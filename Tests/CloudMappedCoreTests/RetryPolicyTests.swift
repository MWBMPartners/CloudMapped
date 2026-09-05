// =============================================================================
// CloudMapped — RetryPolicyTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedCore

final class RetryPolicyTests: XCTestCase {

    private let policy = RetryPolicy()

    private func seconds(_ decision: RetryDecision) -> Double? {
        guard case let .waitThenTryAgain(after, _) = decision else { return nil }
        return Double(after.components.seconds) + Double(after.components.attoseconds) / 1e18
    }

    // MARK: - The rule that comes before every other rule

    /// An unknown outcome is not a failure to try again. It is a question to
    /// answer. Repeating it because the error looks retryable is exactly how a
    /// file gets uploaded twice.
    func testAnUnknownOutcomeIsNeverRetried() {
        let decision = policy.decide(
            after: .indeterminate(detail: "the request was sent and no answer came back"),
            attemptsSoFar: 1, randomFraction: 0.5)
        guard case .findOutWhatHappenedFirst = decision else {
            return XCTFail("an unknown outcome was scheduled for a retry: \(decision)")
        }
    }

    // MARK: - Failures that will never stop failing

    func testFailuresThatCannotImproveAreNotRetried() {
        let hopeless: [ProviderError] = [
            .authenticationRequired, .permissionDenied, .quotaExceeded,
            .itemTooLarge(limitInBytes: 100), .invalidName("con"), .conflict(nil),
            .unsupportedOperation(.rename), .notFound("gone"),
            .integrityFailure(detail: "bad checksum"),
        ]
        for failure in hopeless {
            let decision = policy.decide(after: failure, attemptsSoFar: 1, randomFraction: 0.5)
            guard case let .stopAndExplain(why) = decision else {
                return XCTFail("\(failure) was scheduled for a retry")
            }
            XCTAssertFalse(why.isEmpty, "\(failure) stopped without saying why")
        }
    }

    /// A person reading the explanation should learn what to DO, not just that
    /// something failed.
    func testTheExplanationSaysWhatIsActuallyWrong() {
        guard case let .stopAndExplain(why) = policy.decide(
            after: .quotaExceeded, attemptsSoFar: 1, randomFraction: 0) else {
            return XCTFail("expected a stop")
        }
        XCTAssertTrue(why.contains("out of space"), why)
    }

    // MARK: - Failures worth trying again

    func testABriefFaultIsTriedAgainAndTheWaitGrows() {
        var waits: [Double] = []
        for attempt in 1...4 {
            let decision = policy.decide(
                after: .transient(underlying: "connection dropped"),
                attemptsSoFar: attempt, randomFraction: 1.0)   // no shortening
            guard let wait = seconds(decision) else {
                return XCTFail("attempt \(attempt) was not retried")
            }
            waits.append(wait)
        }
        XCTAssertEqual(waits, waits.sorted(), "the waits did not grow: \(waits)")
        XCTAssertGreaterThan(waits.last!, waits.first!,
                             "every wait was the same, which keeps the pressure constant")
    }

    /// Trying for ever is not persistence. It is a way of never telling anybody
    /// there is a problem.
    func testTryingAgainStopsEventually() {
        let decision = policy.decide(
            after: .transient(underlying: "still broken"),
            attemptsSoFar: 99, randomFraction: 0.5)
        guard case let .stopAndExplain(why) = decision else {
            return XCTFail("it would have gone on for ever: \(decision)")
        }
        XCTAssertTrue(why.contains("kept failing"), why)
    }

    func testTheWaitNeverGrowsPastTheCeiling() {
        for attempt in 1...15 {
            let decision = policy.decide(
                after: .rateLimited(retryAfter: nil), attemptsSoFar: attempt, randomFraction: 1.0)
            if let wait = seconds(decision) {
                XCTAssertLessThanOrEqual(wait, 120.0, "attempt \(attempt) waited \(wait)s")
            }
        }
    }

    /// Doubling a wait enough times overflows. A crash inside the code that
    /// handles failures is the worst possible place for one.
    func testAnAbsurdNumberOfAttemptsDoesNotCrash() {
        let generous = RetryPolicy(
            whenGoingTooFast: RetryBudget(maximumAttempts: .max,
                                          firstWait: .seconds(1), longestWait: .seconds(60)),
            whenSomethingWentWrongBriefly: RetryBudget(maximumAttempts: .max,
                                                       firstWait: .seconds(1),
                                                       longestWait: .seconds(60)))
        for attempt in [30, 100, 10_000, Int.max - 1] {
            let decision = generous.decide(
                after: .transient(underlying: "x"), attemptsSoFar: attempt, randomFraction: 0.5)
            if let wait = seconds(decision) {
                XCTAssertLessThanOrEqual(wait, 60.0)
                XCTAssertGreaterThan(wait, 0)
            }
        }
    }

    // MARK: - Listening to the service

    /// When a service says how long to wait, waiting less is not clever. It is
    /// ignoring the one piece of information that would actually help.
    func testTheServicesOwnGuidanceIsUsedInsteadOfOurGuess() {
        let decision = policy.decide(
            after: .rateLimited(retryAfter: .seconds(45)),
            attemptsSoFar: 1, randomFraction: 0)
        XCTAssertEqual(seconds(decision), 45)
    }

    /// Guidance beyond the ceiling is capped rather than obeyed literally, so a
    /// service cannot park a transfer for a week by saying so.
    func testGuidanceLongerThanTheCeilingIsCapped() {
        let decision = policy.decide(
            after: .rateLimited(retryAfter: .seconds(9999)),
            attemptsSoFar: 1, randomFraction: 0)
        XCTAssertEqual(seconds(decision), 120)
    }

    // MARK: - Spreading the waiting out

    /// Without this, a service that drops every connection at once gets every
    /// client back simultaneously a moment later, and drops them all again.
    func testDifferentClientsDoNotAllComeBackAtTheSameInstant() {
        let earliest = seconds(policy.decide(
            after: .transient(underlying: "x"), attemptsSoFar: 3, randomFraction: 0.0))
        let latest = seconds(policy.decide(
            after: .transient(underlying: "x"), attemptsSoFar: 3, randomFraction: 1.0))
        XCTAssertNotNil(earliest)
        XCTAssertNotNil(latest)
        XCTAssertLessThan(earliest!, latest!, "every client would come back at the same moment")
        // Never instant, and never longer than the calculated wait.
        XCTAssertGreaterThan(earliest!, 0)
        XCTAssertEqual(earliest!, latest! / 2, accuracy: 0.001)
    }

    /// A nonsensical spread value must not produce a nonsensical wait.
    func testAnOutOfRangeSpreadIsClamped() {
        for fraction in [-5.0, 0.0, 1.0, 7.0] {
            let wait = seconds(policy.decide(
                after: .transient(underlying: "x"), attemptsSoFar: 2, randomFraction: fraction))
            XCTAssertNotNil(wait)
            XCTAssertGreaterThan(wait!, 0)
            XCTAssertLessThanOrEqual(wait!, 30.0)
        }
    }

    /// A budget of one attempt means exactly that.
    func testABudgetOfOneMeansDoNotTryAgain() {
        let once = RetryPolicy(
            whenGoingTooFast: .doNotRetry, whenSomethingWentWrongBriefly: .doNotRetry)
        let decision = once.decide(
            after: .transient(underlying: "x"), attemptsSoFar: 1, randomFraction: 0.5)
        XCTAssertFalse(decision.willTryAgain, "got \(decision)")
    }
}
