// =============================================================================
// CloudMapped — TransferQueue.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The thing that decides what to do next.
//
//   Until now there was machinery to carry out one job safely once something
//   had chosen it, and nothing to do the choosing. This chooses.
//
// THE THREE THINGS IT HAS TO BALANCE
//
//   URGENCY. A file the user is waiting for — a save through the Finder, a
//   button they just pressed — must not queue behind a housekeeping sweep
//   simply because the sweep was created first.
//
//   FAIRNESS. Somebody with a ten-thousand-file folder in one account and three
//   urgent files in another should not wait for the ten thousand. So work is
//   spread across accounts rather than taken strictly in order, and the account
//   with the least going on gets the next slot.
//
//   RESTRAINT. Running everything at once is not faster. It saturates the
//   connection, makes every individual transfer slower, and on a service that
//   is already struggling it turns a bad minute into a bad hour. So there is a
//   ceiling overall and a ceiling per account.
//
// WHAT IT WILL NOT HAND OUT
//   A job somebody else already holds. A job that has been told to wait. A job
//   waiting for a person. A job belonging to a service that is being left alone
//   to recover. And nothing at all beyond the ceilings.
//
// WHY THE WAITING IS WRITTEN DOWN
//   A job told to wait thirty seconds would otherwise forget that the instant
//   the app closes, and come straight back on the next start — hammering a
//   service that had just asked to be left alone. So the moment it may next be
//   attempted is recorded with the job.
// =============================================================================

import Foundation
import CloudMappedCore

/// The ceilings, and how patient to be.
public struct QueuePolicy: Sendable, Hashable {
    /// How many transfers may run at once, across everything.
    public let mostAtOnce: Int
    /// How many may run at once against any one account.
    ///
    /// Separate from the overall ceiling because they answer different
    /// questions: the overall one is about this machine's connection, and this
    /// one is about not overwhelming a single service — and about not letting
    /// one account use every slot.
    public let mostAtOncePerAccount: Int

    public init(mostAtOnce: Int = 4, mostAtOncePerAccount: Int = 2) {
        self.mostAtOnce = Swift.max(1, mostAtOnce)
        self.mostAtOncePerAccount = Swift.max(1, mostAtOncePerAccount)
    }
}

/// Why there is nothing to hand out.
public enum NothingToDo: Error, Sendable, Hashable, CustomStringConvertible {
    case theQueueIsEmpty
    case everythingIsAlreadyRunning(Int)
    /// Everything left is waiting — for a moment to arrive, for a service to
    /// recover, or for a person.
    case everythingLeftIsWaiting(until: Date?)

    public var description: String {
        switch self {
        case .theQueueIsEmpty: "there is nothing queued"
        case let .everythingIsAlreadyRunning(n): "\(n) transfers are already running"
        case let .everythingLeftIsWaiting(until):
            "everything left is waiting" + (until.map { " until \($0)" } ?? "")
        }
    }
}

/// A job handed out, together with the proof that we own it.
public struct AssignedJob: Sendable {
    public let transfer: RegisteredTransfer
    public let claim: JobClaim
    /// Set when this job is the one attempt allowed through to see whether a
    /// recovering service has improved. It must be handed back with the result.
    public let trial: UUID?
}

/// Decides what runs next.
public actor TransferQueue {

    private let register: TransferRegister
    private let leases: JobLeases
    private let breaker: ProviderBreaker
    private let policy: QueuePolicy
    private let clock: @Sendable () -> Date
    /// Which account each running job belongs to. Held in memory because it
    /// describes what THIS process is doing right now; the durable record of
    /// ownership is the claim.
    private var running: [UUID: UUID] = [:]      // job -> account

    public init(
        register: TransferRegister,
        leases: JobLeases,
        breaker: ProviderBreaker,
        policy: QueuePolicy = QueuePolicy(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.register = register
        self.leases = leases
        self.breaker = breaker
        self.policy = policy
        self.clock = clock
    }

    public var runningCount: Int { running.count }

    /// Hands out the next job to run, or says why there is nothing.
    ///
    /// - Parameter providerOf: which service each account belongs to, so a
    ///   service being left alone to recover can be skipped. Supplied by the
    ///   caller because the queue does not know how accounts map to services.
    public func next(
        providerOf: @Sendable (UUID) -> ProviderIdentifier
    ) async throws -> Result<AssignedJob, NothingToDo> {
        guard running.count < policy.mostAtOnce else {
            return .failure(.everythingIsAlreadyRunning(running.count))
        }

        let now = clock()
        let candidates = try await register.runnable(at: now)
        guard !candidates.isEmpty else {
            // Nothing runnable now. Say when something becomes runnable, so a
            // caller can sleep until then rather than asking again in a loop.
            let waiting = try await register.unfinished()
            guard !waiting.isEmpty else { return .failure(.theQueueIsEmpty) }
            let soonest = waiting.compactMap(\.notBefore).min()
            return .failure(.everythingLeftIsWaiting(until: soonest))
        }

        // FAIRNESS FIRST, THEN URGENCY WITHIN IT.
        //
        // The candidates arrive most urgent first. Walking them in that order
        // and taking the first that fits would let one account with a great many
        // urgent files take every slot. So accounts already at their ceiling are
        // skipped, and among the rest the one with the least going on is
        // preferred — which is what stops a ten-thousand-file folder starving
        // three urgent files in a different account.
        var busiestFirst: [UUID: Int] = [:]
        for account in running.values { busiestFirst[account, default: 0] += 1 }

        let eligible = candidates.filter { candidate in
            // Belt as well as braces. The database already leaves out anything
            // claimed, but there is a moment between choosing a job and the
            // claim landing, and handing the same job out twice in that moment
            // would mean two attempts at one transfer.
            guard running[candidate.job] == nil else { return false }
            return busiestFirst[candidate.connection, default: 0] < policy.mostAtOncePerAccount
        }
        guard !eligible.isEmpty else {
            return .failure(.everythingIsAlreadyRunning(running.count))
        }

        // Stable: fewest running, then the order the register gave (urgency,
        // then age). `enumerated` keeps that order rather than letting equal
        // keys shuffle.
        let chosen = eligible.enumerated().min { left, right in
            let leftBusy = busiestFirst[left.element.connection, default: 0]
            let rightBusy = busiestFirst[right.element.connection, default: 0]
            if leftBusy != rightBusy { return leftBusy < rightBusy }
            return left.offset < right.offset
        }?.element

        guard let chosen else { return .failure(.theQueueIsEmpty) }

        // Is the service well enough to be asked?
        let service = providerOf(chosen.connection)
        let verdict = await breaker.verdict(for: service)
        var trial: UUID? = nil
        switch verdict {
        case let .waitUntil(until, _):
            // Written down, so the wait survives the app closing.
            try? await register.waitUntil(until, for: chosen.job, at: now)
            return .failure(.everythingLeftIsWaiting(until: until))
        case let .tryOneToSeeIfItIsBetter(token):
            trial = token
        case .goAhead:
            break
        }

        // Take it. If somebody else got there first, that is not an error —
        // there is simply nothing for us here this time round.
        do {
            let claim = try await leases.claim(chosen.job)
            running[chosen.job] = chosen.connection
            return .success(AssignedJob(transfer: chosen, claim: claim, trial: trial))
        } catch is LeaseRefusal {
            // The trial goes straight back. Holding on to one we are not going
            // to use would keep the service locked away for ever.
            if let trial { await breaker.giveBackUnusedTrial(trial, for: service) }
            return .failure(.everythingIsAlreadyRunning(running.count))
        }
    }

    /// Says a job has finished, whatever the outcome, and lets go of it.
    public func finished(
        _ assignment: AssignedJob, state: TransferState
    ) async throws {
        running.removeValue(forKey: assignment.transfer.job)
        try? await register.setState(state, for: assignment.transfer.job, at: clock())
        try? await leases.release(assignment.claim)
    }

    /// Says a job should be tried again later, and when.
    ///
    /// Separate from `finished` on purpose: a job that will be tried again has
    /// not finished, and recording it as though it had is how work quietly
    /// disappears.
    public func tryAgainLater(
        _ assignment: AssignedJob, after wait: Duration, because reason: String
    ) async throws {
        let now = clock()
        let seconds = TimeInterval(wait.components.seconds)
            + TimeInterval(wait.components.attoseconds) / 1e18
        running.removeValue(forKey: assignment.transfer.job)
        try? await register.setState(.retryableFailure, for: assignment.transfer.job, at: now)
        try? await register.waitUntil(now.addingTimeInterval(seconds),
                                      for: assignment.transfer.job, at: now)
        try? await leases.release(assignment.claim)
        _ = reason
    }

    /// Says a job needs a person. Nothing at the destination is touched.
    public func handToAPerson(
        _ assignment: AssignedJob, because reason: String
    ) async throws {
        running.removeValue(forKey: assignment.transfer.job)
        try? await register.setAside(assignment.transfer.job, because: reason, at: clock())
        try? await leases.release(assignment.claim)
    }
}
