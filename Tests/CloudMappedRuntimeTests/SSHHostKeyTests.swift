// =============================================================================
// CloudMapped — SSHHostKeyTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// This is the single decision standing between a user's files and somebody
// sitting in the middle of the connection, so it is tested harder than anything
// else in the SFTP work.
// =============================================================================

import XCTest
import Foundation
import CryptoKit
import NIOCore
import NIOEmbedded
import NIOSSH
@testable import CloudMappedRuntime
import CloudMappedCore

final class SSHHostKeyTests: XCTestCase {

    private var folder: URL!
    private var store: SQLiteStore!
    private var keys: SSHHostKeyStore!
    private let when = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-hostkeys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try SQLiteStore(url: folder.appendingPathComponent("store.sqlite"))
        try CloudMappedSchema.bringUpToDate(store)
        keys = SSHHostKeyStore(store: store, clock: { [when] in when })
    }

    override func tearDownWithError() throws {
        keys = nil
        store = nil
        try? FileManager.default.removeItem(at: folder)
    }

    /// A real key, in the form OpenSSH writes.
    private func aKey(_ seed: UInt8) -> String {
        let key = NIOSSHPrivateKey(ed25519Key: .init())
        _ = seed
        return String(openSSHPublicKey: key.publicKey)
    }

    // MARK: - The rule that matters most

    /// §160: never silently accept a changed host key. Either the server was
    /// rebuilt, or something is standing in the middle pretending to be it — and
    /// those look identical from here.
    func testAChangedIdentityIsRefused() async throws {
        let original = aKey(1)
        let different = aKey(2)
        try await keys.remember(host: "files.example.com", port: 22,
                                algorithm: "ssh-ed25519", publicKey: original)

        let verdict = try await keys.verdict(
            forHost: "files.example.com", port: 22,
            algorithm: "ssh-ed25519", publicKey: different)

        guard case let .changed(recorded, presented) = verdict else {
            return XCTFail("a changed identity was not noticed: \(verdict)")
        }
        XCTAssertNotEqual(recorded, presented)
        XCTAssertTrue(verdict.description.contains("standing in the middle"),
                      "the explanation does not say what the danger actually is")
    }

    /// Recording a change would be how a change stops being noticeable. The
    /// ordinary "remember this" call must refuse to do it.
    func testTheOrdinaryRememberCallWillNotOverwriteADifferentKey() async throws {
        let original = aKey(1)
        try await keys.remember(host: "files.example.com", port: 22,
                                algorithm: "ssh-ed25519", publicKey: original)
        do {
            try await keys.remember(host: "files.example.com", port: 22,
                                    algorithm: "ssh-ed25519", publicKey: aKey(2))
            XCTFail("a changed identity was quietly recorded")
        } catch let error as SFTPTrustError {
            guard case .wouldHideAChangedKey = error else {
                return XCTFail("wrong refusal: \(error)")
            }
        }
        // And the original is untouched.
        let verdict = try await keys.verdict(forHost: "files.example.com", port: 22,
                                             algorithm: "ssh-ed25519", publicKey: original)
        XCTAssertEqual(verdict, .knownAndUnchanged)
    }

    /// Replacing a key that genuinely changed is possible, but only through a
    /// method whose name makes it impossible to call by accident.
    func testAKeyCanBeReplacedOnlyThroughTheDeliberateRoute() async throws {
        let original = aKey(1)
        let rebuilt = aKey(2)
        try await keys.remember(host: "files.example.com", port: 22,
                                algorithm: "ssh-ed25519", publicKey: original)
        try await keys.replaceAfterAPersonConfirmedTheServerWasRebuilt(
            host: "files.example.com", port: 22, algorithm: "ssh-ed25519", publicKey: rebuilt)

        let verdict = try await keys.verdict(forHost: "files.example.com", port: 22,
                                             algorithm: "ssh-ed25519", publicKey: rebuilt)
        XCTAssertEqual(verdict, .knownAndUnchanged)
    }

    // MARK: - First sightings

    func testAServerWeHaveNotMetIsReportedRatherThanTrusted() async throws {
        let verdict = try await keys.verdict(forHost: "new.example.com", port: 22,
                                             algorithm: "ssh-ed25519", publicKey: aKey(1))
        guard case let .neverSeenBefore(fingerprint) = verdict else {
            return XCTFail("got \(verdict)")
        }
        XCTAssertTrue(fingerprint.hasPrefix("SHA256:"))
    }

    /// Deciding and remembering are separate. A verdict of "never seen before"
    /// must not quietly become a record, or asking would be theatre.
    func testAskingDoesNotSilentlyRecordAnything() async throws {
        _ = try await keys.verdict(forHost: "new.example.com", port: 22,
                                   algorithm: "ssh-ed25519", publicKey: aKey(1))
        let recorded = try await keys.everythingRecorded()
        XCTAssertTrue(recorded.isEmpty, "merely asking recorded the server as trusted")
    }

    /// A server can offer several kinds of key. Being handed one kind when we
    /// recorded another is not a change — it is a different key of a different
    /// kind, and treating it as a change would alarm people for no reason.
    func testDifferentKindsOfKeyAreRememberedSeparately() async throws {
        try await keys.remember(host: "files.example.com", port: 22,
                                algorithm: "ssh-ed25519", publicKey: aKey(1))
        let verdict = try await keys.verdict(forHost: "files.example.com", port: 22,
                                             algorithm: "ecdsa-sha2-nistp256",
                                             publicKey: aKey(2))
        guard case .neverSeenBefore = verdict else {
            return XCTFail("a different KIND of key was reported as a change: \(verdict)")
        }
    }

    /// The same host on a different port is a different server.
    func testTheSameNameOnADifferentPortIsADifferentServer() async throws {
        try await keys.remember(host: "files.example.com", port: 22,
                                algorithm: "ssh-ed25519", publicKey: aKey(1))
        let verdict = try await keys.verdict(forHost: "files.example.com", port: 2222,
                                             algorithm: "ssh-ed25519", publicKey: aKey(2))
        guard case .neverSeenBefore = verdict else { return XCTFail("got \(verdict)") }
    }

    // MARK: - The fingerprint people actually compare

    /// The value shown must be the same value `ssh-keygen -lf` prints, character
    /// for character. A fingerprint in a private format is one nobody can check.
    func testTheFingerprintIsInTheFormPeopleCanCompare() {
        let key = aKey(1)
        let fingerprint = SSHHostKeyStore.fingerprint(of: key)

        XCTAssertTrue(fingerprint.hasPrefix("SHA256:"), fingerprint)
        XCTAssertFalse(fingerprint.contains("="), "OpenSSH removes the padding; this did not")

        // And it is genuinely the fingerprint of the key material, not of the text.
        let material = String(key.split(separator: " ")[1])
        let raw = Data(base64Encoded: material)!
        let expected = "SHA256:" + Data(SHA256.hash(data: raw)).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(fingerprint, expected)
    }

    /// Two different keys must never produce the same fingerprint, or the whole
    /// comparison is worthless.
    func testDifferentKeysHaveDifferentFingerprints() {
        var seen: Set<String> = []
        for _ in 0..<20 {
            seen.insert(SSHHostKeyStore.fingerprint(of: aKey(0)))
        }
        XCTAssertEqual(seen.count, 20)
    }

    /// A key we cannot read must produce something that can never match a real
    /// fingerprint, so a comparison simply finds a difference — which is the
    /// safe direction to fail in.
    func testAnUnreadableKeyCannotAccidentallyMatch() {
        let nonsense = SSHHostKeyStore.fingerprint(of: "ssh-ed25519 not-base64-at-all")
        // The property that matters is that it cannot match a real one, so a
        // comparison simply finds a difference — the safe direction to fail in.
        for _ in 0..<20 {
            XCTAssertNotEqual(nonsense, SSHHostKeyStore.fingerprint(of: aKey(1)))
        }
        XCTAssertTrue(nonsense.contains("unreadable"),
                      "an unreadable key produced something indistinguishable from a real "
                      + "fingerprint: \(nonsense)")
    }

    // MARK: - The check the SSH library actually calls

    private func askTheCheck(
        _ check: SSHServerIdentityCheck, key: NIOSSHPublicKey
    ) async -> Result<Void, Error> {
        // An embedded loop rather than a real thread pool: this test is about a
        // decision, not about networking, and a decision should not need threads.
        let loop = EmbeddedEventLoop()
        let promise = loop.makePromise(of: Void.self)
        check.validateHostKey(hostKey: key, validationCompletePromise: promise)
        // The answer is worked out in a task, so the loop is nudged until it
        // arrives rather than assumed to be instant.
        for _ in 0..<200 {
            loop.run()
            
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        loop.run()
        do {
            return .success(try await promise.futureResult.get())
        } catch {
            return .failure(error)
        }
    }

    /// Everything above, exercised through the actual interface the SSH library
    /// calls — because a rule that is only enforced in a helper nobody calls is
    /// not enforced.
    func testTheLibrarysOwnCheckRefusesAChangedIdentity() async throws {
        let server = NIOSSHPrivateKey(ed25519Key: .init())
        let impostor = NIOSSHPrivateKey(ed25519Key: .init())
        try await keys.remember(host: "files.example.com", port: 22,
                                algorithm: "ssh-ed25519",
                                publicKey: String(openSSHPublicKey: server.publicKey))

        let check = SSHServerIdentityCheck(host: "files.example.com", port: 22, keys: keys)
        let answer = await askTheCheck(check, key: impostor.publicKey)

        guard case let .failure(error) = answer else {
            return XCTFail("the connection was allowed to an impostor")
        }
        guard case .theServersIdentityHasChanged = error as? SFTPTrustError else {
            return XCTFail("wrong refusal: \(error)")
        }
    }

    func testTheLibrarysOwnCheckAllowsTheServerWeRecorded() async throws {
        let server = NIOSSHPrivateKey(ed25519Key: .init())
        try await keys.remember(host: "files.example.com", port: 22,
                                algorithm: "ssh-ed25519",
                                publicKey: String(openSSHPublicKey: server.publicKey))

        let check = SSHServerIdentityCheck(host: "files.example.com", port: 22, keys: keys)
        let answer = await askTheCheck(check, key: server.publicKey)
        guard case .success = answer else { return XCTFail("the right server was refused") }
    }

    /// The default for a server we have never met is to refuse and report the
    /// fingerprint — not to trust it. Trusting a first sighting without a word
    /// is exactly what an impostor most wants, because a first connection is
    /// when there is nothing to compare against.
    func testTheLibrarysOwnCheckRefusesAServerWeHaveNotMet() async throws {
        let server = NIOSSHPrivateKey(ed25519Key: .init())
        let check = SSHServerIdentityCheck(host: "new.example.com", port: 22, keys: keys)
        let answer = await askTheCheck(check, key: server.publicKey)

        guard case let .failure(error) = answer,
              case .weHaveNotMetThisServer = error as? SFTPTrustError else {
            return XCTFail("a server we have never met was trusted without a word")
        }
    }

    /// A person can agree to a first sighting — but the value they agreed to
    /// must be the value presented. Otherwise "somebody said yes once" would
    /// authorise trusting whatever turned up next.
    func testAgreeingToOneFingerprintDoesNotAuthoriseAnother() async throws {
        let expected = NIOSSHPrivateKey(ed25519Key: .init())
        let whatTurnedUp = NIOSSHPrivateKey(ed25519Key: .init())
        let agreed = SSHHostKeyStore.fingerprint(
            of: String(openSSHPublicKey: expected.publicKey))

        let check = SSHServerIdentityCheck(
            host: "new.example.com", port: 22, keys: keys,
            firstSighting: .aPersonHasConfirmedThisFingerprint(agreed))
        let answer = await askTheCheck(check, key: whatTurnedUp.publicKey)

        guard case let .failure(error) = answer,
              case .aPersonConfirmedADifferentFingerprint = error as? SFTPTrustError else {
            return XCTFail("agreeing to one server authorised a different one")
        }
        let recorded = try await keys.everythingRecorded()
        XCTAssertTrue(recorded.isEmpty, "the wrong server was recorded as trusted")
    }

    func testAgreeingToTheRightFingerprintConnectsAndRecordsIt() async throws {
        let server = NIOSSHPrivateKey(ed25519Key: .init())
        let agreed = SSHHostKeyStore.fingerprint(of: String(openSSHPublicKey: server.publicKey))

        let check = SSHServerIdentityCheck(
            host: "new.example.com", port: 22, keys: keys,
            firstSighting: .aPersonHasConfirmedThisFingerprint(agreed))
        let answer = await askTheCheck(check, key: server.publicKey)

        guard case .success = answer else { return XCTFail("the agreed server was refused") }
        let recorded = try await keys.everythingRecorded()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.fingerprint, agreed)
        XCTAssertEqual(recorded.first?.host, "new.example.com")
    }

    /// A record with a piece missing must never exist in the first place, and if
    /// one somehow did it must never be filled in with something plausible. A
    /// guessed key would either lock somebody out of their own server or, far
    /// worse, match something it should not.
    ///
    /// The database refuses to store one at all, which is the stronger of the
    /// two guarantees — the reading side's refusal is the second line.
    func testARecordWithAPieceMissingCannotEvenBeStored() throws {
        XCTAssertThrowsError(try store.run("""
            INSERT INTO ssh_known_hosts
                (host, port, algorithm, public_key, fingerprint, first_seen_at, last_seen_at)
            VALUES (?, ?, ?, ?, ?, ?, ?);
            """, [.text("broken.example.com"), .integer(22), .text("ssh-ed25519"),
                  .null, .text("SHA256:whatever"), .integer(0), .integer(0)]))

        // And the same host with everything present is accepted, so the refusal
        // above is about the missing piece and not about the statement itself.
        XCTAssertNoThrow(try store.run("""
            INSERT INTO ssh_known_hosts
                (host, port, algorithm, public_key, fingerprint, first_seen_at, last_seen_at)
            VALUES (?, ?, ?, ?, ?, ?, ?);
            """, [.text("fine.example.com"), .integer(22), .text("ssh-ed25519"),
                  .text("ssh-ed25519 AAAA"), .text("SHA256:whatever"),
                  .integer(0), .integer(0)]))
    }
}
