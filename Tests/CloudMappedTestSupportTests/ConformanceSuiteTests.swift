// =============================================================================
// CloudMapped — ConformanceSuiteTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
import Foundation
@testable import CloudMappedTestSupport
import CloudMappedCore

final class ConformanceSuiteTests: XCTestCase {

    /// A capable provider passes, and nothing is silently skipped.
    func testACapableProviderConforms() async {
        let report = await ConformanceSuite.run(
            against: MockProvider(manifest: MockProvider.fullyCapableManifest()))
        XCTAssertTrue(report.passed, report.summary)
        XCTAssertFalse(report.results.isEmpty)
    }

    /// The point of the suite: an upload-only provider ALSO conforms, by
    /// refusing cleanly rather than by supporting everything.
    func testAnUploadOnlyProviderConformsByRefusingCleanly() async {
        let report = await ConformanceSuite.run(
            against: MockProvider(manifest: MockProvider.uploadOnlyManifest()))
        XCTAssertTrue(report.passed, report.summary)

        let refused = report.results.filter { $0.outcome == .correctlyRefused }.compactMap(\.operation)
        XCTAssertTrue(refused.contains(.rename), "rename should have been correctly refused")
        XCTAssertTrue(refused.contains(.delete), "delete should have been correctly refused")
    }

    /// A manifest that promises what the provider cannot do must FAIL
    /// conformance. This is the failure §151 exists to catch, so the suite is
    /// tested against a deliberately mis-declared provider rather than assumed
    /// to work.
    func testAProviderThatOverDeclaresFailsConformance() async {
        // Claims rename and delete; MockProvider will refuse them because the
        // manifest it enforces internally is the same one — so instead build a
        // provider whose DECLARED set is wider than what it will perform.
        let lying = OverDeclaringProvider(
            actual: MockProvider.uploadOnlyManifest(id: "liar"),
            declaredExtra: [.rename, .delete])
        let report = await ConformanceSuite.run(against: lying)

        XCTAssertFalse(report.passed, "a provider refusing what it declares must fail conformance")
        let failedOps = Set(report.failures.compactMap(\.operation))
        XCTAssertTrue(failedOps.contains(.rename) || failedOps.contains(.delete), report.summary)
    }

    /// Coverage gaps are reported, not hidden. A suite that silently omits
    /// checks reads as broader assurance than it gives.
    func testCoverageGapsAreDeclaredExplicitly() async {
        let report = await ConformanceSuite.run(
            against: MockProvider(manifest: MockProvider.fullyCapableManifest()))
        let gaps = report.results.filter {
            if case .notImplemented = $0.outcome { return true } else { return false }
        }
        XCTAssertGreaterThanOrEqual(gaps.count, 5, "known gaps must remain visible in the report")
        XCTAssertTrue(report.passed, "a declared gap is not a failure")
    }

    func testSummaryNamesTheProviderAndTheFailures() async {
        let report = await ConformanceSuite.run(
            against: MockProvider(manifest: MockProvider.fullyCapableManifest()))
        XCTAssertTrue(report.summary.contains("mock"))
    }
}

    // MARK: - R-004 negative controls

    /// R-004 finding 7, and the most serious defect in the suite. The suite's
    /// OWN assertions were being caught by the generic handler and recorded as
    /// `.passed` for any declared operation — so a corrupted download, a
    /// duplicated listing, a rename that moved the content generation and an
    /// ineffective delete ALL passed. The suite was decorative for precisely
    /// the properties it existed to check.
    func testAProviderThatCorruptsDataFailsConformance() async {
        let report = await ConformanceSuite.run(against: CorruptingProvider())
        XCTAssertFalse(report.passed,
                       "a provider returning corrupted bytes must FAIL conformance:\n\(report.summary)")
        XCTAssertTrue(report.summary.contains("round-trip"), report.summary)
    }

    /// R-004 finding 8. A refusal must name the operation actually attempted.
    /// Previously `unsupportedOperation(.nestedFolders)` was accepted for ANY
    /// probe, so an undeclared quota call refusing with the wrong operation
    /// counted as correct.
    func testARefusalNamingTheWrongOperationIsAFailure() async {
        let report = await ConformanceSuite.run(against: MisrefusingProvider())
        XCTAssertFalse(report.passed, report.summary)
        XCTAssertTrue(report.summary.contains("expected"), report.summary)
    }

/// A provider whose manifest declares more than it will actually perform.
///
/// Exists solely to prove the conformance suite catches a lying manifest — the
/// suite is a safety net, and an untested safety net is decoration.
private struct OverDeclaringProvider: StorageProvider {
    let inner: MockProvider
    let manifest: ProviderManifest

    init(actual: ProviderManifest, declaredExtra: Set<ProviderOperation>) {
        self.inner = MockProvider(manifest: actual)
        self.manifest = ProviderManifest(
            id: actual.id,
            displayName: actual.displayName,
            supportedOperations: actual.supportedOperations.union(declaredExtra),
            apiProvenance: actual.apiProvenance,
            supportState: actual.supportState)
    }

    func describe(_ i: RemoteItemID) async throws -> RemoteItem? { try await inner.describe(i) }
    func listContainer(_ c: RemoteItemID?, pageToken: String?) async throws -> ItemPage {
        try await inner.listContainer(c, pageToken: pageToken)
    }
    func upload(_ s: any PayloadSource, name: String, to c: RemoteItemID?, maximumChunkBytes: Int) async throws -> RemoteItem {
        try await inner.upload(s, name: name, to: c, maximumChunkBytes: maximumChunkBytes)
    }
    func download(_ i: RemoteItemID, range: ByteRange?) async throws -> PayloadStream {
        try await inner.download(i, range: range)
    }
    func rename(_ i: RemoteItemID, to n: String) async throws -> RemoteItem {
        try await inner.rename(i, to: n)
    }
    func delete(_ i: RemoteItemID) async throws { try await inner.delete(i) }
    func createContainer(named n: String, in p: RemoteItemID?) async throws -> RemoteItem {
        try await inner.createContainer(named: n, in: p)
    }
    func quota() async throws -> ProviderQuota { try await inner.quota() }
}

/// Refuses everything with the WRONG operation name, to prove the suite checks
/// which operation a refusal names rather than accepting any refusal.
private struct MisrefusingProvider: StorageProvider {
    let manifest = ProviderManifest(
        id: "misrefusing", displayName: "Misrefusing",
        supportedOperations: [.upload, .containers],
        apiProvenance: .reverseEngineered, supportState: .experimental)

    func describe(_ i: RemoteItemID) async throws -> RemoteItem? { nil }
    func listContainer(_ c: RemoteItemID?, pageToken: String?) async throws -> ItemPage {
        throw ProviderError.unsupportedOperation(.nestedFolders)
    }
    func upload(_ s: any PayloadSource, name: String, to c: RemoteItemID?, maximumChunkBytes: Int) async throws -> RemoteItem {
        throw ProviderError.unsupportedOperation(.nestedFolders)
    }
    func download(_ i: RemoteItemID, range: ByteRange?) async throws -> PayloadStream {
        throw ProviderError.unsupportedOperation(.nestedFolders)
    }
    func rename(_ i: RemoteItemID, to n: String) async throws -> RemoteItem {
        throw ProviderError.unsupportedOperation(.nestedFolders)
    }
    func delete(_ i: RemoteItemID) async throws { throw ProviderError.unsupportedOperation(.nestedFolders) }
    func createContainer(named n: String, in p: RemoteItemID?) async throws -> RemoteItem {
        throw ProviderError.unsupportedOperation(.nestedFolders)
    }
    func quota() async throws -> ProviderQuota { throw ProviderError.unsupportedOperation(.nestedFolders) }
}
