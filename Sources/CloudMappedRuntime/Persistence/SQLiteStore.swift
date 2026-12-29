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
    /// Serialises whole OPERATIONS, not just individual SQLite calls.
    ///
    /// SQLite's serialized mode protects each C call; it does NOT protect a
    /// Swift transaction closure. Without this, caller B's insert could execute
    /// inside caller A's transaction and vanish when A rolled back, and two
    /// migrations could plan from the same stale version. Cross-review R-005.
    private let lock = NSRecursiveLock()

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
        lock.lock(); defer { lock.unlock() }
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
        // Recursive, so `execute` inside `body` does not deadlock, and held for
        // the WHOLE transaction so no other caller can interleave statements
        // into it.
        lock.lock(); defer { lock.unlock() }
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
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError.sql(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }

        // Every step result other than ROW and DONE is an ERROR, and must throw.
        // An earlier version treated them all as "no rows", so SQLITE_BUSY, a
        // runtime SQL error and outright corruption all became `nil` — which
        // made a failed integrity check look CLEAN and a failed version read
        // look like version zero. Cross-review R-005.
        let step = sqlite3_step(statement)
        switch step {
        case SQLITE_ROW:
            guard let text = sqlite3_column_text(statement, 0) else { return nil }
            return String(cString: text)
        case SQLITE_DONE:
            return nil
        default:
            throw StoreError.sql("step returned \(step): \(String(cString: sqlite3_errmsg(handle)))")
        }
    }

    private func allRows(_ sql: String) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError.sql(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW {
                if let text = sqlite3_column_text(statement, 0) { rows.append(String(cString: text)) }
            } else if step == SQLITE_DONE {
                return rows
            } else {
                // Partial rows are worse than none: they look like a complete
                // answer to a caller that cannot tell.
                throw StoreError.sql("step returned \(step): \(String(cString: sqlite3_errmsg(handle)))")
            }
        }
    }

    // MARK: - Prepared statements

    /// The raw SQLite handle, for the binding helpers in `SQLiteBinding.swift`.
    ///
    /// Deliberately `internal`: the handle must not escape the module, or the
    /// lock below stops meaning anything.
    var rawHandle: OpaquePointer? { handle }

    func lastErrorMessage() -> String { String(cString: sqlite3_errmsg(handle)) }

    /// Prepares a statement, binds the values, hands it to `body`, and always
    /// finalises it.
    ///
    /// The lock is held for the WHOLE thing, so the statement cannot be
    /// interleaved into another caller's transaction — the same reason
    /// `inTransaction` holds it.
    func withStatement<T>(
        _ sql: String, _ values: [SQLValue],
        _ body: (OpaquePointer?, Int) throws -> T
    ) throws -> T {
        lock.lock(); defer { lock.unlock() }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError.sql("\(lastErrorMessage()) — while preparing: \(sql)")
        }
        defer { sqlite3_finalize(statement) }

        // The count is checked rather than assumed. Binding four values into a
        // statement with three placeholders silently leaves the fourth unused,
        // and the row written is not the row intended.
        let expected = Int(sqlite3_bind_parameter_count(statement))
        guard expected == values.count else {
            throw StoreError.sql(
                "the statement takes \(expected) value(s) but \(values.count) were given: \(sql)")
        }

        for (offset, value) in values.enumerated() {
            let position = Int32(offset + 1)     // SQLite counts from one
            let status: Int32
            switch value {
            case let .text(text):
                // The LENGTH IS GIVEN, rather than letting SQLite work it out.
                //
                // Left to itself, SQLite stops at the first zero byte. So a name
                // containing one would be stored truncated — and a truncated
                // name is a DIFFERENT name, which could then match an existing
                // file and quietly take over its record. These values arrive
                // from remote servers, which §160 says to treat as untrusted.
                // Cross-review R-007 (finding 2).
                let bytes = Array(text.utf8)
                status = bytes.withUnsafeBufferPointer { buffer in
                    sqlite3_bind_text(
                        statement, position,
                        buffer.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
                        Int32(bytes.count), SQLITE_TRANSIENT)
                }
            case let .integer(number):
                status = sqlite3_bind_int64(statement, position, number)
            case let .blob(data):
                status = data.isEmpty
                    ? sqlite3_bind_zeroblob(statement, position, 0)
                    : data.withUnsafeBytes {
                        sqlite3_bind_blob(statement, position, $0.baseAddress,
                                          Int32(data.count), SQLITE_TRANSIENT)
                    }
            case .null:
                status = sqlite3_bind_null(statement, position)
            }
            guard status == SQLITE_OK else {
                throw StoreError.sql("could not bind value \(position): \(lastErrorMessage())")
            }
        }

        return try body(statement, Int(sqlite3_column_count(statement)))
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
        // An AFFIRMATIVE "ok" is required. An empty result is not evidence of
        // health — it is the absence of evidence, and treating it as a pass is
        // how a database that could not even be read gets reported as clean.
        if rows == ["ok"] { return [] }
        return rows.isEmpty ? ["the integrity check returned no result at all"] : rows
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
        // HELD FOR THE WHOLE THING, planning included.
        //
        // Working out which steps are needed and then running them are two
        // separate acts. Without this, two callers could both read "version 0",
        // both decide step 1 was needed, and the second would then try to create
        // tables the first had already made. The lock is recursive, so the
        // transactions below can still take it. Cross-review R-007 (finding 8).
        lock.lock(); defer { lock.unlock() }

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
