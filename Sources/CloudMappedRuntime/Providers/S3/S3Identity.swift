// =============================================================================
// CloudMapped — S3Identity.swift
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
// WHAT IT DOES NOT DO YET, STATED PLAINLY
//   It remembers things only while the app is running. Close the app and the
//   identities are minted again from scratch. That is tolerable today because
//   nothing yet persists across a restart, and it is deliberately NOT hidden:
//   the durable version belongs with §155's entity tables, which are the next
//   piece of work on the persistence side.
//
//   To soften it, a first-sighting identity is DERIVED from the connection and
//   the key rather than being random. So two runs that see the same unrenamed
//   object agree about what it is. Only renames need the in-memory record, and
//   only until §155 lands.
// =============================================================================

import Foundation
import CloudMappedCore

/// CloudMapped's record of which stable identity belongs to which S3 key.
///
/// An actor because a transfer engine reads and writes this from several jobs at
/// once, and two jobs minting an identity for the same key simultaneously would
/// otherwise produce two identities for one file.
public actor S3IdentityMap {
    private var itemsByKey: [String: RemoteItem] = [:]

    public init() {}

    /// The identity a key should have when we have never seen it before.
    ///
    /// Derived rather than random, so it is the same on every run. It is built
    /// from the connection as well as the key because §42 says two accounts on
    /// the same provider are different scopes and must never be merged — the
    /// same key in two accounts is two different files.
    public static func derivedIdentity(connection: UUID, key: String) -> UUID {
        let seed = Data("\(connection.uuidString)\u{0000}\(key)".utf8)
        let hex = AWSSignatureV4.sha256Hex(seed)
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while bytes.count < 16, index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        // Stamped as a version-8 UUID: the version reserved for identifiers a
        // program derives for itself, which is exactly what this is.
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5],
                           bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11],
                           bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// What we know about a key, if anything.
    public func item(forKey key: String) -> RemoteItem? { itemsByKey[key] }

    /// Records what we now know about a key.
    ///
    /// If we already had a record, its identity wins. The whole point of this
    /// type is that the identity outlives everything else we know about a file,
    /// so a fresh listing must not quietly replace it.
    @discardableResult
    public func remember(_ observed: RemoteItem) -> RemoteItem {
        guard let known = itemsByKey[observed.remoteID.rawValue], known.id != observed.id else {
            itemsByKey[observed.remoteID.rawValue] = observed
            return observed
        }
        let reconciled = observed.withIdentity(known.id)
        itemsByKey[observed.remoteID.rawValue] = reconciled
        return reconciled
    }

    /// Moves a record from one key to another, keeping the identity.
    ///
    /// This is the operation the whole file exists for. `describe` builds the
    /// new record from the old one so the caller decides what changed — for a
    /// rename that is the name, the key and the metadata generation, and
    /// deliberately NOT the content generation, because the bytes did not move.
    public func rename(
        from oldKey: String, to newKey: String, describe: (RemoteItem?) -> RemoteItem
    ) -> RemoteItem {
        let previous = itemsByKey[oldKey]
        var moved = describe(previous)
        if let previous { moved = moved.withIdentity(previous.id) }
        itemsByKey.removeValue(forKey: oldKey)
        itemsByKey[newKey] = moved
        return moved
    }

    /// Forgets a key, after the object behind it is gone.
    public func forget(_ key: String) { itemsByKey.removeValue(forKey: key) }
}

extension RemoteItem {
    /// The same item under a different stable identity.
    func withIdentity(_ id: UUID) -> RemoteItem {
        RemoteItem(
            id: id, provider: provider, connection: connection, remoteID: remoteID,
            parentRemoteID: parentRemoteID, kind: kind, name: name,
            sizeInBytes: sizeInBytes, contentGeneration: contentGeneration,
            metadataGeneration: metadataGeneration, remoteChecksum: remoteChecksum)
    }
}
