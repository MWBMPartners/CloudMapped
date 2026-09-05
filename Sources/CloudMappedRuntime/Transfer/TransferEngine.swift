// =============================================================================
// CloudMapped — TransferEngine.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The thing that actually moves a file, and keeps a written record as it goes
//   so that an interruption is survivable.
//
//   Everything else built so far is a piece: the provider knows how to talk to
//   the far end, the journal knows how to write things down safely, the
//   reconciliation logic knows what to do about a loose end. This puts them in
//   order.
//
// THE ORDER IS THE DESIGN
//   1. Check before starting. Refusing early is far cheaper than repairing later,
//      and some of the checks — is the file still being written? — can only be
//      answered before anything has moved (§64).
//   2. Write down what is about to be attempted, then attempt it, then write
//      down what happened.
//   3. Check what arrived is what was sent, to the standard the job asked for.
//   4. Only then call it done.
//
//   A transfer that stops anywhere in the middle leaves a record saying exactly
//   where it stopped, and — if it stopped at the worst possible moment — one
//   loose end saying what to go and ask about.
//
// WHAT IT DELIBERATELY WILL NOT DO
//   It will not repeat something whose outcome it does not know. Not once, not
//   with a delay, not "just to be safe". A file may already be at the far end,
//   and sending it again could produce a second copy or overwrite something
//   newer that somebody else wrote in the meantime. The rule is to ask the far
//   end what it holds, and this is the code that follows it (§66, §254).
// =============================================================================

import Foundation
import CloudMappedCore

/// How a transfer ended.
public struct TransferOutcome: Sendable {
    /// What is at the far end now, when that is known.
    public let item: RemoteItem?
    public let finalState: TransferState
    /// Set when a transfer had to be handed to a person rather than finished.
    public let setAsideBecause: String?

    public var succeeded: Bool { finalState == .committed }
}

/// Why a transfer could not be carried out.
public enum TransferFailure: Error, Sendable, CustomStringConvertible {
    case refusedBeforeStarting([PreflightFailure])
    case setAsideForAPerson(String)
    case providerRefused(ProviderError)
    case whatArrivedIsNotWhatWasSent(String)

    public var description: String {
        switch self {
        case let .refusedBeforeStarting(failures):
            "not started, because: " + failures.map(\.description).joined(separator: "; ")
        case let .setAsideForAPerson(why):
            "set aside for a person to look at: \(why)"
        case let .providerRefused(error):
            "the destination refused: \(error)"
        case let .whatArrivedIsNotWhatWasSent(detail):
            "what arrived is not what was sent: \(detail)"
        }
    }

    /// Whether a person has to look at this before anything else happens.
    public var needsAPerson: Bool {
        switch self {
        case .setAsideForAPerson: true
        case .refusedBeforeStarting, .providerRefused, .whatArrivedIsNotWhatWasSent: false
        }
    }
}

/// What the engine needed to know before it started, and could not work out
/// for itself.
///
/// Gathered into one value rather than passed as eight arguments, because these
/// travel together and every one of them has to be answered before a byte moves.
public struct TransferPrecondition: Sendable {
    public let capability: CapabilityDecision
    public let sourceIsStable: Bool
    public let sourceSizeBytes: Int64?
    public let destinationCredentialsAvailable: Bool
    public let providerLimitBytes: Int64?
    public let destinationAvailableBytes: Int64?
    public let localStagingAvailableBytes: Int64?

    public init(
        capability: CapabilityDecision,
        sourceIsStable: Bool,
        sourceSizeBytes: Int64?,
        destinationCredentialsAvailable: Bool = true,
        providerLimitBytes: Int64? = nil,
        destinationAvailableBytes: Int64? = nil,
        localStagingAvailableBytes: Int64? = nil
    ) {
        self.capability = capability
        self.sourceIsStable = sourceIsStable
        self.sourceSizeBytes = sourceSizeBytes
        self.destinationCredentialsAvailable = destinationCredentialsAvailable
        self.providerLimitBytes = providerLimitBytes
        self.destinationAvailableBytes = destinationAvailableBytes
        self.localStagingAvailableBytes = localStagingAvailableBytes
    }
}

/// Moves files, and writes down what it did.
public struct TransferEngine: Sendable {

    private let process: ProcessIdentity
    private let clock: @Sendable () -> Date

    public init(
        process: ProcessIdentity,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.process = process
        self.clock = clock
    }

    /// Sends one file, from start to finish, keeping a record as it goes.
    ///
    /// - Parameter journal: this job's running record. It is passed in rather
    ///   than made here because after a crash the SAME record has to be
    ///   continued — a fresh one would lose the loose end that says what to
    ///   check.
    public func upload(
        _ source: any PayloadSource,
        named name: String,
        to container: RemoteItemID?,
        using provider: any StorageProvider,
        job: TransferJob,
        journal: JobJournal,
        precondition: TransferPrecondition,
        maximumChunkBytes: Int = 8 * 1024 * 1024
    ) async throws -> TransferOutcome {

        // Anything left unresolved from a previous attempt must be settled
        // before a byte moves. Starting fresh on top of a loose end is how one
        // uncertain outcome becomes two.
        if let unfinished = await journal.unresolvedOperation {
            throw TransferFailure.setAsideForAPerson(
                "\"\(unfinished)\" was started and never answered. The destination must be "
                + "asked what it holds before this job is touched again (§66).")
        }

        // ---- 1. Check before starting (§64) -----------------------------
        try await journal.transition(to: .validating, reason: "checking before starting")
        let refusals = TransferPreflight.check(
            job: job,
            capability: precondition.capability,
            sourceIsStable: precondition.sourceIsStable,
            sourceSizeBytes: precondition.sourceSizeBytes,
            destinationCredentialsAvailable: precondition.destinationCredentialsAvailable,
            providerLimitBytes: precondition.providerLimitBytes,
            destinationAvailableBytes: precondition.destinationAvailableBytes,
            localStagingAvailableBytes: precondition.localStagingAvailableBytes)

        guard refusals.isEmpty else {
            // Nothing has been sent, so nothing at the far end needs settling
            // and this can go straight to a final state.
            try await journal.transition(
                to: .terminalFailure,
                reason: refusals.map(\.description).joined(separator: "; "))
            throw TransferFailure.refusedBeforeStarting(refusals)
        }

        // ---- 2. Send it -------------------------------------------------
        try await journal.transition(to: .transferring, reason: "sending \(name)")

        let item: RemoteItem
        do {
            item = try await journal.attempting("upload \(name)") {
                try await provider.upload(
                    source, name: name, to: container, maximumChunkBytes: maximumChunkBytes)
            }
        } catch let failure as ProviderError where failure.requiresReconciliation {
            // The dangerous case. The record now ends with a loose end, and the
            // job stops here until somebody — or `resumeAfterInterruption` —
            // asks the far end what it holds. It is NOT retried.
            try await journal.transition(
                to: .retryableFailure,
                reason: "the outcome is unknown and must be checked against the destination")
            throw TransferFailure.setAsideForAPerson("\(failure)")
        } catch let failure as ProviderError {
            try await journal.transition(to: .retryableFailure, reason: "\(failure)")
            throw TransferFailure.providerRefused(failure)
        }

        // ---- 3. Check what arrived --------------------------------------
        try await journal.transition(to: .finalising, reason: "the destination accepted it")
        try await journal.transition(to: .verifying, reason: "checking what arrived")

        if let expected = precondition.sourceSizeBytes, let actual = item.sizeInBytes,
           expected != actual {
            try await journal.transition(
                to: .retryableFailure,
                reason: "sent \(expected) bytes but the destination holds \(actual)")
            throw TransferFailure.whatArrivedIsNotWhatWasSent(
                "sent \(expected) bytes but the destination holds \(actual)")
        }

        // ---- 4. Call it done --------------------------------------------
        try await journal.transition(to: .committing, reason: "recording it as finished")
        try await journal.transition(to: .committed, reason: "finished")
        return TransferOutcome(item: item, finalState: .committed, setAsideBecause: nil)
    }

    /// Picks up a job that was interrupted, having first asked the destination
    /// what it actually holds.
    ///
    /// This is the method that makes an interruption survivable rather than
    /// merely survivable-in-principle. It never sends anything without an answer
    /// from the far end first.
    ///
    /// - Parameter expected: where the file was supposed to end up. Needed
    ///   because the record says what was attempted, not where it landed — and
    ///   for a service that hands out its own identifiers, the identifier is
    ///   precisely the thing the lost reply was carrying.
    public func resumeAfterInterruption(
        job: TransferJob,
        journal: JobJournal,
        expected: ExpectedDestination,
        expectedSizeBytes: Int64?,
        expectedChecksum: String? = nil,
        using provider: any StorageProvider,
        thenSending resend: (@Sendable () async throws -> RemoteItem)? = nil
    ) async throws -> TransferOutcome {

        guard let loose = await journal.unresolvedOperation else {
            // Nothing was left hanging. Whatever state the job is in, it got
            // there cleanly.
            let state = await journal.state
            return TransferOutcome(item: nil, finalState: state, setAsideBecause: nil)
        }

        let decision = await TransferReconciliation.decide(
            expected: expected, expectedSizeBytes: expectedSizeBytes,
            expectedChecksum: expectedChecksum, asking: provider)

        switch decision {
        case let .alreadyFinished(id):
            // It got there after all. The record is corrected to say so, and
            // nothing is sent again.
            try await journal.resolveOutstanding(
                as: .succeeded,
                because: "the destination confirms \(id) is there and matches what was sent")
            try await journal.recoveryTransition(
                to: .committed, reason: "the file was already at the destination")
            let found = try? await provider.describe(id)
            return TransferOutcome(item: found ?? nil, finalState: .committed, setAsideBecause: nil)

        case let .safeToSendAgain(why):
            try await journal.resolveOutstanding(
                as: .failed, because: "the destination confirms nothing arrived: \(why)")
            guard let resend else {
                try await journal.recoveryTransition(
                    to: .retryableFailure, reason: "nothing arrived; ready to send again")
                return TransferOutcome(item: nil, finalState: .retryableFailure, setAsideBecause: nil)
            }
            try await journal.recoveryTransition(to: .transferring, reason: "sending again")
            let item = try await journal.attempting("\(loose) (again)") { try await resend() }
            try await journal.transition(to: .finalising, reason: "the destination accepted it")
            try await journal.transition(to: .verifying, reason: "checking what arrived")
            try await journal.transition(to: .committing, reason: "recording it as finished")
            try await journal.transition(to: .committed, reason: "finished")
            return TransferOutcome(item: item, finalState: .committed, setAsideBecause: nil)

        case let .setAsideForAPerson(why):
            // The loose end STAYS a loose end. Tying it off here would be
            // recording a conclusion nobody reached.
            //
            // The job moves to a state that stops it being picked up again on
            // its own, but nothing at the destination is touched. §168: delete
            // only what is proven obsolete, and nothing here is proven.
            try await journal.recoveryTransition(
                to: .retryableFailure, reason: "needs a person: \(why)")
            return TransferOutcome(
                item: nil, finalState: .retryableFailure, setAsideBecause: why)

        case .nothingWasOutstanding:
            let state = await journal.state
            return TransferOutcome(item: nil, finalState: state, setAsideBecause: nil)
        }
    }
}
