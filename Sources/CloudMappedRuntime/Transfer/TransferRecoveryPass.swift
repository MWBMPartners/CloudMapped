// =============================================================================
// CloudMapped — TransferRecoveryPass.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// WHAT THIS IS, IN PLAIN WORDS
//   The thing that runs when CloudMapped starts up and asks: what was I in the
//   middle of when I stopped?
//
//   Everything else in the transfer machinery deals with one job. This is the
//   sweep across all of them. It reads the list of unfinished work, takes each
//   one so nothing else can pick it up as well, reads its record, asks the
//   destination what actually happened, and either finishes it, gets it ready to
//   try again, or sets it aside for a person.
//
// WHY IT RUNS BEFORE ANY NEW WORK
//   New work started while old work is unresolved competes with it for the same
//   destinations and the same names. A new upload of "report.pdf" starting while
//   an interrupted one is still unaccounted for is how two copies happen. So the
//   sweep completes first, and only then are new jobs admitted (§65's recovery
//   obligation on reboot).
//
// WHAT IT NEVER DOES
//   It never deletes anything. It never sends anything without an answer from
//   the destination first. And it never quietly gives up on a job — a job it
//   cannot resolve is reported, so a person can see there is something to look
//   at rather than finding out months later that a file was never stored.
// =============================================================================

import Foundation
import CloudMappedCore

/// What happened to one job during the sweep.
public struct RecoveredTransfer: Sendable {
    public let job: UUID
    public let outcome: Outcome

    public enum Outcome: Sendable, CustomStringConvertible {
        /// It had in fact finished; the record now says so.
        case finished
        /// Nothing arrived, and it is ready to be sent again. The risk says what
        /// sending it again would cost if the original request turns up late.
        case readyToTryAgain(risk: ResendRisk?)
        /// Somebody has to look at this. Nothing at the destination was touched.
        case needsAPerson(String)
        /// Another part of the app is already dealing with it.
        case somebodyElseHasIt
        /// The job's own record could not be read, so nothing was decided.
        case recordUnreadable(String)

        public var description: String {
            switch self {
            case .finished: "finished after all"
            case let .readyToTryAgain(risk):
                risk == .couldLeaveTwoCopies
                    ? "ready to try again, but sending again could leave two copies"
                    : "ready to try again"
            case let .needsAPerson(why): "needs a person: \(why)"
            case .somebodyElseHasIt: "another part of the app is dealing with it"
            case let .recordUnreadable(why): "its record could not be read: \(why)"
            }
        }
    }

    /// Whether this one needs somebody's attention.
    public var needsAttention: Bool {
        switch outcome {
        case .needsAPerson, .recordUnreadable: true
        case .finished, .readyToTryAgain, .somebodyElseHasIt: false
        }
    }
}

/// The startup sweep over everything that was left unfinished.
public struct TransferRecoveryPass: Sendable {

    private let register: TransferRegister
    private let leases: JobLeases
    private let engine: TransferEngine
    /// How to open a job's written record, given where the register says it is.
    private let openJournal: @Sendable (UUID, String) throws -> JobJournal
    /// How to reach the service a job was talking to.
    private let providerFor: @Sendable (UUID) async throws -> any StorageProvider

    public init(
        register: TransferRegister,
        leases: JobLeases,
        engine: TransferEngine,
        openJournal: @escaping @Sendable (UUID, String) throws -> JobJournal,
        providerFor: @escaping @Sendable (UUID) async throws -> any StorageProvider
    ) {
        self.register = register
        self.leases = leases
        self.engine = engine
        self.openJournal = openJournal
        self.providerFor = providerFor
    }

    /// Goes through everything that was unfinished and resolves what it can.
    ///
    /// Deliberately returns a result for EVERY job it looked at, including the
    /// ones it could not resolve. A sweep that silently skipped the awkward
    /// cases would leave a user believing their files were stored when some of
    /// them are not — which is the failure this whole design exists to prevent.
    public func run() async throws -> [RecoveredTransfer] {
        let unfinished = try await register.unfinished()
        var results: [RecoveredTransfer] = []
        for transfer in unfinished {
            results.append(await resolve(transfer))
        }
        return results
    }

    private func resolve(_ transfer: RegisteredTransfer) async -> RecoveredTransfer {
        // Take it first. If another part of the app already has it, leave it
        // alone — two of us working on one job is the thing to avoid, and it is
        // not an error that it is busy.
        let claim: JobClaim
        do {
            claim = try await leases.claim(transfer.job)
        } catch is LeaseRefusal {
            return RecoveredTransfer(job: transfer.job, outcome: .somebodyElseHasIt)
        } catch {
            return RecoveredTransfer(
                job: transfer.job, outcome: .recordUnreadable("could not take it on: \(error)"))
        }

        // A DOWNLOAD IS NOT RESOLVED FROM THE FAR END.
        //
        // Reconciliation asks the destination what it holds, which is the right
        // question for an upload and the wrong one for a download: the file at
        // the far end is untouched and matches perfectly, so the job would be
        // recorded as finished while the local copy is half-written. The list
        // does not record where that local copy is, so there is nothing here to
        // check it against either. Cross-review R-009.
        //
        // The ordinary download entry point resumes correctly when it is run
        // again, so the honest thing is to leave it ready for that and claim
        // nothing.
        guard transfer.operation != .download else {
            try? await register.setState(.retryableFailure, for: transfer.job)
            try? await leases.release(claim)
            return RecoveredTransfer(
                job: transfer.job, outcome: .readyToTryAgain(risk: .repeatingIsHarmless))
        }

        let journal: JobJournal
        do {
            journal = try openJournal(transfer.job, transfer.journalPath)
        } catch {
            // A record that cannot be read is NOT a reason to start again from
            // scratch. Something was attempted, and repeating it blindly is
            // exactly what §66 forbids. It is reported and left alone (§156).
            try? await register.setAside(
                transfer.job,
                because: "the job's own written record could not be read (\(error)). Nothing "
                    + "was sent and nothing was removed: something WAS attempted, and repeating "
                    + "it without knowing what happened is what causes duplicates (§66, §156).")
            try? await leases.release(claim)
            return RecoveredTransfer(job: transfer.job, outcome: .recordUnreadable("\(error)"))
        }
        guard let destination = transfer.expectedDestination else {
            let why = "the list does not say where this file was going, so there is nothing "
                + "to ask the destination about"
            try? await register.setAside(transfer.job, because: why)
            try? await leases.release(claim)
            return RecoveredTransfer(job: transfer.job, outcome: .needsAPerson(why))
        }

        let provider: any StorageProvider
        do {
            provider = try await providerFor(transfer.connection)
        } catch {
            // NOT set aside. Being unable to reach a service is very likely
            // temporary — no internet, a laptop just woken — and writing the job
            // off for a person to look at would turn a five-minute outage into a
            // pile of manual work.
            try? await leases.release(claim)
            return RecoveredTransfer(job: transfer.job, outcome: .needsAPerson(
                "could not reach the service this job was talking to: \(error)"))
        }

        // Confirm we still hold the job. Reading a record and reaching a service
        // both take time, and a job can be taken over in between.
        var held = claim
        do {
            held = try await leases.confirmStillOurs(claim)
        } catch {
            await journal.close()
            return RecoveredTransfer(job: transfer.job, outcome: .somebodyElseHasIt)
        }

        let job = TransferJob(
            id: transfer.job, operation: transfer.operation,
            source: transfer.connection, destination: transfer.connection,
            priority: .normal, requestedVerification: transfer.verification,
            createdAt: transfer.createdAt)

        // Everything the checks need, rebuilt from what was written down.
        // `sourceIsStable` is true because the question — is the local file still
        // being written? — belongs to starting a transfer, not to working out
        // what an earlier one did.
        let precondition = TransferPrecondition(
            capability: Self.alreadyDecided(for: job),
            sourceIsStable: true,
            sourceSizeBytes: transfer.sourceSizeBytes,
            sourceChecksum: transfer.sourceChecksum)

        do {
            // Deliberately NO resend closure. This sweep works out what
            // happened; it does not move bytes. Sending again needs the source
            // file, which the sweep does not have — and, more importantly, it
            // should be a decision the transfer queue makes with everything else
            // it knows, not a side effect of tidying up at startup.
            let outcome = try await engine.resumeAfterInterruption(
                job: job, journal: journal, expected: destination,
                precondition: precondition, using: provider)

            // ASKING THE FAR END TAKES TIME, AND A JOB CAN BE TAKEN OVER WHILE
            // IT DOES. Confirming ownership again before writing anything down
            // is what stops two processes recording competing conclusions about
            // the same job. Cross-review R-009.
            do {
                _ = try await leases.confirmStillOurs(held)
            } catch {
                await journal.close()
                return RecoveredTransfer(job: transfer.job, outcome: .somebodyElseHasIt)
            }

            if let why = outcome.setAsideBecause {
                await journal.close()
                return await handOver(transfer, claim: held, because: why)
            }

            // The state is written down BEFORE saying what happened, and a
            // failure to write it is reported rather than swallowed. Reporting
            // a job as finished while the list still says otherwise means the
            // next startup picks it up again — and the two records disagreeing
            // is exactly the drift that makes an incident unexplainable.
            let settled: TransferState = outcome.finalState
            do {
                try await register.setState(settled, for: transfer.job)
            } catch {
                await journal.close()
                try? await leases.release(held)
                return RecoveredTransfer(job: transfer.job, outcome: .recordUnreadable(
                    "the job was resolved as \(settled.rawValue) but that could not be written "
                    + "down (\(error)), so the two records now disagree"))
            }
            await journal.close()
            try? await leases.release(held)
            return settled == .committed
                ? RecoveredTransfer(job: transfer.job, outcome: .finished)
                : RecoveredTransfer(job: transfer.job,
                                    outcome: .readyToTryAgain(risk: outcome.resendRisk))
        } catch {
            await journal.close()
            return await handOver(transfer, claim: held, because: "\(error)")
        }
    }

    /// Writes down that a job needs a person, and lets go of it.
    ///
    /// Written down rather than merely reported, so the next startup does not
    /// ask the destination the same question, reach the same conclusion and
    /// report it again for ever — and so the list of files CloudMapped has given
    /// up on is somewhere a person can actually see it. Letting go of the job
    /// matters too: whoever deals with it needs to be able to take it.
    private func handOver(
        _ transfer: RegisteredTransfer, claim: JobClaim, because why: String
    ) async -> RecoveredTransfer {
        do {
            try await register.setAside(transfer.job, because: why)
        } catch {
            // Saying a job needs a person while the durable record still has it
            // queued for automatic recovery means the next startup picks it up
            // again and nobody is ever told. Reported honestly instead.
            try? await leases.release(claim)
            return RecoveredTransfer(job: transfer.job, outcome: .recordUnreadable(
                "this job needs a person (\(why)) but that could not be written down "
                + "(\(error)), so nothing will remember to ask"))
        }
        try? await leases.release(claim)
        return RecoveredTransfer(job: transfer.job, outcome: .needsAPerson(why))
    }

    /// The capability question was already answered when the job was created.
    ///
    /// Re-asking it here would need the whole four-layer decision rebuilt from
    /// records that do not exist yet, and getting a NO would be worse than
    /// useless: it would refuse to work out what happened to a file that has
    /// already been sent. Working out what happened is not a new use of a
    /// capability — it is finishing one that was already permitted.
    private static func alreadyDecided(for job: TransferJob) -> CapabilityDecision {
        CapabilityDecision(
            name: CapabilityName("transfer.recovery.\(job.operation.rawValue)"),
            verdicts: CapabilityLayer.allCases.map {
                LayerVerdict(layer: $0, raw: .allow, resolved: .allow)
            })
    }
}
