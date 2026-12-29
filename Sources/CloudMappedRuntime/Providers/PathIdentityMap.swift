// =============================================================================
// CloudMapped — PathIdentityMap.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT PROBLEM THIS SOLVES, IN PLAIN WORDS
//   §73 is blunt about it: never treat a file's location as its identity. If you
//   do, renaming a file looks like deleting one file and creating another, and a
//   sync will happily re-upload gigabytes because someone changed a name.
//
//   S3 makes that awkward, because in S3 the location IS all there is. An object
//   has a key and nothing else that survives being renamed — and S3 has no
//   rename at all, only "copy to a new key, then delete the old one". So after a
//   rename there is genuinely no thread connecting the new object to the old
//   one, unless we keep one ourselves.
//
//   That is what this is: CloudMapped's own record of "this key is that file".
//
// HOW LONG IT REMEMBERS
//   Give it a `RemoteItemStore` and it remembers on disk, so identities survive
//   the app being closed. Without one it remembers only while the app is
//   running — which is fine for a test and not fine for a user's files, so
//   production code should always pass one.
//
//   Either way, a first-sighting identity is DERIVED from the account and the
//   key rather than being random, so two runs that see the same unrenamed object
//   agree about what it is even with nothing written down.
// =============================================================================

import Foundation
import CloudMappedCore

/// CloudMapped's record of which stable identity belongs to which location.
///
/// Shared by every provider that addresses things by a path or a key rather than
/// by a lasting identifier of its own — S3 and SFTP today. It was written for S3
/// and made common when SFTP turned out to need exactly the same thing: without
/// it, a rename with no database behind it returned the OLD location's identity
/// while a later look-up returned the NEW location's, so one file had two
/// identities depending on which way you asked. Cross-review R-011 (finding 6).
///
/// An actor because a transfer engine reads and writes this from several jobs at
/// once, and two jobs minting an identity for the same key simultaneously would
/// otherwise produce two identities for one file.
public actor PathIdentityMap {
    /// Where identities are kept between runs. Without one, everything here is
    /// forgotten when the app closes.
    private let durable: RemoteItemStore?
    /// The account these keys belong to. Two accounts at the same provider are
    /// different scopes and must never be merged (§42).
    private let connection: UUID

    /// Only used when there is nowhere lasting to keep things.
    ///
    /// Keyed by `RemoteItemID`, which compares byte for byte. Plain Swift text
    /// treats two spellings of the same accented letter as equal; a storage
    /// service comparing bytes does not, so keying by text merged two genuinely
    /// different files into one entry. Cross-review R-007 (finding 1).
    private var itemsByKey: [RemoteItemID: RemoteItem] = [:]
    /// Which key currently holds each identity.
    ///
    /// This is what stops two live files ending up as the same file. Rename
    /// `a.txt` to `b.txt` and the identity derived from `a.txt` travels with it.
    /// Create a NEW `a.txt` afterwards and it would derive that very same
    /// identity again — so there would be two different files claiming to be one
    /// file, and anything working by identity could merge or replace the wrong
    /// one. Cross-review R-006 (finding 4).
    private var keysByIdentity: [UUID: RemoteItemID] = [:]

    public init(connection: UUID, durable: RemoteItemStore? = nil) {
        self.connection = connection
        self.durable = durable
    }

    /// The identity a key should have when we have never seen it before.
    ///
    /// Derived rather than random, so it is the same on every run. It is built
    /// from the connection as well as the key because §42 says two accounts on
    /// the same provider are different scopes and must never be merged — the
    /// same key in two accounts is two different files.
    public static func derivedIdentity(connection: UUID, key: String) -> UUID {
        // Shared with SFTP rather than written twice. Two copies of a rule about
        // identity would drift, and the day they disagree is the day the same
        // file gets two identities on one machine.
        StableIdentity.forLocation(key, inAccount: connection)
    }

    /// What we know about a key, if anything.
    ///
    /// Asks memory first and the lasting record second, because the lasting
    /// record is a file on disk and the answer is usually already to hand.
    public func item(forKey key: String) async throws -> RemoteItem? {
        // With somewhere lasting to look, NOTHING is remembered here.
        //
        // Keeping a copy as well seems obviously faster and is a trap. Two of
        // these can share one lasting record — the app and a background service,
        // say — and then one renames a file while the other is still holding the
        // old answer. The stale one keeps handing out an identity for a name
        // that has moved on, and a file created at that freed name inherits it.
        // A local database file is cheap to ask. Cross-review R-007 (finding 5).
        if let durable {
            return try await durable.item(connection: connection, remoteID: RemoteItemID(key))
        }
        return itemsByKey[RemoteItemID(key)]
    }

    /// Records what we now know about a key.
    ///
    /// Three cases, in order:
    ///
    ///   1. We already know this key. Its existing identity wins — the whole
    ///      point of this type is that the identity outlives everything else we
    ///      know about a file, so a fresh listing must not replace it.
    ///   2. The identity being offered already belongs to a DIFFERENT key. A
    ///      fresh one is minted, because two live files must never share an
    ///      identity.
    ///   3. Otherwise the offered identity is used as it stands.
    @discardableResult
    public func remember(_ observed: RemoteItem) async throws -> RemoteItem {
        // With somewhere lasting to keep it, that is the authority: it holds
        // identities from previous runs, and the database itself enforces the
        // one-identity-per-location rule rather than leaving it to careful code.
        if let durable { return try await durable.remember(observed) }
        return rememberInMemory(observed)
    }

    /// The forgetful version, for when there is nowhere lasting to write.
    @discardableResult
    private func rememberInMemory(_ observed: RemoteItem) -> RemoteItem {
        let key = observed.remoteID

        if let known = itemsByKey[key] {
            let reconciled = observed.withIdentity(known.id)
            itemsByKey[key] = reconciled
            keysByIdentity[known.id] = key
            return reconciled
        }

        var identity = observed.id
        if let owner = keysByIdentity[identity], owner != key {
            // Random rather than derived: there is nothing left to derive it
            // from that would not collide again.
            identity = UUID()
        }
        let settled = observed.withIdentity(identity)
        itemsByKey[key] = settled
        keysByIdentity[identity] = key
        return settled
    }

    /// Moves a record from one key to another, keeping the identity.
    ///
    /// This is the operation the whole file exists for. `describe` builds the
    /// new record from the old one so the caller decides what changed — for a
    /// rename that is the name, the key and the metadata generation.
    /// - Parameter alsoMovingWhatIsInside: pass `true` when a FOLDER is being
    ///   renamed on a provider that addresses things by path, because everything
    ///   inside it silently changes address too. Without this their records still
    ///   name the old location, are then read as gone, and the whole folder is
    ///   re-uploaded as new. Cross-review R-011 (finding 7).
    public func rename(
        from oldKey: String, to newKey: String,
        alsoMovingWhatIsInside: Bool = false,
        describe: @Sendable (RemoteItem?) -> RemoteItem
    ) async throws -> RemoteItem {
        if let durable {
            return try await durable.rename(
                connection: connection, from: RemoteItemID(oldKey), to: RemoteItemID(newKey),
                alsoMovingWhatIsInside: alsoMovingWhatIsInside,
                describe: describe)
        }
        let previous = itemsByKey[RemoteItemID(oldKey)]
        var moved = describe(previous)
        if let previous { moved = moved.withIdentity(previous.id) }
        itemsByKey.removeValue(forKey: RemoteItemID(oldKey))
        itemsByKey[RemoteItemID(newKey)] = moved
        keysByIdentity[moved.id] = RemoteItemID(newKey)

        if alsoMovingWhatIsInside {
            // Same rule as the lasting version: the old address plus a separator,
            // so `/a/b` moves `/a/b/c` and never `/a/bb`.
            let oldPrefix = oldKey + "/"
            let newPrefix = newKey + "/"
            for (key, item) in itemsByKey where key.rawValue.hasPrefix(oldPrefix) {
                let moved = RemoteItemID(newPrefix + key.rawValue.dropFirst(oldPrefix.count))
                let parent = item.parentRemoteID.map { was -> RemoteItemID in
                    if was.rawValue == oldKey { return RemoteItemID(newKey) }
                    if was.rawValue.hasPrefix(oldPrefix) {
                        return RemoteItemID(newPrefix + was.rawValue.dropFirst(oldPrefix.count))
                    }
                    return was
                }
                itemsByKey.removeValue(forKey: key)
                itemsByKey[moved] = item.at(moved, under: parent)
                keysByIdentity[item.id] = moved
            }
        }
        return moved
    }

    /// Forgets a key, after the object behind it is gone.
    public func forget(_ key: String) async throws {
        if let gone = itemsByKey.removeValue(forKey: RemoteItemID(key)) {
            keysByIdentity.removeValue(forKey: gone.id)
        }
        try await durable?.forget(connection: connection, remoteID: RemoteItemID(key))
    }
}

extension RemoteItem {
    /// The same item at a different address, keeping everything else.
    func at(_ remoteID: RemoteItemID, under parentRemoteID: RemoteItemID?) -> RemoteItem {
        RemoteItem(
            id: id, provider: provider, connection: connection, remoteID: remoteID,
            parentRemoteID: parentRemoteID, kind: kind, name: name,
            sizeInBytes: sizeInBytes, contentGeneration: contentGeneration,
            metadataGeneration: metadataGeneration, remoteChecksum: remoteChecksum)
    }

    /// The same item under a different stable identity.
    func withIdentity(_ id: UUID) -> RemoteItem {
        RemoteItem(
            id: id, provider: provider, connection: connection, remoteID: remoteID,
            parentRemoteID: parentRemoteID, kind: kind, name: name,
            sizeInBytes: sizeInBytes, contentGeneration: contentGeneration,
            metadataGeneration: metadataGeneration, remoteChecksum: remoteChecksum)
    }
}
