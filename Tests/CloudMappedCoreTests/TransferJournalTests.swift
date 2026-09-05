// =============================================================================
// CloudMapped — TransferJournalTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// §65's journal is what survives a crash. These tests exercise the property
// everything else depends on: after any interruption, AT MOST ONE operation per
// job has an unknown outcome, and it is always identifiable by name.
// =============================================================================

import XCTest
@testable import CloudMappedCore

final class TransferJournalTests: XCTestCase {

    private let job = UUID(uuidString: "00000000-0000-0000-0000-0000000000J1".replacingOccurrences(of: "J", with: "1"))!
    private var seq = 0

    private func entry(_ event: JournalEvent, process: ProcessIdentity = .backgroundService, attempt: Int = 0) -> JournalEntry {
        defer { seq += 1 }
        return JournalEntry(
            sequence: seq, job: job,
            recordedAt: Date(timeIntervalSince1970: TimeInterval(1_000 + seq)),
            process: process, executor: .native, attempt: attempt, event: event)
    }

    override func setUp() { seq = 0 }

    // MARK: - The central property

    /// Intent written, process dies before the outcome. The operation is
    /// AMBIGUOUS — it may have succeeded at the provider. §66 forbids repeating
    /// it blindly.
    func testAnIntentWithoutAnOutcomeIsReportedAsAmbiguous() {
        let entries = [
            entry(.transition(from: .queued, to: .validating, reason: "preflight")),
            entry(.transition(from: .validating, to: .transferring, reason: "preflight passed")),
            entry(.intent(operation: "completeMultipartUpload")),
            // crash here — no outcome record
        ]
        let recovered = JournalReplay.replay(entries)
        XCTAssertEqual(recovered?.ambiguousOperation, "completeMultipartUpload")
        XCTAssertTrue(recovered!.requiresReconciliation)
    }

    /// The same sequence WITH the outcome recorded is unambiguous, and recovery
    /// may proceed without asking the provider anything.
    func testAnIntentFollowedByItsOutcomeIsNotAmbiguous() {
        let entries = [
            entry(.transition(from: .queued, to: .validating, reason: "preflight")),
            entry(.transition(from: .validating, to: .transferring, reason: "ok")),
            entry(.intent(operation: "putPart:3")),
            entry(.outcome(operation: "putPart:3", succeeded: true, detail: nil)),
        ]
        let recovered = JournalReplay.replay(entries)
        XCTAssertNil(recovered?.ambiguousOperation)
    }

    /// At most ONE operation may be ambiguous. A later intent replacing an
    /// earlier resolved one must not accumulate.
    func testOnlyTheMostRecentUnresolvedIntentIsAmbiguous() {
        let entries = [
            entry(.intent(operation: "putPart:1")),
            entry(.outcome(operation: "putPart:1", succeeded: true, detail: nil)),
            entry(.intent(operation: "putPart:2")),
            entry(.outcome(operation: "putPart:2", succeeded: true, detail: nil)),
            entry(.intent(operation: "putPart:3")),
        ]
        XCTAssertEqual(JournalReplay.replay(entries)?.ambiguousOperation, "putPart:3")
    }

    /// An outcome for a DIFFERENT operation must not resolve an unrelated
    /// intent — otherwise a concurrent write could mask an ambiguity.
    func testAnUnrelatedOutcomeDoesNotResolveAPendingIntent() {
        let entries = [
            entry(.intent(operation: "completeUpload")),
            entry(.outcome(operation: "refreshToken", succeeded: true, detail: nil)),
        ]
        XCTAssertEqual(JournalReplay.replay(entries)?.ambiguousOperation, "completeUpload")
    }

    /// "We do not know" must never be recorded as "it failed". Treating an
    /// unknown outcome as failure is how a successful upload gets repeated.
    func testAFailedOutcomeIsStillAResolvedOutcome() {
        let entries = [
            entry(.intent(operation: "putObject")),
            entry(.outcome(operation: "putObject", succeeded: false, detail: "503")),
        ]
        let recovered = JournalReplay.replay(entries)
        XCTAssertNil(recovered?.ambiguousOperation, "a known failure is not an ambiguity")
    }

    // MARK: - Ordering and durability

    /// Ordering comes from the data, not from the order records are handed to
    /// replay: an append-only file read after a crash may contain records
    /// written by different processes.
    func testReplayOrdersBySequenceNotByArrayOrder() {
        let a = entry(.transition(from: .queued, to: .validating, reason: "1"))
        let b = entry(.transition(from: .validating, to: .transferring, reason: "2"))
        let c = entry(.transition(from: .transferring, to: .finalising, reason: "3"))
        XCTAssertEqual(JournalReplay.replay([c, a, b])?.state, .finalising)
    }

    /// A torn trailing record is expected after a crash (§65 rule 3). Once the
    /// caller drops it, the remaining journal must still replay cleanly — and
    /// report the resulting ambiguity rather than hiding it.
    func testDiscardingATornTrailingRecordStillReplaysCleanly() {
        let full = [
            entry(.transition(from: .queued, to: .validating, reason: "1")),
            entry(.transition(from: .validating, to: .transferring, reason: "2")),
            entry(.intent(operation: "putObject")),
            entry(.outcome(operation: "putObject", succeeded: true, detail: nil)),
        ]
        let torn = Array(full.dropLast())          // the outcome never reached disk
        XCTAssertTrue(JournalReplay.validate(torn).isEmpty, "a truncated journal is still valid")
        XCTAssertEqual(JournalReplay.replay(torn)?.ambiguousOperation, "putObject")
    }

    // MARK: - Validation (§156: corruption must not cause destructive guesses)

    func testGapsAndDuplicatesAreDetected() {
        let a = JournalEntry(sequence: 0, job: job, recordedAt: .distantPast,
                             process: .backgroundService, event: .intent(operation: "x"))
        let c = JournalEntry(sequence: 2, job: job, recordedAt: .distantPast,
                             process: .backgroundService, event: .intent(operation: "y"))
        XCTAssertTrue(JournalReplay.validate([a, c]).contains { $0.contains("gap") })

        let dup = JournalEntry(sequence: 0, job: job, recordedAt: .distantPast,
                               process: .backgroundService, event: .intent(operation: "z"))
        XCTAssertTrue(JournalReplay.validate([a, dup]).contains { $0.contains("duplicate") })
    }

    /// An illegal transition means the journal cannot be trusted. §156 requires
    /// quarantine and provider reconciliation rather than a destructive guess.
    func testIllegalTransitionsAreDetected() {
        let entries = [
            entry(.transition(from: .queued, to: .validating, reason: "1")),
            // finalising cannot be reached from validating, and cannot be
            // cancelled directly — both are deliberate constraints.
            entry(.transition(from: .validating, to: .finalising, reason: "bogus")),
        ]
        let problems = JournalReplay.validate(entries)
        XCTAssertTrue(problems.contains { $0.contains("illegal transition") }, "\(problems)")
    }

    func testATransitionMustStartWhereThePreviousOneEnded() {
        let entries = [
            entry(.transition(from: .queued, to: .validating, reason: "1")),
            entry(.transition(from: .transferring, to: .finalising, reason: "skipped a step")),
        ]
        XCTAssertTrue(JournalReplay.validate(entries).contains { $0.contains("but the journal was in") })
    }

    func testEntriesFromTwoJobsAreRejected() {
        let a = entry(.intent(operation: "x"))
        let b = JournalEntry(sequence: 1, job: UUID(), recordedAt: .distantPast,
                             process: .backgroundService, event: .intent(operation: "y"))
        XCTAssertTrue(JournalReplay.validate([a, b]).contains { $0.contains("more than one job") })
    }

    // MARK: - Leases (§65 rule 4)

    /// A dead process leaves an expired lease. Another may then claim the job —
    /// but claiming means entering recovery, never resuming blind.
    func testAnExpiredLeaseIsClaimableAndALiveOneIsNot() {
        let now = Date(timeIntervalSince1970: 2_000)
        let live = JobLease(job: job, holder: .backgroundService, expiresAt: now.addingTimeInterval(30))
        let dead = JobLease(job: job, holder: .backgroundService, expiresAt: now.addingTimeInterval(-1))
        XCTAssertFalse(live.isExpired(at: now))
        XCTAssertTrue(dead.isExpired(at: now))
    }

    // MARK: - Reconciliation triggers

    /// Interruption in a state that may have left an effect behind requires
    /// reconciliation even when no intent is outstanding.
    func testStatesWithPossibleEffectsForceReconciliationEvenWithoutAnAmbiguity() {
        let entries = [
            entry(.transition(from: .queued, to: .validating, reason: "1")),
            entry(.transition(from: .validating, to: .transferring, reason: "2")),
            entry(.transition(from: .transferring, to: .paused, reason: "user paused")),
        ]
        let recovered = JournalReplay.replay(entries)!
        XCTAssertNil(recovered.ambiguousOperation)
        XCTAssertTrue(recovered.requiresReconciliation,
                      "a paused transfer may still own an open provider session")
    }

    func testACommittedJobNeedsNoReconciliation() {
        let entries = [
            entry(.transition(from: .queued, to: .validating, reason: "1")),
            entry(.transition(from: .validating, to: .transferring, reason: "2")),
            entry(.transition(from: .transferring, to: .finalising, reason: "3")),
            entry(.transition(from: .finalising, to: .verifying, reason: "4")),
            entry(.transition(from: .verifying, to: .committing, reason: "5")),
            entry(.transition(from: .committing, to: .committed, reason: "6")),
        ]
        let recovered = JournalReplay.replay(entries)!
        XCTAssertEqual(recovered.state, .committed)
        XCTAssertFalse(recovered.requiresReconciliation)
        XCTAssertTrue(JournalReplay.validate(entries).isEmpty)
    }

    /// Provenance is a §113 isolation requirement and an §83 explainability
    /// requirement at once: "who moved my file" and "why did this happen" are
    /// the same question asked by different people.
    func testTheJournalRecordsWhichProcessActedLast() {
        let entries = [
            entry(.transition(from: .queued, to: .validating, reason: "1"), process: .commandLine),
            entry(.transition(from: .validating, to: .transferring, reason: "2"), process: .backgroundService),
        ]
        XCTAssertEqual(JournalReplay.replay(entries)?.lastProcess, .backgroundService)
    }
}
