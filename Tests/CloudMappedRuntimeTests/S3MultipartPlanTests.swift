// =============================================================================
// CloudMapped — S3MultipartPlanTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
@testable import CloudMappedRuntime
import CloudMappedCore

final class S3MultipartPlannerTests: XCTestCase {

    private let planner = S3MultipartPlanner()
    private let MiB: Int64 = 1024 * 1024
    private let GiB: Int64 = 1024 * 1024 * 1024

    private func plan(_ size: Int64, _ p: S3MultipartPlanner? = nil) throws -> S3UploadMethod {
        switch (p ?? planner).plan(size: size) {
        case .success(let method): return method
        case .failure(let reason): throw reason
        }
    }

    // MARK: - Method selection

    func testSmallObjectsUseASinglePut() throws {
        XCTAssertFalse(try plan(1).isMultipart)
        XCTAssertFalse(try plan(99 * MiB).isMultipart)
    }

    func testLargeObjectsUseMultipart() throws {
        XCTAssertTrue(try plan(100 * MiB).isMultipart)
        XCTAssertTrue(try plan(500 * MiB).isMultipart)
    }

    // MARK: - Part boundaries

    /// The cheapest possible correctness check: the parts must cover exactly
    /// the source, with no byte dropped or counted twice.
    func testPartsCoverTheObjectExactlyAndContiguously() throws {
        for size in [100 * MiB, 137 * MiB + 7, 1 * GiB, 3 * GiB + 1] {
            let method = try plan(size)
            XCTAssertEqual(method.totalBytes, size, "plan for \(size) does not cover the object")

            var expectedOffset: Int64 = 0
            for (index, part) in method.parts.enumerated() {
                XCTAssertEqual(part.number, index + 1, "S3 part numbers are 1-based")
                XCTAssertEqual(part.offset, expectedOffset, "parts must be contiguous")
                XCTAssertGreaterThan(part.size, 0)
                expectedOffset += part.size
            }
        }
    }

    /// S3 requires every part except the LAST to be at least 5 MiB. Violating
    /// it fails at the provider, typically after the bytes have been sent.
    func testEveryPartExceptTheLastMeetsS3sMinimum() throws {
        for size in [100 * MiB, 100 * MiB + 1, 1 * GiB + 3] {
            let parts = try plan(size).parts
            for part in parts.dropLast() {
                XCTAssertGreaterThanOrEqual(
                    part.size, S3MultipartPlanner.minimumPartBytes,
                    "part \(part.number) of a \(size)-byte object is below S3's minimum")
            }
        }
    }

    /// S3's 10,000-part limit binds long before its object-size limit does. A
    /// planner ignoring it fails at part 10,001 — after nearly the whole object
    /// has been uploaded, which is the most expensive moment to find out.
    func testThePartSizeGrowsRatherThanExceedingTheTenThousandPartLimit() throws {
        // At a fixed 8 MiB, 4 TiB would need over 500,000 parts.
        let huge: Int64 = 4 * 1024 * GiB
        let parts = try plan(huge).parts
        XCTAssertLessThanOrEqual(parts.count, S3MultipartPlanner.maximumParts)
        XCTAssertEqual(parts.reduce(0) { $0 + $1.size }, huge)
        XCTAssertGreaterThan(parts[0].size, 8 * MiB, "the part size should have grown")
    }

    // MARK: - Refusals

    func testAnObjectLargerThanS3PermitsIsRefused() {
        let tooBig = S3MultipartPlanner.maximumObjectBytes + 1
        guard case let .failure(reason) = planner.plan(size: tooBig) else {
            return XCTFail("should have been refused")
        }
        XCTAssertEqual(reason, .tooLargeForS3(size: tooBig, limit: S3MultipartPlanner.maximumObjectBytes))
    }

    func testANegativeSizeIsRefusedRatherThanCoerced() {
        guard case let .failure(reason) = planner.plan(size: -1) else {
            return XCTFail("should have been refused")
        }
        XCTAssertEqual(reason, .negativeSize(-1))
    }

    func testAPartSizeBelowS3sMinimumIsRefused() {
        let bad = S3MultipartPlanner(multipartThresholdBytes: 10, partSizeBytes: 1024)
        guard case let .failure(reason) = bad.plan(size: 1_000_000) else {
            return XCTFail("should have been refused")
        }
        XCTAssertEqual(reason, .partSizeBelowMinimum(
            requested: 1024, minimum: S3MultipartPlanner.minimumPartBytes))
    }

    // MARK: - Edge cases

    /// A zero-byte object is legitimate and must still produce something the
    /// completion call can assemble.
    func testAZeroByteObjectPlansCleanly() throws {
        let method = try plan(0)
        XCTAssertFalse(method.isMultipart)
        XCTAssertEqual(method.totalBytes, 0)
    }

    /// An object just over the single-PUT ceiling must go multipart even if it
    /// is under the configured threshold, because S3 will refuse the PUT.
    func testAnObjectAboveTheSinglePutCeilingIsAlwaysMultipart() throws {
        let permissive = S3MultipartPlanner(multipartThresholdBytes: 100 * 1024 * GiB,
                                            partSizeBytes: 8 * 1024 * 1024)
        let method = try plan(S3MultipartPlanner.maximumSinglePutBytes + 1, permissive)
        XCTAssertTrue(method.isMultipart, "S3 refuses a single PUT above 5 GiB")
    }

    /// §69: multipart, resume and delta are three different things. A part's
    /// range is expressible, which is what a RESUME would later need — but
    /// having ranges does not make this resumable, and conflating them is the
    /// confusion §69 exists to prevent.
    func testPartsExposeRangesWithoutClaimingToBeResumable() throws {
        let parts = try plan(100 * MiB).parts
        let first = try XCTUnwrap(parts.first?.range)
        XCTAssertEqual(first.lowerBound, 0)
        XCTAssertEqual(first.count, parts[0].size)
    }

    // MARK: - R-005 regressions

    /// R-005 finding 10. `size + partSize - 1` overflowed and TRAPPED — the
    /// planner crashing on its own public input.
    func testAnAbsurdPartSizeIsRefusedRatherThanTrapping() {
        let planner = S3MultipartPlanner(multipartThresholdBytes: 1, partSizeBytes: Int64.max)
        guard case let .failure(reason) = planner.plan(size: 100 * 1024 * 1024) else {
            return XCTFail("should have been refused")
        }
        XCTAssertEqual(reason, .partSizeAboveMaximum(
            requested: Int64.max, maximum: S3MultipartPlanner.maximumPartBytes))
    }

    /// R-005 finding 11. A 6 GiB configured part produced 6 GiB parts, which S3
    /// refuses — after the bytes have been sent.
    func testNoPartMayExceedS3sFiveGibibyteMaximum() throws {
        let over = S3MultipartPlanner(multipartThresholdBytes: 1, partSizeBytes: 6 * GiB)
        guard case .failure = over.plan(size: 12 * GiB) else {
            return XCTFail("a part size above S3's maximum must be refused")
        }

        // And adaptive growth must not push past it either.
        let huge = S3MultipartPlanner.maximumObjectBytes
        let parts = try plan(huge)
        for part in parts.parts {
            XCTAssertLessThanOrEqual(part.size, S3MultipartPlanner.maximumPartBytes,
                                     "growth produced a part S3 will refuse")
        }
    }

    /// R-005 finding 12. The object ceiling is DERIVED from 10,000 x 5 GiB
    /// rather than asserted as a stale constant.
    func testTheObjectCeilingIsDerivedFromTheRealLimits() {
        XCTAssertEqual(S3MultipartPlanner.maximumObjectBytes,
                       Int64(S3MultipartPlanner.maximumParts) * S3MultipartPlanner.maximumPartBytes)
        XCTAssertGreaterThan(S3MultipartPlanner.maximumObjectBytes, 5 * 1024 * GiB,
                             "the old hard-coded 5 TiB rejected objects AWS accepts")
    }
}
