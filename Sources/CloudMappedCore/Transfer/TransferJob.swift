// =============================================================================
// CloudMapped — TransferJob.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   A unit of work: move this thing to that place, with these expectations
//   about verification and how careful to be.
//
// DETAILED:
//   §230's `TransferJob` and `TransferOperation`, plus §64's preflight. A job is
//   the durable INTENT; the journal (§65) records what happened to it, and the
//   receipt (§20) records what it finally did.
//
//   §64's preflight exists so a transfer fails EARLY and legibly rather than
//   half-way through a write. Every check it performs is one that would
//   otherwise surface as a partial upload, an orphaned multipart session, or a
//   file the user believes is safe and is not.
// =============================================================================

import Foundation

/// What a job is trying to do (§76's operations, narrowed to a single transfer).
public enum TransferOperation: String, Sendable, Hashable, CaseIterable {
    case upload, download
    /// Provider to provider, without relaying locally where possible (§84).
    case copyBetweenEndpoints
    case move
    case delete
}

/// How urgently a job should be scheduled (§63).
public enum TransferPriority: String, Sendable, Hashable, CaseIterable, Comparable {
    /// A user is waiting — a save through the File Provider, an explicit action.
    case interactive
    case normal
    case background
    /// Housekeeping: verification sweeps, repair, reconciliation.
    case maintenance

    private var rank: Int {
        switch self {
        case .interactive: 0
        case .normal: 1
        case .background: 2
        case .maintenance: 3
        }
    }
    /// Lower rank sorts first, so `<` means "runs sooner".
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

/// A durable unit of transfer work (§230).
public struct TransferJob: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let operation: TransferOperation
    public let source: UUID
    public let destination: UUID
    /// Which application asked. `nil` means CloudMapped itself.
    public let client: ClientApplicationID?
    public let priority: TransferPriority
    /// The verification the caller asked for. The engine may apply a STRONGER
    /// level than requested but never a weaker one — §70's levels are a floor,
    /// not a target, because silently verifying less than asked is the failure
    /// mode that matters.
    public let requestedVerification: VerificationLevel
    public let createdAt: Date

    public init(
        id: UUID, operation: TransferOperation, source: UUID, destination: UUID,
        client: ClientApplicationID? = nil, priority: TransferPriority = .normal,
        requestedVerification: VerificationLevel = .automatic, createdAt: Date
    ) {
        self.id = id
        self.operation = operation
        self.source = source
        self.destination = destination
        self.client = client
        self.priority = priority
        self.requestedVerification = requestedVerification
        self.createdAt = createdAt
    }

    /// Whether a level satisfies what this job asked for.
    ///
    /// `.automatic` defers to the provider's recommendation and so accepts any
    /// level; every other request is a floor.
    public func isVerificationSufficient(_ achieved: VerificationLevel) -> Bool {
        requestedVerification == .automatic || achieved >= requestedVerification
    }
}

/// A reason a job cannot start (§64).
public enum PreflightFailure: Sendable, Hashable, CustomStringConvertible {
    case sourceUnstable
    case credentialsMissing(endpoint: UUID)
    case capabilityDenied(CapabilityName, layers: [CapabilityLayer])
    case itemTooLarge(size: Int64, limit: Int64)
    case insufficientQuota(needed: Int64, available: Int64)
    case insufficientLocalSpace(needed: Int64, available: Int64)
    case providerUnavailable(ProviderIdentifier, ProviderSupportState)
    case sourceAndDestinationIdentical

    public var description: String {
        switch self {
        case .sourceUnstable:
            "the source is still being written; uploading now would capture a partial file (§47)"
        case let .credentialsMissing(endpoint):
            "no credentials are available for endpoint \(endpoint)"
        case let .capabilityDenied(name, layers):
            "\(name) was denied by \(layers.map(\.rawValue).joined(separator: ", "))"
        case let .itemTooLarge(size, limit):
            "the item is \(size) bytes but the provider accepts at most \(limit)"
        case let .insufficientQuota(needed, available):
            "needs \(needed) bytes but only \(available) remain at the destination"
        case let .insufficientLocalSpace(needed, available):
            "needs \(needed) bytes of local staging but only \(available) are free"
        case let .providerUnavailable(id, state):
            "provider \(id) is \(state.rawValue) and cannot accept this operation"
        case .sourceAndDestinationIdentical:
            "the source and destination are the same endpoint"
        }
    }
}

/// §64's preflight.
///
/// Every check here is one that would otherwise surface as a partial upload, an
/// orphaned session, or a file the user believes is safe and is not. Failing
/// early is not merely tidier — §71's repair and §66's reconciliation are far
/// more expensive than refusing to start.
public enum TransferPreflight {

    /// Runs every applicable check and returns ALL failures.
    ///
    /// Deliberately not short-circuiting: a user fixing one problem only to hit
    /// the next is a worse experience than being told both, and §83 requires
    /// CloudMapped to explain itself properly.
    public static func check(
        job: TransferJob,
        capability: CapabilityDecision,
        sourceIsStable: Bool,
        sourceSizeBytes: Int64?,
        destinationCredentialsAvailable: Bool,
        providerLimitBytes: Int64?,
        destinationAvailableBytes: Int64?,
        localStagingAvailableBytes: Int64?
    ) -> [PreflightFailure] {
        var failures: [PreflightFailure] = []

        if job.source == job.destination {
            failures.append(.sourceAndDestinationIdentical)
        }
        if !capability.isAllowed {
            failures.append(.capabilityDenied(capability.name, layers: capability.denyingLayers))
        }
        if !sourceIsStable {
            failures.append(.sourceUnstable)
        }
        if !destinationCredentialsAvailable {
            failures.append(.credentialsMissing(endpoint: job.destination))
        }
        if let size = sourceSizeBytes {
            if let limit = providerLimitBytes, size > limit {
                failures.append(.itemTooLarge(size: size, limit: limit))
            }
            if let available = destinationAvailableBytes, size > available {
                failures.append(.insufficientQuota(needed: size, available: available))
            }
            if let staging = localStagingAvailableBytes, size > staging {
                failures.append(.insufficientLocalSpace(needed: size, available: staging))
            }
        }
        return failures
    }
}
