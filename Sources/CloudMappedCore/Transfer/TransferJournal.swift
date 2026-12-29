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

/// How an attempted operation ended.
///
/// Three cases, not two. Cross-review R-004 found that a Boolean
/// `succeeded` silently destroyed the distinction that matters most: a
/// completion call that TIMED OUT is not a known failure, and recording it as
/// one erases the ambiguity §66 exists to handle. An operation whose outcome
/// nobody knows must stay unresolved until the destination is asked.
public enum OperationResult: String, Sendable, Hashable, CaseIterable {
    /// The provider confirmed it happened.
    case succeeded
    /// The provider confirmed it did NOT happen. Safe to retry.
    case failed
    /// The outcome is unknown — a timeout, a dropped connection during a
    /// completion step. **Does not resolve the operation.** §66 requires
    /// reconciliation against the destination, never a blind retry.
    case indeterminate

    /// Whether this result settles the question of what happened.
    public var isResolved: Bool { self != .indeterminate }
}

/// What a journal entry records.
public enum JournalEvent: Sendable, Hashable {
    /// About to attempt something. Written BEFORE the attempt.
    ///
    /// `id` is unique per INVOCATION, not per operation name. Matching outcomes
    /// by name alone let an outcome from an older attempt clear a newer attempt
    /// of the same operation — found by cross-review R-004.
    case intent(id: String, operation: String)
    /// What the attempt returned. Written before the next transition.
    case outcome(id: String, result: OperationResult, detail: String?)
    /// A state transition, with its reason.
    case transition(from: TransferState, to: TransferState, reason: String)
    /// A state change that recovery made, which the ordinary rules do not allow.
    ///
    /// A SEPARATE kind of record on purpose. §66 says recovery may reach a state
    /// by a path the ordinary table does not list — a job that failed halfway
    /// can turn out to have finished after all, once the destination is asked.
    /// But that must be visible as what it is. Recording it as an ordinary
    /// change would either be rejected as impossible, or, worse, quietly widen
    /// what "ordinary" means until nobody can tell a normal transfer from a
    /// repaired one.
    ///
    /// Anybody reading the file sees the word recovery and knows to expect a
    /// jump, and a reason saying what was found that justified it.
    case recovery(from: TransferState, to: TransferState, reason: String)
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
    /// Operations whose outcome is not known.
    ///
    /// **This is the whole point of the journal.** §65's write-ahead discipline
    /// is meant to keep this to AT MOST ONE — but the field is a collection
    /// because the journal must be able to REPORT a violation rather than hide
    /// it. More than one means the writer broke the discipline or the file is
    /// corrupt, and either way §156 forbids guessing.
    ///
    /// An entry here means the operation may have succeeded at the provider,
    /// failed, or half-completed. §66 forbids repeating it blindly; the
    /// destination must be asked what it holds.
    public let unresolvedOperations: [String]

    /// The single unresolved operation, when the §65 invariant holds.
    public var ambiguousOperation: String? {
        unresolvedOperations.count == 1 ? unresolvedOperations[0] : nil
    }
    public let attempts: Int
    public let lastProcess: ProcessIdentity?

    /// Whether recovery must reconcile against the provider before proceeding.
    ///
    /// True when an operation is ambiguous, OR when the recorded state is one
    /// that may have left an effect behind. Both are needed: an interrupted
    /// `finalising` is ambiguous even if the intent record happened to be the
    /// last thing written.
    public var requiresReconciliation: Bool {
        !unresolvedOperations.isEmpty || state.mayHaveOutstandingProviderEffect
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
        // Keyed by invocation id, preserving the order intents were recorded so
        // the report is deterministic. An earlier version tracked only the most
        // recent intent, so `intent(A), intent(B), outcome(B)` reported NO
        // ambiguity while A was still outstanding — R-004 finding 1.
        var unresolved: [(id: String, operation: String)] = []
        var attempts = 0
        var lastProcess: ProcessIdentity? = nil

        for entry in ordered {
            lastProcess = entry.process
            attempts = Swift.max(attempts, entry.attempt)
            switch entry.event {
            case let .intent(id, operation):
                unresolved.append((id, operation))
            case let .outcome(id, result, _):
                // Only a RESOLVED result clears the intent. An indeterminate
                // outcome is the ambiguity, not its resolution.
                guard result.isResolved else { break }
                unresolved.removeAll { $0.id == id }
            case let .transition(_, to, _):
                state = to
            case let .recovery(_, to, _):
                state = to
            }
        }

        return RecoveredJob(
            job: job, state: state,
            unresolvedOperations: unresolved.map(\.operation),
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
        guard !entries.isEmpty else { return ["empty journal"] }
        let ordered = entries.sorted { $0.sequence < $1.sequence }

        if ordered.contains(where: { $0.sequence < 0 }) {
            problems.append("negative sequence number — the journal is corrupt")
        }

        // Adjacency, checked pairwise. An earlier version computed
        // last - first + 1, which TRAPPED on a corrupt journal containing
        // Int.min and Int.max — the corruption detector crashing on corruption
        // (R-004 finding 3). A detector that can be crashed by its input is not
        // a detector.
        for (a, b) in zip(ordered, ordered.dropFirst()) {
            if a.sequence == b.sequence {
                problems.append("duplicate sequence number \(a.sequence)")
            } else if b.sequence != a.sequence + 1 {
                problems.append("gap in sequence numbers between \(a.sequence) and \(b.sequence) — entries were lost")
            }
        }

        if Set(ordered.map(\.job)).count > 1 {
            problems.append("entries from more than one job were replayed together")
        }

        // A journal must begin at the beginning. Without this, a single entry
        // recording `committing -> committed` at sequence 50 validated cleanly
        // and replayed as a completed job needing no reconciliation — missing
        // history masquerading as a complete one (R-004 finding 2). If
        // compaction is added later, it must write an explicit validated
        // checkpoint carrying the state and any outstanding operations, and
        // that checkpoint becomes the accepted start.
        if let first = ordered.first, first.sequence != 0 {
            problems.append(
                "journal does not begin at sequence 0 — it starts at \(first.sequence), "
                + "so earlier history is missing and the recovered state cannot be trusted")
        }

        var expected: TransferState? = nil
        var open: [String: String] = [:]     // invocation id -> operation
        // Whether anything at all has ever been reported as having worked.
        // Needed because "finished" has to mean something actually happened.
        var anythingSucceeded = false

        for entry in ordered {
            switch entry.event {
            case let .transition(from, to, reason):
                problems.append(contentsOf: Self.problemsWithAStateChange(
                    from: from, to: to, reason: reason, wasRecovery: false,
                    journalWasIn: expected, unanswered: open, anythingSucceeded: anythingSucceeded))
                expected = to

            case let .recovery(from, to, reason):
                problems.append(contentsOf: Self.problemsWithAStateChange(
                    from: from, to: to, reason: reason, wasRecovery: true,
                    journalWasIn: expected, unanswered: open, anythingSucceeded: anythingSucceeded))
                expected = to

            case let .intent(id, operation):
                // §65's discipline is one outstanding operation at a time. More
                // than one means the writer broke it, and recovery cannot tell
                // which of them touched the provider.
                if let existing = open.first {
                    problems.append(
                        "intent \(operation) recorded while \(existing.value) was still unresolved — "
                        + "§65 permits only one outstanding operation per job")
                }
                if open[id] != nil {
                    problems.append("duplicate intent id \(id)")
                }
                open[id] = operation

            case let .outcome(id, result, _):
                if open[id] == nil {
                    problems.append("outcome for \(id) with no matching intent")
                }
                if result == .succeeded { anythingSucceeded = true }
                if result.isResolved { open.removeValue(forKey: id) }
            }
        }
        return problems
    }

    /// Everything wrong with one change of state.
    ///
    /// Shared between the ordinary kind and the recovery kind ON PURPOSE. An
    /// earlier version guarded only the recovery kind, and cross-review R-008
    /// showed three ways round it with a working model of the checks:
    ///
    ///   - `transferring -> cancelled` is an ORDINARY change the table allows,
    ///     so a job could be cancelled while an upload was still unanswered and
    ///     the record read as perfectly valid.
    ///   - Recovery could hop to `committing` — not an ending, so unguarded —
    ///     and then take the ordinary step to `committed`, which was not checked
    ///     at all.
    ///   - A record consisting of nothing but "recovery: queued -> committed"
    ///     read as a finished job. Nothing was ever sent, and the file was
    ///     recorded as delivered.
    ///
    /// A check that only covers the honest route is not a check.
    private static func problemsWithAStateChange(
        from: TransferState, to: TransferState, reason: String, wasRecovery: Bool,
        journalWasIn expected: TransferState?, unanswered open: [String: String],
        anythingSucceeded: Bool
    ) -> [String] {
        var problems: [String] = []
        let what = wasRecovery ? "recovery" : "transition"

        if expected == nil, from != .queued {
            problems.append("the first \(what) starts in \(from), but a job begins in queued")
        }
        if let expected, expected != from {
            problems.append("\(what) from \(from) but the journal was in \(expected)")
        }
        // Recovery is allowed to jump, because that is what recovery is for. The
        // ordinary kind is not.
        if !wasRecovery, !from.canTransition(to: to) {
            problems.append("illegal transition \(from) -> \(to) (\(reason))")
        }

        let isAnEnding = to == .committed || to == .terminalFailure || to == .cancelled
        if isAnEnding, !open.isEmpty {
            // Saying a job finished, failed for good, or was cancelled while
            // nobody knows what the destination did closes the record on a
            // question that was never asked. It is the exact dishonesty §66
            // exists to prevent, and §168 forbids acting on it.
            problems.append(
                "moved to \(to) while \(open.values.sorted().joined(separator: ", ")) "
                + "was still unanswered (\(reason)) — an ending cannot be recorded before "
                + "the destination has been asked what it holds")
        }
        if to == .committed, !anythingSucceeded {
            // "Finished" has to mean something happened. Without this, a record
            // containing only a jump to committed read as a delivered file that
            // was never sent.
            problems.append(
                "moved to committed although nothing was ever reported as having worked "
                + "(\(reason)) — a file cannot be recorded as delivered if it was never sent")
        }
        return problems
    }
}
