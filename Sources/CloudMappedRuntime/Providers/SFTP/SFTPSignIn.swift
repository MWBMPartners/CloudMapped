// =============================================================================
// CloudMapped — SFTPSignIn.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   Proving to the server who the USER is, once we have established who the
//   SERVER is.
//
//   Two separate questions, and they are easy to run together. The host key
//   check answers "am I talking to the right machine?". This answers "and does
//   that machine believe I am who I say I am?". Getting the first one wrong is
//   catastrophic; getting this one wrong is merely a refusal.
//
// HOW CREDENTIALS ARE HELD
//   §255: a secret is materialised for as short a time as possible. A password
//   is fetched when it is needed rather than kept, so it exists during a
//   sign-in and not between them. A key is loaded from a file the user chose,
//   never found by rummaging — inside a sandbox `~/.ssh` is the application's
//   own folder anyway, so there is nothing there to find.
//
// WHAT IS OFFERED, AND IN WHAT ORDER
//   A key first, where there is one, because it is the stronger of the two and
//   because a server that accepts it never sees a password at all. A password
//   only if the server asks for one and the user supplied one.
//
//   Nothing is offered twice. A server that keeps asking after everything has
//   been tried is told there is nothing left, which ends the attempt with a
//   clear message rather than looping.
// =============================================================================

import Foundation
import NIOCore
import NIOSSH
import CloudMappedCore

/// How to prove who the user is.
public struct SFTPCredentials: Sendable {
    public let username: String
    /// Fetched when needed rather than held, so a key exists in memory during a
    /// sign-in and not between them (§255).
    public let privateKey: (@Sendable () async throws -> NIOSSHPrivateKey)?
    /// The same, for a password.
    public let password: (@Sendable () async throws -> String)?

    public init(
        username: String,
        privateKey: (@Sendable () async throws -> NIOSSHPrivateKey)? = nil,
        password: (@Sendable () async throws -> String)? = nil
    ) {
        self.username = username
        self.privateKey = privateKey
        self.password = password
    }
}

/// Why a sign-in could not be attempted or did not succeed.
public enum SFTPSignInProblem: Error, Sendable, CustomStringConvertible {
    case theServerAcceptsNothingWeHave([String])
    case everythingWeHaveWasRefused
    case theCredentialCouldNotBeFetched(String)

    public var description: String {
        switch self {
        case let .theServerAcceptsNothingWeHave(what):
            "this server will only accept " + (what.isEmpty ? "methods we do not have" :
                what.joined(separator: " or "))
            + ", and CloudMapped has none of those. A key is what usually works: make one "
            + "with `ssh-keygen -t ed25519` and add its public half to the server."
        case .everythingWeHaveWasRefused:
            "the server refused everything CloudMapped offered. If you are using a key, check "
            + "its public half is in the server's authorised keys and that the user name is "
            + "right — a key meant for one account will be refused by another."
        case let .theCredentialCouldNotBeFetched(why):
            "the sign-in details could not be read: \(why)"
        }
    }
}

/// Offers the user's credentials to a server, one kind at a time.
///
/// A final class because the SSH library holds it, and marked as safe to share
/// because the only thing that changes is which offers have been made, guarded
/// by a lock.
public final class SFTPSignIn: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {

    private let credentials: SFTPCredentials
    private let lock = NSLock()
    private var keyOffered = false
    private var passwordOffered = false
    /// Told what the server said it would accept, so a refusal can explain
    /// itself rather than saying "authentication failed".
    private let report: @Sendable (String) -> Void

    public init(
        credentials: SFTPCredentials,
        report: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.credentials = credentials
        self.report = report
    }

    public func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        let credentials = self.credentials
        let report = self.report

        // What has already been tried, decided once so the two branches below
        // cannot disagree with each other.
        let (offerKey, offerPassword): (Bool, Bool) = lock.withLock {
            let key = !keyOffered && credentials.privateKey != nil
                && availableMethods.contains(.publicKey)
            let password = !key && !passwordOffered && credentials.password != nil
                && availableMethods.contains(.password)
            if key { keyOffered = true }
            if password { passwordOffered = true }
            return (key, password)
        }

        guard offerKey || offerPassword else {
            // Nothing left to try. Failing the promise is how the library is
            // told to stop; leaving it unfulfilled would hang the connection
            // for ever, which is far worse than a clear refusal.
            var accepted: [String] = []
            if availableMethods.contains(.publicKey) { accepted.append("a key") }
            if availableMethods.contains(.password) { accepted.append("a password") }
            let problem: SFTPSignInProblem = (keyOffered || passwordOffered)
                ? .everythingWeHaveWasRefused
                : .theServerAcceptsNothingWeHave(accepted)
            report(problem.description)
            nextChallengePromise.fail(problem)
            return
        }

        Task {
            do {
                if offerKey, let fetch = credentials.privateKey {
                    let key = try await fetch()
                    nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(
                        username: credentials.username, serviceName: "",
                        offer: .privateKey(.init(privateKey: key))))
                } else if offerPassword, let fetch = credentials.password {
                    let secret = try await fetch()
                    nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(
                        username: credentials.username, serviceName: "",
                        offer: .password(.init(password: secret))))
                } else {
                    nextChallengePromise.succeed(nil)
                }
            } catch {
                // Being unable to READ the credential is a different problem
                // from the server refusing it, and saying which saves somebody a
                // great deal of time.
                let problem = SFTPSignInProblem.theCredentialCouldNotBeFetched("\(error)")
                report(problem.description)
                nextChallengePromise.fail(problem)
            }
        }
    }
}
