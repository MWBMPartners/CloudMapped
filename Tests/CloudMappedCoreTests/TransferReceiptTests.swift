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
    /// after upload" today with no verification behind it.
    func testCompleteEvidenceRequiresProvenIntegrityNotMerelySuccess() {
        XCTAssertTrue(receipt().hasCompleteVerificationEvidence)

        XCTAssertFalse(receipt(verification: .basic).hasCompleteVerificationEvidence,
                       "a size check must never authorise deleting the only other copy")
        XCTAssertFalse(receipt(verification: .standard).hasCompleteVerificationEvidence,
                       "a provider ETag is not proof the bytes we sent arrived")
        XCTAssertFalse(receipt(checksum: nil).hasCompleteVerificationEvidence,
                       "a strong level with no digest recorded proves nothing")
        XCTAssertFalse(receipt(outcome: .failed).hasCompleteVerificationEvidence)
        XCTAssertFalse(receipt(outcome: .cancelled).hasCompleteVerificationEvidence)
    }

    /// R-004 finding 5. An EMPTY checksum string previously satisfied the gate,
    /// because a non-nil string was mistaken for evidence.
    func testAnEmptyOrBlankChecksumIsNotEvidence() {
        XCTAssertFalse(receipt(checksum: "").hasCompleteVerificationEvidence)
        XCTAssertFalse(receipt(checksum: "   ").hasCompleteVerificationEvidence)
    }

    /// R-004 finding 5. A receipt with no source identity, no source generation
    /// and no destination identifier also passed. Incomplete evidence is not
    /// evidence.
    func testIncompleteEvidenceDoesNotAuthoriseAnything() {
        let hollow = TransferReceipt(
            id: UUID(), client: nil, sourceItem: nil, sourceContentGeneration: nil,
            destinationEndpoint: UUID(), destinationRemoteID: nil, transferredBytes: 0,
            route: .directServerToServer, executor: .native, verification: .strong,
            checksum: "abc", startedAt: Date(), completedAt: Date(), outcome: .committed)
        XCTAssertFalse(hollow.hasCompleteVerificationEvidence)
    }

    /// R-004 finding 5, and the most important one. A receipt is HISTORY. It
    /// proves generation G1 was uploaded; it says nothing about a source now at
    /// G2, and deleting on the strength of it destroys the user's only copy of
    /// the newer content.
    func testAStaleReceiptDoesNotAuthoriseDeletingAChangedSource() {
        let item = UUID()
        let r = TransferReceipt(
            id: UUID(), client: nil, sourceItem: item,
            sourceContentGeneration: Generation("G1"),
            destinationEndpoint: UUID(), destinationRemoteID: "remote-1",
            transferredBytes: 10, route: .directServerToServer, executor: .native,
            verification: .strong, checksum: "abc",
            startedAt: Date(), completedAt: Date(), outcome: .committed)

        XCTAssertTrue(r.authorisesDeletingSource(currentItem: item, currentGeneration: Generation("G1")))
        XCTAssertFalse(r.authorisesDeletingSource(currentItem: item, currentGeneration: Generation("G2")),
                       "the source changed after the upload — deleting would destroy the newer content")
        XCTAssertFalse(r.authorisesDeletingSource(currentItem: UUID(), currentGeneration: Generation("G1")),
                       "a receipt for one item must not authorise deleting another")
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
