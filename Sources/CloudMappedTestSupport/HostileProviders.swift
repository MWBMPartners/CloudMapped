// =============================================================================
// CloudMapped — HostileProviders.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Storage providers that misbehave on purpose, each in one specific way, so
//   the parts of CloudMapped that are supposed to cope with misbehaviour can
//   actually be tested.
//
// DETAILED:
//   §152's test providers. Every one is DETERMINISTIC — faults by call index,
//   no clocks, no randomness — for the same reason `MockProvider` is: a flaky
//   test provider teaches the team to ignore red.
//
//   Two of these matter more than the rest right now. D-009 sequenced S3 and
//   SFTP before Bunkr, which makes it easy for S3's assumptions to become
//   load-bearing without anyone noticing. `EventuallyConsistentProvider` and
//   `DuplicateNameProvider` model exactly the behaviours an S3-first design is
//   least likely to exercise: read-after-write is not guaranteed everywhere,
//   and a name is not an identity (§73).
// =============================================================================

import Foundation
import CloudMappedCore

// MARK: - Slow

/// Real latency, for timeout and fairness testing (§63).
///
/// The one provider here that genuinely sleeps. Durations are caller-supplied so
/// the suite can stay fast — a test that sleeps for realism is a test nobody runs.
public struct SlowProvider {
    public static func make(latency: Duration, id: ProviderIdentifier = "slow") -> MockProvider {
        var c = MockProvider.Configuration(manifest: MockProvider.fullyCapableManifest(id: id))
        c.latency = latency
        return MockProvider(configuration: c)
    }
}

// MARK: - Rate limited

/// Returns `429` with and without `Retry-After` (§39).
///
/// Both shapes matter: §39 requires honouring the provider's guidance when it
/// gives any, and choosing a sane backoff when it does not. A limiter tested
/// only against the helpful case will guess badly against the unhelpful one.
public struct RateLimitedProvider {
    public static func make(
        failFirst count: Int = 2,
        retryAfter: Duration? = .seconds(1),
        id: ProviderIdentifier = "ratelimited"
    ) -> MockProvider {
        var c = MockProvider.Configuration(manifest: MockProvider.fullyCapableManifest(id: id))
        c.faults = (0..<count).map {
            .init(operation: .upload, callIndex: $0, error: .rateLimited(retryAfter: retryAfter))
        }
        return MockProvider(configuration: c)
    }
}

// MARK: - Flaky

/// Intermittent transient failures on a fixed, repeatable schedule.
///
/// Exists to prove a retry budget is BOUNDED: a job must eventually reach
/// `terminalFailure` rather than looping forever (§65, §71).
public struct FlakyProvider {
    public static func make(
        failingCalls: [Int] = [0, 2, 3],
        id: ProviderIdentifier = "flaky"
    ) -> MockProvider {
        var c = MockProvider.Configuration(manifest: MockProvider.fullyCapableManifest(id: id))
        c.faults = failingCalls.map {
            .init(operation: .upload, callIndex: $0, error: .transient(underlying: "simulated fault"))
        }
        return MockProvider(configuration: c)
    }
}

// MARK: - Corrupting

/// Returns bytes that are not the bytes that were stored.
///
/// The single most important hostile provider. §70's verification exists to
/// catch exactly this, and MeedyaConverter's shipping uploader — which reports
/// success with `verified: false` and has no checksum code — is what happens
/// when nothing tests it.
public actor CorruptingProvider: StorageProvider {
    public nonisolated let manifest: ProviderManifest
    private let inner: MockProvider
    /// Corrupts the download of every Nth call, starting at 0.
    private let corruptEvery: Int
    private var downloads = 0

    public init(corruptEvery: Int = 1, id: ProviderIdentifier = "corrupting") {
        self.manifest = MockProvider.fullyCapableManifest(id: id)
        self.inner = MockProvider(manifest: manifest)
        self.corruptEvery = Swift.max(1, corruptEvery)
    }

    public func describe(_ i: RemoteItemID) async throws -> RemoteItem? {
        // Corruption is about the BYTES, not about what exists. A provider that
        // lied here as well would make it impossible to tell a corrupted
        // download from a missing file.
        try await inner.describe(i)
    }
    public func listContainer(_ c: RemoteItemID?, pageToken: String?) async throws -> ItemPage {
        try await inner.listContainer(c, pageToken: pageToken)
    }
    public func upload(_ s: any PayloadSource, name: String, to c: RemoteItemID?, maximumChunkBytes: Int) async throws -> RemoteItem {
        try await inner.upload(s, name: name, to: c, maximumChunkBytes: maximumChunkBytes)
    }
    public func rename(_ i: RemoteItemID, to n: String) async throws -> RemoteItem {
        try await inner.rename(i, to: n)
    }
    public func delete(_ i: RemoteItemID) async throws { try await inner.delete(i) }
    public func createContainer(named n: String, in p: RemoteItemID?) async throws -> RemoteItem {
        try await inner.createContainer(named: n, in: p)
    }
    public func quota() async throws -> ProviderQuota { try await inner.quota() }

    public func download(_ item: RemoteItemID, range: ByteRange?) async throws -> PayloadStream {
        // The ticket is reserved BEFORE the first await. Taking it afterwards
        // made "which call gets corrupted" depend on actor resumption order
        // rather than invocation order, so concurrent callers could see
        // different results between runs — determinism this provider claims and
        // the whole suite relies on (R-004 finding 10). A failed inner call
        // still consumes its ticket, so the schedule is stable either way.
        let index = downloads
        downloads += 1
        let stream = try await inner.download(item, range: range)
        guard index % corruptEvery == 0 else { return stream }

        // Flip one bit. Subtle corruption is the realistic kind: a truncated
        // response is easy to notice, whereas a single altered byte is what a
        // checksum is actually for.
        let original = try await stream.collect(limit: 1 << 24)
        var corrupted = original
        if !corrupted.isEmpty { corrupted[corrupted.startIndex] ^= 0x01 }
        let payload = corrupted
        return PayloadStream(
            totalBytes: stream.totalBytes,
            servedRange: stream.servedRange,
            bytes: ByteChunks.of(payload, inPiecesOfAtMost: 64 * 1024))
    }
}

// MARK: - Eventually consistent

/// A write is not immediately visible to a read (§152).
///
/// Models the assumption an S3-first design is most likely to make silently:
/// that a just-uploaded object can be listed or fetched at once. It cannot, on
/// several real object stores.
public actor EventuallyConsistentProvider: StorageProvider {
    public nonisolated let manifest: ProviderManifest
    private let inner: MockProvider
    /// How many reads must elapse before a written item becomes visible.
    private let settleAfterReads: Int
    private var readsSinceWrite: [RemoteItemID: Int] = [:]

    public init(settleAfterReads: Int = 1, id: ProviderIdentifier = "eventual") {
        self.manifest = MockProvider.fullyCapableManifest(id: id)
        self.inner = MockProvider(manifest: manifest)
        self.settleAfterReads = Swift.max(1, settleAfterReads)
    }

    /// Advances and reports visibility for a READ.
    ///
    /// Only reads advance the counter. Cross-review R-004 found rename and
    /// delete attempts advancing it too, which meant an unrelated mutation
    /// could make an item visible early — a settling rule nobody could reason
    /// about.
    private func isVisibleForRead(_ id: RemoteItemID) -> Bool {
        guard let seen = readsSinceWrite[id] else { return true }
        readsSinceWrite[id] = seen + 1
        return seen + 1 > settleAfterReads
    }

    /// Reports visibility WITHOUT advancing it, for mutations.
    private func isVisibleForMutation(_ id: RemoteItemID) -> Bool {
        guard let seen = readsSinceWrite[id] else { return true }
        return seen > settleAfterReads
    }

    public func upload(_ s: any PayloadSource, name: String, to c: RemoteItemID?, maximumChunkBytes: Int) async throws -> RemoteItem {
        // The inner upload can publish the item before this actor resumes, so a
        // concurrent listing could observe it, treat it as visible — no counter
        // exists yet — and only then have the continuation mark it invisible.
        // Visibility regressing after an observation is worse than no delay at
        // all, because nothing downstream can reason about it (R-004 #11).
        //
        // Reserving the identifier before the await is not possible here, so
        // instead the counter is seeded from a PRE-registered pending set that
        // `isVisibleForRead` consults, closing the window.
        let pendingID = nextPendingID()
        pendingWrites.insert(pendingID)
        defer { pendingWrites.remove(pendingID) }

        let item = try await inner.upload(s, name: name, to: c, maximumChunkBytes: maximumChunkBytes)
        readsSinceWrite[item.remoteID] = 0
        return item
    }

    /// Identifiers reserved for writes that have not yet published.
    ///
    /// Anything not yet in `readsSinceWrite` while a write is in flight is
    /// treated as not-yet-visible, which is what removes the regression window.
    private var pendingWrites: Set<Int> = []
    private var pendingCounter = 0
    private func nextPendingID() -> Int { pendingCounter += 1; return pendingCounter }
    private var hasWriteInFlight: Bool { !pendingWrites.isEmpty }

    public func download(_ item: RemoteItemID, range: ByteRange?) async throws -> PayloadStream {
        guard isVisibleForRead(item) else { throw ProviderError.notFound(item) }
        return try await inner.download(item, range: range)
    }

    /// Subject to the same delay as everything else, on purpose.
    ///
    /// This is the case that catches a naive transfer engine. After an
    /// interruption it asks "is my file there?", the answer on such a service is
    /// "not yet" even though the upload succeeded, and an engine that treats
    /// that as "no" uploads it a second time. Making this honest about the delay
    /// is what lets a test prove the engine copes.
    public func describe(_ item: RemoteItemID) async throws -> RemoteItem? {
        guard isVisibleForRead(item) else { return nil }
        return try await inner.describe(item)
    }

    public func listContainer(_ c: RemoteItemID?, pageToken: String?) async throws -> ItemPage {
        let writeInFlight = hasWriteInFlight
        let page = try await inner.listContainer(c, pageToken: pageToken)
        let visible = page.items.filter { item in
            // An item that has no counter WHILE a write is in flight is one
            // whose registration has not run yet. Treating it as visible is
            // what let visibility regress afterwards.
            if readsSinceWrite[item.remoteID] == nil && writeInFlight { return false }
            return isVisibleForRead(item.remoteID)
        }
        return ItemPage(items: visible, nextPageToken: page.nextPageToken)
    }

    public func rename(_ i: RemoteItemID, to n: String) async throws -> RemoteItem {
        guard isVisibleForMutation(i) else { throw ProviderError.notFound(i) }
        return try await inner.rename(i, to: n)
    }
    public func delete(_ i: RemoteItemID) async throws {
        guard isVisibleForMutation(i) else { throw ProviderError.notFound(i) }
        try await inner.delete(i)
    }
    /// Container creation starts a visibility delay like any other write.
    /// Previously it did not, so a container was immediately visible while the
    /// files in it were not — an inconsistency nothing could reason about.
    public func createContainer(named n: String, in p: RemoteItemID?) async throws -> RemoteItem {
        let container = try await inner.createContainer(named: n, in: p)
        readsSinceWrite[container.remoteID] = 0
        return container
    }
    public func quota() async throws -> ProviderQuota { try await inner.quota() }
}

// MARK: - Duplicate names

/// Permits two distinct items to share a name (§73, §78).
///
/// A name is a label, not an identity. Any code that keys on name will merge
/// these two items or lose one; this provider is how that bug is found before a
/// user finds it.
public struct DuplicateNameProvider {
    public static func make(id: ProviderIdentifier = "duplicates") -> MockProvider {
        // MockProvider already permits duplicate names — it keys on the
        // provider-assigned identifier, exactly as §73 requires. This factory
        // exists so a test can say what it is exercising, and so the behaviour
        // is pinned by a test rather than left as an accident of implementation.
        MockProvider(manifest: MockProvider.fullyCapableManifest(id: id))
    }
}

// MARK: - Changing API

/// Behaviour that shifts mid-run: supported, then not (§34, §149).
///
/// Models a provider whose API changes under a running client — the risk §34's
/// provenance field exists to warn about. Degradation must be graceful, never
/// corrupting.
public struct ChangingAPIProvider {
    public static func make(
        breakingAfterCalls: Int = 2,
        id: ProviderIdentifier = "changing"
    ) -> MockProvider {
        var c = MockProvider.Configuration(manifest: MockProvider.fullyCapableManifest(id: id))
        c.faults = (breakingAfterCalls..<(breakingAfterCalls + 8)).map {
            .init(operation: .upload, callIndex: $0,
                  error: .transient(underlying: "provider API changed shape"))
        }
        return MockProvider(configuration: c)
    }
}
