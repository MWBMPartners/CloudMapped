// =============================================================================
// CloudMapped — TransferEngineTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// The interesting tests here are the ones where something goes wrong in the
// middle. A transfer that works is easy; a transfer interrupted at the worst
// possible moment is the whole reason the journal exists.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime
import CloudMappedCore
import CryptoKit
import CloudMappedTestSupport

/// Keeps journal records in memory, so a test can inspect them and can simulate
/// a crash simply by building a new reader over the same records.
private actor MemoryJournal {
    private var entries: [JournalEntry] = []
    func append(_ entry: JournalEntry) { entries.append(entry) }
    func all() -> [JournalEntry] { entries }
    /// Throws away everything after a point, which is what a crash mid-write
    /// leaves behind once the damaged last line has been set aside.
    func truncate(after count: Int) { entries = Array(entries.prefix(count)) }
}

/// The storing interface over that memory.
private struct MemoryJournalStore: JournalStoring {
    let backing: MemoryJournal
    /// Journal writing is synchronous by design — the point is that a record is
    /// on disk before the next thing happens — so the actor is bridged rather
    /// than made asynchronous.
    private let lock = NSLock()
    private let box: Box

    final class Box: @unchecked Sendable {
        var entries: [JournalEntry] = []
    }

    init(box: Box) {
        self.backing = MemoryJournal()
        self.box = box
    }

    func append(_ entry: JournalEntry) throws {
        lock.lock(); defer { lock.unlock() }
        box.entries.append(entry)
    }

    func read() throws -> (entries: [JournalEntry], discardedTornRecord: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (box.entries, false)
    }

    func recover() throws -> (job: RecoveredJob?, problems: [String], discardedTornRecord: Bool) {
        let (entries, torn) = try read()
        guard !entries.isEmpty else { return (nil, ["empty journal"], torn) }
        let problems = JournalReplay.validate(entries)
        guard problems.isEmpty else { return (nil, problems, torn) }
        return (JournalReplay.replay(entries), [], torn)
    }
}

/// A provider that vanishes mid-upload, exactly as a network does when a laptop
/// lid closes: the request went out and no answer came back.
private actor VanishingProvider: StorageProvider {
    nonisolated let manifest: ProviderManifest
    private let inner: MockProvider
    /// Whether the upload should actually take effect before vanishing. Both
    /// happen in real life and they need completely different handling.
    private let uploadActuallyLands: Bool
    private var hasVanished = false

    init(uploadActuallyLands: Bool) {
        self.manifest = MockProvider.fullyCapableManifest(id: "vanishing")
        self.inner = MockProvider(manifest: manifest)
        self.uploadActuallyLands = uploadActuallyLands
    }

    func upload(_ s: any PayloadSource, name: String, to c: RemoteItemID?,
                maximumChunkBytes: Int) async throws -> RemoteItem {
        guard !hasVanished else {
            return try await inner.upload(s, name: name, to: c, maximumChunkBytes: maximumChunkBytes)
        }
        hasVanished = true
        if uploadActuallyLands {
            _ = try await inner.upload(s, name: name, to: c, maximumChunkBytes: maximumChunkBytes)
        }
        throw ProviderError.indeterminate(
            detail: "the request was sent but no response was received")
    }

    func describe(_ i: RemoteItemID) async throws -> RemoteItem? { try await inner.describe(i) }
    func listContainer(_ c: RemoteItemID?, pageToken: String?) async throws -> ItemPage {
        try await inner.listContainer(c, pageToken: pageToken)
    }
    func download(_ i: RemoteItemID, range: ByteRange?) async throws -> PayloadStream {
        try await inner.download(i, range: range)
    }
    func rename(_ i: RemoteItemID, to n: String) async throws -> RemoteItem {
        try await inner.rename(i, to: n)
    }
    func delete(_ i: RemoteItemID) async throws { try await inner.delete(i) }
    func createContainer(named n: String, in p: RemoteItemID?) async throws -> RemoteItem {
        try await inner.createContainer(named: n, in: p)
    }
    func quota() async throws -> ProviderQuota { try await inner.quota() }
    func itemCount() async -> Int { await inner.itemCount() }
}

final class TransferEngineTests: XCTestCase {

    private let when = Date(timeIntervalSince1970: 1_700_000_000)

    private func engine() -> TransferEngine {
        TransferEngine(process: .backgroundService, clock: { [when] in when })
    }

    private func job() -> TransferJob {
        TransferJob(
            id: UUID(), operation: .upload, source: UUID(), destination: UUID(),
            priority: .normal, requestedVerification: .strong, createdAt: when)
    }

    private func allowedEverywhere(_ name: CapabilityName) -> CapabilityDecision {
        CapabilityDecision(name: name, verdicts: CapabilityLayer.allCases.map {
            LayerVerdict(layer: $0, raw: .allow, resolved: .allow)
        })
    }

    private func precondition(
        size: Int64?, stable: Bool = true, checksum: String? = nil
    ) -> TransferPrecondition {
        TransferPrecondition(
            capability: allowedEverywhere("provider.mock.upload"),
            sourceIsStable: stable, sourceSizeBytes: size, sourceChecksum: checksum)
    }

    /// The fingerprint MockProvider reports for a payload, so a test can supply
    /// the same value the destination will.
    private func fingerprint(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func newJournal(_ box: MemoryJournalStore.Box, _ id: UUID) throws -> JobJournal {
        let journal = try JobJournal(job: id, store: MemoryJournalStore(box: box),
                                     process: .backgroundService, clock: { [when] in when })
        opened.append(journal)
        return journal
    }

    /// Only one record per job may be open at a time, so each is let go before
    /// the next is made. That rule exists because two records of one job number
    /// their entries from the same place and produce a file nobody can read.
    private var opened: [JobJournal] = []

    override func tearDown() async throws {
        for journal in opened { await journal.close() }
        opened = []
    }

    /// Simulates the process dying: whatever had the job open lets go of it, and
    /// a fresh record is opened over the same file.
    ///
    /// Letting go first is not a formality. Only one record per job may be open
    /// at a time, and a test that skipped this step would be simulating
    /// something that cannot happen — two live records of one job inside one
    /// process — rather than a crash.
    private func afterACrash(_ box: MemoryJournalStore.Box, _ id: UUID) async throws -> JobJournal {
        for journal in opened { await journal.close() }
        opened = []
        return try newJournal(box, id)
    }

    // MARK: - The ordinary case

    func testASuccessfulUploadIsRecordedFromStartToFinish() async throws {
        let box = MemoryJournalStore.Box()
        let work = job()
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        let payload = InMemoryPayload("the contents")

        let outcome = try await engine().upload(
            payload, named: "notes.txt", to: nil, using: provider,
            job: work, journal: try newJournal(box, work.id),
            precondition: precondition(size: Int64("the contents".utf8.count),
                                       checksum: fingerprint("the contents")))

        XCTAssertTrue(outcome.succeeded)
        XCTAssertEqual(outcome.item?.name, "notes.txt")

        // The written record must tell the whole story, in order.
        let states = box.entries.compactMap { entry -> TransferState? in
            if case let .transition(_, to, _) = entry.event { return to }
            return nil
        }
        XCTAssertEqual(states, [.validating, .transferring, .finalising, .verifying,
                                .committing, .committed])

        let intentAt = box.entries.firstIndex { if case .intent = $0.event { true } else { false } }
        let outcomeAt = box.entries.firstIndex { if case .outcome = $0.event { true } else { false } }
        XCTAssertNotNil(intentAt)
        XCTAssertNotNil(outcomeAt)
        XCTAssertLessThan(intentAt!, outcomeAt!)
    }

    /// The write-ahead rule, checked properly.
    ///
    /// Comparing two entries after the fact proves only that they were written
    /// in that order. It does NOT prove the intention was written before the
    /// destination was touched — moving the intent write to just after the
    /// upload would still pass. The only way to check the real property is to
    /// look at the record FROM INSIDE the provider call, before anything has
    /// been changed. Cross-review R-008.
    func testTheIntentionIsOnDiskBeforeTheDestinationIsTouched() async throws {
        let box = MemoryJournalStore.Box()
        let journal = try newJournal(box, UUID())
        let seenFromInside = SeenFromInside()

        _ = try await journal.attempting("upload important.txt") {
            seenFromInside.record(box.entries)
            return "done"
        }

        XCTAssertEqual(seenFromInside.entries.count, 1,
                       "the destination was touched before anything was written down")
        guard case let .intent(_, operation) = seenFromInside.entries.first?.event else {
            return XCTFail("what was written first was not an intention")
        }
        XCTAssertEqual(operation, "upload important.txt")
    }

    /// And if the intention cannot be written, the destination must never be
    /// touched at all.
    func testIfTheIntentionCannotBeWrittenTheDestinationIsNeverTouched() async throws {
        let box = MemoryJournalStore.Box()
        let breakable = BreakableJournalStore(box: box)
        let journal = try JobJournal(job: UUID(), store: breakable,
                                     process: .backgroundService, clock: { [when] in when })
        opened.append(journal)
        let touched = CallFlag()

        breakable.breakAfter(0)     // even the intention cannot be written
        do {
            _ = try await journal.attempting("upload important.txt") {
                touched.record()
                return "done"
            }
            XCTFail("the attempt should have been refused")
        } catch {}

        XCTAssertFalse(touched.wasCalled,
                       "the destination was touched although nothing could be written down")
    }

    func testARefusedCheckStopsBeforeAnythingIsSent() async throws {
        let box = MemoryJournalStore.Box()
        let work = job()
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))

        do {
            _ = try await engine().upload(
                InMemoryPayload("x"), named: "half-written.txt", to: nil, using: provider,
                job: work, journal: try newJournal(box, work.id),
                // Still being written to. §47: uploading now captures a partial file.
                precondition: precondition(size: 1, stable: false))
            XCTFail("an unstable source should not have been sent")
        } catch let failure as TransferFailure {
            guard case let .refusedBeforeStarting(reasons) = failure else {
                return XCTFail("expected a refusal, got \(failure)")
            }
            XCTAssertTrue(reasons.contains(.sourceUnstable))
        }

        let sent = await provider.itemCount()
        XCTAssertEqual(sent, 0, "something was sent despite the check refusing")
        XCTAssertFalse(box.entries.contains { if case .intent = $0.event { true } else { false } },
                       "an attempt was recorded although nothing was attempted")
    }

    // MARK: - Interrupted at the worst moment

    /// The upload vanished, and it had NOT arrived. Asking the destination
    /// establishes that, so sending it again cannot make a duplicate.
    func testAnInterruptedUploadThatNeverArrivedIsSentAgain() async throws {
        let box = MemoryJournalStore.Box()
        let work = job()
        let provider = VanishingProvider(uploadActuallyLands: false)
        let payload = InMemoryPayload("important")

        // --- the interrupted attempt ---
        do {
            _ = try await engine().upload(
                payload, named: "important.txt", to: nil, using: provider,
                job: work, journal: try newJournal(box, work.id),
                precondition: precondition(size: 9, checksum: fingerprint("important")))
            XCTFail("the upload should have reported an unknown outcome")
        } catch let failure as TransferFailure {
            XCTAssertTrue(failure.needsAPerson)
        }

        // The record ends with a loose end, which is exactly what it is for.
        let interrupted = try await afterACrash(box, work.id)
        let loose = await interrupted.unresolvedOperation
        XCTAssertEqual(loose, "upload important.txt")

        // --- picking it up again ---
        let outcome = try await engine().resumeAfterInterruption(
            job: work, journal: interrupted,
            expected: .nameInFolder(name: "important.txt", folder: nil),
            precondition: precondition(size: 9, checksum: fingerprint("important")),
            using: provider,
            // Said out loud at the call site: this service gives every upload
            // its own identity, so if the original request arrives late there
            // will be two copies. Accepting that is a decision, not a default.
            acceptingTheRiskOfASecondCopy: true,
            thenSending: {
                try await provider.upload(payload, name: "important.txt", to: nil,
                                          maximumChunkBytes: 4096)
            })

        XCTAssertTrue(outcome.succeeded)
        let count = await provider.itemCount()
        XCTAssertEqual(count, 1, "the file exists once, not twice")

        let resumed = try await afterACrash(box, work.id)
        let stillLoose = await resumed.unresolvedOperation
        XCTAssertNil(stillLoose, "the loose end was never tied off")
    }

    /// The nastier one. The upload vanished but it HAD arrived. Sending it again
    /// would be sending a file that is already there — which for a service that
    /// keys by name means an unnecessary transfer, and for one that does not
    /// means a second copy the user never asked for.
    func testAnInterruptedUploadThatDidArriveIsNotSentAgain() async throws {
        let box = MemoryJournalStore.Box()
        let work = job()
        let provider = VanishingProvider(uploadActuallyLands: true)
        let payload = InMemoryPayload("important")
        let resend = CallFlag()

        do {
            _ = try await engine().upload(
                payload, named: "important.txt", to: nil, using: provider,
                job: work, journal: try newJournal(box, work.id),
                precondition: precondition(size: 9, checksum: fingerprint("important")))
            XCTFail("the upload should have reported an unknown outcome")
        } catch let failure as TransferFailure {
            XCTAssertTrue(failure.needsAPerson)
        }

        let countAfterInterruption = await provider.itemCount()
        XCTAssertEqual(countAfterInterruption, 1, "the file did in fact arrive")

        let outcome = try await engine().resumeAfterInterruption(
            job: work, journal: try await afterACrash(box, work.id),
            expected: .nameInFolder(name: "important.txt", folder: nil),
            precondition: precondition(size: 9, checksum: fingerprint("important")),
            using: provider,
            // Said out loud at the call site: this service gives every upload
            // its own identity, so if the original request arrives late there
            // will be two copies. Accepting that is a decision, not a default.
            acceptingTheRiskOfASecondCopy: true,
            thenSending: {
                resend.record()
                return try await provider.upload(payload, name: "important.txt", to: nil,
                                                 maximumChunkBytes: 4096)
            })

        XCTAssertTrue(outcome.succeeded)
        XCTAssertFalse(resend.wasCalled, "a file that was already there was sent again")
        let count = await provider.itemCount()
        XCTAssertEqual(count, 1, "a second copy was created")
    }

    /// Something is at the destination but it is the wrong size. That is either
    /// a half-written copy or somebody else's newer file, and those look
    /// identical from here — so neither is overwritten and neither is deleted.
    func testSomethingUnexpectedAtTheDestinationIsLeftAloneForAPerson() async throws {
        let box = MemoryJournalStore.Box()
        let work = job()
        let provider = VanishingProvider(uploadActuallyLands: true)

        do {
            _ = try await engine().upload(
                InMemoryPayload("important"), named: "important.txt", to: nil, using: provider,
                job: work, journal: try newJournal(box, work.id),
                precondition: precondition(size: 9, checksum: fingerprint("important")))
            XCTFail("expected an unknown outcome")
        } catch {}

        let resend = CallFlag()
        let outcome = try await engine().resumeAfterInterruption(
            job: work, journal: try await afterACrash(box, work.id),
            expected: .nameInFolder(name: "important.txt", folder: nil),
            // Claiming a different size and fingerprint, as if the file had been
            // edited locally since.
            precondition: precondition(size: 999, checksum: fingerprint("something else")),
            using: provider, acceptingTheRiskOfASecondCopy: true,
            thenSending: { resend.record(); throw ProviderError.permissionDenied })

        XCTAssertFalse(outcome.succeeded)
        XCTAssertFalse(resend.wasCalled, "an unexplained file was overwritten")
        XCTAssertNotNil(outcome.setAsideBecause)
        let count = await provider.itemCount()
        XCTAssertEqual(count, 1, "the unexplained file was destroyed")

        // The loose end deliberately STAYS loose: nobody has actually
        // established what happened, so recording a conclusion would be a lie.
        let after = try await afterACrash(box, work.id)
        let stillLoose = await after.unresolvedOperation
        XCTAssertNotNil(stillLoose, "a conclusion was recorded that nobody reached")
    }

    /// A destination that cannot say what it holds means recovery cannot decide.
    /// Guessing either way risks a lost file or a duplicate, so a person is asked.
    func testADestinationThatCannotAnswerLeadsToAPersonNotAGuess() async throws {
        let decision = await TransferReconciliation.decide(
            expected: .knownIdentifier("somewhere.txt"), expectedSizeBytes: 10,
            acceptableEvidence: .basic, asking: UnhelpfulProvider())
        XCTAssertTrue(decision.needsAPerson, "got \(decision)")
    }

    // MARK: - The at-most-one rule

    /// §65 allows at most one unanswered operation per job. A second would leave
    /// two things to check and no way to tell which the destination acted on.
    func testASecondOperationIsRefusedWhileOneIsStillUnanswered() async throws {
        let box = MemoryJournalStore.Box()
        let id = UUID()
        let journal = try newJournal(box, id)

        do {
            _ = try await journal.attempting("first") {
                throw ProviderError.indeterminate(detail: "no answer came back")
            }
        } catch {}

        do {
            _ = try await journal.attempting("second") { 42 }
            XCTFail("a second operation was started on top of an unanswered one")
        } catch let error as JobJournal.JournalError {
            guard case .operationAlreadyOutstanding = error else {
                return XCTFail("wrong refusal: \(error)")
            }
        }
    }

    /// A loose end can only be tied off with a settled answer. Tying it off with
    /// "still do not know" would clear the very thing that says to go and check.
    func testALooseEndCannotBeTiedOffWithAnotherUnknown() async throws {
        let box = MemoryJournalStore.Box()
        let journal = try newJournal(box, UUID())
        do {
            _ = try await journal.attempting("something") {
                throw ProviderError.indeterminate(detail: "no answer")
            }
        } catch {}

        do {
            try await journal.resolveOutstanding("something", as: .indeterminate, because: "still no idea")
            XCTFail("an unknown was accepted as a resolution")
        } catch {}

        let stillLoose = await journal.unresolvedOperation
        XCTAssertEqual(stillLoose, "something")
    }

    /// Reopening a job's record after a crash must continue it, not start again.
    /// Starting again would renumber the entries, and then nothing could tell
    /// what order things actually happened in.
    func testReopeningAJobContinuesItsRecordRatherThanStartingAgain() async throws {
        let box = MemoryJournalStore.Box()
        let id = UUID()
        let first = try newJournal(box, id)
        try await first.transition(to: .validating, reason: "checking")
        try await first.transition(to: .transferring, reason: "sending")

        let second = try await afterACrash(box, id)
        let state = await second.state
        XCTAssertEqual(state, .transferring, "the reopened record forgot where it had got to")

        try await second.transition(to: .finalising, reason: "done sending")
        let numbers = box.entries.map(\.sequence)
        XCTAssertEqual(numbers, Array(0..<numbers.count), "the numbering restarted or skipped")
    }

    /// A state change the model does not allow must be refused, or the record
    /// would describe a transfer that could not have happened.
    func testAnImpossibleStateChangeIsRefused() async throws {
        let box = MemoryJournalStore.Box()
        let journal = try newJournal(box, UUID())
        do {
            try await journal.transition(to: .committed, reason: "skipping to the end")
            XCTFail("a transfer jumped straight to finished")
        } catch {}
        let state = await journal.state
        XCTAssertEqual(state, .queued)
    }

    /// The case that makes a service which hands out its own identifiers
    /// tractable at all: after an interruption, look in the folder by name.
    ///
    /// And the case that must NOT be made worse — if an earlier bad attempt
    /// already left two copies, sending a third is the wrong answer.
    func testTwoCopiesAlreadyPresentAreLeftForAPersonRatherThanMadeThree() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        _ = try await provider.upload(InMemoryPayload("dup"), name: "twice.txt",
                                      to: nil, maximumChunkBytes: 64)
        _ = try await provider.upload(InMemoryPayload("dup"), name: "twice.txt",
                                      to: nil, maximumChunkBytes: 64)

        let decision = await TransferReconciliation.decide(
            expected: .nameInFolder(name: "twice.txt", folder: nil),
            expectedSizeBytes: 3, acceptableEvidence: .basic, asking: provider)

        XCTAssertTrue(decision.needsAPerson, "got \(decision)")
        let count = await provider.itemCount()
        XCTAssertEqual(count, 2, "reconciliation removed something")
    }

    /// A service that hands out its own identifiers AND cannot list a folder
    /// leaves no way to find out what happened. Guessing either way risks a lost
    /// file or a duplicate, so a person is asked.
    func testAServiceThatCannotBeSearchedLeadsToAPerson() async throws {
        let decision = await TransferReconciliation.decide(
            expected: .nameInFolder(name: "somewhere.txt", folder: nil),
            expectedSizeBytes: 10, acceptableEvidence: .basic, asking: UnhelpfulProvider())
        XCTAssertTrue(decision.needsAPerson, "got \(decision)")
    }

    /// The record must show, in plain words, where recovery stepped in. An
    /// ordinary transfer never jumps from "failed" to "finished", and somebody
    /// reading the file after an incident has to be able to see that it did and
    /// why.
    func testTheRecordSaysWhereRecoverySteppedIn() async throws {
        let box = MemoryJournalStore.Box()
        let work = job()
        let provider = VanishingProvider(uploadActuallyLands: true)

        do {
            _ = try await engine().upload(
                InMemoryPayload("important"), named: "important.txt", to: nil, using: provider,
                job: work, journal: try newJournal(box, work.id),
                precondition: precondition(size: 9, checksum: fingerprint("important")))
        } catch {}

        _ = try await engine().resumeAfterInterruption(
            job: work, journal: try await afterACrash(box, work.id),
            expected: .nameInFolder(name: "important.txt", folder: nil),
            precondition: precondition(size: 9, checksum: fingerprint("important")),
            using: provider)

        let recoveries = box.entries.compactMap { entry -> String? in
            if case let .recovery(from, to, reason) = entry.event {
                return "\(from) -> \(to): \(reason)"
            }
            return nil
        }
        XCTAssertEqual(recoveries.count, 1, "got \(recoveries)")
        XCTAssertTrue(recoveries[0].contains("retryableFailure -> committed"), recoveries[0])

        // And the whole record must still read back cleanly, or an incident
        // would leave a journal nobody can replay.
        let problems = JournalReplay.validate(box.entries)
        XCTAssertEqual(problems, [], "the record cannot be read back")
    }

    /// The dishonest move the record must refuse: declaring an ending while
    /// nobody has established what the destination did.
    ///
    /// Refused when it is WRITTEN, not merely noticed when it is read back
    /// later. An earlier version of this test required the unsafe record to be
    /// written successfully and then checked that reading it back complained —
    /// so fixing the writer would have made the test fail. Cross-review R-008.
    func testAnEndingCannotBeRecordedWhileSomethingIsStillUnanswered() async throws {
        let box = MemoryJournalStore.Box()
        let journal = try newJournal(box, UUID())
        try await journal.transition(to: .validating, reason: "checking")
        try await journal.transition(to: .transferring, reason: "sending")
        do {
            _ = try await journal.attempting("upload x") {
                throw ProviderError.indeterminate(detail: "no answer")
            }
        } catch {}

        let entriesBefore = box.entries.count
        do {
            try await journal.recoveryTransition(to: .committed, reason: "assuming it worked")
            XCTFail("a job was recorded as finished with the question still open")
        } catch let error as JobJournal.JournalError {
            guard case .cannotEndWhileSomethingIsUnanswered = error else {
                return XCTFail("wrong refusal: \(error)")
            }
        }

        // Nothing was written, the job did not move, and the loose end survives.
        XCTAssertEqual(box.entries.count, entriesBefore, "something was written anyway")
        let state = await journal.state
        XCTAssertEqual(state, .transferring)
        let stillLoose = await journal.unresolvedOperation
        XCTAssertEqual(stillLoose, "upload x")
        XCTAssertEqual(JournalReplay.validate(box.entries), [])
    }

    /// The same rule on the ordinary route, which was the way round the guard.
    /// Cancelling is an allowed change of state; doing it while an upload is
    /// unanswered is not.
    func testAJobCannotBeCancelledWhileAnUploadIsUnanswered() async throws {
        let box = MemoryJournalStore.Box()
        let journal = try newJournal(box, UUID())
        try await journal.transition(to: .validating, reason: "checking")
        try await journal.transition(to: .transferring, reason: "sending")
        do {
            _ = try await journal.attempting("upload x") {
                throw ProviderError.indeterminate(detail: "no answer")
            }
        } catch {}

        do {
            try await journal.transition(to: .cancelled, reason: "the user changed their mind")
            XCTFail("a job with an unanswered upload was cancelled outright")
        } catch let error as JobJournal.JournalError {
            guard case .cannotEndWhileSomethingIsUnanswered = error else {
                return XCTFail("wrong refusal: \(error)")
            }
        }
    }

    /// Reading a record back must also refuse these, since a record can arrive
    /// from another process or another version. Three ways round the first
    /// version of the check, all found by cross-review R-008.
    func testARecordThatClaimsAnEndingOnAnOpenQuestionCannotBeReadBack() {
        let id = UUID()
        func entry(_ n: Int, _ event: JournalEvent) -> JournalEntry {
            JournalEntry(sequence: n, job: id, recordedAt: when,
                         process: .backgroundService, event: event)
        }

        // A record consisting only of a jump to finished. Nothing was ever sent.
        let inventedSuccess = [entry(0, .recovery(from: .queued, to: .committed, reason: ""))]
        XCTAssertFalse(JournalReplay.validate(inventedSuccess).isEmpty,
                       "a file was recorded as delivered without ever being sent")

        // Cancelling by the ordinary route with an upload unanswered.
        let cancelledWithLooseEnd = [
            entry(0, .transition(from: .queued, to: .validating, reason: "1")),
            entry(1, .transition(from: .validating, to: .transferring, reason: "2")),
            entry(2, .intent(id: "A", operation: "upload")),
            entry(3, .transition(from: .transferring, to: .cancelled, reason: "3"))]
        XCTAssertFalse(JournalReplay.validate(cancelledWithLooseEnd).isEmpty,
                       "a job was cancelled with the question still open")

        // Hopping to a state that is not an ending, then stepping to one.
        let twoStepBypass = [
            entry(0, .intent(id: "A", operation: "upload")),
            entry(1, .recovery(from: .queued, to: .committing, reason: "")),
            entry(2, .transition(from: .committing, to: .committed, reason: ""))]
        XCTAssertFalse(JournalReplay.validate(twoStepBypass).isEmpty,
                       "an ending was reached in two steps with the question still open")
    }

    /// A failure to write the record must never be recorded as a failure of the
    /// upload. The file is at the destination; saying it is not would make
    /// recovery send it a second time.
    func testAFailureToWriteTheRecordIsNotRecordedAsAFailedUpload() async throws {
        let box = MemoryJournalStore.Box()
        let breakable = BreakableJournalStore(box: box)
        let journal = try JobJournal(job: UUID(), store: breakable,
                                     process: .backgroundService, clock: { [when] in when })
        opened.append(journal)

        breakable.breakAfter(1)     // the intent goes in; recording success does not
        do {
            _ = try await journal.attempting("upload important.txt") { "the file is there" }
            XCTFail("the broken record should have been reported")
        } catch let error as JobJournal.JournalError {
            guard case .recordKeepingIsBroken = error else {
                return XCTFail("wrong error: \(error)")
            }
        }

        // Crucially: nothing says the upload failed. The loose end stands, which
        // is exactly right — it means "something was attempted and we do not
        // know what happened", and recovery will go and ask.
        let outcomes = box.entries.compactMap { entry -> OperationResult? in
            if case let .outcome(_, result, _) = entry.event { return result }
            return nil
        }
        XCTAssertEqual(outcomes, [], "an upload that worked was written down as having failed")
        let stillLoose = await journal.unresolvedOperation
        XCTAssertEqual(stillLoose, "upload important.txt")

        // And nothing further may be attempted, because we cannot tell what
        // reached the disk.
        let usable = await journal.isUsable
        XCTAssertFalse(usable)
    }

    /// Two records of one job inside one process would number their entries from
    /// the same place and produce a file nobody can read back — and neither
    /// would see the other's unfinished work, so both could send the same file.
    func testTwoRecordsOfOneJobCannotBeOpenAtOnce() async throws {
        let box = MemoryJournalStore.Box()
        let id = UUID()
        _ = try newJournal(box, id)
        do {
            _ = try newJournal(box, id)
            XCTFail("two records of the same job were opened at once")
        } catch let error as JobJournal.JournalError {
            guard case .alreadyOpenElsewhere = error else {
                return XCTFail("wrong refusal: \(error)")
            }
        }
    }

    /// Settling a loose end must name which one. Without that, a settlement
    /// meant for one attempt lands on a later one and closes the wrong question.
    func testSettlingALooseEndMustSayWhichOne() async throws {
        let box = MemoryJournalStore.Box()
        let journal = try newJournal(box, UUID())
        do {
            _ = try await journal.attempting("upload a.txt") {
                throw ProviderError.indeterminate(detail: "no answer")
            }
        } catch {}

        do {
            try await journal.resolveOutstanding(
                "upload b.txt", as: .succeeded, because: "wrong one")
            XCTFail("a settlement landed on an operation it did not name")
        } catch let error as JobJournal.JournalError {
            guard case .resolvingSomethingElse = error else {
                return XCTFail("wrong refusal: \(error)")
            }
        }
        let stillLoose = await journal.unresolvedOperation
        XCTAssertEqual(stillLoose, "upload a.txt")
    }

    // MARK: - Checking that what arrived is what was sent

    /// A job that asked for the content to be checked against a fingerprint must
    /// not be recorded as finished when no fingerprint could be compared.
    func testAJobAskingForStrongCheckingWillNotFinishOnWeakEvidence() async throws {
        let box = MemoryJournalStore.Box()
        let work = job()        // requests .strong
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))

        do {
            _ = try await engine().upload(
                InMemoryPayload("hello"), named: "hello.txt", to: nil, using: provider,
                job: work, journal: try newJournal(box, work.id),
                // No fingerprint supplied, so none can be compared.
                precondition: precondition(size: 5))
            XCTFail("a job asking for strong checking finished without it")
        } catch let failure as TransferFailure {
            guard case let .notCheckedWellEnough(asked, achieved) = failure else {
                return XCTFail("wrong failure: \(failure)")
            }
            XCTAssertEqual(asked, .strong)
            XCTAssertLessThan(achieved, .strong)
        }
    }

    /// The same rule on the recovery path, which previously did no checking at
    /// all — a resend walked straight through to finished.
    func testAResendIsCheckedJustAsCarefullyAsAFirstAttempt() async throws {
        let box = MemoryJournalStore.Box()
        let work = job()
        let provider = VanishingProvider(uploadActuallyLands: false)

        do {
            _ = try await engine().upload(
                InMemoryPayload("important"), named: "important.txt", to: nil, using: provider,
                job: work, journal: try newJournal(box, work.id),
                precondition: precondition(size: 9, checksum: fingerprint("important")))
        } catch {}

        let outcome = try? await engine().resumeAfterInterruption(
            job: work, journal: try await afterACrash(box, work.id),
            expected: .nameInFolder(name: "important.txt", folder: nil),
            // Claiming a length the resent file will not have.
            precondition: precondition(size: 9999, checksum: fingerprint("important")),
            using: provider, acceptingTheRiskOfASecondCopy: true,
            thenSending: {
                try await provider.upload(InMemoryPayload("important"), name: "important.txt",
                                          to: nil, maximumChunkBytes: 4096)
            })
        XCTAssertNotEqual(outcome?.finalState, .committed,
                          "a resend was recorded as finished without being checked")
    }

    /// On a service that gives every upload its own identity, "nothing is there"
    /// is an answer at a moment in time — not a promise the original request
    /// will not land a second later. Sending again is therefore a decision
    /// somebody has to make, not a default.
    func testSendingAgainIsNotAutomaticWhereItCouldLeaveTwoCopies() async throws {
        let box = MemoryJournalStore.Box()
        let work = job()
        let provider = VanishingProvider(uploadActuallyLands: false)
        let resend = CallFlag()

        do {
            _ = try await engine().upload(
                InMemoryPayload("important"), named: "important.txt", to: nil, using: provider,
                job: work, journal: try newJournal(box, work.id),
                precondition: precondition(size: 9, checksum: fingerprint("important")))
        } catch {}

        let outcome = try await engine().resumeAfterInterruption(
            job: work, journal: try await afterACrash(box, work.id),
            expected: .nameInFolder(name: "important.txt", folder: nil),
            precondition: precondition(size: 9, checksum: fingerprint("important")),
            using: provider,
            // Deliberately NOT accepting the risk.
            thenSending: { resend.record(); return try await provider.upload(
                InMemoryPayload("important"), name: "important.txt", to: nil,
                maximumChunkBytes: 4096) })

        XCTAssertFalse(resend.wasCalled, "the engine sent again without anybody accepting the risk")
        XCTAssertNotNil(outcome.setAsideBecause)
    }

    /// Size alone is not proof. The sequence that catches it: the intention is
    /// written down, the machine dies BEFORE the upload is sent, and an older
    /// file of the same name and length was already at the destination.
    func testAnOlderFileOfTheSameLengthIsNotMistakenForTheOneWeSent() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        // Somebody else's file, same name, same length, different content.
        _ = try await provider.upload(InMemoryPayload("aaaaaaaaa"), name: "important.txt",
                                      to: nil, maximumChunkBytes: 64)

        let decision = await TransferReconciliation.decide(
            expected: .nameInFolder(name: "important.txt", folder: nil),
            expectedSizeBytes: 9,
            expectedChecksum: fingerprint("important"),
            acceptableEvidence: .strong,
            asking: provider)

        XCTAssertTrue(decision.needsAPerson,
                      "an unrelated file of the same length was accepted as ours: \(decision)")
    }

    /// And without any fingerprint at all, a job asking for more than length
    /// must not settle for length.
    func testLengthAloneDoesNotSettleItForAJobThatAskedForMore() async throws {
        let provider = MockProvider(manifest: MockProvider.fullyCapableManifest(id: "mock"))
        _ = try await provider.upload(InMemoryPayload("aaaaaaaaa"), name: "important.txt",
                                      to: nil, maximumChunkBytes: 64)

        let strict = await TransferReconciliation.decide(
            expected: .nameInFolder(name: "important.txt", folder: nil),
            expectedSizeBytes: 9, acceptableEvidence: .strong, asking: provider)
        XCTAssertTrue(strict.needsAPerson, "got \(strict)")

        // A job that explicitly asked for the weakest standard may settle for it.
        let relaxed = await TransferReconciliation.decide(
            expected: .nameInFolder(name: "important.txt", folder: nil),
            expectedSizeBytes: 9, acceptableEvidence: .basic, asking: provider)
        if case .alreadyFinished = relaxed {} else {
            XCTFail("a job that asked only for a length check should accept one: \(relaxed)")
        }
    }
}

/// A copy of the record as it stood at one moment, taken from inside a
/// provider call.
private final class SeenFromInside: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [JournalEntry] = []
    func record(_ entries: [JournalEntry]) { lock.lock(); seen = entries; lock.unlock() }
    var entries: [JournalEntry] { lock.lock(); defer { lock.unlock() }; return seen }
}

/// A record store that can be told to start failing, so the awkward "the disk
/// said no" paths can be tested.
private final class BreakableJournalStore: JournalStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let box: MemoryJournalStore.Box
    private var failAfter: Int?
    private var written = 0

    init(box: MemoryJournalStore.Box) { self.box = box }

    func breakAfter(_ count: Int) { lock.lock(); failAfter = count; lock.unlock() }

    func append(_ entry: JournalEntry) throws {
        lock.lock(); defer { lock.unlock() }
        if let failAfter, written >= failAfter {
            struct DiskSaidNo: Error, CustomStringConvertible {
                let description = "the disk refused the write"
            }
            throw DiskSaidNo()
        }
        written += 1
        box.entries.append(entry)
    }

    func read() throws -> (entries: [JournalEntry], discardedTornRecord: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (box.entries, false)
    }

    func recover() throws -> (job: RecoveredJob?, problems: [String], discardedTornRecord: Bool) {
        let (entries, torn) = try read()
        guard !entries.isEmpty else { return (nil, ["empty journal"], torn) }
        let problems = JournalReplay.validate(entries)
        guard problems.isEmpty else { return (nil, problems, torn) }
        return (JournalReplay.replay(entries), [], torn)
    }
}

/// A note of whether something was called, safe to share with code running
/// somewhere else.
private final class CallFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var called = false
    func record() { lock.lock(); called = true; lock.unlock() }
    var wasCalled: Bool { lock.lock(); defer { lock.unlock() }; return called }
}

/// A destination that will not say what it holds — an upload-only service, which
/// §31 requires the design to accommodate.
private struct UnhelpfulProvider: StorageProvider {
    let manifest = ProviderManifest(
        id: "unhelpful", displayName: "Upload-only",
        supportedOperations: [.upload], apiProvenance: .reverseEngineered,
        supportState: .experimental)

    func describe(_ i: RemoteItemID) async throws -> RemoteItem? {
        throw ProviderError.indeterminate(
            detail: "this service never lets anything be read back")
    }
    func listContainer(_ c: RemoteItemID?, pageToken: String?) async throws -> ItemPage {
        throw ProviderError.unsupportedOperation(.containers)
    }
    func upload(_ s: any PayloadSource, name: String, to c: RemoteItemID?,
                maximumChunkBytes: Int) async throws -> RemoteItem {
        throw ProviderError.unsupportedOperation(.upload)
    }
    func download(_ i: RemoteItemID, range: ByteRange?) async throws -> PayloadStream {
        throw ProviderError.unsupportedOperation(.download)
    }
    func rename(_ i: RemoteItemID, to n: String) async throws -> RemoteItem {
        throw ProviderError.unsupportedOperation(.rename)
    }
    func delete(_ i: RemoteItemID) async throws { throw ProviderError.unsupportedOperation(.delete) }
    func createContainer(named n: String, in p: RemoteItemID?) async throws -> RemoteItem {
        throw ProviderError.unsupportedOperation(.containers)
    }
    func quota() async throws -> ProviderQuota { throw ProviderError.unsupportedOperation(.quota) }
}