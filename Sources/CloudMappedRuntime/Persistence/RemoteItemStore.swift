// =============================================================================
// CloudMapped — RemoteItemStore.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   CloudMapped's own record of which file is which — kept on disk, so it
//   survives the app being closed.
//
// WHY IT HAS TO EXIST
//   §73 says never treat a file's location as its identity, and the reason is
//   practical rather than philosophical. If the name IS the identity, then
//   renaming a file looks exactly like deleting one file and creating another —
//   so a sync throws away the copy it had and fetches the whole thing again,
//   and a large file costs a user their afternoon and their data allowance for
//   nothing.
//
//   Some services give you a lasting identifier and this is easy. S3 does not:
//   an object has a key, and a rename is "copy to a new key, delete the old
//   one", after which nothing connects the two. So the connection has to be
//   ours, and it has to be written down.
//
// WHAT THE DATABASE ENFORCES THAT CODE ALONE DID NOT
//   One identity per location, and one location per identity. The in-memory
//   version of this got that wrong — rename `a` to `b`, create a new `a`, and
//   both live files ended up claiming to be the same file (cross-review R-006,
//   finding 4). Here it is a rule the database itself will not let us break.
// =============================================================================

import Foundation
import CloudMappedCore

/// The lasting record of which file is which.
///
/// An actor because several transfers ask it questions at once, and two of them
/// deciding at the same moment that a newly seen file needs an identity would
/// otherwise create two.
public actor RemoteItemStore {

    private let store: SQLiteStore

    /// Takes a database that has already been brought up to date.
    ///
    /// Deliberately not doing the updating itself: bringing a database up to
    /// date can need the owner's approval for a step that discards something
    /// (§202), and that is not a decision to make quietly inside a constructor.
    public init(store: SQLiteStore) {
        self.store = store
    }

    // MARK: - Accounts

    /// Records an account, or updates what it is called.
    ///
    /// The identifier is the caller's, not generated here, because it also
    /// appears in capability names and receipts — so it has to be decided
    /// before anything is stored.
    public func rememberConnection(
        id: UUID, provider: ProviderIdentifier, label: String, at moment: Date = Date()
    ) throws {
        try store.run("""
            INSERT INTO provider_connections (id, provider, label, created_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET label = excluded.label;
            """, [.text(id.uuidString), .text(provider.rawValue), .text(label),
                  .integer(Int64(moment.timeIntervalSince1970))])
    }

    public func connectionExists(_ id: UUID) throws -> Bool {
        try !store.query("SELECT 1 FROM provider_connections WHERE id = ?;",
                         [.text(id.uuidString)]) { _ in () }.isEmpty
    }

    // MARK: - Files and folders

    /// What we know about a location, if anything.
    public func item(connection: UUID, remoteID: RemoteItemID) throws -> RemoteItem? {
        try store.query(Self.selectColumns + " WHERE connection = ? AND remote_id = ?;",
                        [.text(connection.uuidString), .text(remoteID.rawValue)],
                        read: Self.read).first
    }

    /// Everything directly inside a folder. A `nil` parent means the top level.
    public func children(of parent: RemoteItemID?, in connection: UUID) throws -> [RemoteItem] {
        if let parent {
            return try store.query(
                Self.selectColumns + " WHERE connection = ? AND parent_remote_id = ? ORDER BY name;",
                [.text(connection.uuidString), .text(parent.rawValue)], read: Self.read)
        }
        return try store.query(
            Self.selectColumns + " WHERE connection = ? AND parent_remote_id IS NULL ORDER BY name;",
            [.text(connection.uuidString)], read: Self.read)
    }

    /// Records what we have just seen, and returns it under whatever identity it
    /// should really have.
    ///
    /// Three cases, in order:
    ///
    ///   1. We already have a record for this location. Its identity wins —
    ///      that is the whole point of keeping one, and a fresh sighting must
    ///      not replace it.
    ///   2. The identity being offered already belongs to somewhere else. A new
    ///      one is made, because two live files must never claim to be one.
    ///   3. Otherwise the offered identity is used as it stands, which is what
    ///      makes a first sighting agree between runs when the caller derives it
    ///      from something stable.
    @discardableResult
    public func remember(_ observed: RemoteItem, at moment: Date = Date()) throws -> RemoteItem {
        try store.inTransaction {
            let existing = try self.item(connection: observed.connection, remoteID: observed.remoteID)
            let settled: RemoteItem
            if let existing {
                settled = observed.withIdentity(existing.id)
            } else {
                settled = try self.settleIdentity(for: observed)
            }
            try self.write(settled, at: moment)
            return settled
        }
    }

    /// Gives a record an identity nothing else is using.
    ///
    /// If the identity being offered already belongs to a different file — a
    /// different account, or a different name in the same account — a fresh one
    /// is made. Two live files must never claim to be one, and the caller cannot
    /// know: it derives an identity from the name, and a name freed by a rename
    /// derives the same one all over again.
    ///
    /// The account is checked as well as the name. Without that, offering an
    /// identity that belonged to ANOTHER ACCOUNT'S file quietly moved that
    /// file's record to this name — one user's file record overwritten by
    /// another's, which §42 forbids outright. Cross-review R-007 reproduced it
    /// against a real database.
    private func settleIdentity(for observed: RemoteItem) throws -> RemoteItem {
        guard let owner = try location(of: observed.id) else { return observed }
        if owner == (observed.connection, observed.remoteID.rawValue) { return observed }
        return observed.withIdentity(UUID())
    }

    @discardableResult
    /// Moves a record from one location to another, keeping its identity.
    ///
    /// - Parameter alsoMovingWhatIsInside: pass `true` when the thing being
    ///   renamed is a FOLDER on a provider that addresses items by path. Renaming
    ///   such a folder silently changes the address of everything inside it, and
    ///   without this the records for those still name the old location. They
    ///   would then be treated as gone, and everything under the folder would be
    ///   re-uploaded as new — which is exactly the failure §73 exists to stop.
    ///   Cross-review R-011 (finding 7).
    public func rename(
        connection: UUID, from oldRemoteID: RemoteItemID, to newRemoteID: RemoteItemID,
        at moment: Date = Date(),
        alsoMovingWhatIsInside: Bool = false,
        describe: @Sendable (RemoteItem?) -> RemoteItem
    ) throws -> RemoteItem {
        try store.inTransaction {
            let previous = try self.item(connection: connection, remoteID: oldRemoteID)
            var moved = describe(previous)
            if let previous { moved = moved.withIdentity(previous.id) }

            // The caller describes the new record, so the caller can describe
            // the WRONG one — a different name, or worse, a different account.
            // Writing that would move somebody else's file record, which §42
            // forbids outright. It is a programming mistake rather than
            // something a user can cause, so it is refused loudly rather than
            // quietly corrected. Cross-review R-007 (finding 3).
            guard moved.remoteID == newRemoteID, moved.connection == connection else {
                throw SQLiteStore.StoreError.sql(
                    "a rename to \(newRemoteID) described a record at "
                    + "\(moved.remoteID) in account \(moved.connection) instead")
            }

            // MOVED, not removed and recreated.
            //
            // An earlier version deleted the old row and inserted a new one with
            // the same identity. That broke the moment anything else pointed at
            // the file: a transfer under way refers to it, and the rule that
            // stops a file being deleted out from under a transfer refused the
            // deletion — so renaming a file that was being transferred failed
            // outright. Cross-review R-007 reproduced it against a real
            // database. Changing where a file is was never a deletion anyway.
            if previous != nil {
                try self.store.run("""
                    UPDATE remote_items SET
                        remote_id           = ?,
                        parent_remote_id    = ?,
                        kind                = ?,
                        name                = ?,
                        size_bytes          = ?,
                        content_generation  = ?,
                        metadata_generation = ?,
                        remote_checksum     = ?,
                        last_seen_at        = ?
                    WHERE identity = ? AND connection = ?;
                    """, [
                        .text(moved.remoteID.rawValue),
                        .text(moved.parentRemoteID?.rawValue),
                        .text(moved.kind.rawValue),
                        .text(moved.name),
                        .integer(moved.sizeInBytes),
                        .text(moved.contentGeneration?.rawValue),
                        .text(moved.metadataGeneration?.rawValue),
                        .text(moved.remoteChecksum),
                        .integer(Int64(moment.timeIntervalSince1970)),
                        .text(moved.id.uuidString),
                        .text(connection.uuidString),
                    ])
                guard self.store.lastChangeCount == 1 else {
                    throw SQLiteStore.StoreError.sql(
                        "renaming \(oldRemoteID) changed \(self.store.lastChangeCount) records "
                        + "when it should have changed exactly one")
                }
                if alsoMovingWhatIsInside {
                    try self.moveWhatIsInside(
                        connection: connection, from: oldRemoteID, to: newRemoteID)
                }
                return moved
            }

            // Nothing was recorded at the old location, so this is really a
            // first sighting at the new one and goes through the same identity
            // settling as any other.
            let settled = try self.settleIdentity(for: moved)
            try self.write(settled, at: moment)
            return settled
        }
    }

    /// Re-addresses every record living under a folder that has just moved.
    ///
    /// The old and new addresses are compared as plain text with a separator
    /// after them, so `/a/b` moves `/a/b/c` but never `/a/bb`. `substr` is used
    /// rather than a pattern match because a pattern match would need every
    /// wildcard character in a file name escaped, and a file name is untrusted
    /// input (§160) — one missed escape and the query means something else.
    ///
    /// The parent link is re-addressed the same way, so the direct children of
    /// the moved folder still point at it.
    private func moveWhatIsInside(
        connection: UUID, from oldRemoteID: RemoteItemID, to newRemoteID: RemoteItemID
    ) throws {
        let oldPrefix = oldRemoteID.rawValue + "/"
        let newPrefix = newRemoteID.rawValue + "/"
        let width = Int64(oldPrefix.count)
        try store.run("""
            UPDATE remote_items SET
                remote_id = ? || substr(remote_id, ?),
                parent_remote_id = CASE
                    WHEN parent_remote_id = ? THEN ?
                    WHEN substr(parent_remote_id, 1, ?) = ? THEN ? || substr(parent_remote_id, ?)
                    ELSE parent_remote_id
                END
            WHERE connection = ? AND substr(remote_id, 1, ?) = ?;
            """, [
                .text(newPrefix), .integer(width + 1),
                .text(oldRemoteID.rawValue), .text(newRemoteID.rawValue),
                .integer(width), .text(oldPrefix), .text(newPrefix), .integer(width + 1),
                .text(connection.uuidString), .integer(width), .text(oldPrefix),
            ])
    }

    /// Forgets a location, after whatever was there is gone.
    public func forget(connection: UUID, remoteID: RemoteItemID) throws {
        try store.run("DELETE FROM remote_items WHERE connection = ? AND remote_id = ?;",
                      [.text(connection.uuidString), .text(remoteID.rawValue)])
    }

    public func count(in connection: UUID) throws -> Int {
        try store.query("SELECT COUNT(*) FROM remote_items WHERE connection = ?;",
                        [.text(connection.uuidString)]) { Int($0.integer(0) ?? 0) }.first ?? 0
    }

    // MARK: - Inside

    private func location(of identity: UUID) throws -> (UUID, String)? {
        try store.query("SELECT connection, remote_id FROM remote_items WHERE identity = ?;",
                        [.text(identity.uuidString)]) { row -> (UUID, String)? in
            guard let connection = row.text(0).flatMap(UUID.init(uuidString:)),
                  let remote = row.text(1) else { return nil }
            return (connection, remote)
        }.compactMap { $0 }.first
    }

    private func write(_ item: RemoteItem, at moment: Date) throws {
        try store.run("""
            INSERT INTO remote_items (
                identity, connection, provider, remote_id, parent_remote_id, kind, name,
                size_bytes, content_generation, metadata_generation, remote_checksum, last_seen_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(identity) DO UPDATE SET
                remote_id           = excluded.remote_id,
                parent_remote_id    = excluded.parent_remote_id,
                kind                = excluded.kind,
                name                = excluded.name,
                size_bytes          = excluded.size_bytes,
                content_generation  = excluded.content_generation,
                metadata_generation = excluded.metadata_generation,
                remote_checksum     = excluded.remote_checksum,
                last_seen_at        = excluded.last_seen_at
            WHERE remote_items.connection = excluded.connection;
            """, [
                .text(item.id.uuidString),
                .text(item.connection.uuidString),
                .text(item.provider.rawValue),
                .text(item.remoteID.rawValue),
                .text(item.parentRemoteID?.rawValue),
                .text(item.kind.rawValue),
                .text(item.name),
                .integer(item.sizeInBytes),
                .text(item.contentGeneration?.rawValue),
                .text(item.metadataGeneration?.rawValue),
                .text(item.remoteChecksum),
                .integer(Int64(moment.timeIntervalSince1970)),
            ])
    }

    private static let selectColumns = """
        SELECT identity, connection, provider, remote_id, parent_remote_id, kind, name,
               size_bytes, content_generation, metadata_generation, remote_checksum
        FROM remote_items
        """

    /// Turns a row back into a file record.
    ///
    /// A row missing something it cannot do without is a damaged row, and §156
    /// is explicit that damaged metadata must never lead to a destructive guess.
    /// So this refuses rather than filling in a plausible value — a made-up
    /// identity would be a second file, and a made-up name would be the wrong
    /// file.
    private static func read(_ row: SQLRow) throws -> RemoteItem {
        guard let identity = row.text(0).flatMap(UUID.init(uuidString:)),
              let connection = row.text(1).flatMap(UUID.init(uuidString:)),
              let provider = row.text(2),
              let remote = row.text(3),
              let kind = row.text(5).flatMap(RemoteItemKind.init(rawValue:)),
              let name = row.text(6) else {
            throw SQLiteStore.StoreError.integrityCheckFailed([
                "a stored file record is missing something it cannot do without; "
                + "quarantine the database and rebuild from the providers (§156)"
            ])
        }
        return RemoteItem(
            id: identity, provider: ProviderIdentifier(provider), connection: connection,
            remoteID: RemoteItemID(remote),
            parentRemoteID: row.text(4).map { RemoteItemID($0) },
            kind: kind, name: name, sizeInBytes: row.integer(7),
            contentGeneration: row.text(8).map(Generation.init),
            metadataGeneration: row.text(9).map(Generation.init),
            remoteChecksum: row.text(10))
    }
}
