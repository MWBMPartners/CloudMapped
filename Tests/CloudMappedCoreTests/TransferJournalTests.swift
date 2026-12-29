// =============================================================================
// CloudMapped — TransferJournalTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// §65's journal is what survives a crash. Several of these tests exist because
// cross-review R-004 proved the earlier implementation LOST ambiguity in ways
// that would have caused duplicate uploads in production.
// =============================================================================

import XCTest
@testable import CloudMappedCore

final class TransferJournalTests: XCTestCase {

    private let job = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private var seq = 0
    override func setUp() { seq = 0 }

    private func entry(_ event: JournalEvent, process: ProcessIdentity = .backgroundService, attempt: Int = 0) -> JournalEntry {
        defer { seq += 1 }
        return JournalEntry(
            sequence: seq, job: job,
            recordedAt: Date(timeIntervalSince1970: TimeInterval(1_000 + seq)),
            process: process, executor: .native, attempt: attempt, event: event)
    }

    /// The happy path prefix every test needs: queued -> validating -> transferring.
    private func started() -> [JournalEntry] {
        [entry(.transition(from: .queued, to: .validating, reason: "preflight")),
         entry(.transition(from: .validating, to: .transferring, reason: "ok"))]
    }

    // MARK: - The central property

    func testAnIntentWithoutAnOutcomeIsAmbiguous() {
        let entries = started() + [entry(.intent(id: "op-1", operation: "completeMultipartUpload"))]
        let recovered = JournalReplay.replay(entries)!
        XCTAssertEqual(recovered.ambiguousOperation, "completeMultipartUpload")
        XCTAssertTrue(recovered.requiresReconciliation)
    }

    func testAResolvedOutcomeClearsTheAmbiguity() {
        let entries = started() + [
            entry(.intent(id: "op-1", operation: "putPart:3")),
            entry(.outcome(id: "op-1", result: .succeeded, detail: nil))]
        XCTAssertTrue(JournalReplay.replay(entries)!.unresolvedOperations.isEmpty)
    }

    /// R-004 finding 1. `intent(A), intent(B), outcome(B)` previously reported
    /// NO ambiguity while A was still outstanding — the journal's whole purpose,
    /// silently defeated. A is still unresolved and must be reported, and the
    /// overlap itself must be flagged as a §65 discipline violation.
    func testASecondIntentCannotEraseAnUnresolvedFirstOne() {
        let entries = started() + [
            entry(.intent(id: "a", operation: "A")),
            entry(.intent(id: "b", operation: "B")),
            entry(.outcome(id: "b", result: .succeeded, detail: nil))]

        let recovered = JournalReplay.replay(entries)!
        XCTAssertEqual(recovered.unresolvedOperations, ["A"], "A was lost")
        XCTAssertTrue(recovered.requiresReconciliation)

        XCTAssertTrue(
            JournalReplay.validate(entries).contains { $0.contains("only one outstanding operation") },
            "overlapping intents violate §65 and must be reported")
    }

    /// R-004 finding 4. A completion that TIMED OUT is not a known failure.
    /// Recording it as one erased the ambiguity §66 exists to handle.
    func testAnIndeterminateOutcomeDoesNotResolveTheOperation() {
        let entries = started() + [
            entry(.intent(id: "op-1", operation: "completeUpload")),
            entry(.outcome(id: "op-1", result: .indeterminate, detail: "timed out"))]
        let recovered = JournalReplay.replay(entries)!
        XCTAssertEqual(recovered.ambiguousOperation, "completeUpload")
        XCTAssertTrue(recovered.requiresReconciliation)
    }

    /// A CONFIRMED failure is genuinely resolved — the provider said it did not
    /// happen — so it is safe to retry and needs no reconciliation on its own.
    func testAConfirmedFailureIsResolved() {
        let entries = started() + [
            entry(.intent(id: "op-1", operation: "putObject")),
            entry(.outcome(id: "op-1", result: .failed, detail: "503"))]
        XCTAssertTrue(JournalReplay.replay(entries)!.unresolvedOperations.isEmpty)
    }

    /// Outcomes match by INVOCATION id, not by operation name, so a stale
    /// outcome from an earlier attempt cannot clear a newer attempt of the same
    /// operation.
    func testAnOutcomeFromAnEarlierAttemptCannotClearALaterOne() {
        let entries = started() + [
            entry(.intent(id: "attempt-1", operation: "putObject")),
            entry(.outcome(id: "attempt-1", result: .failed, detail: nil)),
            entry(.intent(id: "attempt-2", operation: "putObject"), attempt: 1),
            entry(.outcome(id: "attempt-1", result: .succeeded, detail: "stale"))]
        XCTAssertEqual(JournalReplay.replay(entries)!.ambiguousOperation, "putObject",
                       "attempt-2 is still outstanding")
    }

    // MARK: - Validation (§156: corruption must not cause destructive guesses)

    /// R-004 finding 2. A single entry at sequence 50 recording
    /// `committing -> committed` validated cleanly and replayed as a finished
    /// job needing no reconciliation. Missing history looked like complete
    /// history.
    func testAJournalThatDoesNotStartAtTheBeginningIsRejected() {
        let orphan = [JournalEntry(
            sequence: 50, job: job, recordedAt: Date(timeIntervalSince1970: 0),
            process: .backgroundService,
            event: .transition(from: .committing, to: .committed, reason: "x"))]
        let problems = JournalReplay.validate(orphan)
        XCTAssertTrue(problems.contains { $0.contains("does not begin at sequence 0") }, "\(problems)")
    }

    func testAJournalWhoseFirstTransitionDoesNotStartInQueuedIsRejected() {
        let entries = [entry(.transition(from: .committing, to: .committed, reason: "x"))]
        XCTAssertTrue(JournalReplay.validate(entries).contains { $0.contains("a job begins in queued") })
    }

    /// R-004 finding 3. This previously TRAPPED: the corruption detector
    /// crashed on corrupt input, which is the one thing it must never do.
    func testValidationSurvivesExtremeSequenceNumbers() {
        let a = JournalEntry(sequence: Int.min, job: job, recordedAt: Date(timeIntervalSince1970: 0),
                             process: .backgroundService, event: .intent(id: "x", operation: "x"))
        let b = JournalEntry(sequence: Int.max, job: job, recordedAt: Date(timeIntervalSince1970: 0),
                             process: .backgroundService, event: .intent(id: "y", operation: "y"))
        let problems = JournalReplay.validate([a, b])   // must not trap
        XCTAssertTrue(problems.contains { $0.contains("negative sequence") })
    }

    func testGapsAndDuplicatesAreDetected() {
        let a = JournalEntry(sequence: 0, job: job, recordedAt: Date(timeIntervalSince1970: 0),
                             process: .backgroundService, event: .transition(from: .queued, to: .validating, reason: "1"))
        let c = JournalEntry(sequence: 2, job: job, recordedAt: Date(timeIntervalSince1970: 0),
                             process: .backgroundService, event: .intent(id: "y", operation: "y"))
        XCTAssertTrue(JournalReplay.validate([a, c]).contains { $0.contains("gap") })

        let dup = JournalEntry(sequence: 0, job: job, recordedAt: Date(timeIntervalSince1970: 0),
                               process: .backgroundService, event: .intent(id: "z", operation: "z"))
        XCTAssertTrue(JournalReplay.validate([a, dup]).contains { $0.contains("duplicate sequence") })
    }

    func testAnOutcomeWithNoMatchingIntentIsRejected() {
        let entries = started() + [entry(.outcome(id: "ghost", result: .succeeded, detail: nil))]
        XCTAssertTrue(JournalReplay.validate(entries).contains { $0.contains("no matching intent") })
    }

    func testIllegalTransitionsAreDetected() {
        let entries = [
            entry(.transition(from: .queued, to: .validating, reason: "1")),
            entry(.transition(from: .validating, to: .finalising, reason: "bogus"))]
        XCTAssertTrue(JournalReplay.validate(entries).contains { $0.contains("illegal transition") })
    }

    func testEmptyJournalIsRejectedRatherThanTreatedAsFresh() {
        XCTAssertEqual(JournalReplay.validate([]), ["empty journal"])
        XCTAssertNil(JournalReplay.replay([]))
    }

    // MARK: - Ordering and durability

    func testReplayOrdersBySequenceNotByArrayOrder() {
        let a = entry(.transition(from: .queued, to: .validating, reason: "1"))
        let b = entry(.transition(from: .validating, to: .transferring, reason: "2"))
        let c = entry(.transition(from: .transferring, to: .finalising, reason: "3"))
        XCTAssertEqual(JournalReplay.replay([c, a, b])?.state, .finalising)
    }

    /// A torn trailing record is expected after a crash (§65 rule 3). Dropping
    /// it must leave a valid journal that reports the resulting ambiguity — the
    /// lost record is precisely the one that would have resolved it.
    func testDiscardingATornTrailingRecordStillReplaysAndReportsAmbiguity() {
        let full = started() + [
            entry(.intent(id: "op-1", operation: "putObject")),
            entry(.outcome(id: "op-1", result: .succeeded, detail: nil))]
        let torn = Array(full.dropLast())
        XCTAssertTrue(JournalReplay.validate(torn).isEmpty, "\(JournalReplay.validate(torn))")
        XCTAssertEqual(JournalReplay.replay(torn)?.ambiguousOperation, "putObject")
    }

    // MARK: - Leases and reconciliation

    func testAnExpiredLeaseIsClaimableAndALiveOneIsNot() {
        let now = Date(timeIntervalSince1970: 2_000)
        XCTAssertFalse(JobLease(job: job, holder: .backgroundService, expiresAt: now.addingTimeInterval(30)).isExpired(at: now))
        XCTAssertTrue(JobLease(job: job, holder: .backgroundService, expiresAt: now.addingTimeInterval(-1)).isExpired(at: now))
    }

    func testAPausedTransferStillRequiresReconciliation() {
        let entries = started() + [entry(.transition(from: .transferring, to: .paused, reason: "user paused"))]
        let recovered = JournalReplay.replay(entries)!
        XCTAssertTrue(recovered.unresolvedOperations.isEmpty)
        XCTAssertTrue(recovered.requiresReconciliation,
                      "a paused transfer may still own an open provider session")
    }

    func testACommittedJobIsCleanAndValid() {
        // The upload itself is part of the fixture now, because a record that
        // reaches "finished" without anything ever having worked describes a
        // file that was recorded as delivered and never sent. The validator
        // refuses that, and rightly — cross-review R-008.
        let entries = started() + [
            entry(.intent(id: "op-1", operation: "upload")),
            entry(.outcome(id: "op-1", result: .succeeded, detail: nil)),
            entry(.transition(from: .transferring, to: .finalising, reason: "3")),
            entry(.transition(from: .finalising, to: .verifying, reason: "4")),
            entry(.transition(from: .verifying, to: .committing, reason: "5")),
            entry(.transition(from: .committing, to: .committed, reason: "6"))]
        let recovered = JournalReplay.replay(entries)!
        XCTAssertEqual(recovered.state, .committed)
        XCTAssertFalse(recovered.requiresReconciliation)
        XCTAssertTrue(JournalReplay.validate(entries).isEmpty, "\(JournalReplay.validate(entries))")
    }

    func testTheJournalRecordsWhichProcessActedLast() {
        let entries = [
            entry(.transition(from: .queued, to: .validating, reason: "1"), process: .commandLine),
            entry(.transition(from: .validating, to: .transferring, reason: "2"), process: .backgroundService)]
        XCTAssertEqual(JournalReplay.replay(entries)?.lastProcess, .backgroundService)
    }
}
