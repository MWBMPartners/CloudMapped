// =============================================================================
// CloudMapped — AppendOnlyJournalStoreTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// §65 rule 3 is the whole subject: a crash mid-write may damage the LAST record
// and nothing else, and that record must be discardable without invalidating
// any earlier one. These tests truncate real files at real byte offsets rather
// than simulating it.
// =============================================================================

import XCTest
@testable import CloudMappedRuntime
import CloudMappedCore

final class AppendOnlyJournalStoreTests: XCTestCase {

    private var directory: URL!
    private var store: AppendOnlyJournalStore!
    private let job = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = AppendOnlyJournalStore(url: directory.appendingPathComponent("journal.log"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func entry(_ n: Int, _ event: JournalEvent) -> JournalEntry {
        JournalEntry(sequence: n, job: job,
                     recordedAt: Date(timeIntervalSince1970: TimeInterval(1_000 + n)),
                     process: .backgroundService, executor: .native, attempt: 0, event: event)
    }

    private func writeHappyPath() throws {
        try store.append(entry(0, .transition(from: .queued, to: .validating, reason: "preflight")))
        try store.append(entry(1, .transition(from: .validating, to: .transferring, reason: "ok")))
        try store.append(entry(2, .intent(id: "op-1", operation: "putObject")))
        try store.append(entry(3, .outcome(id: "op-1", result: .succeeded, detail: nil)))
    }

    // MARK: - Round trip

    func testEveryFieldSurvivesARoundTrip() throws {
        try writeHappyPath()
        let (entries, torn) = try store.read()
        XCTAssertFalse(torn)
        XCTAssertEqual(entries.count, 4)
        XCTAssertEqual(entries.map(\.sequence), [0, 1, 2, 3])
        XCTAssertEqual(entries[0].job, job)
        XCTAssertEqual(entries[0].process, .backgroundService)
        XCTAssertEqual(entries[0].executor, .native)
        XCTAssertEqual(entries[2].event, .intent(id: "op-1", operation: "putObject"))
        XCTAssertEqual(entries[3].event, .outcome(id: "op-1", result: .succeeded, detail: nil))
    }

    /// The three-valued outcome must survive the wire format. If
    /// `.indeterminate` decoded as anything else, the ambiguity §66 depends on
    /// would be lost at the file boundary rather than in the logic.
    func testIndeterminateSurvivesTheWireFormat() throws {
        try store.append(entry(0, .transition(from: .queued, to: .validating, reason: "x")))
        try store.append(entry(1, .intent(id: "op-1", operation: "complete")))
        try store.append(entry(2, .outcome(id: "op-1", result: .indeterminate, detail: "timeout")))

        let (entries, _) = try store.read()
        guard case let .outcome(_, result, detail) = entries[2].event else {
            return XCTFail("wrong event decoded")
        }
        XCTAssertEqual(result, .indeterminate)
        XCTAssertEqual(detail, "timeout")

        let recovered = JournalReplay.replay(entries)!
        XCTAssertEqual(recovered.ambiguousOperation, "complete")
    }

    // MARK: - Crash consistency (§65 rule 3)

    /// The real test: truncate the file at every byte offset and confirm that
    /// what remains always reads back as a valid PREFIX. A crash can happen at
    /// any instant, so "works if you truncate somewhere reasonable" is not the
    /// property — this is.
    func testTruncationAtEveryOffsetYieldsAValidPrefix() throws {
        try writeHappyPath()
        let full = try Data(contentsOf: store.url)
        let complete = try store.read().entries

        var boundaries = 0
        for cut in 0...full.count {
            try full.prefix(cut).write(to: store.url)
            let (entries, torn) = try store.read()

            XCTAssertTrue(
                entries.count <= complete.count,
                "truncating to \(cut) bytes produced MORE records than the intact file")
            // Whatever survived must be an exact prefix of the intact journal.
            XCTAssertEqual(entries.map(\.sequence), complete.prefix(entries.count).map(\.sequence),
                           "truncating to \(cut) bytes did not yield a prefix")
            // `torn` means a PARTIAL record was found, not merely that the file
            // is shorter. Cutting exactly at a record boundary is a clean
            // truncation and must NOT report one — the first version of this
            // test asserted otherwise and was wrong at offsets 0, 225, 449, 660,
            // every one of them a boundary.
            if torn {
                XCTAssertLessThan(entries.count, complete.count,
                                  "reported a torn record at \(cut) bytes but lost nothing")
            }
            boundaries += torn ? 0 : 1
        }
        // Sanity: there should be exactly one clean boundary per record, plus
        // the empty file. If this collapses to 1 the parser is rejecting
        // everything and the prefix assertions above become vacuous.
        XCTAssertEqual(boundaries, complete.count + 1,
                       "expected one clean truncation point per record boundary")
    }

    /// A torn trailing record is reported, not silently absorbed — it is
    /// precisely the record that would have resolved an outstanding intent, so
    /// recovery must expect an ambiguity rather than a tidy journal.
    func testATornFinalOutcomeIsReportedAndLeavesAnAmbiguity() throws {
        try writeHappyPath()
        var data = try Data(contentsOf: store.url)
        data = data.prefix(data.count - 12)          // damage the final outcome
        try data.write(to: store.url)

        let (recovered, problems, torn) = try store.recover()
        XCTAssertTrue(torn)
        XCTAssertTrue(problems.isEmpty, "a truncated journal is still valid: \(problems)")
        XCTAssertEqual(recovered?.ambiguousOperation, "putObject")
        XCTAssertTrue(recovered!.requiresReconciliation)
    }

    /// A corrupt length prefix means everything after it is untrustworthy.
    /// Stopping is correct; SKIPPING would silently drop records that are
    /// intact and change the recovered state.
    func testACorruptLengthPrefixStopsRatherThanSkips() throws {
        try writeHappyPath()
        var data = try Data(contentsOf: store.url)
        // Corrupt the third record's length prefix.
        if let idx = data.firstRange(of: Data("\n".utf8))?.upperBound {
            data.replaceSubrange(idx..<data.index(idx, offsetBy: 2), with: Data("XX".utf8))
        }
        try data.write(to: store.url)

        let (entries, torn) = try store.read()
        XCTAssertTrue(torn)
        XCTAssertEqual(entries.count, 1, "reading should stop at the corruption, not skip past it")
    }

    /// §156, and a real availability concern: a corrupt prefix claiming a huge
    /// length must not make recovery try to allocate it.
    func testAnAbsurdLengthPrefixIsRefusedRatherThanAllocated() throws {
        try Data("999999999999 {}\n".utf8).write(to: store.url)
        let (entries, torn) = try store.read()
        XCTAssertTrue(entries.isEmpty)
        XCTAssertTrue(torn)
    }

    func testAMissingFileIsAnEmptyJournalNotAnError() throws {
        let (entries, torn) = try store.read()
        XCTAssertTrue(entries.isEmpty)
        XCTAssertFalse(torn)
    }

    // MARK: - Recovery

    func testRecoverRefusesAJournalThatFailsValidation() throws {
        // Starts at sequence 5, so earlier history is missing.
        try store.append(entry(5, .transition(from: .queued, to: .validating, reason: "x")))
        let (recovered, problems, _) = try store.recover()
        XCTAssertNil(recovered, "an invalid journal must not be replayed into a recovered state")
        XCTAssertTrue(problems.contains { $0.contains("does not begin at sequence 0") }, "\(problems)")
    }

    func testAppendIsGenuinelyAppendOnly() throws {
        try store.append(entry(0, .transition(from: .queued, to: .validating, reason: "x")))
        let afterFirst = try Data(contentsOf: store.url)
        try store.append(entry(1, .transition(from: .validating, to: .transferring, reason: "y")))
        let afterSecond = try Data(contentsOf: store.url)
        XCTAssertTrue(afterSecond.starts(with: afterFirst),
                      "appending rewrote earlier bytes; a crash could then damage a committed record")
    }

    // MARK: - R-005 regressions

    /// R-005 finding 9. A record that decodes as JSON but is not a valid event
    /// was COERCED: an unknown kind became a transition, an unknown state
    /// became `.queued`, an unknown process became `.backgroundService`. A
    /// corrupt record could then pass replay validation as legitimate history —
    /// corruption turned into invention, which is the destructive guess §156
    /// forbids.
    func testAMalformedRecordIsCorruptionNotAnInventedEvent() throws {
        let json = #"{"sequence":0,"job":"00000000-0000-0000-0000-0000000000AA","recordedAt":0,"process":"WRONG","attempt":0,"kind":"nonsense","from":"queued","to":"validating","reason":"r"}"#
        let payload = Data(json.utf8)
        var line = Data("\(payload.count) ".utf8); line.append(payload); line.append(0x0A)
        try line.write(to: store.url)

        let (entries, torn) = try store.read()
        XCTAssertTrue(entries.isEmpty, "a malformed record was accepted as an event")
        XCTAssertTrue(torn, "corruption must be reported")
    }

    func testAnUnknownEnumValueIsRejectedRatherThanDefaulted() throws {
        for (field, value) in [("process", "WRONG"), ("kind", "unknown")] {
            var json = #"{"sequence":0,"job":"00000000-0000-0000-0000-0000000000AA","recordedAt":0,"process":"sessionAgent","attempt":0,"kind":"transition","from":"queued","to":"validating","reason":"r"}"#
            json = json.replacingOccurrences(of: "\"\(field)\":\"sessionAgent\"", with: "\"\(field)\":\"\(value)\"")
            json = json.replacingOccurrences(of: "\"\(field)\":\"transition\"", with: "\"\(field)\":\"\(value)\"")
            let payload = Data(json.utf8)
            var line = Data("\(payload.count) ".utf8); line.append(payload); line.append(0x0A)
            try line.write(to: store.url)
            XCTAssertTrue(try store.read().entries.isEmpty, "\(field)=\(value) was defaulted rather than rejected")
        }
    }

    /// R-005 finding 8. A damaged suffix was discarded logically but left on
    /// disk, so a later append landed BEYOND the damage — written, fsynced, and
    /// never readable again.
    func testAppendingAfterATornRecordDoesNotStrandTheNewRecord() throws {
        try writeHappyPath()
        var data = try Data(contentsOf: store.url)
        data = data.prefix(data.count - 12)          // damage the last record
        try data.write(to: store.url)

        // Append a further record, as a recovering process would.
        try store.append(entry(4, .transition(from: .transferring, to: .finalising, reason: "resumed")))

        let (entries, _) = try store.read()
        XCTAssertEqual(entries.map(\.sequence).last, 4,
                       "the appended record must be readable, not stranded behind the damage")
    }

    /// R-005 finding 15: the round-trip test omitted several fields, so a
    /// serialisation bug in any of them would have gone unnoticed.
    func testEveryFieldIncludingTimestampAndAttemptSurvives() throws {
        let original = JournalEntry(
            sequence: 0, job: job, recordedAt: Date(timeIntervalSince1970: 1_234_567),
            process: .fileProviderExtension, executor: .rclone, attempt: 7,
            event: .transition(from: .queued, to: .validating, reason: "a reason"))
        try store.append(original)

        let read = try XCTUnwrap(try store.read().entries.first)
        XCTAssertEqual(read.sequence, original.sequence)
        XCTAssertEqual(read.job, original.job)
        XCTAssertEqual(read.recordedAt.timeIntervalSince1970, original.recordedAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(read.process, .fileProviderExtension)
        XCTAssertEqual(read.executor, .rclone)
        XCTAssertEqual(read.attempt, 7)
        XCTAssertEqual(read.event, original.event)
    }
}
