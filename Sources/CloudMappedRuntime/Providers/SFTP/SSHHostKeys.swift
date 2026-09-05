// =============================================================================
// CloudMapped — SSHHostKeys.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The part that decides whether the server on the other end is really the
//   server we meant to talk to.
//
// WHY IT IS THE MOST IMPORTANT FILE IN THE SFTP WORK
//   An SSH server proves who it is with a key. The first time you connect you
//   have nothing to compare it against. Every time after, you do.
//
//   A key that has CHANGED means one of two things. Either somebody rebuilt the
//   server, or something is sitting in the middle pretending to be it and
//   reading everything that goes past — the password, the files, all of it.
//   Those look identical from here. §160 is blunt about the answer: never
//   silently accept a changed host key.
//
//   The word doing the work is "silently". Refusing and explaining is fine.
//   Asking a person is fine. Carrying on as though nothing happened is not.
//
// WHAT THE REST OF THE ESTATE DOES, AND WHY IT IS NOT COPIED
//   Fifteen places across six repositories pass `StrictHostKeyChecking=no`,
//   which accepts a changed key without a word. The product code uses
//   `accept-new`, which does refuse a changed key — but silently trusts a
//   first-seen one, and sets no file of its own, so it quietly edits the user's
//   personal `~/.ssh/known_hosts`.
//
//   Neither is good enough here. CloudMapped keeps its own record, so it can
//   show a person a fingerprint and explain a change — and so it never alters a
//   file the user maintains by hand.
// =============================================================================

import Foundation
import CryptoKit
import CloudMappedCore

/// A server's key, as we recorded it.
public struct KnownHostKey: Sendable, Hashable {
    public let host: String
    public let port: Int
    /// Which kind of key. A server can offer several, and they are remembered
    /// separately — being handed an Ed25519 key when we recorded an ECDSA one is
    /// not a change, it is a different key of a different kind.
    public let algorithm: String
    /// The key itself, in the form OpenSSH writes.
    public let publicKey: String
    /// A short value a person can read out and compare, in the same form
    /// `ssh-keygen` shows: `SHA256:` followed by letters and digits.
    public let fingerprint: String
    public let firstSeenAt: Date
    public let lastSeenAt: Date
}

/// What we make of the key a server just presented.
public enum HostKeyVerdict: Sendable, Hashable, CustomStringConvertible {
    /// We have met this server before and it is presenting the same key.
    case knownAndUnchanged
    /// We have never met this server before.
    case neverSeenBefore(fingerprint: String)
    /// **We have met it before and the key is different.** Either it was
    /// rebuilt, or something is pretending to be it.
    case changed(recorded: String, presented: String)

    public var description: String {
        switch self {
        case .knownAndUnchanged:
            "this is the server we recorded"
        case let .neverSeenBefore(fingerprint):
            "we have not connected to this server before. Its fingerprint is \(fingerprint)"
        case let .changed(recorded, presented):
            "THIS SERVER'S IDENTITY HAS CHANGED. We recorded \(recorded) and it is now "
            + "presenting \(presented). Either the server was rebuilt, or something is "
            + "standing in the middle pretending to be it — and those look identical from "
            + "here. Nothing will be sent until somebody says which it is."
        }
    }
}

/// What to do about a server we have never met.
///
/// A change is never a matter of policy — it is always refused. This is only
/// about the first sighting, where there is genuinely nothing to compare
/// against.
public enum FirstSightingPolicy: Sendable, Hashable {
    /// Refuse, and report the fingerprint so somebody can check it and say yes.
    /// The default, and the right one for anything automatic.
    case askFirst
    /// Trust it and remember it.
    ///
    /// Only for the moment a person has actually been shown the fingerprint and
    /// said yes. Setting this as a default would recreate exactly the behaviour
    /// this file exists to avoid: the first connection to *anything* accepted
    /// without a word, which is the one connection an impostor most wants.
    case aPersonHasConfirmedThisFingerprint(String)
}

/// Remembers which servers we have met, and what key each presented.
public actor SSHHostKeyStore {

    private let store: SQLiteStore
    private let clock: @Sendable () -> Date

    public init(store: SQLiteStore, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.clock = clock
    }

    /// Works out what to make of a key, without recording anything.
    ///
    /// Deciding and remembering are deliberately separate. A verdict of "never
    /// seen before" must not quietly become a record, or the asking would be
    /// theatre.
    public func verdict(
        forHost host: String, port: Int, algorithm: String, publicKey: String
    ) throws -> HostKeyVerdict {
        guard let known = try recorded(host: host, port: port, algorithm: algorithm) else {
            return .neverSeenBefore(fingerprint: Self.fingerprint(of: publicKey))
        }
        guard known.publicKey == publicKey else {
            return .changed(recorded: known.fingerprint,
                            presented: Self.fingerprint(of: publicKey))
        }
        return .knownAndUnchanged
    }

    /// Notes that a server we already trust was seen again.
    ///
    /// Returns false if the record no longer matches — which means somebody
    /// replaced it between our looking and our writing, and the connection being
    /// checked is no longer the one that was approved.
    ///
    /// Separate from `remember` because that one THROWS when the record has
    /// changed, and the caller of this cannot usefully throw: it is inside a
    /// yes-or-no answer to the SSH library. An earlier version swallowed that
    /// failure with `try?` and then said yes anyway — accepting an old key after
    /// its replacement had been recorded. Cross-review R-010.
    public func noteWeSawItAgain(
        host: String, port: Int, algorithm: String, publicKey: String
    ) -> Bool {
        do {
            guard let known = try recorded(host: host, port: port, algorithm: algorithm),
                  known.publicKey == publicKey else { return false }
            try store.run("""
                UPDATE ssh_known_hosts SET last_seen_at = ?
                WHERE host = ? AND port = ? AND algorithm = ? AND public_key = ?;
                """, [.integer(Int64(clock().timeIntervalSince1970)), .text(host),
                      .integer(Int64(port)), .text(algorithm), .text(publicKey)])
            // Exactly one row, or the record moved under us.
            return store.lastChangeCount == 1
        } catch {
            return false
        }
    }

    /// Records a server's key as trusted from now on.
    ///
    /// **Refuses to overwrite a different key.** Remembering a change is how a
    /// change stops being noticeable, and a single call that quietly did so
    /// would undo the entire point of this file. Replacing a key that genuinely
    /// changed is a separate, deliberate act.
    public func remember(
        host: String, port: Int, algorithm: String, publicKey: String
    ) throws {
        if let known = try recorded(host: host, port: port, algorithm: algorithm),
           known.publicKey != publicKey {
            throw SFTPTrustError.wouldHideAChangedKey(
                host: host, recorded: known.fingerprint,
                presented: Self.fingerprint(of: publicKey))
        }
        let now = Int64(clock().timeIntervalSince1970)
        try store.run("""
            INSERT INTO ssh_known_hosts
                (host, port, algorithm, public_key, fingerprint, first_seen_at, last_seen_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(host, port, algorithm) DO UPDATE SET last_seen_at = excluded.last_seen_at;
            """, [.text(host), .integer(Int64(port)), .text(algorithm), .text(publicKey),
                  .text(Self.fingerprint(of: publicKey)), .integer(now), .integer(now)])
    }

    /// Replaces a key that genuinely changed, after somebody established that
    /// the server really was rebuilt.
    ///
    /// A separate method with an unmistakable name, because this is the one
    /// operation that can undo the protection. It should appear in exactly one
    /// place in the application: the moment a person is shown both fingerprints
    /// and says the new one is right.
    public func replaceAfterAPersonConfirmedTheServerWasRebuilt(
        host: String, port: Int, algorithm: String, publicKey: String
    ) throws {
        let now = Int64(clock().timeIntervalSince1970)
        try store.run("""
            INSERT INTO ssh_known_hosts
                (host, port, algorithm, public_key, fingerprint, first_seen_at, last_seen_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(host, port, algorithm) DO UPDATE SET
                public_key   = excluded.public_key,
                fingerprint  = excluded.fingerprint,
                last_seen_at = excluded.last_seen_at;
            """, [.text(host), .integer(Int64(port)), .text(algorithm), .text(publicKey),
                  .text(Self.fingerprint(of: publicKey)), .integer(now), .integer(now)])
    }

    public func forget(host: String, port: Int) throws {
        try store.run("DELETE FROM ssh_known_hosts WHERE host = ? AND port = ?;",
                      [.text(host), .integer(Int64(port))])
    }

    /// Everything we have recorded, so a person can look at it.
    public func everythingRecorded() throws -> [KnownHostKey] {
        try store.query("""
            SELECT host, port, algorithm, public_key, fingerprint, first_seen_at, last_seen_at
            FROM ssh_known_hosts ORDER BY host, port, algorithm;
            """, [], read: Self.read)
    }

    private func recorded(host: String, port: Int, algorithm: String) throws -> KnownHostKey? {
        try store.query("""
            SELECT host, port, algorithm, public_key, fingerprint, first_seen_at, last_seen_at
            FROM ssh_known_hosts WHERE host = ? AND port = ? AND algorithm = ?;
            """, [.text(host), .integer(Int64(port)), .text(algorithm)], read: Self.read).first
    }

    private static func read(_ row: SQLRow) throws -> KnownHostKey {
        guard let host = row.text(0), let port = row.integer(1), let algorithm = row.text(2),
              let key = row.text(3), let fingerprint = row.text(4) else {
            // A damaged row here must never be filled in. A guessed key would
            // either lock somebody out of their own server or, far worse, match
            // something it should not.
            throw SQLiteStore.StoreError.integrityCheckFailed([
                "a recorded SSH server key is incomplete; quarantine the database rather "
                + "than guessing (§156)"
            ])
        }
        return KnownHostKey(
            host: host, port: Int(port), algorithm: algorithm, publicKey: key,
            fingerprint: fingerprint,
            firstSeenAt: Date(timeIntervalSince1970: TimeInterval(row.integer(5) ?? 0)),
            lastSeenAt: Date(timeIntervalSince1970: TimeInterval(row.integer(6) ?? 0)))
    }

    /// The short value a person can compare, in the same form `ssh-keygen -lf`
    /// prints: `SHA256:` followed by the fingerprint in base64 with the padding
    /// removed.
    ///
    /// Matching that format exactly is not cosmetic. It is what lets somebody
    /// read the value off their server with a command they already know and
    /// compare it, character for character, with what CloudMapped shows them. A
    /// fingerprint in a private format is a fingerprint nobody can check.
    public static func fingerprint(of openSSHPublicKey: String) -> String {
        // The line is "algorithm base64key [comment]"; the fingerprint is over
        // the key material, not over the text.
        let parts = openSSHPublicKey.split(separator: " ", maxSplits: 2)
        let material = parts.count >= 2 ? String(parts[1]) : openSSHPublicKey
        guard let raw = Data(base64Encoded: material) else {
            // Rather than throw, produce something that can never match a real
            // fingerprint. A caller comparing it will simply see a difference,
            // which is the safe direction to fail in.
            return "SHA256:unreadable-key"
        }
        let digest = SHA256.hash(data: raw)
        let encoded = Data(digest).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        return "SHA256:\(encoded)"
    }
}

/// Why a connection was refused on trust grounds.
public enum SFTPTrustError: Error, Sendable, CustomStringConvertible {
    case theServersIdentityHasChanged(host: String, recorded: String, presented: String)
    case weHaveNotMetThisServer(host: String, fingerprint: String)
    case aPersonConfirmedADifferentFingerprint(expected: String, presented: String)
    case wouldHideAChangedKey(host: String, recorded: String, presented: String)

    public var description: String {
        switch self {
        case let .theServersIdentityHasChanged(host, recorded, presented):
            "\(host) is not presenting the identity we recorded for it. We have \(recorded) "
            + "and it offered \(presented). Either the server was rebuilt, or something is "
            + "standing in the middle pretending to be it — and those look identical from "
            + "here. Nothing has been sent."
        case let .weHaveNotMetThisServer(host, fingerprint):
            "we have not connected to \(host) before. Its identity is \(fingerprint) — check "
            + "that against the server itself before agreeing to it. On the server, "
            + "`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` prints the same value."
        case let .aPersonConfirmedADifferentFingerprint(expected, presented):
            "somebody agreed to \(expected) but the server presented \(presented). Nothing "
            + "has been sent."
        case let .wouldHideAChangedKey(host, recorded, presented):
            "refusing to quietly record a new identity for \(host): we have \(recorded) and "
            + "this is \(presented). Remembering a change is how a change stops being "
            + "noticeable."
        }
    }
}
