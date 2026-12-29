// =============================================================================
// CloudMapped — SchemaMigrationTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
@testable import CloudMappedRuntime

final class MigrationPlannerTests: XCTestCase {

    private let ledger = MigrationPlanner(migrations: [
        Migration(id: 1, name: "initial"),
        Migration(id: 2, name: "add transfer journal"),
        Migration(id: 3, name: "add endpoint grants"),
    ])

    func testPlansOnlyTheStepsThatAreMissing() {
        guard case let .success(steps) = ledger.plan(from: 1) else { return XCTFail("should have planned") }
        XCTAssertEqual(steps.map(\.id), [2, 3])
    }

    func testAnUpToDateDatabaseNeedsNoSteps() {
        guard case let .success(steps) = ledger.plan(from: 3) else { return XCTFail("should have planned") }
        XCTAssertTrue(steps.isEmpty)
    }

    func testAFreshDatabaseRunsEverything() {
        guard case let .success(steps) = ledger.plan(from: 0) else { return XCTFail("should have planned") }
        XCTAssertEqual(steps.map(\.id), [1, 2, 3])
    }

    /// §157: an unknown incompatible version must fail safely. An older build
    /// writing to a newer schema is how a downgrade destroys data it does not
    /// understand — so the database is refused, not opened optimistically.
    func testADatabaseFromANewerBuildIsRefusedNotOpened() {
        guard case let .failure(reason) = ledger.plan(from: 9) else {
            return XCTFail("a newer database must be refused")
        }
        XCTAssertEqual(reason, .databaseIsNewerThanThisBuild(found: 9, supported: 3))
        XCTAssertTrue("\(reason)".contains("destroys data"))
    }

    /// §202 and the migration gate: a destructive step must not run because
    /// nobody said no. The default is refusal.
    func testADestructiveStepIsRefusedUnlessExplicitlyApproved() {
        let destructive = MigrationPlanner(migrations: [
            Migration(id: 1, name: "initial"),
            Migration(id: 2, name: "drop legacy column", isDestructive: true),
        ])
        guard case let .failure(reason) = destructive.plan(from: 1) else {
            return XCTFail("a destructive step must not run unattended")
        }
        XCTAssertEqual(reason, .destructiveStepRequiresApproval(version: 2, name: "drop legacy column"))

        guard case let .success(steps) = destructive.plan(from: 1, destructiveStepsApproved: true) else {
            return XCTFail("approval should permit it")
        }
        XCTAssertEqual(steps.map(\.id), [2])
    }

    /// A hole in the ledger is a build-time bug, and must be caught before any
    /// user's data is touched rather than discovered mid-migration.
    func testAHoleInTheLedgerIsRefusedBeforeAnythingRuns() {
        let holey = MigrationPlanner(migrations: [
            Migration(id: 1, name: "initial"),
            Migration(id: 3, name: "skips 2"),
        ])
        XCTAssertTrue(holey.ledgerProblems().contains(.missingMigration(version: 2)))
        guard case let .failure(reason) = holey.plan(from: 0) else { return XCTFail("should refuse") }
        XCTAssertEqual(reason, .missingMigration(version: 2))
    }

    func testDuplicateVersionsAreRefused() {
        let dup = MigrationPlanner(migrations: [
            Migration(id: 1, name: "a"), Migration(id: 1, name: "b"),
        ])
        XCTAssertTrue(dup.ledgerProblems().contains(.duplicateMigration(version: 1)))
    }

    /// §156: corruption must never produce a destructive guess. A nonsensical
    /// recorded version is refused rather than coerced to something plausible.
    func testANegativeVersionIsRefusedRatherThanCoerced() {
        guard case let .failure(reason) = ledger.plan(from: -1) else { return XCTFail("should refuse") }
        XCTAssertEqual(reason, .impossibleVersion(-1))
    }

    func testAnEmptyLedgerTargetsZeroAndPlansNothing() {
        let empty = MigrationPlanner(migrations: [])
        XCTAssertEqual(empty.targetVersion, 0)
        guard case let .success(steps) = empty.plan(from: 0) else { return XCTFail("should plan") }
        XCTAssertTrue(steps.isEmpty)
    }
}
