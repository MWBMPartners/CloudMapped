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

    private func bytes(_ s: String) -> Data { Data(s.utf8) }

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
        let back = try await p.download(item.remoteID)
        XCTAssertEqual(back, bytes("hello"))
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
        repeat {
            let page = try await p.listContainer(nil, pageToken: token)
            seen.append(contentsOf: page.items.map(\.remoteID))
            token = page.nextPageToken
            pages += 1
            XCTAssertLessThan(pages, 20, "pagination did not terminate")
        } while token != nil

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
            _ = try await p.download(item.remoteID)
            XCTFail("download of a deleted item should fail")
        } catch let error as ProviderError {
            XCTAssertEqual(error, .notFound(item.remoteID))
        }
    }

    func testQuotaReflectsStoredBytesAndRefusesOverflow() async throws {
        let p = capable { $0.totalQuotaBytes = 10 }
        _ = try await p.upload(Data(repeating: 0, count: 8), name: "big", to: nil)
        let q = try await p.quota()
        XCTAssertEqual(q.usedBytes, 8)
        XCTAssertEqual(q.availableBytes, 2)

        do {
            _ = try await p.upload(Data(repeating: 0, count: 5), name: "toomuch", to: nil)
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
            _ = try await p.upload(Data(repeating: 0, count: 5), name: "x", to: nil)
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
                case .download: _ = try await p.download(item.remoteID)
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
    func testDeclaredCapabilitiesMatchActualBehaviour() async throws {
        for provider in [capable(), uploadOnly()] {
            let m = provider.manifest
            do {
                _ = try await provider.upload(bytes("x"), name: "x", to: nil)
                XCTAssertTrue(m.supports(.upload), "\(m.id) performed an upload it does not declare")
            } catch ProviderError.unsupportedOperation(.upload) {
                XCTAssertFalse(m.supports(.upload), "\(m.id) refused an upload it declares")
            }
        }
    }
}
