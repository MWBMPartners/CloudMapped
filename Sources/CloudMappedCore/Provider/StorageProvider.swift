// =============================================================================
// CloudMapped — StorageProvider.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   What every storage provider must be able to do, and the vocabulary it uses
//   to explain a failure.
//
// DETAILED:
//   Core defines the provider protocol but implements no transport (ADR-0013).
//   Concrete providers live in the Runtime; the deterministic test providers
//   §152 requires live in CloudMappedTestSupport.
//
//   The error taxonomy matters more than the operations. §39's retry policy,
//   §66's reconciliation and §83's explainability all key off *why* something
//   failed, and a provider that collapses every failure into one generic error
//   makes all three impossible. MeedyaConverter's existing uploader gets this
//   right and is worth copying: it retries 429/500/502/503/504 with bounded
//   backoff and fails FAST on 401/403/404/409, because retrying a permission
//   error is just a slower way to fail.
// =============================================================================

import Foundation

/// Why a provider operation failed, in terms the retry policy can act on.
public enum ProviderError: Error, Sendable, Hashable {
    /// The provider's manifest does not declare this operation. Never retried:
    /// it will not start working.
    case unsupportedOperation(ProviderOperation)
    /// No item with that identifier.
    case notFound(RemoteItemID)
    /// Credentials are missing, expired or rejected. Needs a user, not a retry.
    case authenticationRequired
    /// Permission denied for an otherwise valid request.
    case permissionDenied
    /// Rate limited. `retryAfter` carries the provider's own guidance when it
    /// gave any — §39 requires honouring `Retry-After` rather than guessing.
    case rateLimited(retryAfter: Duration?)
    /// The account is out of space.
    case quotaExceeded
    /// The item exceeds a provider limit (§37). Preflight should have caught
    /// this (§64); reaching it at transfer time is a bug worth surfacing.
    case itemTooLarge(limitInBytes: Int64?)
    /// A name the provider will not accept — reserved, too long, or containing
    /// prohibited characters (§74).
    case invalidName(String)
    /// An item with that name already exists and the provider refuses to
    /// overwrite; or the operation is refused because it would destroy
    /// structure, such as deleting a container that still has contents.
    case conflict(RemoteItemID?)
    /// A continuation token that did not come from this provider, or is
    /// otherwise unusable. Never retried: it will not become valid.
    case invalidPageToken(String)
    /// A transient fault: network, timeout, or a provider 5xx.
    case transient(underlying: String)
    /// The provider returned data that failed verification (§70). Never retried
    /// blindly — §71 governs repair.
    case integrityFailure(detail: String)
    /// The outcome is genuinely unknown — typically a timeout during a
    /// completion step. **This is the dangerous one.** §66 forbids blindly
    /// repeating it; the destination must be asked what it holds.
    case indeterminate(detail: String)
}

public extension ProviderError {
    /// Whether another attempt could plausibly succeed.
    ///
    /// `indeterminate` is deliberately **not** retryable. Retrying an operation
    /// whose outcome is unknown is how duplicates and half-assembled objects
    /// happen; it must be reconciled against the destination first (§66).
    var isRetryable: Bool {
        switch self {
        case .rateLimited, .transient: true
        case .unsupportedOperation, .notFound, .authenticationRequired,
             .permissionDenied, .quotaExceeded, .itemTooLarge, .invalidName,
             .conflict, .invalidPageToken, .integrityFailure, .indeterminate:
            false
        }
    }

    /// Whether resolving this needs a person — a sign-in, more space, a renamed
    /// file. Distinguishing it from a transient fault is what stops CloudMapped
    /// retrying silently against a wall (§83).
    var requiresUserAction: Bool {
        switch self {
        case .authenticationRequired, .permissionDenied, .quotaExceeded,
             .itemTooLarge, .invalidName, .conflict:
            true
        default: false
        }
    }

    /// Whether a provider-side effect may be outstanding, so recovery must
    /// reconcile before doing anything else (§66).
    var requiresReconciliation: Bool {
        if case .indeterminate = self { return true }
        return false
    }

    /// The provider's own retry guidance, when it gave any (§39).
    var retryAfter: Duration? {
        if case let .rateLimited(after) = self { return after }
        return nil
    }
}

/// One page of a container listing (§35's `containers`, and §37's pagination).
public struct ItemPage: Sendable, Hashable {
    public let items: [RemoteItem]
    /// Opaque continuation token. `nil` means this was the last page.
    public let nextPageToken: String?

    public init(items: [RemoteItem], nextPageToken: String? = nil) {
        self.items = items
        self.nextPageToken = nextPageToken
    }
}

/// What a provider reports about space (§35's `quota`).
public struct ProviderQuota: Sendable, Hashable {
    public let usedBytes: Int64?
    public let totalBytes: Int64?

    /// Negative inputs are clamped to zero rather than accepted.
    ///
    /// A byte count is untrusted input: it comes from a provider response
    /// (§160). Cross-review R-003 found that `ProviderQuota(usedBytes: -1,
    /// totalBytes: .max)` TRAPPED on overflow inside `availableBytes` — a
    /// hostile or merely buggy provider could crash the process by reporting a
    /// negative figure.
    public init(usedBytes: Int64?, totalBytes: Int64?) {
        self.usedBytes = usedBytes.map { Swift.max(0, $0) }
        self.totalBytes = totalBytes.map { Swift.max(0, $0) }
    }

    /// Remaining space, when both figures are known. `nil` is normal — many
    /// providers report neither, and §38's conservative fallback applies.
    ///
    /// Uses checked arithmetic and saturates rather than trapping: a provider
    /// reporting nonsense must never be able to halt CloudMapped.
    public var availableBytes: Int64? {
        guard let used = usedBytes, let total = totalBytes else { return nil }
        let (difference, overflowed) = total.subtractingReportingOverflow(used)
        return overflowed ? 0 : Swift.max(0, difference)
    }
}

/// The contract every storage provider satisfies.
///
/// Every method may throw ``ProviderError``. A provider MUST throw
/// ``ProviderError/unsupportedOperation(_:)`` for anything its manifest does
/// not declare, rather than failing arbitrarily — §151's conformance suite
/// verifies exactly that, because "refused cleanly" and "broke" must be
/// distinguishable.
public protocol StorageProvider: Sendable {
    var manifest: ProviderManifest { get }

    /// Lists one page of a container. A `nil` container means the root.
    func listContainer(_ container: RemoteItemID?, pageToken: String?) async throws -> ItemPage

    /// Uploads a payload as a new item.
    ///
    /// Takes a ``PayloadSource`` rather than `Data` so a large object never has
    /// to fit in memory (§67). `maximumChunkBytes` is the CALLER's bound: the
    /// transfer engine decides how much memory it will hold, which is what makes
    /// the guarantee a property of the system rather than a hope about each
    /// provider's good behaviour.
    func upload(
        _ source: any PayloadSource,
        name: String,
        to container: RemoteItemID?,
        maximumChunkBytes: Int
    ) async throws -> RemoteItem

    /// Downloads an item, optionally a byte range (§68).
    ///
    /// A provider that does not declare `.ranges` must throw
    /// ``ProviderError/unsupportedOperation(_:)`` when given a range rather than
    /// quietly returning the whole object — silently ignoring a range turns a
    /// resumed transfer into a corrupted one.
    func download(_ item: RemoteItemID, range: ByteRange?) async throws -> PayloadStream

    /// Renames an item in place.
    func rename(_ item: RemoteItemID, to newName: String) async throws -> RemoteItem

    /// Deletes an item.
    func delete(_ item: RemoteItemID) async throws

    /// Creates a container.
    func createContainer(named name: String, in parent: RemoteItemID?) async throws -> RemoteItem

    /// Reports quota.
    func quota() async throws -> ProviderQuota
}
