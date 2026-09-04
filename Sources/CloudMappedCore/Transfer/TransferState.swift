// =============================================================================
// CloudMapped — TransferState.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Every transfer is always in exactly one of fourteen named states, and only
//   certain moves between them are legal. Writing the legal moves down here
//   means a wrong move is a caught error rather than a corrupted transfer.
//
// DETAILED:
//   §65's durable transfer journal. The states and their ordinary successors are
//   transcribed from docs/TRANSFER_MODEL.md §3.2, which is itself §65 expanded.
//   No other state names are permitted anywhere in code, logs, UI or docs.
//
//   Two states carry the weight:
//
//     `finalising` is where AMBIGUITY lives. A completion call that times out
//     has an unknown outcome — the object may exist, may not, or may exist
//     partially assembled. Every recovery path out of it begins by asking the
//     destination what it holds, NEVER by re-issuing the call (§66).
//
//     `terminalFailure` and `cancelled` are not exits from responsibility. A job
//     may not enter either until any outstanding provider-side effect — an open
//     multipart session, a staging object, a partial local file — has been
//     reconciled or explicitly quarantined. "Give up" must not mean "leave
//     litter at the provider and half a file on disk".
// =============================================================================

/// The fourteen states of the durable transfer journal (§65).
public enum TransferState: String, Sendable, Hashable, CaseIterable, Comparable {
    /// Accepted, persisted, addressable by identifier. Nothing attempted.
    case queued
    /// Preflight (§64) running.
    case validating
    /// Blocked on an `EffectiveCapability` input, a schedule window, or a user
    /// decision.
    case waitingForPolicy
    /// Blocked on reachability or network policy (§59).
    case waitingForNetwork
    /// The source has not reached `UPLOADABLE` (§47).
    case waitingForSourceStability
    /// Bytes moving. Parts, ranges and offsets are journalled as accepted.
    case transferring
    /// The provider-side completion step. **The dangerous one** — see the file
    /// header.
    case finalising
    /// Gathering evidence to the requested verification level (§70).
    case verifying
    /// Making the result durable and visible: the receipt, sync state, staging
    /// release, lease release.
    case committing
    /// Terminal success. A `TransferReceipt` exists (§20).
    case committed
    /// Suspended by the user, a schedule, a resource condition, or
    /// destructive-change protection (§79).
    case paused
    /// Failed with a classification permitting another bounded attempt.
    case retryableFailure
    /// No further automatic attempt. Carries an explainable cause (§83).
    case terminalFailure
    /// Terminal, by user or client.
    case cancelled

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

public extension TransferState {

    /// The states this one may ordinarily move to, per docs/TRANSFER_MODEL.md §3.2.
    ///
    /// "Ordinarily" is deliberate: recovery (§66) may reach a state by a path
    /// this table does not list, but it does so through an explicit recovery
    /// transition that records why — never by silently widening this table.
    var ordinarySuccessors: Set<TransferState> {
        switch self {
        case .queued:
            [.validating, .paused, .cancelled]
        case .validating:
            [.transferring, .waitingForPolicy, .waitingForNetwork,
             .waitingForSourceStability, .retryableFailure, .terminalFailure, .cancelled]
        case .waitingForPolicy:
            [.validating, .paused, .terminalFailure, .cancelled]
        case .waitingForNetwork:
            [.validating, .cancelled]
        case .waitingForSourceStability:
            [.validating, .terminalFailure, .cancelled]
        case .transferring:
            [.finalising, .paused, .retryableFailure, .cancelled]
        case .finalising:
            // Deliberately narrow. There is no direct route to `cancelled`:
            // an outstanding provider-side effect must be reconciled first.
            [.verifying, .retryableFailure]
        case .verifying:
            [.committing, .retryableFailure]
        case .committing:
            [.committed, .retryableFailure]
        case .paused:
            [.validating, .transferring, .cancelled]
        case .retryableFailure:
            [.validating, .terminalFailure, .cancelled]
        case .committed, .terminalFailure, .cancelled:
            []
        }
    }

    /// True when no further transition is permitted.
    var isTerminal: Bool { ordinarySuccessors.isEmpty }

    /// True when entering this state may have left an effect at the provider
    /// whose outcome is not yet known.
    ///
    /// This is what recovery keys on: a job interrupted in one of these states
    /// must ask the destination what it holds before doing anything else. It
    /// must never assume, and must never simply retry (§66).
    var mayHaveOutstandingProviderEffect: Bool {
        switch self {
        case .transferring, .finalising, .committing, .retryableFailure: true
        default: false
        }
    }

    /// True when reaching this state requires that any outstanding provider-side
    /// effect has already been reconciled or quarantined.
    ///
    /// Giving up is not an exit from responsibility.
    var requiresReconciliationBeforeEntry: Bool {
        self == .terminalFailure || self == .cancelled
    }

    /// Whether an ordinary transition to `next` is permitted.
    func canTransition(to next: TransferState) -> Bool {
        ordinarySuccessors.contains(next)
    }
}
