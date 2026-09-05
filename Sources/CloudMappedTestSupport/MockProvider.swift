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

    /// A scheduled fault: the Nth call to `operation` fails with `error`.
    ///
    /// Indexed by call, not by time, so behaviour never depends on scheduling.
    public struct Fault: Sendable, Hashable {
        public let operation: ProviderOperation
        /// Zero-based index of the call to fail.
        public let callIndex: Int
        public let error: ProviderError

        public init(operation: ProviderOperation, callIndex: Int, error: ProviderError) {
            self.operation = operation
            self.callIndex = callIndex
            self.error = error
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
    public static func fullyCapableManifest(id: ProviderIdentifier = "mock") -> ProviderManifest {
        ProviderManifest(
            id: id,
            displayName: "Mock",
            supportedOperations: [
                .upload, .download, .rename, .move, .delete,
                .containers, .nestedFolders,
                .multipart, .resumableUpload, .resumableDownload, .ranges,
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
        let uuid = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!
        return (uuid, RemoteItemID("item-\(n)"))
    }

    /// Enforces the manifest, then any scheduled fault, then latency.
    ///
    /// Order matters: an unsupported operation is refused BEFORE a fault is
    /// consumed, because §151 requires unsupported operations to fail cleanly
    /// and predictably regardless of what else is scheduled.
    private func begin(_ operation: ProviderOperation) async throws {
        guard configuration.manifest.supports(operation) else {
            throw ProviderError.unsupportedOperation(operation)
        }
        let index = callCounts[operation, default: 0]
        callCounts[operation] = index + 1

        if let fault = configuration.faults.first(where: { $0.operation == operation && $0.callIndex == index }) {
            throw fault.error
        }
        if configuration.latency > .zero {
            try? await Task.sleep(for: configuration.latency)
        }
    }

    private func checksum(_ data: Data) -> String? {
        guard configuration.manifest.supports(.remoteChecksum) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private var usedBytes: Int64 { contents.values.reduce(0) { $0 + Int64($1.count) } }

    // MARK: - StorageProvider

    public func listContainer(_ container: RemoteItemID?, pageToken: String?) async throws -> ItemPage {
        try await begin(.containers)
        let children = items.values
            .filter { $0.parentRemoteID == container }
            .sorted { $0.remoteID.rawValue < $1.remoteID.rawValue }   // stable order
        let offset = pageToken.flatMap(Int.init) ?? 0
        guard offset <= children.count else { throw ProviderError.notFound(RemoteItemID(pageToken ?? "")) }
        let slice = Array(children[offset..<min(offset + configuration.pageSize, children.count)])
        let next = offset + slice.count
        return ItemPage(items: slice, nextPageToken: next < children.count ? String(next) : nil)
    }

    public func upload(_ data: Data, name: String, to container: RemoteItemID?) async throws -> RemoteItem {
        try await begin(.upload)
        if name.isEmpty { throw ProviderError.invalidName(name) }
        if let maximum = configuration.maximumItemBytes, Int64(data.count) > maximum {
            throw ProviderError.itemTooLarge(limitInBytes: maximum)
        }
        if let total = configuration.totalQuotaBytes, usedBytes + Int64(data.count) > total {
            throw ProviderError.quotaExceeded
        }
        // A provider without nested folders cannot place an item inside another
        // container. Refused explicitly rather than silently flattening.
        if container != nil, !configuration.manifest.supports(.nestedFolders),
           let parent = container, items[parent]?.parentRemoteID != nil {
            throw ProviderError.unsupportedOperation(.nestedFolders)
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
        return item
    }

    public func download(_ item: RemoteItemID) async throws -> Data {
        try await begin(.download)
        guard let data = contents[item] else { throw ProviderError.notFound(item) }
        return data
    }

    public func rename(_ item: RemoteItemID, to newName: String) async throws -> RemoteItem {
        try await begin(.rename)
        guard let existing = items[item] else { throw ProviderError.notFound(item) }
        if newName.isEmpty { throw ProviderError.invalidName(newName) }
        // A rename changes metadata only. The content generation MUST NOT move,
        // or every rename triggers a needless re-transfer (§72).
        let renamed = RemoteItem(
            id: existing.id, provider: existing.provider, connection: existing.connection,
            remoteID: existing.remoteID, parentRemoteID: existing.parentRemoteID,
            kind: existing.kind, name: newName, sizeInBytes: existing.sizeInBytes,
            contentGeneration: existing.contentGeneration,
            metadataGeneration: Generation("m-\(existing.remoteID.rawValue)-\(callCounts[.rename, default: 0])"),
            remoteChecksum: existing.remoteChecksum
        )
        items[item] = renamed
        return renamed
    }

    public func delete(_ item: RemoteItemID) async throws {
        try await begin(.delete)
        guard items.removeValue(forKey: item) != nil else { throw ProviderError.notFound(item) }
        contents.removeValue(forKey: item)
    }

    public func createContainer(named name: String, in parent: RemoteItemID?) async throws -> RemoteItem {
        try await begin(.containers)
        if name.isEmpty { throw ProviderError.invalidName(name) }
        if parent != nil, !configuration.manifest.supports(.nestedFolders) {
            throw ProviderError.unsupportedOperation(.nestedFolders)
        }
        let (uuid, remoteID) = nextIdentity()
        let container = RemoteItem(
            id: uuid, provider: manifest.id, connection: connectionID,
            remoteID: remoteID, parentRemoteID: parent, kind: .container, name: name,
            metadataGeneration: Generation("m-\(remoteID.rawValue)-0")
        )
        items[remoteID] = container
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
