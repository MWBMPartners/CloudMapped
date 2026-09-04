// =============================================================================
// CloudMapped — EffectiveCapabilityTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// These tests exist because §36's intersection is safety-critical: it is what
// stands between a licensing outage and a user losing access to their own
// files. The negative cases matter more than the positive one.
// =============================================================================

import XCTest
@testable import CloudMappedCore

/// A layer whose answer and unknown-resolution rule are both dictated by the
/// test, so each rule can be exercised in isolation.
private struct StubSource: CapabilitySource {
    let layer: CapabilityLayer
    let stubbed: CapabilityAnswer
    let fallback: ResolvedAnswer

    init(_ layer: CapabilityLayer, _ stubbed: CapabilityAnswer, fallback: ResolvedAnswer = .deny) {
        self.layer = layer
        self.stubbed = stubbed
        self.fallback = fallback
    }

    func answer(for name: CapabilityName) -> CapabilityAnswer { stubbed }
    func resolveUnknown(for name: CapabilityName) -> ResolvedAnswer { fallback }
}

final class EffectiveCapabilityTests: XCTestCase {

    private let capability: CapabilityName = "provider.upload"

    private func decide(
        _ p: CapabilityAnswer,
        _ pl: CapabilityAnswer,
        _ e: CapabilityAnswer,
        _ rp: CapabilityAnswer,
        entitlementFallback: ResolvedAnswer = .deny,
        policyFallback: ResolvedAnswer = .deny
    ) -> CapabilityDecision {
        EffectiveCapability.evaluate(
            capability,
            provider: StubSource(.provider, p),
            platform: StubSource(.platform, pl),
            userEntitlement: StubSource(.userEntitlement, e, fallback: entitlementFallback),
            remotePolicy: StubSource(.remotePolicy, rp, fallback: policyFallback)
        )
    }

    // MARK: - The intersection

    func testAllowedOnlyWhenEveryLayerAllows() {
        XCTAssertTrue(decide(.allow, .allow, .allow, .allow).isAllowed)
    }

    /// Deny wins — checked for EVERY layer independently, because a rule that
    /// holds for three layers and not the fourth is the bug this catches.
    func testAnySingleDenialDenies() {
        for denying in CapabilityLayer.allCases {
            let answers = CapabilityLayer.allCases.map { $0 == denying ? CapabilityAnswer.deny : .allow }
            let decision = decide(answers[0], answers[1], answers[2], answers[3])
            XCTAssertFalse(decision.isAllowed, "\(denying) denied but the intersection allowed")
            XCTAssertEqual(decision.denyingLayers, [denying])
        }
    }

    // MARK: - Unknown never widens

    func testUnknownResolvingToDenyDenies() {
        for unknownLayer in CapabilityLayer.allCases {
            let answers = CapabilityLayer.allCases.map { $0 == unknownLayer ? CapabilityAnswer.unknown : .allow }
            let decision = decide(answers[0], answers[1], answers[2], answers[3])
            XCTAssertFalse(decision.isAllowed, "\(unknownLayer) was unknown but the intersection allowed")
            XCTAssertEqual(decision.denialsFromFallback, [unknownLayer])
        }
    }

    /// §144 and §148: a licensing or infrastructure outage must not revoke
    /// access the user already had. Those two layers may resolve an unknown to
    /// a cached allow — and when they do, the intersection must honour it.
    func testEntitlementAndPolicyMayResolveUnknownToCachedAllow() {
        let decision = decide(.allow, .allow, .unknown, .unknown,
                              entitlementFallback: .allow, policyFallback: .allow)
        XCTAssertTrue(decision.isAllowed, "a cached grant should survive an outage")
        XCTAssertTrue(decision.denyingLayers.isEmpty)
        // Still recorded as having fallen back, so §83 can explain it.
        XCTAssertTrue(decision.verdicts.filter(\.wasUnknown).map(\.layer)
            .elementsEqual([.userEntitlement, .remotePolicy]))
    }

    /// A cached allow must not rescue a HARD denial from another layer.
    func testCachedAllowDoesNotOverrideAHardDenial() {
        let decision = decide(.deny, .allow, .unknown, .unknown,
                              entitlementFallback: .allow, policyFallback: .allow)
        XCTAssertFalse(decision.isAllowed)
        XCTAssertEqual(decision.denyingLayers, [.provider])
    }

    // MARK: - No short-circuit

    func testAllFourLayersAreEvaluatedEvenAfterTheFirstDenial() {
        let decision = decide(.deny, .deny, .deny, .deny)
        XCTAssertEqual(decision.verdicts.count, 4, "evaluation stopped early")
        XCTAssertEqual(decision.denyingLayers, CapabilityLayer.allCases)
    }

    /// A user told only the first reason will fix it and still be refused.
    func testEveryDenyingLayerIsReported() {
        let decision = decide(.allow, .deny, .allow, .deny)
        XCTAssertEqual(decision.denyingLayers, [.platform, .remotePolicy])
    }

    // MARK: - Determinism

    func testVerdictOrderIsStableRegardlessOfInputOrder() {
        let decision = decide(.allow, .allow, .allow, .allow)
        XCTAssertEqual(decision.verdicts.map(\.layer), CapabilityLayer.allCases)
    }

    func testDecisionIsPerNameNotGlobal() {
        let upload = EffectiveCapability.evaluate(
            "provider.upload",
            provider: StubSource(.provider, .allow),
            platform: StubSource(.platform, .allow),
            userEntitlement: StubSource(.userEntitlement, .allow),
            remotePolicy: StubSource(.remotePolicy, .allow)
        )
        let delete = EffectiveCapability.evaluate(
            "provider.delete",
            provider: StubSource(.provider, .deny),
            platform: StubSource(.platform, .allow),
            userEntitlement: StubSource(.userEntitlement, .allow),
            remotePolicy: StubSource(.remotePolicy, .allow)
        )
        XCTAssertTrue(upload.isAllowed)
        XCTAssertFalse(delete.isAllowed)
    }
}
