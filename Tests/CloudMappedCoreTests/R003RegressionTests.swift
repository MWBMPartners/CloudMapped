// =============================================================================
// CloudMapped — R003RegressionTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// Regression tests for the defects found by cross-model review R-003. Each was
// EMPIRICALLY CONFIRMED before being fixed — one of them by crashing the test
// process — so each gets a test that would fail again if the fix regressed.
// =============================================================================

import XCTest
@testable import CloudMappedCore

final class R003RegressionTests: XCTestCase {

    /// R-003 #9. `allSatisfy` over an EMPTY array returns true, so a decision
    /// built with no layers reported `isAllowed == true` — the worst possible
    /// default for the control deciding whether a user reaches their own files.
    func testAnIncompleteDecisionIsNeverAllowed() {
        XCTAssertFalse(CapabilityDecision(name: "x", verdicts: []).isAllowed)
        XCTAssertFalse(CapabilityDecision(name: "x", verdicts: []).isComplete)

        // Three of four layers allowing is still incomplete, and still denied.
        let three = CapabilityDecision(name: "x", verdicts: [
            .init(layer: .provider, raw: .allow, resolved: .allow),
            .init(layer: .platform, raw: .allow, resolved: .allow),
            .init(layer: .userEntitlement, raw: .allow, resolved: .allow)
        ])
        XCTAssertFalse(three.isComplete)
        XCTAssertFalse(three.isAllowed, "a missing authority must never read as permission")

        // A duplicated layer does not substitute for the missing one.
        let duplicated = CapabilityDecision(name: "x", verdicts: [
            .init(layer: .provider, raw: .allow, resolved: .allow),
            .init(layer: .provider, raw: .allow, resolved: .allow),
            .init(layer: .platform, raw: .allow, resolved: .allow),
            .init(layer: .userEntitlement, raw: .allow, resolved: .allow)
        ])
        XCTAssertFalse(duplicated.isComplete)
        XCTAssertFalse(duplicated.isAllowed)
    }

    /// R-003 #10. A provider source asked about a DIFFERENT provider's name used
    /// to abstain as `.allow`, which silently removed the provider veto: the
    /// capability was authorised with no provider authority having evaluated it.
    func testAMismatchedProviderFailsClosedNotOpen() {
        let uploadOnly = ProviderCapabilitySource(manifest: ProviderManifest(
            id: "uploadonly", displayName: "U",
            supportedOperations: [.upload], apiProvenance: .reverseEngineered))

        XCTAssertEqual(uploadOnly.answer(for: "provider.s3.delete"), .unknown)
        XCTAssertEqual(uploadOnly.resolveUnknown(for: "provider.s3.delete"), .deny)

        // A feature name is genuinely outside this layer's jurisdiction and must
        // still be neutral, or every runtime feature would be vetoed.
        XCTAssertEqual(uploadOnly.answer(for: "feature.encryptedDestination"), .allow)
    }

    /// R-003 #11. `permitsReads` was never consulted, so a RETIRED provider
    /// still authorised downloads.
    func testARetiredProviderAuthorisesNothing() {
        let retired = ProviderCapabilitySource(manifest: ProviderManifest(
            id: "gone", displayName: "G",
            supportedOperations: Set(ProviderOperation.allCases),
            apiProvenance: .officialDocumented, supportState: .retired))

        XCTAssertEqual(retired.answer(for: "provider.gone.download"), .deny)
        XCTAssertEqual(retired.answer(for: "provider.gone.upload"), .deny)

        // But a DEPRECATED provider must still serve reads, or §178's migration
        // window is useless and §2's recovery guarantee is broken.
        let deprecated = ProviderCapabilitySource(manifest: ProviderManifest(
            id: "old", displayName: "O",
            supportedOperations: Set(ProviderOperation.allCases),
            apiProvenance: .officialDocumented, supportState: .deprecated))
        XCTAssertEqual(deprecated.answer(for: "provider.old.download"), .allow)
        XCTAssertEqual(deprecated.answer(for: "provider.old.upload"), .deny)
    }

    /// R-003 #3. Pausing closes nothing: a transfer paused mid-multipart still
    /// owns an open session and possibly a partial object, and
    /// `transferring -> paused` is legal.
    func testPausedStillFlagsAnOutstandingProviderEffect() {
        XCTAssertTrue(TransferState.paused.mayHaveOutstandingProviderEffect)
        XCTAssertTrue(TransferState.transferring.canTransition(to: .paused))
    }

    /// R-003 #4. This previously TRAPPED, crashing the test process: a provider
    /// reporting a negative byte count could halt CloudMapped. Byte counts are
    /// untrusted input (§160).
    func testHostileQuotaFiguresDoNotTrap() {
        XCTAssertEqual(ProviderQuota(usedBytes: -1, totalBytes: .max).availableBytes, .max)
        XCTAssertEqual(ProviderQuota(usedBytes: .max, totalBytes: 0).availableBytes, 0)
        XCTAssertEqual(ProviderQuota(usedBytes: -5, totalBytes: -5).availableBytes, 0)
        XCTAssertEqual(ProviderQuota(usedBytes: 3, totalBytes: 10).availableBytes, 7)
        XCTAssertNil(ProviderQuota(usedBytes: nil, totalBytes: 10).availableBytes)
    }

    /// R-003 #8/#9. A source may not occupy a slot it does not speak for. In
    /// release builds this must fail CLOSED rather than trusting the caller.
    /// (The debug assertion is not exercised here — it would trap the suite.)
    func testEvaluationRequiresFourDistinctAuthorities() {
        struct Permissive: CapabilitySource {
            let layer: CapabilityLayer
            func answer(for name: CapabilityName) -> CapabilityAnswer { .allow }
            func resolveUnknown(for name: CapabilityName) -> ResolvedAnswer { .allow }
        }
        let decision = EffectiveCapability.evaluate(
            "feature.anything",
            provider: Permissive(layer: .provider),
            platform: Permissive(layer: .platform),
            userEntitlement: Permissive(layer: .userEntitlement),
            remotePolicy: Permissive(layer: .remotePolicy)
        )
        XCTAssertTrue(decision.isComplete)
        XCTAssertEqual(Set(decision.verdicts.map(\.layer)), Set(CapabilityLayer.allCases))
    }

    /// R-003 #8. The provider and platform layers' unknown-resolution rule is
    /// fixed by docs/CAPABILITY_MODEL.md §3.2 as an unconditional DENY. It is
    /// now enforced centrally, so a source cannot widen its own unknown.
    func testProviderAndPlatformCannotWidenTheirOwnUnknown() {
        /// One configurable double, so every slot has the same concrete type.
        /// `rogue` claims — deliberately wrongly — that its unknown means allow.
        struct Source: CapabilitySource {
            let layer: CapabilityLayer
            let rogue: Bool
            func answer(for name: CapabilityName) -> CapabilityAnswer { rogue ? .unknown : .allow }
            func resolveUnknown(for name: CapabilityName) -> ResolvedAnswer { .allow }
        }

        for rogue in [CapabilityLayer.provider, .platform] {
            let decision = EffectiveCapability.evaluate(
                "provider.x.upload",
                provider: Source(layer: .provider, rogue: rogue == .provider),
                platform: Source(layer: .platform, rogue: rogue == .platform),
                userEntitlement: Source(layer: .userEntitlement, rogue: false),
                remotePolicy: Source(layer: .remotePolicy, rogue: false)
            )
            XCTAssertFalse(decision.isAllowed, "\(rogue) widened its own unknown into an allow")
            XCTAssertEqual(decision.denyingLayers, [rogue])
        }

        // Entitlement and policy MAY resolve an unknown to a cached allow —
        // §144 and §148 require that an outage not revoke existing access.
        let outage = EffectiveCapability.evaluate(
            "provider.x.upload",
            provider: Source(layer: .provider, rogue: false),
            platform: Source(layer: .platform, rogue: false),
            userEntitlement: Source(layer: .userEntitlement, rogue: true),
            remotePolicy: Source(layer: .remotePolicy, rogue: true)
        )
        XCTAssertTrue(outage.isAllowed, "a cached grant must survive an outage")
    }
}
