// =============================================================================
// CloudMapped — ProviderBreaker.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   A way of noticing that a whole service is having a bad time, and easing off
//   until it recovers.
//
//   The rules for trying again work one job at a time: this one failed, wait a
//   bit, try it again. That is right for one job and wrong for two hundred. If a
//   service is down, two hundred jobs each patiently backing off still means two
//   hundred streams of requests arriving at something that cannot answer them —
//   which keeps it down, and burns the user's battery and data allowance doing
//   it.
//
//   So failures are counted per service. Enough of them in a row and the whole
//   service is left alone for a while. When the cooling-off period ends, exactly
//   ONE job is allowed through to see whether things have improved. If it
//   works, everything resumes. If it does not, the cooling-off period starts
//   again and gets longer.
//
// WHAT COUNTS AS THE SERVICE BEING UNWELL
//   Only things that suggest the service itself is struggling: a dropped
//   connection, a timeout, a server error, being told to slow down.
//
//   NOT a refused password, NOT a full account, NOT a name the service will not
//   accept. Those are about one request, and they will be exactly as true in ten
//   minutes. Counting them would take a service away from every other job
//   because one job had a bad filename.
//
//   And emphatically NOT an unknown outcome. "We do not know what happened" is a
//   question to answer, not evidence about anybody's health, and treating it as
//   a failure would take the service away at precisely the moment we most need
//   to ask it what it holds.
//
// EASING OFF IS NOT FAILING
//   A job turned away here has not failed. It is told when to come back. Nothing
//   is abandoned and nothing is recorded as unsuccessful — the work is simply
//   not attempted yet.
// =============================================================================

import Foundation
import CloudMappedCore

/// Whether to go ahead with work against a service.
public enum BreakerVerdict: Sendable, Hashable, CustomStringConvertible {
    /// Carry on as normal.
    case goAhead
    /// The service is being left alone. Come back after this moment.
    case waitUntil(Date, becauseOf: String)
    /// The cooling-off period has ended and this is the ONE attempt allowed
    /// through to see whether things have improved.
    ///
    /// The token has to come back with the result. Without it the breaker cannot
    /// tell this attempt's outcome from any other job's, and an unrelated
    /// failure would clear this attempt's slot — leaving one job still running
    /// while a second is let through as though it were the only one.
    /// Cross-review R-009.
    case tryOneToSeeIfItIsBetter(token: UUID)

    public var description: String {
        switch self {
        case .goAhead: "go ahead"
        case let .waitUntil(when, why): "wait until \(when) — \(why)"
        case .tryOneToSeeIfItIsBetter: "one attempt, to see whether the service has recovered"
        }
    }

    public var mayProceed: Bool {
        switch self {
        case .goAhead, .tryOneToSeeIfItIsBetter: true
        case .waitUntil: false
        }
    }
}

/// Notices when a whole service is unwell and eases off.
public actor ProviderBreaker {

    /// How many failures in a row before a service is left alone.
    public let failuresBeforeEasingOff: Int
    /// How long to leave it alone the first time.
    public let firstCoolingPeriod: Duration
    /// A ceiling, so a service that stays down is still checked occasionally
    /// rather than being abandoned.
    public let longestCoolingPeriod: Duration
    private let clock: @Sendable () -> Date

    private struct Health {
        var failuresInARow = 0
        var easedOffUntil: Date?
        /// How many times in a row the cooling-off has been extended. Resets on
        /// any success.
        var timesExtended = 0
        /// Which attempt is out checking whether the service has recovered, if
        /// any. An identity rather than a flag, so a result can be matched to
        /// the attempt that produced it.
        var trialOut: UUID?
    }

    private var health: [ProviderIdentifier: Health] = [:]

    public init(
        failuresBeforeEasingOff: Int = 5,
        firstCoolingPeriod: Duration = .seconds(30),
        longestCoolingPeriod: Duration = .seconds(600),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.failuresBeforeEasingOff = Swift.max(1, failuresBeforeEasingOff)
        self.firstCoolingPeriod = firstCoolingPeriod
        self.longestCoolingPeriod = longestCoolingPeriod
        self.clock = clock
    }

    /// Whether to attempt work against this service now.
    public func verdict(for provider: ProviderIdentifier) -> BreakerVerdict {
        guard var state = health[provider], let until = state.easedOffUntil else { return .goAhead }
        let now = clock()
        guard now >= until else {
            return .waitUntil(
                until,
                becauseOf: "\(provider) failed \(state.failuresInARow) times in a row, so it is "
                    + "being left alone for a moment rather than being asked again immediately")
        }
        // The cooling-off period has ended. Exactly ONE attempt goes through.
        // Letting them all through at once is how a service that has just come
        // back is knocked over again by the queue that built up while it was
        // away.
        guard state.trialOut == nil else {
            return .waitUntil(
                // Pushed forward from NOW, not from a moment that has already
                // passed. Returning a time in the past told a caller to come
                // back immediately, which is the opposite of what was meant.
                clock().addingTimeInterval(5),
                becauseOf: "one job is already checking whether \(provider) has recovered")
        }
        let token = UUID()
        state.trialOut = token
        health[provider] = state
        return .tryOneToSeeIfItIsBetter(token: token)
    }

    /// Records that work against this service went fine.
    public func recordSuccess(for provider: ProviderIdentifier, trial: UUID? = nil) {
        guard var state = health[provider] else { return }
        // A success from a job that is NOT the trial attempt is good news but it
        // does not end the trial — the trial is still out, and clearing
        // everything would let a second job through beside it.
        if let out = state.trialOut, let trial, out != trial {
            state.failuresInARow = 0
            health[provider] = state
            return
        }
        health[provider] = nil
    }

    /// Records a failure, and works out whether the service should be left alone.
    ///
    /// Returns the verdict that now applies, so a caller does not have to ask
    /// again straight away.
    @discardableResult
    public func recordFailure(
        _ failure: ProviderError, for provider: ProviderIdentifier, trial: UUID? = nil
    ) -> BreakerVerdict {
        var state = health[provider] ?? Health()

        // WHATEVER THE FAILURE WAS, A TRIAL THAT REPORTS BACK IS NO LONGER OUT.
        //
        // This has to come before every other decision. An earlier version
        // returned early for failures that say nothing about the service's
        // health — a refused password, an unknown outcome — and those early
        // returns never cleared the trial. So one badly-named file during a
        // trial locked the service away permanently, for everybody, even after
        // it had fully recovered. Cross-review R-009.
        let wasTrial = trial != nil && state.trialOut == trial
        if wasTrial { state.trialOut = nil }

        // An unknown outcome says nothing about the service's health, and taking
        // the service away here would be taking it away exactly when we most
        // need to ask it what it holds.
        if failure.requiresReconciliation {
            health[provider] = state
            return currentVerdict(for: provider)
        }
        // A refused password or a rejected filename is about one request. It
        // will be just as true in ten minutes, and counting it would take a
        // whole service away from every other job because of one bad name.
        guard Self.suggestsTheServiceIsStruggling(failure) else {
            health[provider] = state
            return currentVerdict(for: provider)
        }

        state.failuresInARow += 1

        if wasTrial {
            // The trial failed, so it is still unwell. Wait longer this time.
            state.timesExtended += 1
            state.easedOffUntil = clock().addingTimeInterval(
                Self.secondsIn(coolingPeriod(after: state.timesExtended)))
        } else if state.failuresInARow >= failuresBeforeEasingOff {
            state.easedOffUntil = clock().addingTimeInterval(
                Self.secondsIn(coolingPeriod(after: state.timesExtended)))
        }
        health[provider] = state
        return currentVerdict(for: provider)
    }

    /// Gives back a trial that was never used — because the job was cancelled,
    /// or the caller decided not to go ahead after all.
    ///
    /// Without this a trial handed out and never reported on would keep the
    /// service locked away for ever.
    public func giveBackUnusedTrial(_ token: UUID, for provider: ProviderIdentifier) {
        guard var state = health[provider], state.trialOut == token else { return }
        state.trialOut = nil
        health[provider] = state
    }

    /// How long a service has been left alone for, for reporting.
    public func easedOffUntil(_ provider: ProviderIdentifier) -> Date? {
        health[provider]?.easedOffUntil
    }

    public func failuresInARow(for provider: ProviderIdentifier) -> Int {
        health[provider]?.failuresInARow ?? 0
    }

    // MARK: - Inside

    private func currentVerdict(for provider: ProviderIdentifier) -> BreakerVerdict {
        guard let state = health[provider], let until = state.easedOffUntil else { return .goAhead }
        return .waitUntil(
            until,
            becauseOf: "\(provider) failed \(state.failuresInARow) times in a row")
    }

    /// Each cooling-off period is twice the last, up to the ceiling.
    ///
    /// The ceiling matters: a service that is down for a day should still be
    /// checked every ten minutes rather than every fortnight, or a user who
    /// fixes the problem waits an absurd time before anything notices.
    private func coolingPeriod(after extensions: Int) -> Duration {
        guard extensions < 20 else { return longestCoolingPeriod }
        let grown = firstCoolingPeriod * (1 << extensions)
        return Swift.min(grown, longestCoolingPeriod)
    }

    private static func secondsIn(_ duration: Duration) -> TimeInterval {
        TimeInterval(duration.components.seconds)
            + TimeInterval(duration.components.attoseconds) / 1e18
    }

    /// Whether a failure suggests the SERVICE is struggling, as opposed to
    /// something being wrong with one particular request.
    static func suggestsTheServiceIsStruggling(_ failure: ProviderError) -> Bool {
        switch failure {
        case .transient, .rateLimited:
            true
        case .authenticationRequired, .permissionDenied, .quotaExceeded, .itemTooLarge,
             .invalidName, .conflict, .notFound, .unsupportedOperation, .invalidPageToken,
             .integrityFailure, .indeterminate:
            false
        }
    }
}
