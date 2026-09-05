// =============================================================================
// CloudMapped — TransferReceipt.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Durable proof of what a finished transfer actually did, which the
//   application that asked for it can keep.
//
// DETAILED:
//   §20's transfer receipt. Deliberately SEPARATE from the journal (§65):
//   the journal is CloudMapped's own operational record, with different
//   compaction, retention and privacy rules. Conflating them would either bloat
//   the receipt with internal state or lose the audit trail when the journal is
//   compacted.
//
//   The receipt records HOW a transfer was verified, not merely that it
//   finished. "Uploaded" and "uploaded and proven intact" are different claims,
//   and MeedyaConverter's shipping uploader — which reports success with
//   `verified: false` — is what the first claim looks like on its own.
// =============================================================================

import Foundation

/// How thoroughly a transfer was verified (§70).
public enum VerificationLevel: String, Sendable, Hashable, CaseIterable, Comparable {
    /// The provider's own recommendation for this operation.
    case automatic
    /// Size only. The weakest claim that is still a claim.
    case basic
    /// Size plus a provider-supplied validator such as an ETag.
    case standard
    /// A cryptographic digest computed over the content.
    case strong
    /// Digest plus a read-back of what was actually stored.
    case maximum

    private var rank: Int {
        switch self {
        case .automatic: 0
        case .basic: 1
        case .standard: 2
        case .strong: 3
        case .maximum: 4
        }
    }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }

    /// Whether this level proves the CONTENT arrived intact, as opposed to
    /// proving only that something of the right shape exists.
    ///
    /// §70's evidence types are not interchangeable: a matching size says
    /// almost nothing, and an ETag is a provider's opinion about its own
    /// storage rather than a check on the bytes CloudMapped sent.
    public var provesContentIntegrity: Bool { self >= .strong }
}

/// Which backend actually moved the bytes (§101).
public enum TransferExecutorKind: String, Sendable, Hashable, CaseIterable {
    case native
    case rclone
    case rsync
    case fxp
    case providerServerSide
    case peerToPeer
    case relay
}

/// The route the planner chose (§85).
public enum TransferRoute: String, Sendable, Hashable, CaseIterable {
    case providerServerSideCopy
    case providerRemoteIngest
    case directServerToServer
    case directPeerToPeer
    case encryptedRelay
    case localRelay

    /// Whether the bytes passed through this machine.
    ///
    /// §84 says not to relay locally unnecessarily, and §86 lets a user
    /// prioritise minimising local bandwidth — both need this answerable from
    /// the receipt rather than inferred.
    public var usedLocalBandwidth: Bool { self == .localRelay }
}

/// How a transfer ended.
public enum TransferOutcome: String, Sendable, Hashable, CaseIterable {
    case committed
    case cancelled
    case failed
}

/// Durable evidence of a completed transfer (§20).
public struct TransferReceipt: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let client: ClientApplicationID?
    /// The source item's CloudMapped identity, not its path (§73).
    public let sourceItem: UUID?
    /// The source's content generation at the moment it was read. This is what
    /// makes the receipt meaningful later: it says which version was
    /// transferred, so a subsequent local edit cannot be mistaken for a failed
    /// upload.
    public let sourceContentGeneration: Generation?
    public let destinationEndpoint: UUID
    public let destinationRemoteID: RemoteItemID?
    public let transferredBytes: Int64
    public let route: TransferRoute
    public let executor: TransferExecutorKind
    public let verification: VerificationLevel
    /// The digest, when the verification level produced one. Absent at `basic`
    /// and often at `standard`, which is normal rather than a failure.
    public let checksum: String?
    public let startedAt: Date
    public let completedAt: Date
    public let outcome: TransferOutcome

    public init(
        id: UUID,
        client: ClientApplicationID?,
        sourceItem: UUID?,
        sourceContentGeneration: Generation?,
        destinationEndpoint: UUID,
        destinationRemoteID: RemoteItemID?,
        transferredBytes: Int64,
        route: TransferRoute,
        executor: TransferExecutorKind,
        verification: VerificationLevel,
        checksum: String?,
        startedAt: Date,
        completedAt: Date,
        outcome: TransferOutcome
    ) {
        self.id = id
        self.client = client
        self.sourceItem = sourceItem
        self.sourceContentGeneration = sourceContentGeneration
        self.destinationEndpoint = destinationEndpoint
        self.destinationRemoteID = destinationRemoteID
        self.transferredBytes = transferredBytes
        self.route = route
        self.executor = executor
        self.verification = verification
        self.checksum = checksum
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.outcome = outcome
    }

    public var duration: TimeInterval { completedAt.timeIntervalSince(startedAt) }

    /// Whether this receipt carries complete, usable verification evidence.
    ///
    /// Deliberately NOT named "safe to delete": a receipt is a HISTORICAL
    /// record, and history cannot authorise a present-tense destructive act.
    /// Cross-review R-004 found the earlier property returning `true` for a
    /// receipt with an EMPTY checksum string, no source identity, no source
    /// generation and no destination identifier — a non-nil string proved
    /// nothing.
    public var hasCompleteVerificationEvidence: Bool {
        outcome == .committed
            && verification.provesContentIntegrity
            && !(checksum ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && sourceItem != nil
            && sourceContentGeneration != nil
            && destinationRemoteID != nil
    }

    /// Whether deleting the local source is authorised RIGHT NOW.
    ///
    /// §254 forbids trading data safety for convenience, and "delete local
    /// after upload" is the single most destructive thing CloudMapped will
    /// offer. Three things must hold together, and the third is why this is a
    /// function rather than a property:
    ///
    /// 1. the transfer committed;
    /// 2. it was verified strongly enough to prove the content arrived, with a
    ///    digest actually recorded — a size match says almost nothing and an
    ///    ETag is a provider's opinion about its own storage;
    /// 3. **the source has not changed since.** A receipt proving generation G1
    ///    was uploaded says nothing about a source now at G2, and deleting on
    ///    the strength of it destroys the user's only copy of the newer content.
    ///
    /// MeedyaConverter offers this option today with no verification at all
    /// behind it, which is the combination this exists to make impossible.
    public func authorisesDeletingSource(
        currentItem: UUID,
        currentGeneration: Generation
    ) -> Bool {
        hasCompleteVerificationEvidence
            && sourceItem == currentItem
            && sourceContentGeneration == currentGeneration
    }
}
