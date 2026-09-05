// =============================================================================
// CloudMapped — TransferJobTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
@testable import CloudMappedCore

final class TransferPriorityTests: XCTestCase {

    /// §63: an interactive save must never queue behind a large background job.
    /// Ordering is what makes that expressible.
    func testInteractiveSortsAheadOfEverything() {
        XCTAssertLessThan(TransferPriority.interactive, .normal)
        XCTAssertLessThan(TransferPriority.normal, .background)
        XCTAssertLessThan(TransferPriority.background, .maintenance)

        let queue: [TransferPriority] = [.maintenance, .background, .interactive, .normal]
        XCTAssertEqual(queue.sorted(), [.interactive, .normal, .background, .maintenance])
    }
}

final class TransferJobTests: XCTestCase {

    private func job(
        verification: VerificationLevel = .automatic,
        source: UUID = UUID(), destination: UUID = UUID()
    ) -> TransferJob {
        TransferJob(id: UUID(), operation: .upload, source: source, destination: destination,
                    priority: .normal, requestedVerification: verification,
                    createdAt: Date(timeIntervalSince1970: 0))
    }

    /// §70's levels are a FLOOR, not a target. Verifying less than was asked is
    /// the failure that matters; verifying more is always acceptable.
    func testRequestedVerificationIsAFloorNotATarget() {
        let strict = job(verification: .strong)
        XCTAssertTrue(strict.isVerificationSufficient(.strong))
        XCTAssertTrue(strict.isVerificationSufficient(.maximum), "exceeding the request is fine")
        XCTAssertFalse(strict.isVerificationSufficient(.standard), "falling short is not")
        XCTAssertFalse(strict.isVerificationSufficient(.basic))
    }

    /// `.automatic` defers to the provider's recommendation, so any level
    /// satisfies it.
    func testAutomaticAcceptsWhateverTheProviderRecommends() {
        let auto = job(verification: .automatic)
        for level in VerificationLevel.allCases {
            XCTAssertTrue(auto.isVerificationSufficient(level))
        }
    }
}

final class TransferPreflightTests: XCTestCase {

    private let endpointA = UUID()
    private let endpointB = UUID()

    private func allowed(_ name: CapabilityName = "provider.s3.upload") -> CapabilityDecision {
        CapabilityDecision(name: name, verdicts: CapabilityLayer.allCases.map {
            LayerVerdict(layer: $0, raw: .allow, resolved: .allow)
        })
    }

    private func denied(by layers: [CapabilityLayer]) -> CapabilityDecision {
        CapabilityDecision(name: "provider.s3.upload", verdicts: CapabilityLayer.allCases.map {
            LayerVerdict(layer: $0, raw: layers.contains($0) ? .deny : .allow,
                         resolved: layers.contains($0) ? .deny : .allow)
        })
    }

    private func job() -> TransferJob {
        TransferJob(id: UUID(), operation: .upload, source: endpointA, destination: endpointB,
                    createdAt: Date(timeIntervalSince1970: 0))
    }

    func testACleanJobPassesPreflight() {
        let failures = TransferPreflight.check(
            job: job(), capability: allowed(), sourceIsStable: true, sourceSizeBytes: 100,
            destinationCredentialsAvailable: true, providerLimitBytes: 1_000,
            destinationAvailableBytes: 1_000, localStagingAvailableBytes: 1_000)
        XCTAssertTrue(failures.isEmpty, "\(failures)")
    }

    /// §47: uploading a file still being written captures a partial. This is
    /// the check that stops a save-in-progress becoming a corrupt remote copy.
    func testAnUnstableSourceIsRefused() {
        let failures = TransferPreflight.check(
            job: job(), capability: allowed(), sourceIsStable: false, sourceSizeBytes: 100,
            destinationCredentialsAvailable: true, providerLimitBytes: nil,
            destinationAvailableBytes: nil, localStagingAvailableBytes: nil)
        XCTAssertTrue(failures.contains(.sourceUnstable))
    }

    /// ALL failures are reported, not the first. A user fixing one problem only
    /// to hit the next is a worse experience than being told both, and §83
    /// requires CloudMapped to explain itself properly.
    func testEveryFailureIsReportedNotJustTheFirst() {
        let failures = TransferPreflight.check(
            job: job(), capability: denied(by: [.remotePolicy]), sourceIsStable: false,
            sourceSizeBytes: 10_000, destinationCredentialsAvailable: false,
            providerLimitBytes: 100, destinationAvailableBytes: 50,
            localStagingAvailableBytes: 20)

        XCTAssertTrue(failures.contains(.sourceUnstable))
        XCTAssertTrue(failures.contains(.credentialsMissing(endpoint: endpointB)))
        XCTAssertTrue(failures.contains(.itemTooLarge(size: 10_000, limit: 100)))
        XCTAssertTrue(failures.contains(.insufficientQuota(needed: 10_000, available: 50)))
        XCTAssertTrue(failures.contains(.insufficientLocalSpace(needed: 10_000, available: 20)))
        XCTAssertTrue(failures.contains { if case .capabilityDenied = $0 { true } else { false } })
        XCTAssertGreaterThanOrEqual(failures.count, 6)
    }

    /// The denial names WHICH layers refused, so §83 can explain it rather than
    /// saying "not permitted".
    func testACapabilityDenialNamesTheRefusingLayers() {
        let failures = TransferPreflight.check(
            job: job(), capability: denied(by: [.userEntitlement, .remotePolicy]),
            sourceIsStable: true, sourceSizeBytes: nil,
            destinationCredentialsAvailable: true, providerLimitBytes: nil,
            destinationAvailableBytes: nil, localStagingAvailableBytes: nil)

        guard case let .capabilityDenied(_, layers)? = failures.first(where: {
            if case .capabilityDenied = $0 { return true } else { return false }
        }) else { return XCTFail("expected a capability denial") }
        XCTAssertEqual(layers, [.userEntitlement, .remotePolicy])
    }

    func testTransferringAnEndpointToItselfIsRefused() {
        let same = TransferJob(id: UUID(), operation: .upload, source: endpointA,
                               destination: endpointA, createdAt: Date(timeIntervalSince1970: 0))
        let failures = TransferPreflight.check(
            job: same, capability: allowed(), sourceIsStable: true, sourceSizeBytes: nil,
            destinationCredentialsAvailable: true, providerLimitBytes: nil,
            destinationAvailableBytes: nil, localStagingAvailableBytes: nil)
        XCTAssertTrue(failures.contains(.sourceAndDestinationIdentical))
    }

    /// An unknown size cannot be checked against a limit. §64 must not invent
    /// one — a streaming source genuinely does not know its length, and
    /// assuming zero would let an oversized transfer start.
    func testAnUnknownSizeSkipsSizeChecksRatherThanAssumingZero() {
        let failures = TransferPreflight.check(
            job: job(), capability: allowed(), sourceIsStable: true, sourceSizeBytes: nil,
            destinationCredentialsAvailable: true, providerLimitBytes: 10,
            destinationAvailableBytes: 10, localStagingAvailableBytes: 10)
        XCTAssertTrue(failures.isEmpty, "unknown size must not fabricate a size failure: \(failures)")
    }

    /// Every failure must render as something a person can act on.
    func testEveryFailureExplainsItself() {
        let all: [PreflightFailure] = [
            .sourceUnstable, .credentialsMissing(endpoint: endpointB),
            .capabilityDenied("provider.s3.upload", layers: [.remotePolicy]),
            .itemTooLarge(size: 5, limit: 1), .insufficientQuota(needed: 5, available: 1),
            .insufficientLocalSpace(needed: 5, available: 1),
            .providerUnavailable("s3", .temporarilyDisabled),
            .sourceAndDestinationIdentical,
        ]
        for failure in all {
            XCTAssertGreaterThan(failure.description.count, 20, "\(failure) explains too little")
        }
    }
}
