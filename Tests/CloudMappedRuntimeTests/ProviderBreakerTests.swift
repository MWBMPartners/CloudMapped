// =============================================================================
// CloudMapped — ProviderBreakerTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedRuntime
import CloudMappedCore

final class ProviderBreakerTests: XCTestCase {

    private let service: ProviderIdentifier = "s3"

    /// A clock a test can move forward, so nothing has to actually wait.
    private final class Hands: @unchecked Sendable {
        private let lock = NSLock()
        private var now = Date(timeIntervalSince1970: 1_700_000_000)
        var reading: Date { lock.lock(); defer { lock.unlock() }; return now }
        func moveForward(_ seconds: TimeInterval) {
            lock.lock(); now = now.addingTimeInterval(seconds); lock.unlock()
        }
    }

    private func breaker(_ hands: Hands, failuresBeforeEasingOff: Int = 3) -> ProviderBreaker {
        ProviderBreaker(
            failuresBeforeEasingOff: failuresBeforeEasingOff,
            firstCoolingPeriod: .seconds(30), longestCoolingPeriod: .seconds(600),
            clock: { hands.reading })
    }

    // MARK: - Easing off

    func testAServiceIsLeftAloneAfterEnoughFailuresInARow() async {
        let hands = Hands()
        let breaker = self.breaker(hands)

        for _ in 0..<2 {
            await breaker.recordFailure(.transient(underlying: "connection dropped"), for: service)
            let verdict = await breaker.verdict(for: service)
            XCTAssertEqual(verdict, .goAhead, "eased off too early")
        }

        await breaker.recordFailure(.transient(underlying: "connection dropped"), for: service)
        let verdict = await breaker.verdict(for: service)
        XCTAssertFalse(verdict.mayProceed, "the service kept being hammered: \(verdict)")
    }

    /// A single success clears the count. A service that works most of the time
    /// is not unwell.
    func testOneSuccessClearsTheCount() async {
        let hands = Hands()
        let breaker = self.breaker(hands)
        await breaker.recordFailure(.transient(underlying: "x"), for: service)
        await breaker.recordFailure(.transient(underlying: "x"), for: service)
        await breaker.recordSuccess(for: service)

        let count = await breaker.failuresInARow(for: service)
        XCTAssertEqual(count, 0)
        await breaker.recordFailure(.transient(underlying: "x"), for: service)
        let verdict = await breaker.verdict(for: service)
        XCTAssertEqual(verdict, .goAhead)
    }

    // MARK: - What counts, and what does not

    /// A refused password or a rejected filename is about ONE request. Counting
    /// it would take a whole service away from every other job because one job
    /// had a bad name.
    func testProblemsWithOneRequestDoNotTakeTheWholeServiceAway() async {
        let hands = Hands()
        let breaker = self.breaker(hands, failuresBeforeEasingOff: 2)
        let aboutOneRequest: [ProviderError] = [
            .authenticationRequired, .permissionDenied, .quotaExceeded,
            .invalidName("con"), .conflict(nil), .notFound("gone"),
            .itemTooLarge(limitInBytes: 10), .integrityFailure(detail: "bad"),
        ]
        for failure in aboutOneRequest {
            await breaker.recordFailure(failure, for: service)
            await breaker.recordFailure(failure, for: service)
            await breaker.recordFailure(failure, for: service)
        }
        let verdict = await breaker.verdict(for: service)
        XCTAssertEqual(verdict, .goAhead,
                       "a whole service was taken away because of problems with single requests")
    }

    /// "We do not know what happened" is a question to answer, not evidence
    /// about anybody's health — and taking the service away here would do it at
    /// exactly the moment we most need to ask what it holds.
    func testAnUnknownOutcomeDoesNotTakeTheServiceAway() async {
        let hands = Hands()
        let breaker = self.breaker(hands, failuresBeforeEasingOff: 2)
        for _ in 0..<5 {
            await breaker.recordFailure(
                .indeterminate(detail: "the request was sent and no answer came back"),
                for: service)
        }
        let verdict = await breaker.verdict(for: service)
        XCTAssertEqual(verdict, .goAhead,
                       "recovery would have been unable to ask the service what it holds")
    }

    func testBeingToldToSlowDownCountsAsTheServiceStruggling() async {
        let hands = Hands()
        let breaker = self.breaker(hands, failuresBeforeEasingOff: 2)
        await breaker.recordFailure(.rateLimited(retryAfter: .seconds(5)), for: service)
        await breaker.recordFailure(.rateLimited(retryAfter: .seconds(5)), for: service)
        let verdict = await breaker.verdict(for: service)
        XCTAssertFalse(verdict.mayProceed, "got \(verdict)")
    }

    // MARK: - Coming back

    /// When the cooling-off ends, exactly ONE job goes through. Letting them all
    /// through at once is how a service that has just come back is knocked over
    /// again by the queue that built up while it was away.
    func testOnlyOneJobIsLetThroughToSeeIfTheServiceHasRecovered() async {
        let hands = Hands()
        let breaker = self.breaker(hands, failuresBeforeEasingOff: 1)
        await breaker.recordFailure(.transient(underlying: "down"), for: service)
        hands.moveForward(31)

        let first = await breaker.verdict(for: service)
        guard case .tryOneToSeeIfItIsBetter = first else {
            return XCTFail("no attempt was let through: \(first)")
        }

        let second = await breaker.verdict(for: service)
        XCTAssertFalse(second.mayProceed,
                       "the whole queue was let through at once: \(second)")
    }

    func testWhenTheTrialSucceedsEverythingResumes() async {
        let hands = Hands()
        let breaker = self.breaker(hands, failuresBeforeEasingOff: 1)
        await breaker.recordFailure(.transient(underlying: "down"), for: service)
        hands.moveForward(31)
        guard case let .tryOneToSeeIfItIsBetter(token) = await breaker.verdict(for: service) else {
            return XCTFail("no attempt was let through")
        }
        await breaker.recordSuccess(for: service, trial: token)

        let verdict = await breaker.verdict(for: service)
        XCTAssertEqual(verdict, .goAhead)
    }

    /// When the trial fails, the wait gets longer — but not without limit, or a
    /// user who fixes the problem would wait an absurd time before anything
    /// noticed.
    func testWhenTheTrialFailsTheWaitGrowsButIsCapped() async {
        let hands = Hands()
        let breaker = self.breaker(hands, failuresBeforeEasingOff: 1)
        await breaker.recordFailure(.transient(underlying: "down"), for: service)

        var previousWait: TimeInterval = 0
        for round in 0..<12 {
            guard let until = await breaker.easedOffUntil(service) else {
                return XCTFail("round \(round): the service was not being left alone")
            }
            let wait = until.timeIntervalSince(hands.reading)
            XCTAssertLessThanOrEqual(wait, 600.0, "round \(round) waited \(wait)s")
            if round > 0 && previousWait < 600 {
                XCTAssertGreaterThanOrEqual(wait, previousWait,
                                            "round \(round): the wait did not grow")
            }
            previousWait = wait

            hands.moveForward(wait + 1)
            let verdict = await breaker.verdict(for: service)
            guard case let .tryOneToSeeIfItIsBetter(token) = verdict else {
                return XCTFail("round \(round): no attempt was let through: \(verdict)")
            }
            await breaker.recordFailure(.transient(underlying: "still down"), for: service,
                                        trial: token)
        }
        XCTAssertEqual(previousWait, 600.0, "the wait never reached its ceiling")
    }

    /// One service being unwell must not stop work against a different one.
    func testOneServiceBeingUnwellDoesNotAffectAnother() async {
        let hands = Hands()
        let breaker = self.breaker(hands, failuresBeforeEasingOff: 1)
        await breaker.recordFailure(.transient(underlying: "down"), for: "s3")

        let s3 = await breaker.verdict(for: "s3")
        let sftp = await breaker.verdict(for: "sftp")
        XCTAssertFalse(s3.mayProceed)
        XCTAssertEqual(sftp, .goAhead)
    }

    /// A job turned away here has not failed. It is told when to come back.
    func testATurnedAwayJobIsToldWhenToComeBack() async {
        let hands = Hands()
        let breaker = self.breaker(hands, failuresBeforeEasingOff: 1)
        await breaker.recordFailure(.transient(underlying: "down"), for: service)

        guard case let .waitUntil(when, why) = await breaker.verdict(for: service) else {
            return XCTFail("expected a time to come back")
        }
        XCTAssertGreaterThan(when, hands.reading)
        XCTAssertFalse(why.isEmpty, "turned away without saying why")
    }

    // MARK: - R-009

    /// One badly-named file during a trial must not lock a service away for
    /// ever. Failures that say nothing about the service's health still END the
    /// trial — otherwise the slot is never given back and every future job is
    /// refused, even after the service has fully recovered.
    func testATrialThatFailsForAnUnrelatedReasonDoesNotLockTheServiceAway() async {
        for unrelated: ProviderError in [
            .permissionDenied, .notFound("gone"), .invalidName("con"),
            .indeterminate(detail: "no answer"),
        ] {
            let hands = Hands()
            let breaker = self.breaker(hands, failuresBeforeEasingOff: 1)
            await breaker.recordFailure(.transient(underlying: "down"), for: service)
            hands.moveForward(31)
            guard case let .tryOneToSeeIfItIsBetter(token) = await breaker.verdict(for: service) else {
                return XCTFail("no attempt was let through")
            }
            await breaker.recordFailure(unrelated, for: service, trial: token)

            // The service has recovered; the next job must get through.
            await breaker.recordSuccess(for: service)
            let verdict = await breaker.verdict(for: service)
            XCTAssertEqual(verdict, .goAhead,
                           "\(unrelated) during a trial locked the service away for ever")
        }
    }

    /// A failure from a job that is NOT the trial must not clear the trial's
    /// slot. Otherwise one job is still running while a second is let through as
    /// though it were the only one.
    func testAnUnrelatedJobsFailureDoesNotReleaseTheTrialSlot() async {
        let hands = Hands()
        let breaker = self.breaker(hands, failuresBeforeEasingOff: 1)
        await breaker.recordFailure(.transient(underlying: "down"), for: service)
        hands.moveForward(31)
        guard case .tryOneToSeeIfItIsBetter = await breaker.verdict(for: service) else {
            return XCTFail("no attempt was let through")
        }

        // An older job, admitted before the service was eased off, reports back.
        await breaker.recordFailure(.transient(underlying: "an older request"), for: service)

        hands.moveForward(1000)
        let verdict = await breaker.verdict(for: service)
        if case .tryOneToSeeIfItIsBetter = verdict {
            XCTFail("a second attempt was let through while the first was still out")
        }
    }

    /// A trial handed out and never used must be given back, or the service
    /// stays locked away for ever.
    func testAnUnusedTrialCanBeGivenBack() async {
        let hands = Hands()
        let breaker = self.breaker(hands, failuresBeforeEasingOff: 1)
        await breaker.recordFailure(.transient(underlying: "down"), for: service)
        hands.moveForward(31)
        guard case let .tryOneToSeeIfItIsBetter(token) = await breaker.verdict(for: service) else {
            return XCTFail("no attempt was let through")
        }

        await breaker.giveBackUnusedTrial(token, for: service)
        guard case .tryOneToSeeIfItIsBetter = await breaker.verdict(for: service) else {
            return XCTFail("the unused attempt was never given back")
        }
    }

    /// Being told to come back at a time that has already passed means "come
    /// back immediately", which is the opposite of what was meant.
    func testTheTimeToComeBackIsAlwaysInTheFuture() async {
        let hands = Hands()
        let breaker = self.breaker(hands, failuresBeforeEasingOff: 1)
        await breaker.recordFailure(.transient(underlying: "down"), for: service)
        hands.moveForward(31)
        _ = await breaker.verdict(for: service)      // the trial goes out
        hands.moveForward(5000)                      // a long time passes

        guard case let .waitUntil(when, _) = await breaker.verdict(for: service) else {
            return XCTFail("a second attempt was let through")
        }
        XCTAssertGreaterThan(when, hands.reading,
                             "told to come back at a moment that has already passed")
    }
}
