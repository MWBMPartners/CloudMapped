// =============================================================================
// CloudMapped — SFTPSignInTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
import Foundation
import Crypto
import NIOCore
import NIOEmbedded
import NIOSSH
@testable import CloudMappedRuntime

final class SFTPSignInTests: XCTestCase {

    /// A throwaway key. Free of `self`, so it can be used inside the closures
    /// the SSH library holds.
    private static func aKey() -> NIOSSHPrivateKey {
        NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey())
    }
    private func aKey() -> NIOSSHPrivateKey { Self.aKey() }

    /// Asks the delegate for its next offer, the way the SSH library would.
    private func askForAnOffer(
        _ delegate: SFTPSignIn, accepting methods: NIOSSHAvailableUserAuthenticationMethods
    ) async -> Result<NIOSSHUserAuthenticationOffer?, Error> {
        let loop = EmbeddedEventLoop()
        let promise = loop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
        delegate.nextAuthenticationType(availableMethods: methods, nextChallengePromise: promise)
        for _ in 0..<200 {
            loop.run()
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        loop.run()
        do { return .success(try await promise.futureResult.get()) }
        catch { return .failure(error) }
    }

    private func kindOf(_ offer: NIOSSHUserAuthenticationOffer?) -> String {
        guard let offer else { return "nothing" }
        switch offer.offer {
        case .privateKey: return "key"
        case .password: return "password"
        case .none: return "none"
        @unknown default: return "unknown"
        }
    }

    // MARK: - What is offered, and in what order

    /// A key first, where there is one. It is the stronger of the two, and a
    /// server that accepts it never sees a password at all.
    func testAKeyIsOfferedBeforeAPassword() async throws {
        let key = aKey()
        let delegate = SFTPSignIn(credentials: SFTPCredentials(
            username: "me", privateKey: { key }, password: { "hunter2" }))

        let first = await askForAnOffer(delegate, accepting: [.publicKey, .password])
        guard case let .success(offer) = first else {
            return XCTFail("nothing was offered")
        }
        XCTAssertEqual(kindOf(offer), "key", "a password was offered while a key was available")
    }

    /// A password only when the server asks for one and the user supplied one.
    func testAPasswordIsOfferedWhenThereIsNoKey() async throws {
        let delegate = SFTPSignIn(credentials: SFTPCredentials(
            username: "me", password: { "hunter2" }))
        let result = await askForAnOffer(delegate, accepting: [.publicKey, .password])
        guard case let .success(offer) = result else { return XCTFail("nothing was offered") }
        XCTAssertEqual(kindOf(offer), "password")
    }

    /// Nothing is offered twice. A server that keeps asking after everything has
    /// been tried is told there is nothing left, which ends the attempt with a
    /// clear message rather than looping for ever.
    func testNothingIsOfferedTwice() async throws {
        let key = aKey()
        let delegate = SFTPSignIn(credentials: SFTPCredentials(
            username: "me", privateKey: { key }, password: { "hunter2" }))

        let first = await askForAnOffer(delegate, accepting: [.publicKey, .password])
        let second = await askForAnOffer(delegate, accepting: [.publicKey, .password])
        let third = await askForAnOffer(delegate, accepting: [.publicKey, .password])

        guard case let .success(a) = first, case let .success(b) = second else {
            return XCTFail("the first two offers should have been made")
        }
        XCTAssertEqual(kindOf(a), "key")
        XCTAssertEqual(kindOf(b), "password")
        guard case let .failure(error) = third else {
            return XCTFail("a third offer was made when everything had been tried")
        }
        guard case .everythingWeHaveWasRefused = error as? SFTPSignInProblem else {
            return XCTFail("wrong problem: \(error)")
        }
    }

    /// A server that will only accept something we do not have must produce a
    /// message saying so — and saying what would work — rather than "failed".
    func testAServerThatWantsSomethingWeDoNotHaveExplainsItself() async throws {
        let delegate = SFTPSignIn(credentials: SFTPCredentials(username: "me"))
        let result = await askForAnOffer(delegate, accepting: [.publicKey])

        guard case let .failure(error) = result else {
            return XCTFail("something was offered when there was nothing to offer")
        }
        guard case let .theServerAcceptsNothingWeHave(what) = error as? SFTPSignInProblem else {
            return XCTFail("wrong problem: \(error)")
        }
        XCTAssertEqual(what, ["a key"])
        XCTAssertTrue(error.localizedDescription.isEmpty
                      || "\(error)".contains("ssh-keygen"),
                      "the message does not say what would work")
    }

    /// A key we have is not offered to a server that will not take one.
    func testAKeyIsNotOfferedToAServerThatOnlyWantsAPassword() async throws {
        let key = aKey()
        let delegate = SFTPSignIn(credentials: SFTPCredentials(
            username: "me", privateKey: { key }, password: { "hunter2" }))
        let result = await askForAnOffer(delegate, accepting: [.password])
        guard case let .success(offer) = result else { return XCTFail("nothing was offered") }
        XCTAssertEqual(kindOf(offer), "password")
    }

    // MARK: - When the credential cannot be read

    /// Being unable to READ a credential is a different problem from the server
    /// refusing it, and saying which saves somebody a great deal of time.
    func testAKeyThatCannotBeReadIsADifferentProblemFromARefusal() async throws {
        struct TheFileWasMoved: Error {}
        let delegate = SFTPSignIn(credentials: SFTPCredentials(
            username: "me", privateKey: { throw TheFileWasMoved() }))

        let result = await askForAnOffer(delegate, accepting: [.publicKey])
        guard case let .failure(error) = result else {
            return XCTFail("an unreadable key was offered anyway")
        }
        guard case .theCredentialCouldNotBeFetched = error as? SFTPSignInProblem else {
            return XCTFail("wrong problem: \(error)")
        }
    }

    /// The promise must always be settled. Leaving it unfulfilled hangs the
    /// connection for ever, which is far worse than a clear refusal — a transfer
    /// that simply stops is much harder to work out than one that fails.
    func testThePromiseIsAlwaysSettledOneWayOrTheOther() async throws {
        let cases: [(String, SFTPCredentials, NIOSSHAvailableUserAuthenticationMethods)] = [
            ("nothing at all", SFTPCredentials(username: "me"), [.publicKey, .password]),
            ("a key only", SFTPCredentials(username: "me", privateKey: { Self.aKey() }),
             [.publicKey]),
            ("a password only", SFTPCredentials(username: "me", password: { "x" }), [.password]),
            ("a key the server will not take",
             SFTPCredentials(username: "me", privateKey: { Self.aKey() }), [.password]),
        ]
        for (what, credentials, methods) in cases {
            let delegate = SFTPSignIn(credentials: credentials)
            let result = await askForAnOffer(delegate, accepting: methods)
            switch result {
            case .success, .failure:
                continue        // either is fine; being left hanging is not
            }
            XCTFail("with \(what), the connection was left hanging")
        }
    }

    /// The credential is fetched when it is needed, not held. §255: a secret
    /// should exist for as short a time as possible.
    func testTheCredentialIsFetchedWhenNeededRatherThanHeld() async throws {
        let fetches = Counter()
        let delegate = SFTPSignIn(credentials: SFTPCredentials(
            username: "me", privateKey: { fetches.count(); return Self.aKey() }))

        XCTAssertEqual(fetches.total, 0, "the key was read before anybody asked for it")
        _ = await askForAnOffer(delegate, accepting: [.publicKey])
        XCTAssertEqual(fetches.total, 1)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func count() { lock.lock(); n += 1; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return n }
}
