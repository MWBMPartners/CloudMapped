// =============================================================================
// CloudMapped — MockProvider.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   A pretend storage provider that behaves exactly the same way every time you
//   run it, and that can be told to misbehave on purpose.
//
// DETAILED:
//   §231 requires a deterministic MockProvider BEFORE relying on any real
//   provider, and §152 requires a family of deliberately hostile providers.
//   This is the substrate for §151 conformance, §170 fault injection and §169
//   crash testing.
//
//   DETERMINISM IS THE WHOLE POINT. There is no clock, no randomness and no
//   ambient state. Faults are scheduled by call index, so "the third upload
//   fails with a 429" means exactly that, on every machine, in every run. A
//   flaky test provider would be worse than none: it would teach the team to
//   ignore red.
//
//   D-009 gives this a second job. S3 and SFTP now ship before Bunkr, which
//   creates a real risk that S3's assumptions — rename, delete, checksums,
//   nested folders — quietly become load-bearing in the model. MockProvider is
//   the designated guard: `.uploadOnly` models a provider with none of them, and
//   the conformance suite runs against it too.
// =============================================================================

import Foundation
import CryptoKit
import CloudMappedCore

/// A deterministic in-memory provider (§231).
public actor MockProvider: StorageProvider {

    // MARK: - Shape

    /// When in an operation's lifetime a fault fires.
    ///
    /// This distinction is the whole point of the type. A fault that fires
    /// BEFORE the mutation means nothing was stored — which is the *easy* case,
    /// because there is nothing to reconcile.
    ///
    /// The dangerous case is the other one: **the destination committed the
    /// object and the caller never learned it.** That is what `finalising`
    /// models (§65), what §66's reconciliation exists for, and what ADR-0008
    /// calls the ambiguity recovery must resolve by asking the destination what
    /// it holds rather than re-issuing the call. Without this phase it could not
    /// be simulated at all, so the most safety-critical recovery path in the
    /// product had no test. Cross-review R-003 finding 12.
    public enum FaultPhase: String, Sendable, Hashable, CaseIterable {
        /// Fails before any state changes. Nothing was stored.
        case beforeMutation
        /// The mutation SUCCEEDS, then the call fails. The provider holds the
        /// object; the caller sees an error and does not know that.
        case afterMutationBeforeResponse
    }

    /// A scheduled fault: the Nth call to `operation` fails with `error`.
    ///
    /// Indexed by call, not by time, so behaviour never depends on scheduling.
    public struct Fault: Sendable, Hashable {
        public let operation: ProviderOperation
        /// Zero-based index of the call to fail.
        public let callIndex: Int
        public let error: ProviderError
        public let phase: FaultPhase

        public init(
            operation: ProviderOperation,
            callIndex: Int,
            error: ProviderError,
            phase: FaultPhase = .beforeMutation
        ) {
            self.operation = operation
            self.callIndex = callIndex
            self.error = error
            self.phase = phase
        }
    }

    public struct Configuration: Sendable {
        public var manifest: ProviderManifest
        /// Items returned per listing page. Small values are deliberate: §151
        /// requires pagination be exercised, and a provider that only ever
        /// returns one page never tests the caller's paging loop.
        public var pageSize: Int
        public var faults: [Fault]
        /// Simulated per-call latency. Zero by default — a test that sleeps is
        /// a test nobody runs. `SlowProvider` sets it deliberately.
        public var latency: Duration
        public var totalQuotaBytes: Int64?
        /// Maximum accepted item size (§37). Exceeding it throws
        /// `itemTooLarge`, which preflight (§64) should have caught first.
        public var maximumItemBytes: Int64?

        public init(
            manifest: ProviderManifest,
            pageSize: Int = 3,
            faults: [Fault] = [],
            latency: Duration = .zero,
            totalQuotaBytes: Int64? = 1_000_000,
            maximumItemBytes: Int64? = nil
        ) {
            precondition(pageSize > 0, "MockProvider pageSize must be positive; \(pageSize) would never advance a listing")
            self.manifest = manifest
            self.pageSize = pageSize
            self.faults = faults
            self.latency = latency
            self.totalQuotaBytes = totalQuotaBytes
            self.maximumItemBytes = maximumItemBytes
        }
    }

    // MARK: - Ready-made shapes

    /// A capable, well-behaved provider. Roughly S3-shaped.
    ///
    /// Deliberately declares ONLY what `StorageProvider` can actually express.
    /// An earlier version advertised `.move`, `.multipart`, `.resumableUpload`
    /// and `.resumableDownload`, for which the protocol exposes no operations —
    /// so no caller could exercise them and the conformance suite could not
    /// verify them. Cross-review R-003 caught it. A manifest that promises what
    /// cannot be called is a lie the type system will not catch, so those
    /// capabilities return only when their operations do (issue #59).
    public static func fullyCapableManifest(id: ProviderIdentifier = "mock") -> ProviderManifest {
        ProviderManifest(
            id: id,
            displayName: "Mock",
            supportedOperations: [
                .upload, .download, .rename, .delete,
                .containers, .nestedFolders,
                .ranges,
                .remoteChecksum, .quota
            ],
            apiProvenance: .officialDocumented,
            supportState: .supported
        )
    }

    /// **The D-009 guard.** An upload-only service with no rename, no delete, no
    /// checksums and no nested folders — the shape §31 requires the
    /// architecture to accommodate and that an S3-first design is most likely
    /// to quietly break.
    public static func uploadOnlyManifest(id: ProviderIdentifier = "uploadonly") -> ProviderManifest {
        ProviderManifest(
            id: id,
            displayName: "Upload Only",
            supportedOperations: [.upload, .containers],
            apiProvenance: .reverseEngineered,
            supportState: .experimental
        )
    }

    // MARK: - State

    private let configuration: Configuration
    private let connectionID: UUID
    /// Deterministic identifier issuance. No UUID randomness: the Nth item
    /// created always has the same identifier, so a failing test is reproducible.
    private var nextSequence: Int = 0
    private var callCounts: [ProviderOperation: Int] = [:]
    private var items: [RemoteItemID: RemoteItem] = [:]
    private var contents: [RemoteItemID: Data] = [:]

    public nonisolated var manifest: ProviderManifest { configuration.manifest }

    public init(configuration: Configuration, connectionID: UUID = UUID(uuidString: "00000000-0000-0000-0000-0000000000C0")!) {
        // Configuration is a mutable struct, so a caller can construct a valid
        // one and then assign pageSize = 0, bypassing the initialiser's guard —
        // producing a listing that returns the same continuation token forever
        // (R-004 finding 14). Revalidate here, where it cannot be bypassed.
        precondition(configuration.pageSize > 0,
                     "MockProvider pageSize must be positive; \(configuration.pageSize) would never advance a listing")
        self.configuration = configuration
        self.connectionID = connectionID
    }

    public init(manifest: ProviderManifest) {
        self.init(configuration: Configuration(manifest: manifest))
    }

    // MARK: - Determinism helpers

    /// Deterministic UUIDs: item N is always the same UUID.
    private func nextIdentity() -> (UUID, RemoteItemID) {
        let n = nextSequence
        nextSequence += 1
        // `%d` formats a C int, not a Swift Int — a large sequence would have
        // truncated, produced negative text and trapped the force-unwrap, or
        // repeated a UUID. Found by cross-review R-003. `%012llu` over UInt64
        // is exact, and the exhaustion policy is explicit rather than latent.
        precondition(n < 1_000_000_000_000, "MockProvider identifier space exhausted at \(n)")
        let uuid = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012llu", UInt64(n)))!
        // Zero-padded so lexicographic order matches creation order; otherwise
        // `item-10` sorts before `item-2` and paging order surprises callers.
        return (uuid, RemoteItemID(String(format: "item-%012llu", UInt64(n))))
    }

    /// Enforces the manifest, then any scheduled fault, then latency.
    ///
    /// Order matters: an unsupported operation is refused BEFORE a fault is
    /// consumed, because §151 requires unsupported operations to fail cleanly
    /// and predictably regardless of what else is scheduled.
    /// Returns the zero-based index of THIS call.
    ///
    /// Returning the index matters: with non-zero latency the actor suspends,
    /// and two concurrent renames could both increment the counter before
    /// either resumed, then both read the same final value and issue identical
    /// metadata generations — making `metadataDiffers` wrongly report `false`.
    /// Cross-review R-003 found this. Each caller now carries its own ticket
    /// across the suspension.
    @discardableResult
    private func begin(_ operation: ProviderOperation, mutating: Bool = false) async throws -> Int {
        guard configuration.manifest.supports(operation) else {
            throw ProviderError.unsupportedOperation(operation)
        }
        // §178: a capability may be declared while the lifecycle state forbids
        // using it for mutation. `containers` covers both listing and creation,
        // so the operation name alone cannot decide this — the call site says
        // whether it is mutating.
        if mutating, !configuration.manifest.supportState.permitsWrites {
            throw ProviderError.permissionDenied
        }
        let index = callCounts[operation, default: 0]
        callCounts[operation] = index + 1

        if let fault = configuration.faults.first(where: {
            $0.operation == operation && $0.callIndex == index && $0.phase == .beforeMutation
        }) {
            throw fault.error
        }
        if configuration.latency > .zero {
            // Cancellation is propagated, not swallowed: a cancelled upload
            // must not proceed to mutate state.
            try await Task.sleep(for: configuration.latency)
        }
        return index
    }

    /// Fires a fault scheduled for AFTER the mutation has been applied.
    ///
    /// Call sites invoke this once state has changed but before returning, so
    /// the provider genuinely holds the result while the caller sees a failure.
    private func afterMutation(_ operation: ProviderOperation, _ ticket: Int) throws {
        if let fault = configuration.faults.first(where: {
            $0.operation == operation && $0.callIndex == ticket && $0.phase == .afterMutationBeforeResponse
        }) {
            throw fault.error
        }
    }

    private func checksum(_ data: Data) -> String? {
        guard configuration.manifest.supports(.remoteChecksum) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private var usedBytes: Int64 { contents.values.reduce(0) { $0 + Int64($1.count) } }

    // MARK: - StorageProvider

    /// Answers "what is at this location?".
    ///
    /// Deliberately NOT gated on any declared capability, and deliberately not
    /// affected by the fault injection above. A transfer engine recovering from
    /// an interruption asks this question to avoid repeating work whose outcome
    /// it does not know; a version of it that could itself fail arbitrarily
    /// would make recovery impossible to reason about.
    public func describe(_ item: RemoteItemID) async throws -> RemoteItem? {
        items[item]
    }

    public func listContainer(_ container: RemoteItemID?, pageToken: String?) async throws -> ItemPage {
        try await begin(.containers)
        if let container { try requireContainer(container) }

        // A malformed or negative token used to restart silently at zero, and
        // "-1" produced an invalid array index. It is now refused: a token that
        // did not come from this provider is an error, not a fresh start.
        var offset = 0
        if let pageToken {
            guard let parsed = Int(pageToken), parsed >= 0 else {
                throw ProviderError.invalidPageToken(pageToken)
            }
            offset = parsed
        }

        let children = items.values
            .filter { $0.parentRemoteID == container }
            .sorted { $0.remoteID.rawValue < $1.remoteID.rawValue }   // stable order

        guard offset <= children.count else { throw ProviderError.invalidPageToken(pageToken ?? "") }
        // Computed from the remaining count so `offset + pageSize` cannot overflow.
        let take = min(configuration.pageSize, children.count - offset)
        let slice = Array(children[offset..<(offset + take)])
        let next = offset + take
        return ItemPage(items: slice, nextPageToken: next < children.count ? String(next) : nil)
    }

    /// A parent must exist and must actually be a container.
    ///
    /// Without this, an upload beneath a nonexistent identifier succeeded and a
    /// FILE could serve as a parent, producing items unreachable by any listing
    /// while still consuming quota. Cross-review R-003.
    private func requireContainer(_ id: RemoteItemID) throws {
        guard let parent = items[id] else { throw ProviderError.notFound(id) }
        guard parent.kind == .container else { throw ProviderError.conflict(id) }
    }

    public func upload(
        _ source: any PayloadSource,
        name: String,
        to container: RemoteItemID?,
        maximumChunkBytes: Int = 64 * 1024
    ) async throws -> RemoteItem {
        let ticket = try await begin(.upload, mutating: true)
        if name.isEmpty { throw ProviderError.invalidName(name) }

        // Read the source in bounded chunks, exactly as a real provider would.
        // Reading it whole here would let a mock pass tests that a streaming
        // provider then fails.
        var data = Data()
        for try await chunk in source.chunks(ofAtMost: maximumChunkBytes) {
            // Cancellation can end an AsyncThrowingStream iteration WITHOUT
            // throwing, so without this the loop would exit early and the
            // truncated prefix would be committed as if complete
            // (R-004 finding 12).
            try Task.checkCancellation()
            data.append(chunk)
        }
        try Task.checkCancellation()
        // If the source knew its length, a short read is a truncation, not a
        // successful small upload. Committing it would silently store a
        // corrupted object.
        if let expected = source.totalBytes, Int64(data.count) != expected {
            throw ProviderError.indeterminate(
                detail: "source ended after \(data.count) of \(expected) bytes")
        }
        if let maximum = configuration.maximumItemBytes, Int64(data.count) > maximum {
            throw ProviderError.itemTooLarge(limitInBytes: maximum)
        }
        if let total = configuration.totalQuotaBytes, usedBytes + Int64(data.count) > total {
            throw ProviderError.quotaExceeded
        }
        if let container {
            try requireContainer(container)
            // A provider without nested folders cannot place an item inside a
            // container that is itself nested. Refused explicitly rather than
            // silently flattening, which would lose the user's structure.
            if !configuration.manifest.supports(.nestedFolders),
               items[container]?.parentRemoteID != nil {
                throw ProviderError.unsupportedOperation(.nestedFolders)
            }
        }
        let (uuid, remoteID) = nextIdentity()
        let item = RemoteItem(
            id: uuid, provider: manifest.id, connection: connectionID,
            remoteID: remoteID, parentRemoteID: container, kind: .file, name: name,
            sizeInBytes: Int64(data.count),
            contentGeneration: Generation("c-\(remoteID.rawValue)-0"),
            metadataGeneration: Generation("m-\(remoteID.rawValue)-0"),
            remoteChecksum: checksum(data)
        )
        items[remoteID] = item
        contents[remoteID] = data
        // The object is now genuinely stored. A fault fired here leaves the
        // provider holding it while the caller sees an error — the exact
        // ambiguity §66 requires reconciliation for.
        try afterMutation(.upload, ticket)
        return item
    }

    public func download(_ item: RemoteItemID, range: ByteRange? = nil) async throws -> PayloadStream {
        try await begin(.download)
        guard let data = contents[item] else { throw ProviderError.notFound(item) }

        var served: ByteRange? = nil
        var slice = data
        if let range {
            // Silently ignoring a range turns a resumed transfer into a
            // corrupted one, so a provider without `.ranges` must refuse.
            guard configuration.manifest.supports(.ranges) else {
                throw ProviderError.unsupportedOperation(.ranges)
            }
            let upper = Swift.min(range.upperBound, Int64(data.count))
            guard range.lowerBound <= upper else { throw ProviderError.invalidPageToken(range.description) }
            slice = data.subdata(in: Int(range.lowerBound)..<Int(upper))
            served = ByteRange(lowerBound: range.lowerBound, upperBound: upper)
        }

        // Handed over in pieces, as a real provider does. A mock that delivered
        // the whole object at once would let a provider pass tests that a
        // streaming implementation then fails.
        let payload = slice
        return PayloadStream(
            totalBytes: Int64(data.count), servedRange: served,
            bytes: ByteChunks.of(payload, inPiecesOfAtMost: 64 * 1024))
    }

    public func rename(_ item: RemoteItemID, to newName: String) async throws -> RemoteItem {
        let ticket = try await begin(.rename, mutating: true)
        guard let existing = items[item] else { throw ProviderError.notFound(item) }
        if newName.isEmpty { throw ProviderError.invalidName(newName) }
        // A rename changes metadata only. The content generation MUST NOT move,
        // or every rename triggers a needless re-transfer (§72).
        let renamed = RemoteItem(
            id: existing.id, provider: existing.provider, connection: existing.connection,
            remoteID: existing.remoteID, parentRemoteID: existing.parentRemoteID,
            kind: existing.kind, name: newName, sizeInBytes: existing.sizeInBytes,
            contentGeneration: existing.contentGeneration,
            metadataGeneration: Generation("m-\(existing.remoteID.rawValue)-\(ticket + 1)"),
            remoteChecksum: existing.remoteChecksum
        )
        items[item] = renamed
        try afterMutation(.rename, ticket)
        return renamed
    }

    public func delete(_ item: RemoteItemID) async throws {
        let ticket = try await begin(.delete, mutating: true)
        guard let existing = items[item] else { throw ProviderError.notFound(item) }

        // Deleting a container that still has contents used to remove only the
        // parent, orphaning its descendants: unreachable by any listing, yet
        // still consuming quota. Refused explicitly rather than deleted
        // recursively — §80 prefers the cautious option, and a recursive delete
        // is exactly the kind of silent bulk destruction §79 guards against.
        if existing.kind == .container, items.values.contains(where: { $0.parentRemoteID == item }) {
            throw ProviderError.conflict(item)
        }

        items.removeValue(forKey: item)
        contents.removeValue(forKey: item)
        try afterMutation(.delete, ticket)
    }

    public func createContainer(named name: String, in parent: RemoteItemID?) async throws -> RemoteItem {
        let ticket = try await begin(.containers, mutating: true)
        if name.isEmpty { throw ProviderError.invalidName(name) }
        if let parent {
            try requireContainer(parent)
            if !configuration.manifest.supports(.nestedFolders) {
                throw ProviderError.unsupportedOperation(.nestedFolders)
            }
        }
        let (uuid, remoteID) = nextIdentity()
        let container = RemoteItem(
            id: uuid, provider: manifest.id, connection: connectionID,
            remoteID: remoteID, parentRemoteID: parent, kind: .container, name: name,
            metadataGeneration: Generation("m-\(remoteID.rawValue)-0")
        )
        items[remoteID] = container
        // Previously the ticket was discarded here, so an
        // afterMutationBeforeResponse fault on .containers never fired and an
        // ambiguously-successful container creation could not be simulated
        // (R-004 finding 13).
        try afterMutation(.containers, ticket)
        return container
    }

    public func quota() async throws -> ProviderQuota {
        try await begin(.quota)
        return ProviderQuota(usedBytes: usedBytes, totalBytes: configuration.totalQuotaBytes)
    }

    // MARK: - Inspection, for tests

    public func callCount(_ operation: ProviderOperation) -> Int { callCounts[operation, default: 0] }
    public func itemCount() -> Int { items.count }
}
