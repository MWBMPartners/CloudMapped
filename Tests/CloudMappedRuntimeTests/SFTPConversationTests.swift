// =============================================================================
// CloudMapped — SFTPConversationTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// Matching answers to questions is where a connection goes subtly wrong: not by
// failing, but by handing the right-looking answer to the wrong caller.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime

final class SFTPConversationTests: XCTestCase {

    /// Records what was sent, so a test can answer it the way a server would.
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [[UInt8]] = []
        func record(_ bytes: [UInt8]) { lock.lock(); messages.append(bytes); lock.unlock() }
        var all: [[UInt8]] { lock.lock(); defer { lock.unlock() }; return messages }
        /// The number inside a message, which is always the four bytes after the
        /// length and the kind.
        func numberIn(_ index: Int) -> UInt32? {
            let all = self.all
            guard index < all.count, all[index].count >= 9 else { return nil }
            let m = all[index]
            return (UInt32(m[5]) << 24) | (UInt32(m[6]) << 16) | (UInt32(m[7]) << 8) | UInt32(m[8])
        }

        /// Every read request that was sent, with the part of the file it asked
        /// for — so an answer can be matched to a question by its CONTENT rather
        /// than by the order things happened to be sent in.
        func readRequests() -> [(number: UInt32, offset: UInt64)] {
            all.compactMap { message in
                guard message.count > 5,
                      message[4] == SFTPMessageKind.read.rawValue else { return nil }
                var reader = SFTPReader(Array(message.dropFirst(5)))
                guard let number = reader.readUInt32(), reader.readBytes() != nil,
                      let offset = reader.readUInt64() else { return nil }
                return (number, offset)
            }
        }
    }

    private func conversation(_ sent: Sent) -> SFTPConversation {
        SFTPConversation(send: { bytes in sent.record(bytes) })
    }

    private func ok(_ number: UInt32) -> SFTPResponse {
        .status(requestID: number, code: .ok, message: "", language: "")
    }

    // MARK: - The ordinary case

    func testAnAnswerReachesTheCallerThatAskedTheQuestion() async throws {
        let sent = Sent()
        let talk = conversation(sent)

        async let answer = talk.ask { SFTPRequest.remove(id: $0, path: SFTPFilename("x")) }
        try await Task.sleep(nanoseconds: 30_000_000)
        let number = try XCTUnwrap(sent.numberIn(0))
        await talk.deliver(ok(number))

        let response = try await answer
        XCTAssertEqual(response.requestID, number)
    }

    /// Several questions at once is where the speed comes from — waiting for
    /// each answer before asking the next costs a full round trip per block.
    /// Each caller must get its own answer, not somebody else's.
    ///
    /// The answers are matched to the questions by what is INSIDE each message,
    /// not by the order they were sent in. Three tasks started together reach
    /// the conversation in whatever order the system feels like, so an earlier
    /// version of this test that assumed the send order matched the declaration
    /// order failed about one run in five — and would have looked exactly like a
    /// real correlation bug.
    func testSeveralQuestionsAtOnceEachGetTheirOwnAnswer() async throws {
        let sent = Sent()
        let talk = conversation(sent)

        // Each caller asks for a different part of the file, and expects the
        // answer belonging to that part.
        let expected: [UInt64: UInt8] = [0: 0xAA, 8: 0xBB, 16: 0xCC]

        async let first = talk.askForBytes { SFTPRequest.read(id: $0, handle: [1], offset: 0, length: 8) }
        async let second = talk.askForBytes { SFTPRequest.read(id: $0, handle: [1], offset: 8, length: 8) }
        async let third = talk.askForBytes { SFTPRequest.read(id: $0, handle: [1], offset: 16, length: 8) }
        try await Task.sleep(nanoseconds: 100_000_000)

        let questions = sent.readRequests()
        XCTAssertEqual(questions.count, 3, "not every question was sent")
        XCTAssertEqual(Set(questions.map(\.number)).count, 3,
                       "two questions were given the same number")

        // Answered in a deliberately jumbled order, which is exactly what a real
        // server does when several requests are outstanding.
        for question in questions.reversed() {
            let answer = try XCTUnwrap(expected[question.offset])
            await talk.deliver(.data(requestID: question.number, bytes: [answer]))
        }

        let (a, b, c) = try await (first, second, third)
        XCTAssertEqual(a, [0xAA], "the caller asking for byte 0 got somebody else's answer")
        XCTAssertEqual(b, [0xBB], "the caller asking for byte 8 got somebody else's answer")
        XCTAssertEqual(c, [0xCC], "the caller asking for byte 16 got somebody else's answer")
    }

    // MARK: - The three sharp edges

    /// A number still in use must never be handed out again. Reusing one matches
    /// the next answer to the wrong question — "here are the bytes you asked
    /// for" landing against a request for something else entirely.
    ///
    /// Two hundred questions never come close to the counter wrapping, so this
    /// only shows that fresh numbers are distinct. The wraparound itself is
    /// checked separately below — an earlier version had only this test, and
    /// removing the skip-what-is-in-use check would still have passed it.
    /// Cross-review R-010.
    func testANumberStillInUseIsNeverHandedOutAgain() async throws {
        let sent = Sent()
        let talk = conversation(sent)
        let howMany = 200

        var pending: [Task<[UInt8]?, Error>] = []
        for _ in 0..<howMany {
            pending.append(Task {
                try await talk.askForBytes {
                    SFTPRequest.read(id: $0, handle: [1], offset: 0, length: 1)
                }
            })
        }
        try await Task.sleep(nanoseconds: 200_000_000)

        let numbers = (0..<howMany).compactMap { sent.numberIn($0) }
        XCTAssertEqual(numbers.count, howMany, "not every question was sent")
        XCTAssertEqual(Set(numbers).count, howMany, "a number was handed out twice")

        for number in numbers { await talk.deliver(.data(requestID: number, bytes: [1])) }
        for task in pending { _ = try await task.value }
    }

    /// An answer arriving twice must not reach a caller twice. In Swift that
    /// does not merely confuse it — it stops the program.
    func testTheSameAnswerArrivingTwiceIsHarmless() async throws {
        let sent = Sent()
        let talk = conversation(sent)

        async let answer = talk.ask { SFTPRequest.remove(id: $0, path: SFTPFilename("x")) }
        try await Task.sleep(nanoseconds: 30_000_000)
        let number = try XCTUnwrap(sent.numberIn(0))

        await talk.deliver(ok(number))
        await talk.deliver(ok(number))      // a server repeating itself
        await talk.deliver(ok(number))
        _ = try await answer

        let outstanding = await talk.questionsOutstanding
        XCTAssertEqual(outstanding, 0)
    }

    /// An answer to a question nobody asked is ignored rather than treated as a
    /// reason to end a working connection.
    func testAnAnswerToAQuestionNobodyAskedIsIgnored() async throws {
        let talk = conversation(Sent())
        await talk.deliver(ok(999))
        await talk.deliver(.data(requestID: 12345, bytes: [1, 2, 3]))
        let ended = await talk.hasEnded
        XCTAssertFalse(ended, "a stray answer ended a working connection")
    }

    /// When the connection goes away, every caller still waiting must be told.
    /// Otherwise they wait for ever, and a transfer that simply stops is far
    /// harder to work out than one that fails.
    func testEverybodyWaitingIsToldWhenTheConnectionEnds() async throws {
        let sent = Sent()
        let talk = conversation(sent)

        async let first = talk.ask { SFTPRequest.remove(id: $0, path: SFTPFilename("a")) }
        async let second = talk.ask { SFTPRequest.remove(id: $0, path: SFTPFilename("b")) }
        try await Task.sleep(nanoseconds: 50_000_000)

        await talk.connectionEnded("the network went away")

        var told = 0
        do { _ = try await first } catch { told += 1 }
        do { _ = try await second } catch { told += 1 }
        XCTAssertEqual(told, 2, "somebody was left waiting for ever")
    }

    /// After the connection has ended, asking anything else fails at once rather
    /// than hanging.
    func testAskingAfterTheEndFailsImmediately() async throws {
        let talk = conversation(Sent())
        await talk.connectionEnded("gone")
        do {
            _ = try await talk.ask { SFTPRequest.remove(id: $0, path: SFTPFilename("x")) }
            XCTFail("a question was accepted after the connection ended")
        } catch {}
    }

    /// A message that cannot be read cannot be matched to a question either, so
    /// there is no single caller to tell. After one, there is no way to know the
    /// stream is still aligned — carrying on could match later answers to the
    /// wrong questions.
    func testAnUnreadableMessageEndsTheConversationRatherThanBeingSkipped() async throws {
        let sent = Sent()
        let talk = conversation(sent)
        async let answer = talk.ask { SFTPRequest.remove(id: $0, path: SFTPFilename("x")) }
        try await Task.sleep(nanoseconds: 30_000_000)

        await talk.somethingUnreadableArrived()

        do {
            _ = try await answer
            XCTFail("a caller was left waiting after the stream became unreadable")
        } catch {}
        let ended = await talk.hasEnded
        XCTAssertTrue(ended)
    }

    /// A question that could not even be sent must fail at once. Nothing will
    /// ever answer it.
    func testAQuestionThatCouldNotBeSentFailsRatherThanWaiting() async throws {
        struct TheNetworkRefused: Error {}
        let talk = SFTPConversation(send: { _ in throw TheNetworkRefused() })
        do {
            _ = try await talk.ask { SFTPRequest.remove(id: $0, path: SFTPFilename("x")) }
            XCTFail("a question that never left was waited on")
        } catch {}
    }

    // MARK: - Reading the answers

    /// "That is everything" is not a failure. Treating it as one turns every
    /// completed read into an error.
    func testTheEndOfAFileIsNotAFailure() async throws {
        let sent = Sent()
        let talk = conversation(sent)
        async let bytes = talk.askForBytes { SFTPRequest.read(id: $0, handle: [1], offset: 0, length: 8) }
        try await Task.sleep(nanoseconds: 30_000_000)
        let number = try XCTUnwrap(sent.numberIn(0))
        await talk.deliver(.status(requestID: number, code: .endOfFile, message: "", language: ""))

        let result = try await bytes
        XCTAssertNil(result, "the end of a file was reported as an error")
    }

    func testTheEndOfAListingIsNotAFailure() async throws {
        let sent = Sent()
        let talk = conversation(sent)
        async let names = talk.askForNames { SFTPRequest.readDirectory(id: $0, handle: [1]) }
        try await Task.sleep(nanoseconds: 30_000_000)
        let number = try XCTUnwrap(sent.numberIn(0))
        await talk.deliver(.status(requestID: number, code: .endOfFile, message: "", language: ""))
        let result = try await names
        XCTAssertNil(result)
    }

    /// A refusal must come back as the reason the server gave, not as a generic
    /// failure — §83 requires CloudMapped to explain itself.
    func testARefusalCarriesTheReasonTheServerGave() async throws {
        let sent = Sent()
        let talk = conversation(sent)
        async let handle = talk.askForAHandle {
            SFTPRequest.openFile(id: $0, path: SFTPFilename("x"), flags: .read)
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        let number = try XCTUnwrap(sent.numberIn(0))
        await talk.deliver(.status(requestID: number, code: .permissionDenied,
                                   message: "no read access", language: "en"))

        do {
            _ = try await handle
            XCTFail("a refusal was read as success")
        } catch let error as SFTPConversationError {
            guard case let .theServerSaid(code, message) = error else {
                return XCTFail("wrong error: \(error)")
            }
            XCTAssertEqual(code, .permissionDenied)
            XCTAssertEqual(message, "no read access")
        }
    }

    /// An answer of the wrong kind entirely — a handle where bytes were asked
    /// for — must be refused rather than half-understood.
    func testAnAnswerOfTheWrongKindIsRefused() async throws {
        let sent = Sent()
        let talk = conversation(sent)
        async let bytes = talk.askForBytes { SFTPRequest.read(id: $0, handle: [1], offset: 0, length: 8) }
        try await Task.sleep(nanoseconds: 30_000_000)
        let number = try XCTUnwrap(sent.numberIn(0))
        await talk.deliver(.handle(requestID: number, handle: [9, 9]))

        do {
            _ = try await bytes
            XCTFail("an answer of the wrong kind was accepted")
        } catch let error as SFTPConversationError {
            guard case .theServerAnsweredADifferentQuestion = error else {
                return XCTFail("wrong error: \(error)")
            }
        }
    }

    /// A bound on outstanding questions, so a server that has stopped answering
    /// cannot accumulate an unbounded pile of waiting callers — and so the
    /// counter cannot race round to a number still in use.
    func testThereIsALimitOnHowManyQuestionsWaitAtOnce() async throws {
        let talk = SFTPConversation(send: { _ in })
        var tasks: [Task<SFTPResponse, Error>] = []
        for _ in 0..<(SFTPConversation.mostQuestionsAtOnce + 20) {
            tasks.append(Task {
                try await talk.ask { SFTPRequest.remove(id: $0, path: SFTPFilename("x")) }
            })
        }
        try await Task.sleep(nanoseconds: 400_000_000)

        let outstanding = await talk.questionsOutstanding
        XCTAssertLessThanOrEqual(outstanding, SFTPConversation.mostQuestionsAtOnce)

        await talk.connectionEnded("finished with")
        for task in tasks { _ = try? await task.value }
    }

    // MARK: - R-010

    /// The counter wraps. A number still in use must be SKIPPED when it comes
    /// round again, or the next answer is matched to a question from a previous
    /// lap — and "here are the bytes you asked for" lands against a request for
    /// something else entirely.
    ///
    /// Checked by driving the counter all the way round, which two hundred
    /// questions never do.
    func testANumberThatComesRoundAgainWhileStillInUseIsSkipped() async throws {
        let sent = Sent()
        let talk = SFTPConversation(send: { bytes in sent.record(bytes) })

        // One question that is never answered, holding its number.
        let held = Task { try await talk.ask { SFTPRequest.remove(id: $0, path: SFTPFilename("held")) } }
        try await Task.sleep(nanoseconds: 50_000_000)
        let heldNumber = try XCTUnwrap(sent.numberIn(0))

        // Now drive the counter round past that number, answering as we go so
        // nothing else stays outstanding.
        var handedOut: Set<UInt32> = [heldNumber]
        var collided = false
        for _ in 0..<3000 {
            let before = sent.all.count
            let one = Task { try await talk.ask { SFTPRequest.remove(id: $0, path: SFTPFilename("x")) } }
            try await Task.sleep(nanoseconds: 300_000)
            guard sent.all.count > before, let number = sent.numberIn(sent.all.count - 1) else {
                one.cancel(); continue
            }
            if number == heldNumber { collided = true }
            handedOut.insert(number)
            await talk.deliver(.status(requestID: number, code: .ok, message: "", language: ""))
            _ = try? await one.value
        }

        XCTAssertFalse(collided, "a number still in use was handed out again")
        await talk.connectionEnded("finished")
        _ = try? await held.value
    }

    /// Cancelling a transfer must actually stop it. Without a cancellation
    /// handler the caller stays suspended for ever AND its number stays
    /// occupied — enough of those and every number is taken and nothing can be
    /// asked at all.
    func testCancellingAQuestionReleasesTheCallerAndItsNumber() async throws {
        let sent = Sent()
        let talk = conversation(sent)

        let waiting = Task {
            try await talk.askForBytes {
                SFTPRequest.read(id: $0, handle: [1], offset: 0, length: 8)
            }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        let outstandingBefore = await talk.questionsOutstanding
        XCTAssertEqual(outstandingBefore, 1)

        waiting.cancel()
        do {
            _ = try await waiting.value
            XCTFail("a cancelled question returned an answer nobody sent")
        } catch {
            // Correct: it stopped rather than hanging.
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        let outstandingAfter = await talk.questionsOutstanding
        XCTAssertEqual(outstandingAfter, 0, "a cancelled question kept its number for ever")
    }

    /// A caller already cancelled before it asks must not cause a request to
    /// reach the server. For a write or a delete that would change something
    /// nobody is waiting to hear about.
    func testAnAlreadyCancelledCallerSendsNothing() async throws {
        let sent = Sent()
        let talk = conversation(sent)

        let task = Task {
            try await Task.sleep(nanoseconds: 100_000_000)
            return try await talk.ask { SFTPRequest.remove(id: $0, path: SFTPFilename("x")) }
        }
        task.cancel()
        _ = try? await task.value
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertTrue(sent.all.isEmpty,
                      "a cancelled caller sent a delete to the server anyway")
    }
}
