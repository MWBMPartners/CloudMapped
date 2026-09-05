// =============================================================================
// CloudMapped — RetryPolicy.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The rules for trying again after something goes wrong: whether to try at
//   all, how long to wait first, and when to stop and tell somebody.
//
// WHY IT IS NOT ONE RULE FOR EVERYTHING
//   "It failed, try again" is the obvious approach and it is wrong in three
//   separate ways.
//
//   It is wrong because some failures will never stop failing. Being refused
//   permission is not bad luck; trying again is just a slower way of being
//   refused, and doing it ten times wastes ten times as long before the person
//   is told what is actually wrong.
//
//   It is wrong because some failures are made WORSE by trying again. A service
//   that says "you are going too fast" and is answered with an immediate repeat
//   is being told the message was not received. Every client behaving that way
//   at once is how a busy service becomes an unavailable one.
//
//   And it is wrong because some failures leave us not knowing what happened.
//   Repeating those is how a file gets uploaded twice. Those must be checked
//   against the destination first — never repeated on the strength of a
//   classification alone.
//
// WHAT THIS FILE DOES NOT DO
//   It makes no decisions about time passing and it never sleeps. It is given
//   the facts and returns a decision; something else acts on it. That keeps it
//   testable without waiting, and keeps the reasoning in one readable place
//   rather than spread through a retry loop.
// =============================================================================

import Foundation

/// How many attempts, and how long to wait between them.
public struct RetryBudget: Sendable, Hashable {
    /// Including the first. One means "do not try again".
    public let maximumAttempts: Int
    /// How long to wait before the second attempt.
    public let firstWait: Duration
    /// A ceiling, so waits do not grow without limit.
    public let longestWait: Duration

    public init(maximumAttempts: Int, firstWait: Duration, longestWait: Duration) {
        self.maximumAttempts = Swift.max(1, maximumAttempts)
        self.firstWait = firstWait
        self.longestWait = longestWait
    }

    /// Nothing to be gained by trying again.
    public static let doNotRetry = RetryBudget(
        maximumAttempts: 1, firstWait: .zero, longestWait: .zero)
}

/// What to do after a failure.
public enum RetryDecision: Sendable, Hashable, CustomStringConvertible {
    /// Wait this long, then try again. `attempt` is the number the next try will be.
    case waitThenTryAgain(after: Duration, attempt: Int)
    /// Do not try again. A person has to do something, or nothing can be done.
    case stopAndExplain(String)
    /// The outcome is unknown. Ask the destination what it holds before
    /// deciding anything at all.
    case findOutWhatHappenedFirst(String)

    public var description: String {
        switch self {
        case let .waitThenTryAgain(after, attempt):
            "wait \(after) then make attempt \(attempt)"
        case let .stopAndExplain(why): "stop: \(why)"
        case let .findOutWhatHappenedFirst(why): "find out what happened first: \(why)"
        }
    }

    public var willTryAgain: Bool {
        if case .waitThenTryAgain = self { return true }
        return false
    }
}

/// Decides whether and when to try again (§39).
public struct RetryPolicy: Sendable {

    /// For a service saying "you are going too fast". Generous, because this
    /// one really does pass — the service is telling us so.
    public let whenGoingTooFast: RetryBudget
    /// For a fault that looks temporary: a dropped connection, a timeout, a
    /// server having a bad minute.
    public let whenSomethingWentWrongBriefly: RetryBudget
    /// Beyond this, a service asking us to wait is really telling us it cannot
    /// serve us. Waiting is no longer the right answer; saying so is.
    public let longestWorthWaiting: Duration

    public init(
        whenGoingTooFast: RetryBudget = RetryBudget(
            maximumAttempts: 8, firstWait: .seconds(1), longestWait: .seconds(120)),
        whenSomethingWentWrongBriefly: RetryBudget = RetryBudget(
            maximumAttempts: 5, firstWait: .milliseconds(500), longestWait: .seconds(30)),
        longestWorthWaiting: Duration = .seconds(24 * 60 * 60)
    ) {
        self.whenGoingTooFast = whenGoingTooFast
        self.whenSomethingWentWrongBriefly = whenSomethingWentWrongBriefly
        self.longestWorthWaiting = longestWorthWaiting
    }

    /// Decides what to do after one failure.
    ///
    /// - Parameters:
    ///   - attemptsSoFar: how many attempts have already been made, including
    ///     the one that just failed. One means this was the first try.
    ///   - randomFraction: a number from 0 to 1, used to spread the waiting out.
    ///     Supplied rather than generated here so a test gets the same answer
    ///     every time — and so the spreading is visibly a decision rather than a
    ///     hidden accident.
    public func decide(
        after failure: ProviderError,
        attemptsSoFar: Int,
        randomFraction: Double
    ) -> RetryDecision {
        // FIRST, AND BEFORE ANY CLASSIFICATION: an unknown outcome is not a
        // failure to retry. It is a question to answer. §66 forbids repeating it
        // on the strength of what kind of error it looks like, because the
        // operation may well have taken effect.
        if failure.requiresReconciliation {
            return .findOutWhatHappenedFirst(
                "the outcome is unknown, so the destination must be asked what it holds "
                + "before anything is sent again")
        }

        guard failure.isRetryable else {
            return .stopAndExplain(Self.whyThereIsNoPointTryingAgain(failure))
        }

        let budget: RetryBudget
        let guidance: Duration?
        switch failure {
        case let .rateLimited(retryAfter):
            budget = whenGoingTooFast
            guidance = retryAfter
        default:
            budget = whenSomethingWentWrongBriefly
            guidance = nil
        }

        let attemptsAlready = Swift.max(1, attemptsSoFar)
        guard attemptsAlready < budget.maximumAttempts else {
            return .stopAndExplain(
                "tried \(attemptsAlready) times and it kept failing (\(failure)). Trying for "
                + "ever is not persistence, it is a way of never telling anybody there is a "
                + "problem.")
        }

        // THE SERVICE'S OWN GUIDANCE WINS, AND IS NOT SHORTENED.
        //
        // An earlier version capped it at our own ceiling, so a service asking
        // for 9,999 seconds was asked again after 120 — which is not a
        // compromise, it is ignoring the instruction and then wondering why the
        // refusals continue. Worse, the repeated refusals used up the attempt
        // budget, so the transfer gave up before the service had even said it
        // was ready. Cross-review R-009.
        //
        // Waiting is durable now, so a long wait costs nothing: it is written
        // down with the job and survives the app closing.
        let wait: Duration
        if let guidance {
            guard guidance <= longestWorthWaiting else {
                // A service asking for more than a day is not asking us to wait.
                // It is telling us it cannot serve us, and somebody should be
                // told that rather than left wondering why nothing happens.
                return .stopAndExplain(
                    "the service asked to be left alone for \(guidance), which is longer than "
                    + "waiting is sensible. That is not a busy moment; it is the service saying "
                    + "it cannot help at present.")
            }
            wait = guidance
        } else {
            wait = Self.spreadOut(
                Self.growing(budget.firstWait, attemptsAlready: attemptsAlready,
                             ceiling: budget.longestWait),
                by: randomFraction)
        }
        return .waitThenTryAgain(after: wait, attempt: attemptsAlready + 1)
    }

    /// Each wait is twice the last, up to the ceiling.
    ///
    /// Doubling matters: a service that is struggling needs the pressure to drop
    /// quickly, and a fixed interval keeps the pressure constant no matter how
    /// long the trouble lasts.
    static func growing(_ first: Duration, attemptsAlready: Int, ceiling: Duration) -> Duration {
        let doublings = Swift.max(0, attemptsAlready - 1)
        // Capped before multiplying, because doubling a duration thirty times
        // overflows — and a crash inside the code that handles failures is the
        // worst place for one.
        guard doublings < 20 else { return ceiling }
        let grown = first * (1 << doublings)
        return Swift.min(grown, ceiling)
    }

    /// Spreads the waiting out so that many clients that failed together do not
    /// all come back at the same instant.
    ///
    /// Without this, a service that drops every connection for one second gets
    /// every client back simultaneously a moment later, which drops them all
    /// again. The spread here keeps between half and all of the calculated wait,
    /// so it never waits LONGER than the ceiling and never returns immediately.
    static func spreadOut(_ wait: Duration, by fraction: Double) -> Duration {
        let safeFraction = Swift.min(1, Swift.max(0, fraction))
        let keep = 0.5 + (safeFraction * 0.5)
        let attoseconds = wait.components.attoseconds
        let seconds = Double(wait.components.seconds) + Double(attoseconds) / 1e18
        return .seconds(seconds * keep)
    }

    private static func whyThereIsNoPointTryingAgain(_ failure: ProviderError) -> String {
        switch failure {
        case .authenticationRequired:
            "the sign-in is not accepted. Trying again with the same details will be refused "
            + "again; somebody has to sign in."
        case .permissionDenied:
            "permission was refused. That is a decision at the far end, not bad luck."
        case .quotaExceeded:
            "the account is out of space. Trying again cannot make room."
        case let .itemTooLarge(limit):
            "the file is larger than the service accepts"
            + (limit.map { " (\($0) bytes)" } ?? "") + ". It will still be too large next time."
        case let .invalidName(name):
            "the service will not accept the name \"\(name)\". Only a different name will do."
        case .conflict:
            "something is already there. Overwriting it is a decision, not a retry."
        case let .unsupportedOperation(operation):
            "this service does not do \(operation.rawValue) at all."
        case let .notFound(item):
            "there is nothing at \(item)."
        case .invalidPageToken:
            "the position in the listing was not accepted, so the listing has to start again "
            + "rather than continue."
        case let .integrityFailure(detail):
            "what arrived is not what was sent (\(detail)). Sending it again on its own is a "
            + "guess; this needs looking at."
        case .indeterminate, .rateLimited, .transient:
            // Handled above; here for completeness so a new case cannot slip
            // through with no explanation.
            "\(failure)"
        }
    }
}
