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
            var identity = existing?.id ?? observed.id

            if existing == nil, let owner = try self.location(of: identity),
               owner != (observed.connection, observed.remoteID.rawValue) {
                identity = UUID()
            }

            let settled = observed.withIdentity(identity)
            try self.write(settled, at: moment)
            return settled
        }
    }

    /// Moves a record to a new location, keeping its identity.
    ///
    /// This is the operation the whole type exists for. `describe` builds the
    /// new record from the old one, so the caller decides what changed — for a
    /// rename that is the name, the location and the metadata marker.
    @discardableResult
    public func rename(
        connection: UUID, from oldRemoteID: RemoteItemID, to newRemoteID: RemoteItemID,
        at moment: Date = Date(),
        describe: @Sendable (RemoteItem?) -> RemoteItem
    ) throws -> RemoteItem {
        try store.inTransaction {
            let previous = try self.item(connection: connection, remoteID: oldRemoteID)
            var moved = describe(previous)
            if let previous { moved = moved.withIdentity(previous.id) }

            // The old row goes first. Leaving it would break the one-identity-
            // per-location rule the moment the new row is written, and the
            // database would refuse the write with a message about an index
            // rather than about a rename.
            try self.store.run("DELETE FROM remote_items WHERE connection = ? AND remote_id = ?;",
                               [.text(connection.uuidString), .text(oldRemoteID.rawValue)])
            try self.write(moved, at: moment)
            return moved
        }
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
                last_seen_at        = excluded.last_seen_at;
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
