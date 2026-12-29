// =============================================================================
// CloudMapped — SQLiteStoreTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
@testable import CloudMappedRuntime

final class SQLiteStoreTests: XCTestCase {

    private var directory: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-db-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        dbURL = directory.appendingPathComponent("cloudmapped.sqlite")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let ledger = MigrationPlanner(migrations: [
        Migration(id: 1, name: "initial"),
        Migration(id: 2, name: "add endpoints"),
    ])

    private func applyStep(_ m: Migration, _ store: SQLiteStore) throws {
        switch m.id {
        case 1: try store.execute("CREATE TABLE transfers (id TEXT PRIMARY KEY, state TEXT NOT NULL);")
        case 2: try store.execute("CREATE TABLE endpoints (id TEXT PRIMARY KEY, name TEXT NOT NULL);")
        default: break
        }
    }

    // MARK: - Configuration

    /// §154 requires WAL. It also matters for §65: a reader recovering the
    /// journal must not be blocked by a writer, or recovery and normal
    /// operation deadlock each other.
    func testWriteAheadLoggingAndFullSynchronousAreEnabled() throws {
        let store = try SQLiteStore(url: dbURL)
        try store.execute("CREATE TABLE t (x INTEGER);")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbURL.path + "-wal"))
        // R-005 finding 15: the earlier version never checked synchronous mode,
        // despite naming it.
        XCTAssertEqual(try store.scalarValue("PRAGMA journal_mode;")?.lowercased(), "wal")
        XCTAssertEqual(try store.scalarValue("PRAGMA synchronous;"), "2", "2 is FULL")
    }

    /// R-005 finding 5. Every `sqlite3_step` result other than ROW and DONE is
    /// an ERROR. An earlier version treated them all as "no rows", so a failing
    /// integrity check looked CLEAN and a failed version read looked like
    /// version zero — the two most dangerous possible misreadings.
    func testAStatementErrorThrowsRatherThanLookingLikeNoRows() throws {
        let store = try SQLiteStore(url: dbURL)
        try store.execute("CREATE TABLE t (x INTEGER);")
        XCTAssertThrowsError(try store.scalarValue("SELECT x FROM t WHERE 1 = (SELECT 1 FROM missing);"))
    }

    /// An empty integrity result is the ABSENCE of evidence, not evidence of
    /// health. It must not read as clean.
    func testIntegrityRequiresAnAffirmativeOK() throws {
        let store = try SQLiteStore(url: dbURL)
        XCTAssertTrue(try store.integrityProblems().isEmpty)
        XCTAssertEqual(try store.scalarValue("PRAGMA integrity_check;"), "ok")
    }

    // MARK: - Migration

    func testMigratesAFreshDatabaseAndRecordsTheVersion() throws {
        let store = try SQLiteStore(url: dbURL)
        XCTAssertEqual(try store.schemaVersion, 0)

        let applied = try store.migrate(using: ledger, apply: applyStep)
        XCTAssertEqual(applied.map(\.id), [1, 2])
        XCTAssertEqual(try store.schemaVersion, 2)

        try store.execute("INSERT INTO transfers (id, state) VALUES ('a', 'queued');")
        try store.execute("INSERT INTO endpoints (id, name) VALUES ('e', 'Archive');")
    }

    func testMigratingAnAlreadyCurrentDatabaseDoesNothing() throws {
        let store = try SQLiteStore(url: dbURL)
        _ = try store.migrate(using: ledger, apply: applyStep)
        let second = try store.migrate(using: ledger, apply: applyStep)
        XCTAssertTrue(second.isEmpty)
        XCTAssertEqual(try store.schemaVersion, 2)
    }

    /// The version advances in the SAME transaction as the step. If the process
    /// dies mid-migration the database is left at a version that genuinely
    /// reflects its shape — never claiming a migration that only half-applied.
    func testAFailingStepLeavesTheVersionAndSchemaUntouched() throws {
        let store = try SQLiteStore(url: dbURL)
        struct Boom: Error {}

        XCTAssertThrowsError(try store.migrate(using: ledger) { m, s in
            if m.id == 1 {
                try s.execute("CREATE TABLE transfers (id TEXT PRIMARY KEY);")
                throw Boom()
            }
        })

        XCTAssertEqual(try store.schemaVersion, 0, "the version must not advance past a failed step")
        // The table created inside the rolled-back transaction must be gone.
        XCTAssertThrowsError(try store.execute("SELECT 1 FROM transfers;"),
                             "the failed step's table survived the rollback")
    }

    /// §202 and the migration gate. Approval defaults to false so an unattended
    /// run cannot perform a destructive step by omission.
    func testADestructiveStepIsRefusedWithoutApproval() throws {
        let store = try SQLiteStore(url: dbURL)
        let destructive = MigrationPlanner(migrations: [
            Migration(id: 1, name: "initial"),
            Migration(id: 2, name: "drop column", isDestructive: true),
        ])
        XCTAssertThrowsError(try store.migrate(using: destructive) { _, _ in }) { error in
            XCTAssertTrue("\(error)".contains("destructive"), "\(error)")
        }
        XCTAssertEqual(try store.schemaVersion, 0)
    }

    /// §157: a database from a newer build is refused rather than opened. An
    /// older build writing a schema it does not understand is how a downgrade
    /// destroys data.
    func testADatabaseFromANewerBuildIsRefused() throws {
        let store = try SQLiteStore(url: dbURL)
        try store.setSchemaVersion(99)
        XCTAssertThrowsError(try store.migrate(using: ledger, apply: applyStep)) { error in
            XCTAssertTrue("\(error)".contains("destroys data"), "\(error)")
        }
        XCTAssertEqual(try store.schemaVersion, 99, "the database must be left exactly as found")
    }

    // MARK: - Integrity (§156)

    func testAHealthyDatabaseReportsNoIntegrityProblems() throws {
        let store = try SQLiteStore(url: dbURL)
        _ = try store.migrate(using: ledger, apply: applyStep)
        XCTAssertTrue(try store.integrityProblems().isEmpty)
    }

    /// A corrupt database must be REPORTED, not repaired hopefully and not
    /// deleted. §156 makes rebuilding from the providers the correct recovery,
    /// because it cannot lose data that was not already lost.
    /// Opening a corrupt database must report §156's diagnosis, not an opaque
    /// SQL error. A caller can only quarantine and rebuild if it is told to.
    func testOpeningACorruptDatabaseReportsTheRightDiagnosis() throws {
        do {
            let store = try SQLiteStore(url: dbURL)
            _ = try store.migrate(using: ledger, apply: applyStep)
            for i in 0..<200 {
                try store.execute("INSERT INTO transfers (id, state) VALUES ('r\(i)', 'queued');")
            }
            try store.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        }
        var bytes = try Data(contentsOf: dbURL)
        for offset in stride(from: 2_000, to: min(bytes.count, 6_000), by: 7) { bytes[offset] = 0xFF }
        try bytes.write(to: dbURL)
        let sizeBefore = try Data(contentsOf: dbURL).count

        XCTAssertThrowsError(try SQLiteStore(url: dbURL)) { error in
            XCTAssertTrue("\(error)".contains("integrity check"), "\(error)")
            XCTAssertTrue("\(error)".contains("rebuild from the providers"), "\(error)")
            XCTAssertTrue("\(error)".contains("has NOT been modified"), "\(error)")
        }
        XCTAssertEqual(try Data(contentsOf: dbURL), bytes,
                       "a corrupt database must be left BYTE-IDENTICAL for quarantine")
        _ = sizeBefore
    }

    func testACorruptDatabaseIsReportedAndNotModified() throws {
        // Build a valid database, close it, then damage its pages.
        do {
            let store = try SQLiteStore(url: dbURL)
            _ = try store.migrate(using: ledger, apply: applyStep)
            for i in 0..<200 {
                try store.execute("INSERT INTO transfers (id, state) VALUES ('r\(i)', 'queued');")
            }
            try store.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        }

        var bytes = try Data(contentsOf: dbURL)
        // Corrupt well past the header so the file still opens as a database.
        for offset in stride(from: 2_000, to: min(bytes.count, 6_000), by: 7) {
            bytes[offset] = 0xFF
        }
        try bytes.write(to: dbURL)
        let corruptedSize = try Data(contentsOf: dbURL).count

        // Opening reports the diagnosis directly.
        XCTAssertThrowsError(try SQLiteStore(url: dbURL)) { error in
            XCTAssertTrue("\(error)".contains("integrity check"), "\(error)")
        }
        XCTAssertEqual(try Data(contentsOf: dbURL), bytes,
                       "the corrupt database must be left BYTE-IDENTICAL for quarantine")
        _ = corruptedSize
    }

    // MARK: - Transactions

    func testATransactionRollsBackOnThrow() throws {
        let store = try SQLiteStore(url: dbURL)
        _ = try store.migrate(using: ledger, apply: applyStep)
        struct Boom: Error {}

        XCTAssertEqual(try store.scalarValue("SELECT count(*) FROM transfers;"), "0")

        XCTAssertThrowsError(try store.inTransaction {
            try store.execute("INSERT INTO transfers (id, state) VALUES ('x', 'queued');")
            throw Boom()
        })

        // Assert on the actual row count. An earlier version of this test used
        // `AND 1/0` expecting an error — SQLite returns NULL for division by
        // zero, so the assertion could never fail and proved nothing.
        XCTAssertEqual(try store.scalarValue("SELECT count(*) FROM transfers;"), "0",
                       "the rolled-back insert survived")

        // And a committed one does persist, so the test is not passing merely
        // because writes never work.
        try store.inTransaction {
            try store.execute("INSERT INTO transfers (id, state) VALUES ('y', 'queued');")
        }
        XCTAssertEqual(try store.scalarValue("SELECT count(*) FROM transfers;"), "1")
    }

    /// Two callers bringing the same database up to date at once must not both
    /// decide the same step is needed.
    ///
    /// Working out which steps are needed and running them are two separate
    /// acts. Without holding the lock across both, both callers read "version
    /// 0", both plan step 1, and the second fails trying to create a table the
    /// first already made. Cross-review R-007 (finding 8).
    func testTwoCallersMigratingAtOnceDoNotBothRunTheSameStep() throws {
        let store = try SQLiteStore(url: directory.appendingPathComponent("race.sqlite"))
        let applied = Applied()
        let raceLedger = MigrationPlanner(migrations: [
            Migration(id: 1, name: "make a table"),
        ])

        let group = DispatchGroup()
        var failures: [Error] = []
        let recordLock = NSLock()

        for _ in 0..<8 {
            DispatchQueue.global().async(group: group) {
                do {
                    try store.migrate(using: raceLedger) { step, db in
                        applied.note(step.id)
                        try db.execute("CREATE TABLE made_once (id INTEGER PRIMARY KEY);")
                    }
                } catch {
                    recordLock.lock(); failures.append(error); recordLock.unlock()
                }
            }
        }
        group.wait()

        XCTAssertEqual(failures.count, 0, "a caller failed: \(failures)")
        XCTAssertEqual(applied.total, 1, "the step ran \(applied.total) times instead of once")
        XCTAssertEqual(try store.schemaVersion, 1)
    }

    /// A small counter that several threads can add to safely.
    private final class Applied: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [Int] = []
        func note(_ id: Int) { lock.lock(); ids.append(id); lock.unlock() }
        var total: Int { lock.lock(); defer { lock.unlock() }; return ids.count }
    }
}
