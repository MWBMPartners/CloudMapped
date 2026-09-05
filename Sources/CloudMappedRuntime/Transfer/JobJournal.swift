// =============================================================================
// CloudMapped — JobJournal.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   A running written record of one transfer, kept in an order that makes a
//   crash survivable.
//
// THE ONE IDEA THAT MATTERS: WRITE DOWN WHAT YOU ARE ABOUT TO DO, FIRST
//   Before touching the far end, write "I am about to upload this". After the
//   far end answers, write "it worked" or "it failed".
//
//   Do it the other way round and a machine that dies mid-upload leaves no
//   record at all. On restarting, the app sees a job that never started, sends
//   the file again, and the user ends up with two copies — or, worse, the app
//   sees nothing amiss and reports the file as safely stored when it is not.
//
//   Doing it in this order means a crash leaves exactly one loose end: an "about
//   to" with no answer after it. That loose end is not a problem, it is the
//   POINT. It says precisely what to go and check.
//
// AT MOST ONE LOOSE END AT A TIME
//   §65 requires it, and this enforces it. Starting a second operation while the
//   first is unresolved would produce two things to check and no way to tell
//   which one the far end acted on. So a new operation is refused until the
//   loose end is tied off — and tying it off means asking the far end what it
//   actually holds, not assuming.
// =============================================================================

import Foundation
import CloudMappedCore

/// Somewhere durable to put journal records.
///
/// A protocol so a test can use memory instead of a file, and so the file format
/// can change without the engine noticing.
public protocol JournalStoring: Sendable {
    func append(_ entry: JournalEntry) throws
    func read() throws -> (entries: [JournalEntry], discardedTornRecord: Bool)
    func recover() throws -> (job: RecoveredJob?, problems: [String], discardedTornRecord: Bool)
}

extension AppendOnlyJournalStore: JournalStoring {}

/// The running record of one job.
///
/// An actor because the record has to stay in order. Two parts of the app
/// writing at once could interleave an "about to" and an answer belonging to
/// different attempts, and the file would then describe something that never
/// happened.
public actor JobJournal {

    public enum JournalError: Error, Sendable, CustomStringConvertible {
        case operationAlreadyOutstanding(String)
        case nothingOutstanding
        case journalUnreadable([String])

        public var description: String {
            switch self {
            case let .operationAlreadyOutstanding(what):
                "\"\(what)\" was started and never finished. Nothing else may be attempted "
                + "on this job until the far end has been asked what it actually holds — "
                + "starting a second thing would leave two loose ends and no way to tell "
                + "which one took effect (§65, §66)."
            case .nothingOutstanding:
                "there is no unfinished operation to resolve"
            case let .journalUnreadable(problems):
                "the record of this job cannot be trusted: \(problems.joined(separator: "; ")). "
                + "It must be quarantined rather than guessed at (§156)."
            }
        }
    }

    public let job: UUID
    private let store: any JournalStoring
    private let process: ProcessIdentity
    private let clock: @Sendable () -> Date

    private var sequence: Int
    private var attempt: Int
    private(set) public var state: TransferState
    /// The operation that was started and has not been answered. At most one.
    private var outstanding: (id: String, operation: String)?
    /// True when the record on disk was damaged at its end and the damaged part
    /// was set aside. Not fatal — §65 expects it — but worth reporting.
    public private(set) var discardedTornRecord = false

    /// Opens a job's record, continuing from whatever is already written.
    ///
    /// Continuing rather than starting fresh is the whole point after a crash:
    /// the numbering must carry on, or a later reading cannot tell what order
    /// things happened in.
    public init(
        job: UUID,
        store: any JournalStoring,
        process: ProcessIdentity,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        self.job = job
        self.store = store
        self.process = process
        self.clock = clock

        let (entries, torn) = try store.read()
        self.discardedTornRecord = torn
        let mine = entries.filter { $0.job == job }
        self.sequence = (mine.map(\.sequence).max() ?? -1) + 1
        self.attempt = mine.map(\.attempt).max() ?? 0

        if mine.isEmpty {
            self.state = .queued
            self.outstanding = nil
        } else {
            let problems = JournalReplay.validate(mine)
            guard problems.isEmpty else { throw JournalError.journalUnreadable(problems) }
            guard let recovered = JournalReplay.replay(mine) else {
                throw JournalError.journalUnreadable(["the record could not be replayed"])
            }
            self.state = recovered.state
            // Reconstructing WHICH operation is outstanding needs the identifier,
            // which the summary does not carry — so it is found from the records
            // themselves. Without it, a resolution could not name what it was
            // resolving, and an answer that names nothing can be matched to the
            // wrong attempt.
            self.outstanding = Self.unfinishedOperation(in: mine)
        }
    }

    /// The operation that was started and never answered, if there is one.
    static func unfinishedOperation(in entries: [JournalEntry]) -> (id: String, operation: String)? {
        var open: [(id: String, operation: String)] = []
        for entry in entries.sorted(by: { $0.sequence < $1.sequence }) {
            switch entry.event {
            case let .intent(id, operation):
                open.append((id, operation))
            case let .outcome(id, result, _):
                // Only a settled answer closes it. "We do not know" is the loose
                // end, not its resolution.
                guard result.isResolved else { break }
                open.removeAll { $0.id == id }
            case .transition, .recovery:
                break
            }
        }
        return open.last
    }

    /// What still needs checking against the far end, if anything.
    public var unresolvedOperation: String? { outstanding?.operation }

    // MARK: - Recording

    /// Records a change of state, and refuses one the model does not allow.
    ///
    /// `reason` is required rather than optional. A record of what happened
    /// without why is nearly useless to whoever reads it after an incident, and
    /// §83 requires CloudMapped to be able to explain itself.
    public func transition(to next: TransferState, reason: String) throws {
        guard state.ordinarySuccessors.contains(next) else {
            throw JournalError.journalUnreadable([
                "\(state.rawValue) does not lead to \(next.rawValue)"
            ])
        }
        try write(.transition(from: state, to: next, reason: reason))
        state = next
    }

    /// Records a change of state that the ordinary model does not allow,
    /// because recovery reached it another way.
    ///
    /// Kept separate from `transition` on purpose. §66 says recovery may arrive
    /// at a state by a path the ordinary table does not list — but it must do so
    /// through a route that SAYS it is a recovery, and records why. Quietly
    /// widening the ordinary table instead would make every future reader
    /// believe the path was normal.
    public func recoveryTransition(to next: TransferState, reason: String) throws {
        try write(.recovery(from: state, to: next, reason: reason))
        state = next
    }

    /// Writes down what is about to be attempted, attempts it, and writes down
    /// what happened — in that order.
    ///
    /// If the machine dies in the middle, the record ends with an "about to" and
    /// no answer. That is the loose end recovery goes and checks.
    public func attempting<T: Sendable>(
        _ operation: String,
        _ body: @Sendable () async throws -> T
    ) async throws -> T {
        if let outstanding {
            throw JournalError.operationAlreadyOutstanding(outstanding.operation)
        }
        let id = UUID().uuidString
        attempt += 1
        try write(.intent(id: id, operation: operation))
        outstanding = (id, operation)

        do {
            let value = try await body()
            try write(.outcome(id: id, result: .succeeded, detail: nil))
            outstanding = nil
            return value
        } catch let failure as ProviderError where failure.requiresReconciliation {
            // The far end may or may not have acted. Recording this as a plain
            // failure would be a lie, and a lie in the direction that causes a
            // duplicate upload or a lost file. It stays a loose end until
            // somebody asks the far end what it holds.
            try write(.outcome(id: id, result: .indeterminate, detail: "\(failure)"))
            throw failure
        } catch {
            try write(.outcome(id: id, result: .failed, detail: "\(error)"))
            outstanding = nil
            throw error
        }
    }

    /// Ties off a loose end, after the far end has been asked what it holds.
    ///
    /// This is the ONLY way an unresolved operation is cleared, and it is
    /// deliberately awkward to call: it takes a stated result and a reason, so
    /// the record says what was found rather than that somebody moved on.
    public func resolveOutstanding(as result: OperationResult, because reason: String) throws {
        guard let pending = outstanding else { throw JournalError.nothingOutstanding }
        guard result.isResolved else {
            throw JournalError.operationAlreadyOutstanding(pending.operation)
        }
        try write(.outcome(id: pending.id, result: result, detail: reason))
        outstanding = nil
    }

    private func write(_ event: JournalEvent) throws {
        try store.append(JournalEntry(
            sequence: sequence, job: job, recordedAt: clock(),
            process: process, attempt: attempt, event: event))
        sequence += 1
    }
}
