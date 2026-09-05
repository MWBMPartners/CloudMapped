// =============================================================================
// CloudMapped — MockProviderTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// §231's MockProvider is the substrate for §151 conformance, §170 fault
// injection and §169 crash testing. If it is not deterministic, none of those
// mean anything — so determinism is tested first and hardest.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedTestSupport
import CloudMappedCore

final class MockProviderTests: XCTestCase {

    private func capable(_ config: (inout MockProvider.Configuration) -> Void = { _ in }) -> MockProvider {
        var c = MockProvider.Configuration(manifest: MockProvider.fullyCapableManifest())
        config(&c)
        return MockProvider(configuration: c)
    }

    private func uploadOnly() -> MockProvider {
        MockProvider(manifest: MockProvider.uploadOnlyManifest())
    }

    private func bytes(_ s: String) -> InMemoryPayload { InMemoryPayload(s) }
    private func zeros(_ n: Int) -> InMemoryPayload { InMemoryPayload(Data(repeating: 0, count: n)) }
    /// Tests may collect a whole payload; production code must not (§67).
    private let testCollectLimit = 1 << 20

    // MARK: - Determinism

    /// Two independently constructed providers, given identical calls, must
    /// produce byte-identical results — identifiers included. A flaky test
    /// provider teaches the team to ignore red.
    func testTwoRunsProduceIdenticalIdentifiers() async throws {
        func run() async throws -> [String] {
            let p = capable()
            var out: [String] = []
            for name in ["a.txt", "b.txt", "c.txt"] {
                let item = try await p.upload(bytes(name), name: name, to: nil)
                out.append("\(item.id.uuidString)|\(item.remoteID.rawValue)|\(item.remoteChecksum ?? "-")")
            }
            return out
        }
        let first = try await run()
        let second = try await run()
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 3)
    }

    // MARK: - §231's required behaviours

    func testUploadThenDownloadRoundTrips() async throws {
        let p = capable()
        let item = try await p.upload(bytes("hello"), name: "hello.txt", to: nil)
        let back = try await p.download(item.remoteID).collect(limit: testCollectLimit)
        XCTAssertEqual(back, Data("hello".utf8))
    }

    func testChecksumIsPresentWhenDeclaredAndAbsentWhenNot() async throws {
        let withChecksums = try await capable().upload(bytes("x"), name: "x", to: nil)
        XCTAssertNotNil(withChecksums.remoteChecksum)
        XCTAssertEqual(withChecksums.remoteChecksum?.count, 64, "SHA-256 hex")

        // An upload-only provider declares no remoteChecksum. Absent is normal
        // and is NOT a failure — verification must cope (§70).
        let without = try await uploadOnly().upload(bytes("x"), name: "x", to: nil)
        XCTAssertNil(without.remoteChecksum)
    }

    func testPaginationYieldsEveryItemExactlyOnce() async throws {
        let p = capable { $0.pageSize = 2 }
        for i in 0..<7 { _ = try await p.upload(bytes("\(i)"), name: "f\(i)", to: nil) }

        var seen: [RemoteItemID] = []
        var token: String? = nil
        var pages = 0
        // A bounded loop, not an assertion inside an unbounded one: cross-review
        // R-003 noted XCTAssert does not stop iteration, so a provider that
        // never terminated would have hung the suite rather than failed it.
        for _ in 0..<20 {
            let page = try await p.listContainer(nil, pageToken: token)
            seen.append(contentsOf: page.items.map(\.remoteID))
            pages += 1
            token = page.nextPageToken
            if token == nil { break }
        }
        XCTAssertNil(token, "pagination did not terminate within 20 pages")

        XCTAssertEqual(seen.count, 7)
        XCTAssertEqual(Set(seen).count, 7, "an item was returned twice")
        XCTAssertEqual(pages, 4, "7 items at page size 2")
    }

    func testRenameChangesMetadataGenerationButNotContentGeneration() async throws {
        let p = capable()
        let original = try await p.upload(bytes("data"), name: "old.txt", to: nil)
        let renamed = try await p.rename(original.remoteID, to: "new.txt")

        XCTAssertEqual(renamed.name, "new.txt")
        XCTAssertEqual(renamed.id, original.id, "CloudMapped identity survives a rename (§73)")
        XCTAssertEqual(
            renamed.contentGeneration, original.contentGeneration,
            "a rename must not move the content generation, or every rename re-transfers (§72)"
        )
        XCTAssertNotEqual(renamed.metadataGeneration, original.metadataGeneration)
        XCTAssertEqual(original.contentDiffers(from: renamed), false)
        XCTAssertEqual(original.metadataDiffers(from: renamed), true)
    }

    func testDeleteRemovesTheItem() async throws {
        let p = capable()
        let item = try await p.upload(bytes("x"), name: "x", to: nil)
        try await p.delete(item.remoteID)
        let count = await p.itemCount()
        XCTAssertEqual(count, 0)
        do {
            _ = try await p.download(item.remoteID, range: nil)
            XCTFail("download of a deleted item should fail")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .notFound(item.remoteID))
        }
    }

    func testQuotaReflectsStoredBytesAndRefusesOverflow() async throws {
        let p = capable { $0.totalQuotaBytes = 10 }
        _ = try await p.upload(zeros(8), name: "big", to: nil)
        let q = try await p.quota()
        XCTAssertEqual(q.usedBytes, 8)
        XCTAssertEqual(q.availableBytes, 2)

        do {
            _ = try await p.upload(zeros(5), name: "toomuch", to: nil)
            XCTFail("should have exceeded quota")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .quotaExceeded)
            XCTAssertFalse(error.isRetryable, "retrying a full disk is a slower way to fail")
            XCTAssertTrue(error.requiresUserAction)
        }
    }

    func testItemTooLargeIsReportedWithTheLimit() async throws {
        let p = capable { $0.maximumItemBytes = 4 }
        do {
            _ = try await p.upload(zeros(5), name: "x", to: nil)
            XCTFail("should have been refused")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .itemTooLarge(limitInBytes: 4))
        }
    }

    // MARK: - Fault injection (§170)

    /// Faults are scheduled by CALL INDEX, so "the second upload fails" means
    /// exactly that, on every machine, in every run.
    func testAScheduledFaultFiresOnExactlyTheNominatedCall() async throws {
        let p = capable {
            $0.faults = [.init(operation: .upload, callIndex: 1,
                               error: .rateLimited(retryAfter: .seconds(2)))]
        }
        _ = try await p.upload(bytes("1"), name: "1", to: nil)   // call 0 — succeeds

        do {
            _ = try await p.upload(bytes("2"), name: "2", to: nil)  // call 1 — fails
            XCTFail("the scheduled fault did not fire")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .rateLimited(retryAfter: .seconds(2)))
            XCTAssertTrue(error.isRetryable)
            XCTAssertEqual(error.retryAfter, .seconds(2), "§39 requires honouring Retry-After, not guessing")
        }

        _ = try await p.upload(bytes("3"), name: "3", to: nil)   // call 2 — succeeds again
        let count = await p.itemCount()
        XCTAssertEqual(count, 2, "the failed upload must not have stored anything")
    }

    /// `indeterminate` is the dangerous one: it must never be classified as
    /// retryable, because repeating an operation whose outcome is unknown is
    /// how duplicates and half-assembled objects happen (§66).
    func testIndeterminateIsNeverRetryableAndDemandsReconciliation() {
        let error = ProviderError.indeterminate(detail: "completion timed out")
        XCTAssertFalse(error.isRetryable)
        XCTAssertTrue(error.requiresReconciliation)
        XCTAssertFalse(ProviderError.transient(underlying: "dns").requiresReconciliation)
    }

    // MARK: - The D-009 guard

    /// D-009 sequences S3 and SFTP before Bunkr, which risks S3's assumptions —
    /// rename, delete, checksums, nested folders — quietly becoming
    /// load-bearing. An upload-only provider must refuse them CLEANLY, with
    /// `unsupportedOperation`, not fail arbitrarily. §151 requires exactly this
    /// distinction: "refused cleanly" and "broke" must be distinguishable.
    func testUploadOnlyProviderRefusesUnsupportedOperationsCleanly() async throws {
        let p = uploadOnly()
        let item = try await p.upload(bytes("x"), name: "x.txt", to: nil)

        for probe in [ProviderOperation.rename, .delete, .download] {
            do {
                switch probe {
                case .rename: _ = try await p.rename(item.remoteID, to: "y.txt")
                case .delete: try await p.delete(item.remoteID)
                case .download: _ = try await p.download(item.remoteID, range: nil)
                default: break
                }
                XCTFail("\(probe) should have been refused by an upload-only provider")
            } catch let error as ProviderError {
                XCTAssertEqual(error, .unsupportedOperation(probe))
                XCTAssertFalse(error.isRetryable, "an unsupported operation will not start working")
            }
        }
    }

    /// A provider without nested folders must say so rather than silently
    /// flattening the hierarchy — silent flattening loses user structure.
    func testUploadOnlyProviderRefusesNestedContainers() async throws {
        let p = uploadOnly()
        let album = try await p.createContainer(named: "Album", in: nil)
        do {
            _ = try await p.createContainer(named: "Nested", in: album.remoteID)
            XCTFail("nested containers should be refused")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .unsupportedOperation(.nestedFolders))
        }
    }

    /// The manifest and the runtime behaviour must agree. A provider that
    /// declares an operation it cannot perform, or refuses one it declares, is
    /// the failure §151's conformance suite exists to catch.
    /// Broadened after cross-review R-003: the original probed only `upload`,
    /// against two manifests that both support it, so it could not fail.
    ///
    /// Every callable operation is now probed against both a capable and an
    /// upload-only provider, and the manifest must not lie in either direction —
    /// performing something it does not declare, or refusing something it does.
    func testDeclaredCapabilitiesMatchActualBehaviourForEveryOperation() async throws {
        for provider in [capable(), uploadOnly()] {
            let m = provider.manifest
            let seed = try? await provider.upload(bytes("seed"), name: "seed.txt", to: nil)

            // (operation, invocation)
            var probes: [(ProviderOperation, () async throws -> Void)] = [
                (.upload, { _ = try await provider.upload(self.bytes("p"), name: "p", to: nil) }),
                (.containers, { _ = try await provider.listContainer(nil, pageToken: nil) }),
                (.quota, { _ = try await provider.quota() })
            ]
            if let seed {
                probes += [
                    (.download, { _ = try await provider.download(seed.remoteID, range: nil) }),
                    (.rename, { _ = try await provider.rename(seed.remoteID, to: "renamed") }),
                    (.delete, { try await provider.delete(seed.remoteID) })
                ]
            }

            for (operation, invoke) in probes {
                do {
                    try await invoke()
                    XCTAssertTrue(m.supports(operation),
                                  "\(m.id) performed \(operation) it does not declare")
                } catch ProviderError.unsupportedOperation(let refused) {
                    XCTAssertEqual(refused, operation)
                    XCTAssertFalse(m.supports(operation),
                                   "\(m.id) refused \(operation) it declares")
                } catch {
                    // Any other error is a legitimate operational failure, not a
                    // capability mismatch — but a DECLARED operation must never
                    // fail with unsupportedOperation, which is the case above.
                    XCTAssertTrue(m.supports(operation),
                                  "\(m.id) failed \(operation) with \(error) but does not declare it")
                }
            }
        }
    }

    // MARK: - R-003 regressions

    /// R-003 #1. A negative or malformed token used to restart silently at
    /// zero, and "-1" produced an invalid array index.
    func testMalformedPageTokensAreRefused() async throws {
        let p = capable()
        _ = try await p.upload(bytes("a"), name: "a", to: nil)
        for bad in ["-1", "abc", "9999"] {
            do {
                _ = try await p.listContainer(nil, pageToken: bad)
                XCTFail("token \(bad) should have been refused")
            } catch let error as ProviderError {
                XCTAssertEqual(error, .invalidPageToken(bad))
                XCTAssertFalse(error.isRetryable)
            }
        }
    }

    /// R-003 #2. Uploading beneath a nonexistent identifier used to succeed, and
    /// a FILE could serve as a parent — producing items no listing could reach
    /// while still consuming quota.
    func testAParentMustExistAndBeAContainer() async throws {
        let p = capable()
        let file = try await p.upload(bytes("x"), name: "x", to: nil)

        do {
            _ = try await p.upload(bytes("y"), name: "y", to: RemoteItemID("does-not-exist"))
            XCTFail("upload beneath a nonexistent parent should fail")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .notFound(RemoteItemID("does-not-exist")))
        }

        do {
            _ = try await p.upload(bytes("z"), name: "z", to: file.remoteID)
            XCTFail("a file must not serve as a parent")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .conflict(file.remoteID))
        }
    }

    /// R-003 #2. Deleting a non-empty container used to orphan its descendants.
    func testDeletingANonEmptyContainerIsRefused() async throws {
        let p = capable()
        let folder = try await p.createContainer(named: "Folder", in: nil)
        _ = try await p.upload(bytes("inside"), name: "inside.txt", to: folder.remoteID)

        do {
            try await p.delete(folder.remoteID)
            XCTFail("deleting a non-empty container should be refused, not silently orphan its contents")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .conflict(folder.remoteID))
        }

        let count = await p.itemCount()
        XCTAssertEqual(count, 2, "nothing should have been removed")
    }

    /// R-003 #7. Identifiers must sort in creation order, or paging order
    /// surprises callers once there are ten or more items.
    func testIdentifiersSortInCreationOrder() async throws {
        let p = capable { $0.pageSize = 100 }
        for i in 0..<12 { _ = try await p.upload(bytes("\(i)"), name: "f\(i)", to: nil) }
        let page = try await p.listContainer(nil, pageToken: nil)
        let ids = page.items.map(\.remoteID.rawValue)
        XCTAssertEqual(ids, ids.sorted(), "listing order must be stable and lexicographic")
        XCTAssertEqual(page.items.count, 12)
    }

    // MARK: - §67 bounded memory and §68 ranges (R-003 #14 / issue #59)

    /// The payload is read in bounded chunks, not materialised whole. A mock
    /// that slurped its source would let a provider pass tests that a real
    /// streaming implementation then fails.
    func testUploadReadsTheSourceInBoundedChunks() async throws {
        let p = capable()
        let item = try await p.upload(zeros(10_000), name: "big.bin", to: nil, maximumChunkBytes: 1_024)
        XCTAssertEqual(item.sizeInBytes, 10_000)
        let back = try await p.download(item.remoteID, range: nil).collect(limit: testCollectLimit)
        XCTAssertEqual(back.count, 10_000)
    }

    func testRangedDownloadServesOnlyTheRequestedBytes() async throws {
        let p = capable()
        let item = try await p.upload(bytes("0123456789"), name: "digits", to: nil)

        let range = try XCTUnwrap(ByteRange(lowerBound: 2, upperBound: 5))
        let stream = try await p.download(item.remoteID, range: range)
        let data = try await stream.collect(limit: testCollectLimit)

        XCTAssertEqual(String(decoding: data, as: UTF8.self), "234")
        XCTAssertEqual(stream.servedRange, range)
        XCTAssertEqual(stream.totalBytes, 10, "totalBytes is the whole object, not the slice")
    }

    /// A provider without `.ranges` must REFUSE a ranged request. Quietly
    /// returning the whole object turns a resumed transfer into a corrupt one.
    func testAProviderWithoutRangesRefusesARangedRequest() async throws {
        let noRanges = MockProvider(manifest: ProviderManifest(
            id: "noranges", displayName: "No Ranges",
            supportedOperations: [.upload, .download, .containers],
            apiProvenance: .officialDocumented, supportState: .supported))
        let item = try await noRanges.upload(bytes("abcdef"), name: "f", to: nil)
        let range = try XCTUnwrap(ByteRange(lowerBound: 1, upperBound: 3))
        do {
            _ = try await noRanges.download(item.remoteID, range: range)
            XCTFail("a ranged request must be refused when .ranges is not declared")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .unsupportedOperation(.ranges))
        }
    }

    /// A range that is negative or inverted is untrusted input and must not trap.
    func testInvalidRangesAreRejectedAtConstruction() {
        XCTAssertNil(ByteRange(lowerBound: -1, upperBound: 5))
        XCTAssertNil(ByteRange(lowerBound: 9, upperBound: 2))
        XCTAssertNotNil(ByteRange(lowerBound: 0, upperBound: 0))
        XCTAssertEqual(ByteRange(lowerBound: 4, upperBound: 9)?.count, 5)
    }

    /// `collect(limit:)` must refuse to grow without bound — the whole point of
    /// requiring the limit rather than defaulting it.
    func testCollectRefusesToExceedItsLimit() async throws {
        let p = capable()
        let item = try await p.upload(zeros(5_000), name: "big", to: nil)
        do {
            _ = try await p.download(item.remoteID, range: nil).collect(limit: 100)
            XCTFail("collect should have refused to exceed its limit")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .itemTooLarge(limitInBytes: 100))
        }
    }

    /// The manifest must not advertise what the protocol cannot express.
    func testTheManifestOnlyDeclaresExpressibleCapabilities() {
        let declared = MockProvider.fullyCapableManifest().supportedOperations
        for notYetExpressible: ProviderOperation in [.move, .multipart, .resumableUpload, .resumableDownload] {
            XCTAssertFalse(
                declared.contains(notYetExpressible),
                "\(notYetExpressible) is advertised but StorageProvider exposes no operation for it (issue #59)"
            )
        }
    }

    // MARK: - Fault phases: the ambiguity recovery exists for (#58, R-003 #12)

    /// **The dangerous case.** The destination committed the object and the
    /// caller never learned it. Before fault phases existed this could not be
    /// simulated at all, so the most safety-critical recovery path in the
    /// product — §66's reconciliation, and the way out of `finalising` — had no
    /// test behind it.
    func testAPostMutationFaultLeavesTheObjectAtTheProvider() async throws {
        let p = capable {
            $0.faults = [.init(operation: .upload, callIndex: 0,
                               error: .indeterminate(detail: "completion timed out"),
                               phase: .afterMutationBeforeResponse)]
        }

        do {
            _ = try await p.upload(bytes("payload"), name: "ghost.txt", to: nil)
            XCTFail("the post-mutation fault did not fire")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .indeterminate(detail: "completion timed out"))
            XCTAssertFalse(error.isRetryable, "retrying an unknown outcome creates duplicates")
            XCTAssertTrue(error.requiresReconciliation)
        }

        // The caller saw a failure. The provider disagrees.
        let count = await p.itemCount()
        XCTAssertEqual(count, 1, "the object IS stored despite the caller seeing an error")

        // Reconciliation — asking the destination what it holds, per §66 — finds
        // it. A naive retry would have produced a second copy.
        let page = try await p.listContainer(nil, pageToken: nil)
        XCTAssertEqual(page.items.map(\.name), ["ghost.txt"])
    }

    /// The contrast case: a fault before the mutation leaves nothing behind, so
    /// a retry is safe. Distinguishing the two is the entire point.
    func testAPreMutationFaultLeavesNothingBehind() async throws {
        let p = capable {
            $0.faults = [.init(operation: .upload, callIndex: 0,
                               error: .transient(underlying: "connection reset"),
                               phase: .beforeMutation)]
        }
        do {
            _ = try await p.upload(bytes("payload"), name: "never.txt", to: nil)
            XCTFail("the fault did not fire")
        } catch let error as ProviderError {
            XCTAssertTrue(error.isRetryable)
            XCTAssertFalse(error.requiresReconciliation)
        }
        let count = await p.itemCount()
        XCTAssertEqual(count, 0, "nothing should have been stored")
    }

    /// A delete that succeeded but failed to report is equally ambiguous, and in
    /// the opposite direction: retrying it would report `notFound` and could be
    /// mistaken for the item never having existed.
    func testAPostMutationFaultOnDeleteStillRemovesTheItem() async throws {
        let p = capable {
            $0.faults = [.init(operation: .delete, callIndex: 0,
                               error: .indeterminate(detail: "timeout"),
                               phase: .afterMutationBeforeResponse)]
        }
        let item = try await p.upload(bytes("x"), name: "x", to: nil)
        do {
            try await p.delete(item.remoteID)
            XCTFail("the post-mutation fault did not fire")
        } catch let error as ProviderError {
            XCTAssertTrue(error.requiresReconciliation)
        }
        let count = await p.itemCount()
        XCTAssertEqual(count, 0, "the delete DID take effect despite the reported failure")
    }

    /// An unsupported operation is refused before any fault is consumed, so
    /// capability enforcement stays predictable no matter what is scheduled.
    func testUnsupportedOperationTakesPrecedenceOverAScheduledFault() async throws {
        var c = MockProvider.Configuration(manifest: MockProvider.uploadOnlyManifest())
        c.faults = [.init(operation: .delete, callIndex: 0, error: .transient(underlying: "x"))]
        let p = MockProvider(configuration: c)
        let item = try await p.upload(bytes("x"), name: "x", to: nil)
        do {
            try await p.delete(item.remoteID)
            XCTFail("should have been refused")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .unsupportedOperation(.delete),
                           "capability enforcement must precede fault injection")
        }
    }

    // MARK: - R-004 medium regressions

    /// R-004 #15. The limit was checked AFTER appending, so it was exceeded in
    /// memory before it was enforced — which defeats having one.
    func testCollectEnforcesItsLimitBeforeAppending() async throws {
        let p = capable()
        let item = try await p.upload(zeros(1_000), name: "x", to: nil)
        do {
            _ = try await p.download(item.remoteID, range: nil).collect(limit: 10)
            XCTFail("collect should have refused")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .itemTooLarge(limitInBytes: 10))
        }
    }

    /// R-004 #15. A non-positive bound is a caller error, not something to
    /// silently reinterpret as 1 — quietly changing it violates the contract
    /// the parameter states.
    func testANonPositiveChunkBoundIsRejectedRatherThanReinterpreted() async {
        do {
            for try await _ in InMemoryPayload("abc").chunks(ofAtMost: 0) {}
            XCTFail("a zero chunk bound should be rejected")
        } catch let e as ProviderError {
            XCTAssertEqual(e, .itemTooLarge(limitInBytes: 0))
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    /// R-004 #13. The ticket was discarded, so an ambiguously-successful
    /// container creation could not be simulated at all.
    func testAPostMutationFaultOnContainerCreationStillCreatesIt() async throws {
        let p = capable {
            $0.faults = [.init(operation: .containers, callIndex: 0,
                               error: .indeterminate(detail: "timeout"),
                               phase: .afterMutationBeforeResponse)]
        }
        do {
            _ = try await p.createContainer(named: "Album", in: nil)
            XCTFail("the post-mutation fault did not fire")
        } catch let e as ProviderError {
            XCTAssertTrue(e.requiresReconciliation)
        }
        let count = await p.itemCount()
        XCTAssertEqual(count, 1, "the container WAS created despite the reported failure")
    }

    /// R-004 #12. A truncated source must not be committed as a complete
    /// object. If the source knew its length, a short read is corruption.
    func testAShortSourceIsRefusedRatherThanStoredTruncated() async throws {
        let p = capable()
        do {
            _ = try await p.upload(TruncatingPayload(claimed: 100, actual: 10),
                                   name: "short", to: nil, maximumChunkBytes: 8)
            XCTFail("a short read should not commit")
        } catch let e as ProviderError {
            XCTAssertTrue(e.requiresReconciliation, "a truncated upload is ambiguous, not a clean failure")
        }
        let count = await p.itemCount()
        XCTAssertEqual(count, 0)
    }
}

/// Claims one length and delivers another, to prove a short read is caught.
private struct TruncatingPayload: PayloadSource {
    let claimed: Int
    let actual: Int
    var totalBytes: Int64? { Int64(claimed) }

    func chunks(ofAtMost maxBytes: Int) -> AsyncThrowingStream<Data, Error> {
        let n = actual
        return AsyncThrowingStream { c in
            c.yield(Data(repeating: 0, count: n))
            c.finish()
        }
    }
}
