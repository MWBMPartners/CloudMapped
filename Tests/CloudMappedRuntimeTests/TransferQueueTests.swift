// =============================================================================
// CloudMapped — TransferQueueTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime
import CloudMappedCore

final class TransferQueueTests: XCTestCase {

    private var folder: URL!
    private var store: SQLiteStore!
    private var register: TransferRegister!
    private let accountA = UUID()
    private let accountB = UUID()

    /// A clock a test can move forward, so nothing has to actually wait.
    private final class Hands: @unchecked Sendable {
        private let lock = NSLock()
        private var now = Date(timeIntervalSince1970: 1_700_000_000)
        var reading: Date { lock.lock(); defer { lock.unlock() }; return now }
        func moveForward(_ seconds: TimeInterval) {
            lock.lock(); now = now.addingTimeInterval(seconds); lock.unlock()
        }
    }
    private var hands: Hands!

    override func setUp() async throws {
        hands = Hands()
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cm-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try SQLiteStore(url: folder.appendingPathComponent("store.sqlite"))
        try CloudMappedSchema.bringUpToDate(store)
        let items = RemoteItemStore(store: store)
        try await items.rememberConnection(id: accountA, provider: "s3", label: "A")
        try await items.rememberConnection(id: accountB, provider: "s3", label: "B")
        register = TransferRegister(store: store)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func queue(_ policy: QueuePolicy = QueuePolicy()) -> TransferQueue {
        let hands = self.hands!
        return TransferQueue(
            register: register,
            leases: JobLeases(store: store, ownerKind: .backgroundService, clock: { hands.reading }),
            breaker: ProviderBreaker(clock: { hands.reading }),
            policy: policy, clock: { hands.reading })
    }

    @discardableResult
    private func queueJob(
        _ account: UUID, priority: TransferPriority = .normal,
        createdAt offset: TimeInterval = 0
    ) async throws -> UUID {
        let id = UUID()
        try await register.record(
            job: id, connection: account, state: .queued, journalPath: "/tmp/\(id)",
            at: hands.reading.addingTimeInterval(offset), priority: priority)
        return id
    }

    private let sameServiceEverywhere: @Sendable (UUID) -> ProviderIdentifier = { _ in "s3" }

    private func take(_ queue: TransferQueue) async throws -> AssignedJob? {
        try? await queue.next(providerOf: sameServiceEverywhere).get()
    }

    // MARK: - Urgency

    /// A save the user is waiting for must not queue behind a housekeeping
    /// sweep merely because the sweep was created first.
    func testSomethingUrgentJumpsAheadOfHousekeepingCreatedEarlier() async throws {
        let sweep = try await queueJob(accountA, priority: .maintenance, createdAt: -3600)
        let save = try await queueJob(accountA, priority: .interactive)

        let first = try await take(queue())
        XCTAssertEqual(first?.transfer.job, save, "the housekeeping sweep went first")
        _ = sweep
    }

    /// Within one level of urgency, the oldest goes first, so nothing is starved
    /// by newer arrivals.
    func testWithinOneLevelOfUrgencyTheOldestGoesFirst() async throws {
        let older = try await queueJob(accountA, createdAt: -600)
        _ = try await queueJob(accountA, createdAt: -60)

        let first = try await take(queue())
        XCTAssertEqual(first?.transfer.job, older)
    }

    // MARK: - Fairness

    /// Ten thousand files in one account must not starve three urgent files in
    /// another.
    func testOneBusyAccountDoesNotTakeEverySlot() async throws {
        for n in 0..<10 { _ = try await queueJob(accountA, createdAt: TimeInterval(-1000 + n)) }
        _ = try await queueJob(accountB)

        let queue = self.queue(QueuePolicy(mostAtOnce: 4, mostAtOncePerAccount: 2))
        var handedOut: [UUID] = []
        for _ in 0..<3 {
            guard let job = try await take(queue) else { break }
            handedOut.append(job.transfer.connection)
        }

        XCTAssertTrue(handedOut.contains(accountB),
                      "the busy account took every slot and the other one waited")
        XCTAssertEqual(handedOut.filter { $0 == accountA }.count, 2,
                       "one account exceeded its own ceiling")
    }

    // MARK: - Restraint

    func testNothingRunsBeyondTheOverallCeiling() async throws {
        for _ in 0..<6 { _ = try await queueJob(accountA) }
        for _ in 0..<6 { _ = try await queueJob(accountB) }

        let queue = self.queue(QueuePolicy(mostAtOnce: 3, mostAtOncePerAccount: 3))
        var count = 0
        while try await take(queue) != nil { count += 1; if count > 10 { break } }
        XCTAssertEqual(count, 3, "the ceiling was ignored")

        let running = await queue.runningCount
        XCTAssertEqual(running, 3)
    }

    func testFinishingAJobFreesItsSlot() async throws {
        for _ in 0..<4 { _ = try await queueJob(accountA) }
        let queue = self.queue(QueuePolicy(mostAtOnce: 1, mostAtOncePerAccount: 1))

        let taken = try await take(queue)
        let first = try XCTUnwrap(taken)
        let second = try await take(queue)
        XCTAssertNil(second, "two ran at once despite a ceiling of one")

        try await queue.finished(first, state: .committed)
        let third = try await take(queue)
        XCTAssertNotNil(third, "the slot was never freed")
    }

    // MARK: - Waiting

    /// A job told to wait must actually wait — and must still be waiting after
    /// the app closes, or it comes straight back and hammers a service that had
    /// just asked to be left alone.
    func testAJobToldToWaitStaysWaitingEvenAfterTheAppCloses() async throws {
        _ = try await queueJob(accountA)
        let queue = self.queue()
        let taken = try await take(queue)
        let job = try XCTUnwrap(taken)
        try await queue.tryAgainLater(job, after: .seconds(300), because: "the service was busy")

        // A completely fresh queue, as if the app had restarted.
        let afterRestart = self.queue()
        let tooSoon = try await take(afterRestart)
        XCTAssertNil(tooSoon, "a job that was told to wait came straight back")

        hands.moveForward(301)
        let laterStill = self.queue()
        let nowReady = try await take(laterStill)
        XCTAssertNotNil(nowReady, "the job never became runnable again")
    }

    func testAnEmptyQueueSaysSoRatherThanHangingAround() async throws {
        let result = await (try? queue().next(providerOf: sameServiceEverywhere))
        guard case .failure(.theQueueIsEmpty) = result else {
            return XCTFail("got \(String(describing: result))")
        }
    }

    /// When everything is waiting, the queue says when something becomes
    /// runnable — so a caller can sleep until then rather than asking in a loop.
    func testWhenEverythingIsWaitingItSaysWhenToComeBack() async throws {
        _ = try await queueJob(accountA)
        let queue = self.queue()
        let taken = try await take(queue)
        let job = try XCTUnwrap(taken)
        try await queue.tryAgainLater(job, after: .seconds(120), because: "busy")

        let afterRestart = self.queue()
        let result = await (try? afterRestart.next(providerOf: sameServiceEverywhere))
        guard case let .failure(.everythingLeftIsWaiting(until)) = result else {
            return XCTFail("got \(String(describing: result))")
        }
        XCTAssertNotNil(until)
        XCTAssertGreaterThan(until!, hands.reading)
    }

    // MARK: - What it refuses to hand out

    /// A job waiting for a person is not work to be picked up.
    func testAJobWaitingForAPersonIsNotHandedOut() async throws {
        let id = try await queueJob(accountA)
        try await register.setAside(id, because: "somebody needs to look at this",
                                    at: hands.reading)
        let handedOut = try await take(queue())
        XCTAssertNil(handedOut)
    }

    /// A job somebody else already holds must not be handed out again.
    func testAJobSomebodyElseHoldsIsNotHandedOut() async throws {
        let id = try await queueJob(accountA)
        let hands = self.hands!
        let other = JobLeases(store: store, ownerKind: .sessionAgent, clock: { hands.reading })
        _ = try await other.claim(id, for: 3600)

        let handedOut = try await take(queue())
        XCTAssertNil(handedOut, "a job somebody else was doing was handed out")
    }

    /// A service being left alone to recover must not be given more work — and
    /// the wait must be written down so it survives a restart.
    func testAServiceBeingLeftAloneIsNotGivenMoreWork() async throws {
        _ = try await queueJob(accountA)
        let hands = self.hands!
        let breaker = ProviderBreaker(failuresBeforeEasingOff: 1, clock: { hands.reading })
        await breaker.recordFailure(.transient(underlying: "down"), for: "s3")

        let queue = TransferQueue(
            register: register,
            leases: JobLeases(store: store, ownerKind: .backgroundService, clock: { hands.reading }),
            breaker: breaker, policy: QueuePolicy(), clock: { hands.reading })

        let result = await (try? queue.next(providerOf: sameServiceEverywhere))
        guard case .failure(.everythingLeftIsWaiting) = result else {
            return XCTFail("work was sent to a service that is recovering: \(String(describing: result))")
        }
        // Written down, so a restart does not undo it.
        let waiting = try await register.runnable(at: hands.reading)
        XCTAssertTrue(waiting.isEmpty, "the wait was not recorded and would be lost on a restart")
    }

    /// A job that has finished is not handed out again.
    func testFinishedJobsAreNotHandedOutAgain() async throws {
        let id = try await queueJob(accountA)
        try await register.setState(.committed, for: id, at: hands.reading)
        let handedOut = try await take(queue())
        XCTAssertNil(handedOut)
    }
}
