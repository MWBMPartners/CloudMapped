// =============================================================================
// CloudMapped — SSHServerIdentityCheck.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The piece the SSH library calls when a server presents its identity, and
//   which answers yes or no.
//
// WHY IT EXISTS AS A SEPARATE, SMALL FILE
//   This is the single decision that stands between a user's files and somebody
//   sitting in the middle of the connection. It should be short enough to read
//   in one go, and it should have nothing else in it.
//
//   The library requires this — it is not an optional setting with a permissive
//   default. That property is the main reason this library was chosen at all:
//   the alternative puts the same check in a separate object the connection
//   never consults, so forgetting it connects to anybody, silently.
//
// THE ONE RULE
//   A key that has CHANGED is always refused, whatever anybody has configured.
//   A first sighting is refused too, unless somebody has actually been shown the
//   fingerprint and agreed to that exact value.
// =============================================================================

import Foundation
import NIOCore
import NIOSSH
import CloudMappedCore

/// Answers the SSH library's question: do we trust this server?
///
/// A final class rather than a struct because the library holds it, and marked
/// as safe to share because everything it holds is immutable and the store
/// behind it serialises its own work.
public final class SSHServerIdentityCheck: NIOSSHClientServerAuthenticationDelegate,
                                           @unchecked Sendable {

    private let host: String
    private let port: Int
    private let keys: SSHHostKeyStore
    private let firstSighting: FirstSightingPolicy
    /// Told what happened, so the application can show a person a fingerprint
    /// and offer to record it. Reporting is separate from deciding: this file
    /// decides, and something else does the asking.
    private let report: @Sendable (HostKeyVerdict) -> Void

    public init(
        host: String,
        port: Int,
        keys: SSHHostKeyStore,
        firstSighting: FirstSightingPolicy = .askFirst,
        report: @escaping @Sendable (HostKeyVerdict) -> Void = { _ in }
    ) {
        self.host = host
        self.port = port
        self.keys = keys
        self.firstSighting = firstSighting
        self.report = report
    }

    public func validateHostKey(
        hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>
    ) {
        let openSSHForm = String(openSSHPublicKey: hostKey)
        let algorithm = openSSHForm.split(separator: " ").first.map(String.init) ?? "unknown"
        let host = self.host
        let port = self.port
        let keys = self.keys
        let firstSighting = self.firstSighting
        let report = self.report

        // The library asks on its own thread and wants an answer through the
        // promise. The record lives behind an actor, so the answer is worked out
        // in a task and delivered when it is ready.
        Task {
            do {
                let verdict = try await keys.verdict(
                    forHost: host, port: port, algorithm: algorithm, publicKey: openSSHForm)
                report(verdict)

                switch verdict {
                case .knownAndUnchanged:
                    // Noting that we saw it again also RE-CHECKS the record, in
                    // one instruction, and says no if it has moved.
                    //
                    // The two steps — working out the verdict, and accepting it
                    // — are not one operation. Between them another part of the
                    // app can record a replacement key, and an earlier version
                    // then swallowed the resulting error and said yes anyway,
                    // accepting a key that had already been superseded.
                    // Cross-review R-010.
                    guard await keys.noteWeSawItAgain(
                        host: host, port: port, algorithm: algorithm, publicKey: openSSHForm)
                    else {
                        validationCompletePromise.fail(
                            SFTPTrustError.theServersIdentityHasChanged(
                                host: host,
                                recorded: "a different key, recorded while this connection "
                                    + "was being checked",
                                presented: SSHHostKeyStore.fingerprint(of: openSSHForm)))
                        return
                    }
                    validationCompletePromise.succeed(())

                case let .changed(recorded, presented):
                    // ALWAYS REFUSED. Not configurable, not overridable here.
                    // Replacing a key that genuinely changed is a separate,
                    // deliberate act with an unmistakable name, done after
                    // somebody has established that the server really was
                    // rebuilt (§160).
                    validationCompletePromise.fail(
                        SFTPTrustError.theServersIdentityHasChanged(
                            host: host, recorded: recorded, presented: presented))

                case let .neverSeenBefore(fingerprint):
                    switch firstSighting {
                    case .askFirst:
                        validationCompletePromise.fail(
                            SFTPTrustError.weHaveNotMetThisServer(
                                host: host, fingerprint: fingerprint))
                    case let .aPersonHasConfirmedThisFingerprint(agreed):
                        // The value agreed to must be the value presented. Without
                        // this, "somebody said yes once" would authorise trusting
                        // whatever turned up afterwards — which is the impostor's
                        // best opportunity, because a first connection is exactly
                        // when there is nothing to compare against.
                        guard agreed == fingerprint else {
                            validationCompletePromise.fail(
                                SFTPTrustError.aPersonConfirmedADifferentFingerprint(
                                    expected: agreed, presented: fingerprint))
                            return
                        }
                        try await keys.remember(host: host, port: port,
                                                algorithm: algorithm, publicKey: openSSHForm)
                        validationCompletePromise.succeed(())
                    }
                }
            } catch {
                // Anything unexpected refuses. A check that cannot run is not a
                // check that passed.
                validationCompletePromise.fail(error)
            }
        }
    }
}
