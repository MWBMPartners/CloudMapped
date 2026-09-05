// =============================================================================
// CloudMapped — TransferRegister.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   A list of every transfer that exists, and where each one's detailed record
//   is kept.
//
// WHY IT IS SEPARATE FROM THE DETAILED RECORD
//   The blow-by-blow account of a single transfer lives in its own file, written
//   one line at a time and flushed to disk immediately. That format is chosen
//   because a machine dying halfway through a write can only ever damage the
//   LAST line, which can then be thrown away without losing anything before it.
//   A database row does not have that property.
//
//   But a pile of files is not a list. After a crash the app has to answer "what
//   was I in the middle of?", and answering that by rummaging through a folder
//   means the answer depends on what happens to be lying around. This is the
//   list, so the question has a real answer.
//
// WHAT IT IS NOT
//   It is not the authority on what a transfer did. If the list and the detailed
//   record disagree, the detailed record wins — it is the one written in the
//   order that survives a crash.
// =============================================================================

import Foundation
import CloudMappedCore

/// One transfer, as the register knows it.
public struct RegisteredTransfer: Sendable, Hashable {
    public let job: UUID
    public let connection: UUID
    /// The file being moved, when it is already known. Absent for an upload that
    /// has not yet produced anything at the far end.
    public let item: UUID?
    public let state: TransferState
    /// Where the detailed record of this transfer is kept.
    public let journalPath: String
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        job: UUID, connection: UUID, item: UUID?, state: TransferState,
        journalPath: String, createdAt: Date, updatedAt: Date
    ) {
        self.job = job
        self.connection = connection
        self.item = item
        self.state = state
        self.journalPath = journalPath
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// The list of transfers.
public actor TransferRegister {

    private let store: SQLiteStore

    public init(store: SQLiteStore) { self.store = store }

    /// Adds a transfer, or updates one already listed.
    public func record(
        job: UUID, connection: UUID, item: UUID? = nil, state: TransferState,
        journalPath: String, at moment: Date = Date()
    ) throws {
        let stamp = Int64(moment.timeIntervalSince1970)
        try store.run("""
            INSERT INTO transfers (job, connection, item, state, journal_path, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(job) DO UPDATE SET
                item         = excluded.item,
                state        = excluded.state,
                journal_path = excluded.journal_path,
                updated_at   = excluded.updated_at;
            """, [
                .text(job.uuidString), .text(connection.uuidString),
                .text(item?.uuidString), .text(state.rawValue), .text(journalPath),
                .integer(stamp), .integer(stamp),
            ])
    }

    /// Notes that a transfer has moved on.
    public func setState(_ state: TransferState, for job: UUID, at moment: Date = Date()) throws {
        try store.run("UPDATE transfers SET state = ?, updated_at = ? WHERE job = ?;",
                      [.text(state.rawValue), .integer(Int64(moment.timeIntervalSince1970)),
                       .text(job.uuidString)])
        guard store.lastChangeCount == 1 else {
            // Saying "done" about a transfer nobody listed means the two records
            // have already drifted apart, and carrying on would hide it.
            throw SQLiteStore.StoreError.sql(
                "no transfer is listed under \(job), so its state could not be updated")
        }
    }

    public func transfer(_ job: UUID) throws -> RegisteredTransfer? {
        try store.query(Self.columns + " WHERE job = ?;", [.text(job.uuidString)], read: Self.read).first
    }

    /// Everything that was still going when the app last stopped.
    ///
    /// This is the question recovery asks first. It deliberately returns
    /// anything not in a finished state, INCLUDING transfers that were paused or
    /// had failed in a way worth retrying — those still have a claim on the far
    /// end and cannot simply be forgotten.
    public func unfinished() throws -> [RegisteredTransfer] {
        let finished = [TransferState.committed, .terminalFailure, .cancelled]
            .map { "'\($0.rawValue)'" }.joined(separator: ", ")
        // The state names are this file's own constants, not anything a user or
        // a server supplied, so putting them straight into the text is safe here.
        // Every value that comes from outside goes in as a separate value.
        return try store.query(
            Self.columns + " WHERE state NOT IN (\(finished)) ORDER BY created_at;",
            [], read: Self.read)
    }

    public func count() throws -> Int {
        try store.query("SELECT COUNT(*) FROM transfers;") { Int($0.integer(0) ?? 0) }.first ?? 0
    }

    private static let columns = """
        SELECT job, connection, item, state, journal_path, created_at, updated_at FROM transfers
        """

    private static func read(_ row: SQLRow) throws -> RegisteredTransfer {
        guard let job = row.text(0).flatMap(UUID.init(uuidString:)),
              let connection = row.text(1).flatMap(UUID.init(uuidString:)),
              let state = row.text(3).flatMap(TransferState.init(rawValue:)),
              let path = row.text(4) else {
            // A damaged row must never be filled in with something plausible.
            // A guessed state could mark an unfinished transfer as finished, and
            // the file it was moving would simply never arrive (§156).
            throw SQLiteStore.StoreError.integrityCheckFailed([
                "a listed transfer is missing something it cannot do without; "
                + "quarantine the database rather than guessing (§156)"
            ])
        }
        return RegisteredTransfer(
            job: job, connection: connection,
            item: row.text(2).flatMap(UUID.init(uuidString:)),
            state: state, journalPath: path,
            createdAt: Date(timeIntervalSince1970: TimeInterval(row.integer(5) ?? 0)),
            updatedAt: Date(timeIntervalSince1970: TimeInterval(row.integer(6) ?? 0)))
    }
}
