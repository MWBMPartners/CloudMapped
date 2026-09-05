// =============================================================================
// CloudMapped — TransferJournal.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   A write-ahead log of what each transfer was ABOUT to do and what happened.
//   After a crash it tells you exactly which single operation you are unsure
//   about, so recovery never has to guess.
//
// DETAILED:
//   §65's durable transfer journal. This file is the MODEL and the replay
//   logic; where the records physically live is the Runtime's problem (§154),
//   and on macOS is constrained by OG-6 because the agent, the service and the
//   sandboxed File Provider extension must all reach one consistent view.
//
//   The property everything else depends on comes from rule 1: record the
//   INTENT before attempting, and the OUTCOME before transitioning. Then after
//   any crash **at most one operation per job has an unknown outcome, and it is
//   always identifiable by name**. Without write-ahead intent, recovery finds a
//   job in some state with no idea what it was doing, and the only safe move
//   left is to do nothing.
// =============================================================================

import Foundation

/// Which process wrote a journal entry (§113, §83).
///
/// Provenance is a multi-user isolation requirement and an explainability
/// requirement at once: "who moved my file" and "why did this happen" are the
/// same question asked by different people.
public enum ProcessIdentity: String, Sendable, Hashable, CaseIterable {
    case sessionAgent
    case backgroundService
    case fileProviderExtension
    case commandLine
    case embeddedRuntime
}

/// What a journal entry records.
public enum JournalEvent: Sendable, Hashable {
    /// About to attempt something. Written BEFORE the attempt.
    case intent(operation: String)
    /// What the attempt returned. Written before the next transition.
    case outcome(operation: String, succeeded: Bool, detail: String?)
    /// A state transition, with its reason.
    case transition(from: TransferState, to: TransferState, reason: String)
}

/// One durable, self-describing record (§65 rule 2).
public struct JournalEntry: Sendable, Hashable {
    /// Monotonic within a job. Gaps mean loss; repeats mean a bug.
    public let sequence: Int
    public let job: UUID
    public let recordedAt: Date
    public let process: ProcessIdentity
    public let executor: TransferExecutorKind?
    public let attempt: Int
    public let event: JournalEvent

    public init(
        sequence: Int, job: UUID, recordedAt: Date, process: ProcessIdentity,
        executor: TransferExecutorKind? = nil, attempt: Int = 0, event: JournalEvent
    ) {
        self.sequence = sequence
        self.job = job
        self.recordedAt = recordedAt
        self.process = process
        self.executor = executor
        self.attempt = attempt
        self.event = event
    }
}

/// Exclusive execution rights over a job (§65 rule 4).
///
/// This is what stops the agent, the service and an embedded runtime in a host
/// application all executing the same job — which would duplicate uploads and,
/// worse, race each other's reconciliation.
public struct JobLease: Sendable, Hashable {
    public let job: UUID
    public let holder: ProcessIdentity
    public let expiresAt: Date

    public init(job: UUID, holder: ProcessIdentity, expiresAt: Date) {
        self.job = job
        self.holder = holder
        self.expiresAt = expiresAt
    }

    public func isExpired(at now: Date) -> Bool { now >= expiresAt }
}

/// What replaying a job's journal tells recovery.
public struct RecoveredJob: Sendable, Hashable {
    public let job: UUID
    /// The last state the journal actually recorded reaching.
    public let state: TransferState
    /// An operation whose intent was recorded but whose outcome was not.
    ///
    /// **This is the whole point of the journal.** At most one can exist per
    /// job, and its presence means the outcome is genuinely unknown — the
    /// operation may have succeeded at the provider, failed, or half-completed.
    /// §66 forbids blindly repeating it; the destination must be asked what it
    /// holds.
    public let ambiguousOperation: String?
    public let attempts: Int
    public let lastProcess: ProcessIdentity?

    /// Whether recovery must reconcile against the provider before proceeding.
    ///
    /// True when an operation is ambiguous, OR when the recorded state is one
    /// that may have left an effect behind. Both are needed: an interrupted
    /// `finalising` is ambiguous even if the intent record happened to be the
    /// last thing written.
    public var requiresReconciliation: Bool {
        ambiguousOperation != nil || state.mayHaveOutstandingProviderEffect
    }
}

/// Replays journal entries into recoverable state.
public enum JournalReplay {

    /// Reconstructs a job's state from its entries.
    ///
    /// Entries are sorted by sequence rather than trusted in the order given:
    /// an append-only file read after a crash may legitimately contain records
    /// written by different processes, and ordering must come from the data.
    ///
    /// A TORN TRAILING RECORD is expected, not exceptional (§65 rule 3). The
    /// caller discards it before calling this; what matters here is that a
    /// missing final outcome is reported as ambiguity rather than silently
    /// treated as failure — treating "we do not know" as "it failed" is how a
    /// successful upload gets repeated.
    public static func replay(_ entries: [JournalEntry]) -> RecoveredJob? {
        guard let job = entries.first?.job else { return nil }
        let ordered = entries.sorted { $0.sequence < $1.sequence }

        var state: TransferState = .queued
        var pendingOperation: String? = nil
        var attempts = 0
        var lastProcess: ProcessIdentity? = nil

        for entry in ordered {
            lastProcess = entry.process
            attempts = Swift.max(attempts, entry.attempt)
            switch entry.event {
            case .intent(let operation):
                pendingOperation = operation
            case .outcome(let operation, _, _):
                // Only clears the operation it names. An outcome for a
                // different operation must not resolve an unrelated intent.
                if pendingOperation == operation { pendingOperation = nil }
            case .transition(_, let to, _):
                state = to
            }
        }

        return RecoveredJob(
            job: job, state: state, ambiguousOperation: pendingOperation,
            attempts: attempts, lastProcess: lastProcess)
    }

    /// Whether a sequence of entries is internally consistent.
    ///
    /// Used by recovery to decide whether a journal can be trusted at all
    /// before acting on it. §156's rule applies: corruption must never lead to
    /// destructive guesses, so a journal that fails this is quarantined and
    /// reconciled against the provider rather than replayed.
    public static func validate(_ entries: [JournalEntry]) -> [String] {
        var problems: [String] = []
        let ordered = entries.sorted { $0.sequence < $1.sequence }

        var seen = Set<Int>()
        for entry in ordered {
            if !seen.insert(entry.sequence).inserted {
                problems.append("duplicate sequence number \(entry.sequence)")
            }
        }
        if let first = ordered.first, let last = ordered.last,
           last.sequence - first.sequence + 1 != ordered.count {
            problems.append("gap in sequence numbers — entries were lost")
        }
        if Set(ordered.map(\.job)).count > 1 {
            problems.append("entries from more than one job were replayed together")
        }

        // A transition must start where the previous one ended.
        var expected: TransferState? = nil
        for entry in ordered {
            if case let .transition(from, to, _) = entry.event {
                if let expected, expected != from {
                    problems.append("transition from \(from) but the journal was in \(expected)")
                }
                if !from.canTransition(to: to) {
                    problems.append("illegal transition \(from) -> \(to)")
                }
                expected = to
            }
        }
        return problems
    }
}
