// =============================================================================
// CloudMapped — SQLiteStore.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Opens the database, applies any migrations it needs, and refuses to touch
//   it at all if something looks wrong.
//
// DETAILED:
//   §154's persistence: SQLite with migrations, transactions, WAL and
//   corruption handling. The engine choice lives HERE and nowhere else — the
//   migration rules (`MigrationPlanner`) and the domain model are both engine
//   agnostic, so replacing SQLite later means rewriting this file rather than
//   relitigating the invariants.
//
//   §156 governs the failure paths: **metadata corruption must never lead to
//   destructive guesses.** A database that fails an integrity check is not
//   repaired hopefully and is not deleted. It is reported, so the caller can
//   quarantine it and rebuild from the providers — the one recovery route that
//   cannot lose data it did not already have.
// =============================================================================

import Foundation
import SQLite3
import CloudMappedCore

/// The runtime's SQLite-backed store.
public final class SQLiteStore: @unchecked Sendable {

    public enum StoreError: Error, CustomStringConvertible {
        case cannotOpen(String)
        case sql(String)
        case integrityCheckFailed([String])
        case migrationRefused(MigrationRefusal)

        public var description: String {
            switch self {
            case let .cannotOpen(m): "could not open the database: \(m)"
            case let .sql(m): "SQL error: \(m)"
            case let .integrityCheckFailed(problems):
                "the database failed its integrity check: \(problems.joined(separator: "; ")). "
                + "It has NOT been modified — quarantine it and rebuild from the providers (§156)."
            case let .migrationRefused(reason): "migration refused: \(reason)"
            }
        }
    }

    private var handle: OpaquePointer?
    public let url: URL

    public init(url: URL) throws {
        self.url = url
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close_v2(db)
            throw StoreError.cannotOpen(message)
        }
        self.handle = db

        // Configure, but translate a failure here into the RIGHT error.
        //
        // A corrupt database fails at the first pragma with "database disk
        // image is malformed", which tells a caller nothing about what to do.
        // §156's answer is specific — quarantine and rebuild from the providers
        // — and a caller can only follow it if the error says so. Found by this
        // type's own corruption test, which initially could not even open the
        // file it had damaged.
        do {
            // WAL, per §154. It also matters for §65: a reader recovering the
            // journal must not be blocked by a writer, and vice versa, or
            // recovery and normal operation deadlock each other.
            try execute("PRAGMA journal_mode=WAL;")
            // Durability over speed. This database records what has happened to
            // a user's files; a fast lie is worse than a slow truth.
            try execute("PRAGMA synchronous=FULL;")
            try execute("PRAGMA foreign_keys=ON;")
        } catch {
            // Ask the database what is wrong, but note that on a badly damaged
            // file the integrity check ITSELF fails — which is not an absence of
            // evidence, it is the strongest evidence available. Both outcomes
            // mean the same thing to a caller, so both produce the same
            // actionable §156 error rather than an opaque SQL message.
            let problems: [String]
            do {
                let found = try integrityProblems()
                problems = found.isEmpty ? ["\(error)"] : found
            } catch {
                problems = ["the integrity check could not run: \(error)"]
            }
            throw StoreError.integrityCheckFailed(problems)
        }
    }

    deinit { sqlite3_close_v2(handle) }

    // MARK: - Primitives

    public func execute(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(error)
            throw StoreError.sql("\(message) — while running: \(sql)")
        }
    }

    /// Runs `body` inside a transaction, rolling back if it throws.
    ///
    /// §154 requires transactions, and the reason is §156: a migration or a
    /// multi-row update that fails half-way must leave the database as it was,
    /// not in a shape nobody designed.
    public func inTransaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE;")
        do {
            let value = try body()
            try execute("COMMIT;")
            return value
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    /// Runs a query and returns the first column of the first row.
    ///
    /// Public so tests and diagnostics can assert on real state rather than
    /// inferring it from whether an unrelated statement happened to error.
    public func scalarValue(_ sql: String) throws -> String? { try scalar(sql) }

    private func scalar(_ sql: String) throws -> String? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError.sql(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        guard let text = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: text)
    }

    private func allRows(_ sql: String) throws -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError.sql(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0) { rows.append(String(cString: text)) }
        }
        return rows
    }

    // MARK: - Schema version

    /// SQLite's own `user_version`, used as the schema version.
    ///
    /// Chosen over a metadata table on purpose: it cannot be dropped by a
    /// migration, it costs no query, and it survives a `VACUUM`.
    public var schemaVersion: Int {
        get throws { Int(try scalar("PRAGMA user_version;") ?? "0") ?? 0 }
    }

    public func setSchemaVersion(_ version: Int) throws {
        try execute("PRAGMA user_version=\(version);")
    }

    // MARK: - Integrity (§156)

    /// Runs SQLite's integrity check and returns any problems.
    ///
    /// A clean database returns an empty array. Anything else means the file is
    /// damaged, and the caller must NOT try to repair it hopefully — §156 makes
    /// rebuilding from the providers the correct recovery, because it cannot
    /// lose data that was not already lost.
    public func integrityProblems() throws -> [String] {
        let rows = try allRows("PRAGMA integrity_check;")
        return rows == ["ok"] ? [] : rows
    }

    // MARK: - Migration

    /// Brings the database to the planner's target version, or refuses.
    ///
    /// Each step runs inside its own transaction and advances `user_version` in
    /// the SAME transaction. If the process dies mid-migration, the database is
    /// left at a version that genuinely reflects its shape — never at a version
    /// claiming a migration that only half-applied.
    @discardableResult
    public func migrate(
        using planner: MigrationPlanner,
        destructiveStepsApproved: Bool = false,
        apply: (Migration, SQLiteStore) throws -> Void
    ) throws -> [Migration] {
        // Integrity BEFORE anything is written. Migrating a corrupt database
        // turns one problem into two.
        let problems = try integrityProblems()
        guard problems.isEmpty else { throw StoreError.integrityCheckFailed(problems) }

        let current = try schemaVersion
        let steps: [Migration]
        switch planner.plan(from: current, destructiveStepsApproved: destructiveStepsApproved) {
        case let .success(planned): steps = planned
        case let .failure(reason): throw StoreError.migrationRefused(reason)
        }

        for step in steps {
            try inTransaction {
                try apply(step, self)
                try setSchemaVersion(step.id)
            }
        }
        return steps
    }
}
