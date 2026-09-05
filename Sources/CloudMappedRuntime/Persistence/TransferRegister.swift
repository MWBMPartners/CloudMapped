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

    /// What the job was doing, and enough about it to pick it up again.
    ///
    /// Without this, the list could say a job was unfinished but nothing could
    /// resume it — "job 4 was interrupted" is useless without knowing what file
    /// was going where.
    public let operation: TransferOperation
    public let targetName: String?
    public let targetContainer: RemoteItemID?
    /// What the service called it, once that is known. For an interrupted
    /// upload it usually is not — the reply carrying it is what went missing.
    public let targetIdentifier: RemoteItemID?
    public let sourceSizeBytes: Int64?
    public let sourceChecksum: String?
    public let verification: VerificationLevel
    /// How urgent this is. A save somebody is waiting for should not queue
    /// behind a housekeeping sweep merely because the sweep was created first.
    public let priority: TransferPriority
    /// The earliest moment this should be attempted again. Written down rather
    /// than held in memory, so a job told to wait thirty seconds does not forget
    /// that the moment the app closes and come straight back on the next start.
    public let notBefore: Date?
    public let attempts: Int
    /// When this was set aside for a person, if it was.
    public let setAsideAt: Date?
    /// A plain account of what was found and what was deliberately not done.
    public let setAsideReason: String?

    /// Whether somebody has to look at this before anything else happens.
    public var isSetAside: Bool { setAsideAt != nil }

    public init(
        job: UUID, connection: UUID, item: UUID?, state: TransferState,
        journalPath: String, createdAt: Date, updatedAt: Date,
        operation: TransferOperation = .upload,
        targetName: String? = nil, targetContainer: RemoteItemID? = nil,
        targetIdentifier: RemoteItemID? = nil,
        sourceSizeBytes: Int64? = nil, sourceChecksum: String? = nil,
        verification: VerificationLevel = .standard,
        priority: TransferPriority = .normal, notBefore: Date? = nil, attempts: Int = 0,
        setAsideAt: Date? = nil, setAsideReason: String? = nil
    ) {
        self.priority = priority
        self.notBefore = notBefore
        self.attempts = attempts
        self.setAsideAt = setAsideAt
        self.setAsideReason = setAsideReason
        self.job = job
        self.connection = connection
        self.item = item
        self.state = state
        self.journalPath = journalPath
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.operation = operation
        self.targetName = targetName
        self.targetContainer = targetContainer
        self.targetIdentifier = targetIdentifier
        self.sourceSizeBytes = sourceSizeBytes
        self.sourceChecksum = sourceChecksum
        self.verification = verification
    }

    /// Where the file was supposed to end up, expressed the way reconciliation
    /// needs to hear it.
    public var expectedDestination: ExpectedDestination? {
        if let targetIdentifier { return .knownIdentifier(targetIdentifier) }
        if let targetName { return .nameInFolder(name: targetName, folder: targetContainer) }
        return nil
    }
}

/// The list of transfers.
public actor TransferRegister {

    private let store: SQLiteStore

    public init(store: SQLiteStore) { self.store = store }

    /// Adds a transfer, or updates one already listed.
    public func record(
        job: UUID, connection: UUID, item: UUID? = nil, state: TransferState,
        journalPath: String, at moment: Date = Date(),
        operation: TransferOperation = .upload,
        targetName: String? = nil, targetContainer: RemoteItemID? = nil,
        targetIdentifier: RemoteItemID? = nil,
        sourceSizeBytes: Int64? = nil, sourceChecksum: String? = nil,
        verification: VerificationLevel = .standard,
        priority: TransferPriority = .normal, notBefore: Date? = nil
    ) throws {
        let stamp = Int64(moment.timeIntervalSince1970)
        try store.run("""
            INSERT INTO transfers (
                job, connection, item, state, journal_path, created_at, updated_at,
                operation, target_name, target_container, target_identifier,
                source_size_bytes, source_checksum, verification, priority, not_before)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(job) DO UPDATE SET
                item              = excluded.item,
                state             = excluded.state,
                journal_path      = excluded.journal_path,
                updated_at        = excluded.updated_at,
                target_identifier = excluded.target_identifier;
            """, [
                .text(job.uuidString), .text(connection.uuidString),
                .text(item?.uuidString), .text(state.rawValue), .text(journalPath),
                .integer(stamp), .integer(stamp),
                .text(operation.rawValue), .text(targetName),
                .text(targetContainer?.rawValue), .text(targetIdentifier?.rawValue),
                .integer(sourceSizeBytes), .text(sourceChecksum),
                .text(verification.rawValue), .text(priority.rawValue),
                .integer(notBefore.map { Int64($0.timeIntervalSince1970) }),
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

    /// Sets a transfer aside for a person, with a plain account of why.
    ///
    /// **Nothing at the destination is touched.** Setting aside is the third
    /// rung of §168's ladder — carry on if safe, try again if safe, set aside if
    /// uncertain, remove only what is proven obsolete — and it exists precisely
    /// so that uncertainty has somewhere to go other than a guess.
    public func setAside(_ job: UUID, because reason: String, at moment: Date = Date()) throws {
        try store.run("""
            UPDATE transfers SET set_aside_at = ?, set_aside_reason = ?, updated_at = ?
            WHERE job = ?;
            """, [.integer(Int64(moment.timeIntervalSince1970)), .text(reason),
                  .integer(Int64(moment.timeIntervalSince1970)), .text(job.uuidString)])
        guard store.lastChangeCount == 1 else {
            throw SQLiteStore.StoreError.sql(
                "no transfer is listed under \(job), so it could not be set aside")
        }
    }

    /// Puts a transfer back into ordinary circulation, after somebody has dealt
    /// with whatever was wrong.
    public func bringBack(_ job: UUID, at moment: Date = Date()) throws {
        try store.run("""
            UPDATE transfers SET set_aside_at = NULL, set_aside_reason = NULL, updated_at = ?
            WHERE job = ?;
            """, [.integer(Int64(moment.timeIntervalSince1970)), .text(job.uuidString)])
    }

    /// Everything waiting for a person.
    ///
    /// This list has to be reachable, or a file CloudMapped quietly gave up on
    /// looks exactly like a file it was never asked about.
    public func setAside() throws -> [RegisteredTransfer] {
        try store.query(
            Self.columns + " WHERE set_aside_at IS NOT NULL ORDER BY set_aside_at;",
            [], read: Self.read)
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
        // Anything set aside is deliberately EXCLUDED. It is not unfinished work
        // waiting to be picked up; it is work waiting for a person. Sweeping it
        // again every startup would ask the destination the same question,
        // reach the same conclusion and report it again, for ever — while
        // burying the jobs that genuinely could be resolved.
        return try store.query(
            Self.columns + " WHERE state NOT IN (\(finished)) AND set_aside_at IS NULL "
            + "ORDER BY created_at;",
            [], read: Self.read)
    }

    /// Says a job should not be attempted again until a given moment, and counts
    /// the attempt.
    ///
    /// Written down rather than kept in memory. A job told to wait thirty
    /// seconds forgets that the instant the app closes, and comes back
    /// immediately on the next start — hammering a service that had just asked
    /// to be left alone.
    public func waitUntil(_ moment: Date, for job: UUID, at now: Date = Date()) throws {
        try store.run("""
            UPDATE transfers
            SET not_before = ?, attempts = attempts + 1, updated_at = ?
            WHERE job = ?;
            """, [.integer(Int64(moment.timeIntervalSince1970)),
                  .integer(Int64(now.timeIntervalSince1970)), .text(job.uuidString)])
        guard store.lastChangeCount == 1 else {
            throw SQLiteStore.StoreError.sql("no transfer is listed under \(job)")
        }
    }

    /// Everything that could run right now, most urgent first.
    ///
    /// Excludes anything finished, anything waiting for a person, and anything
    /// that has been told to wait. Ordered by urgency and then by age, so a save
    /// somebody is waiting for does not queue behind a housekeeping sweep merely
    /// because the sweep was created first — and so that within one level of
    /// urgency, nothing is starved by newer arrivals.
    public func runnable(at moment: Date = Date(), limit: Int = 100) throws -> [RegisteredTransfer] {
        let finished = [TransferState.committed, .terminalFailure, .cancelled]
            .map { "'\($0.rawValue)'" }.joined(separator: ", ")
        let order = TransferPriority.allCases.sorted()
            .enumerated()
            .map { "WHEN '\($0.element.rawValue)' THEN \($0.offset)" }
            .joined(separator: " ")
        // The state names and the urgency levels are this file's own constants,
        // not anything a user or a service supplied, so putting them straight
        // into the text is safe here. Every value that comes from outside goes
        // in as a separate value.
        return try store.query("""
            \(Self.columns)
            WHERE state NOT IN (\(finished))
              AND set_aside_at IS NULL
              AND (not_before IS NULL OR not_before <= ?)
              AND (owner IS NULL OR owner_expires_at IS NULL OR owner_expires_at <= ?)
            ORDER BY CASE priority \(order) ELSE 99 END, created_at
            LIMIT ?;
            """, [.integer(Int64(moment.timeIntervalSince1970)),
                  // ANYTHING SOMEBODY IS ALREADY DOING IS NOT WORK TO HAND OUT.
                  //
                  // Without this the same job comes back every time the question
                  // is asked, because holding it does not stop it looking
                  // runnable — so a ceiling of three would hand out the same
                  // three jobs over and over. A claim that has run out does not
                  // count, which is what lets a job survive the process that
                  // held it dying.
                  .integer(Int64(moment.timeIntervalSince1970)),
                  .integer(Int64(limit))],
            read: Self.read)
    }

    public func count() throws -> Int {
        try store.query("SELECT COUNT(*) FROM transfers;") { Int($0.integer(0) ?? 0) }.first ?? 0
    }

    private static let columns = """
        SELECT job, connection, item, state, journal_path, created_at, updated_at,
               operation, target_name, target_container, target_identifier,
               source_size_bytes, source_checksum, verification,
               set_aside_at, set_aside_reason, priority, not_before, attempts
        FROM transfers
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
            updatedAt: Date(timeIntervalSince1970: TimeInterval(row.integer(6) ?? 0)),
            operation: row.text(7).flatMap(TransferOperation.init(rawValue:)) ?? .upload,
            targetName: row.text(8),
            targetContainer: row.text(9).map { RemoteItemID($0) },
            targetIdentifier: row.text(10).map { RemoteItemID($0) },
            sourceSizeBytes: row.integer(11),
            sourceChecksum: row.text(12),
            verification: row.text(13).flatMap(VerificationLevel.init(rawValue:)) ?? .standard,
            priority: row.text(16).flatMap(TransferPriority.init(rawValue:)) ?? .normal,
            notBefore: row.isNull(17) ? nil
                : Date(timeIntervalSince1970: TimeInterval(row.integer(17) ?? 0)),
            attempts: Int(row.integer(18) ?? 0),
            setAsideAt: row.isNull(14) ? nil
                : Date(timeIntervalSince1970: TimeInterval(row.integer(14) ?? 0)),
            setAsideReason: row.text(15))
    }
}
