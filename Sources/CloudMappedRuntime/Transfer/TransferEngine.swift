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
    /// What sending this again would risk, when the answer was "nothing is
    /// there" and nothing was sent.
    ///
    /// Passed on rather than acted on. Whoever sends the file next is better
    /// placed to weigh it than a tidy-up at startup, which has no source file
    /// and no idea what else is queued.
    public let resendRisk: ResendRisk?

    public init(
        item: RemoteItem?, finalState: TransferState,
        setAsideBecause: String?, resendRisk: ResendRisk? = nil
    ) {
        self.item = item
        self.finalState = finalState
        self.setAsideBecause = setAsideBecause
        self.resendRisk = resendRisk
    }

    public var succeeded: Bool { finalState == .committed }
}

/// Why a transfer could not be carried out.
public enum TransferFailure: Error, Sendable, CustomStringConvertible {
    case refusedBeforeStarting([PreflightFailure])
    case setAsideForAPerson(String)
    case providerRefused(ProviderError)
    case whatArrivedIsNotWhatWasSent(String)
    case notCheckedWellEnough(asked: VerificationLevel, achieved: VerificationLevel)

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
        case let .notCheckedWellEnough(asked, achieved):
            "this job asked for \(asked.rawValue) checking but only \(achieved.rawValue) was "
            + "possible, so it is not recorded as finished. Saying a file is safely stored on "
            + "weaker evidence than was asked for is a promise CloudMapped cannot keep."
        }
    }

    /// Whether a person has to look at this before anything else happens.
    public var needsAPerson: Bool {
        switch self {
        case .setAsideForAPerson: true
        case .refusedBeforeStarting, .providerRefused, .whatArrivedIsNotWhatWasSent,
             .notCheckedWellEnough: false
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
    /// A fingerprint of what is being sent, when one has been computed. This is
    /// what makes strong checking possible at all, both after the upload and
    /// after an interruption.
    public let sourceChecksum: String?
    public let destinationCredentialsAvailable: Bool
    public let providerLimitBytes: Int64?
    public let destinationAvailableBytes: Int64?
    public let localStagingAvailableBytes: Int64?

    public init(
        capability: CapabilityDecision,
        sourceIsStable: Bool,
        sourceSizeBytes: Int64?,
        sourceChecksum: String? = nil,
        destinationCredentialsAvailable: Bool = true,
        providerLimitBytes: Int64? = nil,
        destinationAvailableBytes: Int64? = nil,
        localStagingAvailableBytes: Int64? = nil
    ) {
        self.capability = capability
        self.sourceIsStable = sourceIsStable
        self.sourceSizeBytes = sourceSizeBytes
        self.sourceChecksum = sourceChecksum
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
        try await checkWhatArrived(item, against: precondition, for: job, journal: journal)

        // ---- 4. Call it done --------------------------------------------
        try await journal.transition(to: .committing, reason: "recording it as finished")
        try await journal.transition(to: .committed, reason: "finished")
        return TransferOutcome(item: item, finalState: .committed, setAsideBecause: nil)
    }

    /// Compares what the destination now holds against what was sent, to the
    /// standard the job asked for.
    ///
    /// Both the ordinary path and the recovery path go through here. An earlier
    /// version checked only the size, only on the ordinary path, and only when
    /// both sizes happened to be known — so a job asking for the content to be
    /// checked against a fingerprint could commit having compared nothing at
    /// all, and a resend was committed with no check whatsoever. Cross-review
    /// R-008.
    private func checkWhatArrived(
        _ item: RemoteItem,
        against precondition: TransferPrecondition,
        for job: TransferJob,
        journal: JobJournal
    ) async throws {
        // A mismatch is a mismatch whatever standard was asked for.
        if let expected = precondition.sourceSizeBytes, let actual = item.sizeInBytes,
           expected != actual {
            let why = "sent \(expected) bytes but the destination holds \(actual)"
            try await journal.transition(to: .retryableFailure, reason: why)
            throw TransferFailure.whatArrivedIsNotWhatWasSent(why)
        }
        if let expected = precondition.sourceChecksum, let actual = item.remoteChecksum,
           expected != actual {
            let why = "the destination's fingerprint of what it stored does not match what was sent"
            try await journal.transition(to: .retryableFailure, reason: why)
            throw TransferFailure.whatArrivedIsNotWhatWasSent(why)
        }

        let achieved = Self.evidenceGathered(about: item, given: precondition)
        guard job.isVerificationSufficient(achieved) else {
            let why = "asked for \(job.requestedVerification.rawValue) checking but only "
                + "\(achieved.rawValue) was possible"
            try await journal.transition(to: .retryableFailure, reason: why)
            throw TransferFailure.notCheckedWellEnough(
                asked: job.requestedVerification, achieved: achieved)
        }
    }

    /// How strong the evidence actually is that the right thing arrived.
    ///
    /// §70's evidence types are not interchangeable. A matching length says
    /// almost nothing — two different files of the same size look identical by
    /// it. The service's own marker is its opinion about its own storage. Only a
    /// fingerprint computed over the content says the bytes are the bytes.
    static func evidenceGathered(
        about item: RemoteItem, given precondition: TransferPrecondition
    ) -> VerificationLevel {
        if let expected = precondition.sourceChecksum, item.remoteChecksum == expected {
            return .strong
        }
        if item.contentGeneration != nil { return .standard }
        if let expected = precondition.sourceSizeBytes, item.sizeInBytes == expected {
            return .basic
        }
        // Nothing could be compared at all. `.automatic` is the weakest thing
        // the vocabulary can say, and saying it honestly is better than
        // pretending to `.basic` on no evidence.
        return .automatic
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
        precondition: TransferPrecondition,
        using provider: any StorageProvider,
        acceptingTheRiskOfASecondCopy: Bool = false,
        thenSending resend: (@Sendable () async throws -> RemoteItem)? = nil
    ) async throws -> TransferOutcome {

        guard let loose = await journal.unresolvedOperation else {
            // Nothing was left hanging, but that does not mean there is nothing
            // to do. A machine can die AFTER an upload's outcome is safely
            // recorded and BEFORE the job is walked forward to finished — and an
            // earlier version simply reported the state back and changed
            // nothing, so the job sat half-done for ever with no way to move it
            // on. Cross-review R-008.
            return try await carryOnFromWhereItStopped(
                job: job, journal: journal, expected: expected,
                precondition: precondition, using: provider)
        }

        let decision = await TransferReconciliation.decide(
            expected: expected,
            expectedSizeBytes: precondition.sourceSizeBytes,
            expectedChecksum: precondition.sourceChecksum,
            acceptableEvidence: job.requestedVerification,
            asking: provider)

        switch decision {
        case let .alreadyFinished(id):
            // It got there after all. The record is corrected to say so, and
            // nothing is sent again.
            try await journal.resolveOutstanding(
                loose, as: .succeeded,
                because: "the destination confirms \(id) is there and matches what was sent")
            try await journal.recoveryTransition(
                to: .committed, reason: "the file was already at the destination")
            let found = try? await provider.describe(id)
            return TransferOutcome(item: found ?? nil, finalState: .committed, setAsideBecause: nil)

        case let .safeToSendAgain(why, risk):
            guard let resend else {
                // NOTHING IS BEING SENT HERE, so no risk is being taken — only
                // noted, for whoever does send it.
                //
                // The loose end deliberately STAYS. Whoever picks this up later
                // must ask the destination again rather than trusting an answer
                // from minutes or days ago, and leaving the loose end is what
                // forces them to.
                try await journal.recoveryTransition(
                    to: .retryableFailure, reason: "nothing arrived: \(why)")
                return TransferOutcome(
                    item: nil, finalState: .retryableFailure,
                    setAsideBecause: nil, resendRisk: risk)
            }

            // SENDING AGAIN IS NOT AUTOMATICALLY SAFE, even though nothing is
            // there right now.
            //
            // "Nothing is there" is an answer from a service at a moment in
            // time. The request that never answered could still be on its way.
            // Where the file goes to a place we chose, a late arrival simply
            // rewrites the same place and no harm is done. Where the service
            // gives every upload its own identity, a late arrival means two
            // files — so that case needs somebody to have decided the risk is
            // acceptable, rather than the engine deciding for them.
            if risk == .couldLeaveTwoCopies, !acceptingTheRiskOfASecondCopy {
                try await journal.recoveryTransition(
                    to: .retryableFailure,
                    reason: "nothing is there, but this service gives every upload its own "
                        + "identity, so sending again could leave two copies if the original "
                        + "arrives late")
                return TransferOutcome(
                    item: nil, finalState: .retryableFailure,
                    setAsideBecause: "sending again could leave two copies: \(why)",
                    resendRisk: risk)
            }

            try await journal.resolveOutstanding(
                loose, as: .failed,
                because: "the destination confirms nothing arrived: \(why)")
            try await journal.recoveryTransition(to: .transferring, reason: "sending again")

            let item: RemoteItem
            do {
                item = try await journal.attempting("\(loose) (again)") { try await resend() }
            } catch let refusal as ProviderError {
                // A REFUSAL BECAUSE SOMETHING IS ALREADY THERE IS GOOD NEWS.
                //
                // It means the original request landed between our looking and
                // our sending — and that the send was protected against writing
                // over it. That is the eventual-consistency case, answered by
                // the destination itself rather than by a guess.
                guard case .conflict = refusal else { throw refusal }
                try await journal.recoveryTransition(
                    to: .committing,
                    reason: "sending again was refused because the file is already there, so "
                        + "the original request arrived after all")
                try await journal.transition(to: .committed, reason: "finished")
                return TransferOutcome(item: nil, finalState: .committed, setAsideBecause: nil)
            }

            try await journal.transition(to: .finalising, reason: "the destination accepted it")
            try await journal.transition(to: .verifying, reason: "checking what arrived")
            // The SAME check as the ordinary path. An earlier version walked a
            // resend straight through to finished without comparing anything.
            try await checkWhatArrived(item, against: precondition, for: job, journal: journal)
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
            return try await carryOnFromWhereItStopped(
                job: job, journal: journal, expected: expected,
                precondition: precondition, using: provider)
        }
    }

    /// Picks up a job that stopped part-way with nothing left unanswered.
    ///
    /// This happens when a machine dies between recording an upload's outcome
    /// and walking the job forward to finished. There is no uncertainty about
    /// what the destination did — the record says — but the job is stuck in the
    /// middle, and nothing was moving it on.
    private func carryOnFromWhereItStopped(
        job: TransferJob,
        journal: JobJournal,
        expected: ExpectedDestination,
        precondition: TransferPrecondition,
        using provider: any StorageProvider
    ) async throws -> TransferOutcome {
        let state = await journal.state
        guard !state.isTerminal else {
            return TransferOutcome(item: nil, finalState: state, setAsideBecause: nil)
        }
        // Before finishing, still ask the destination. The record says the
        // upload worked; it does not say the file is still there, and a job
        // resumed days later must not take that on trust.
        let decision = await TransferReconciliation.decide(
            expected: expected,
            expectedSizeBytes: precondition.sourceSizeBytes,
            expectedChecksum: precondition.sourceChecksum,
            acceptableEvidence: job.requestedVerification,
            asking: provider)

        switch decision {
        case let .alreadyFinished(id):
            let found = try? await provider.describe(id)
            try await journal.recoveryTransition(
                to: .committed,
                reason: "the record says the upload worked and the destination agrees the "
                    + "file is there and matches")
            return TransferOutcome(item: found ?? nil, finalState: .committed, setAsideBecause: nil)

        case let .safeToSendAgain(why, _):
            // The record says it worked, and the destination says it is not
            // there. Something removed it, or the record is wrong. Either way
            // this is not a case for quietly sending it again.
            try await journal.recoveryTransition(
                to: .retryableFailure,
                reason: "the record says this worked but the destination disagrees (\(why))")
            return TransferOutcome(
                item: nil, finalState: .retryableFailure,
                setAsideBecause: "the record and the destination disagree: \(why)")

        case let .setAsideForAPerson(why):
            try await journal.recoveryTransition(
                to: .retryableFailure, reason: "needs a person: \(why)")
            return TransferOutcome(item: nil, finalState: .retryableFailure, setAsideBecause: why)

        case .nothingWasOutstanding:
            return TransferOutcome(item: nil, finalState: state, setAsideBecause: nil)
        }
    }
}
