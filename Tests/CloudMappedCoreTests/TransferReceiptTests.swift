// =============================================================================
// CloudMapped — TransferReceiptTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
@testable import CloudMappedCore

final class VerificationLevelTests: XCTestCase {

    func testLevelsOrderFromWeakestToStrongest() {
        XCTAssertLessThan(VerificationLevel.basic, .standard)
        XCTAssertLessThan(VerificationLevel.standard, .strong)
        XCTAssertLessThan(VerificationLevel.strong, .maximum)
    }

    /// §70's evidence types are not interchangeable. A matching size says almost
    /// nothing; an ETag is a provider's opinion about its own storage rather
    /// than a check on the bytes CloudMapped sent.
    func testOnlyStrongAndAboveProveContentIntegrity() {
        XCTAssertFalse(VerificationLevel.basic.provesContentIntegrity)
        XCTAssertFalse(VerificationLevel.standard.provesContentIntegrity)
        XCTAssertTrue(VerificationLevel.strong.provesContentIntegrity)
        XCTAssertTrue(VerificationLevel.maximum.provesContentIntegrity)
    }
}

final class TransferReceiptTests: XCTestCase {

    private func receipt(
        outcome: TransferOutcome = .committed,
        verification: VerificationLevel = .strong,
        checksum: String? = "abc123",
        route: TransferRoute = .directServerToServer
    ) -> TransferReceipt {
        TransferReceipt(
            id: UUID(), client: "ltd.mwbmpartners.meedyaconverter",
            sourceItem: UUID(), sourceContentGeneration: Generation("c-1"),
            destinationEndpoint: UUID(), destinationRemoteID: "remote-1",
            transferredBytes: 1024, route: route, executor: .native,
            verification: verification, checksum: checksum,
            startedAt: Date(timeIntervalSince1970: 1_000),
            completedAt: Date(timeIntervalSince1970: 1_030),
            outcome: outcome)
    }

    func testDurationIsComputedFromTheRecordedTimes() {
        XCTAssertEqual(receipt().duration, 30)
    }

    /// §254 and the most destructive option CloudMapped will offer. A committed
    /// outcome ALONE is not sufficient — MeedyaConverter offers "delete local
    /// after upload" today with no verification behind it, which is exactly the
    /// combination this refuses.
    func testDeletingTheSourceRequiresProvenIntegrityNotMerelySuccess() {
        XCTAssertTrue(receipt().isSafeToDeleteSource)

        XCTAssertFalse(receipt(verification: .basic).isSafeToDeleteSource,
                       "a size check must never authorise deleting the only other copy")
        XCTAssertFalse(receipt(verification: .standard).isSafeToDeleteSource,
                       "a provider ETag is not proof the bytes we sent arrived")
        XCTAssertFalse(receipt(checksum: nil).isSafeToDeleteSource,
                       "a strong level with no digest recorded proves nothing")
        XCTAssertFalse(receipt(outcome: .failed).isSafeToDeleteSource)
        XCTAssertFalse(receipt(outcome: .cancelled).isSafeToDeleteSource)
    }

    /// §84 and §86: whether the bytes crossed this machine must be answerable
    /// from the receipt, not inferred.
    func testTheReceiptSaysWhetherLocalBandwidthWasUsed() {
        XCTAssertTrue(receipt(route: .localRelay).route.usedLocalBandwidth)
        XCTAssertFalse(receipt(route: .providerServerSideCopy).route.usedLocalBandwidth)
        XCTAssertFalse(receipt(route: .directServerToServer).route.usedLocalBandwidth)
    }

    /// The receipt records WHICH version was transferred, so a later local edit
    /// cannot be mistaken for a failed upload (§72, §73).
    func testTheReceiptPinsTheSourceContentGeneration() {
        XCTAssertEqual(receipt().sourceContentGeneration, Generation("c-1"))
    }
}
