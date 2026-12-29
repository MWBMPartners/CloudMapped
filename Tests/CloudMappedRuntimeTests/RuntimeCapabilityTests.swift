// =============================================================================
// CloudMapped — RuntimeCapabilityTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
@testable import CloudMappedRuntime
import CloudMappedCore

final class RuntimeCapabilityTests: XCTestCase {

    /// §10: a host application embeds only the modules it needs, so two builds
    /// of the same runtime VERSION legitimately differ in capability. §15 then
    /// requires a consumer to shape its UX from what is present rather than
    /// from a version number.
    func testTwoBuildsOfTheSameVersionCanDifferInCapability() {
        let full = RuntimeCapability(provided: [
            "provider.s3.upload", "provider.sftp.upload", "feature.encryptedDestination"
        ])
        let embedded = RuntimeCapability(provided: ["provider.s3.upload"])

        XCTAssertEqual(full.runtimeVersion, embedded.runtimeVersion)
        XCTAssertEqual(full.answer(for: "feature.encryptedDestination"), .allow)
        XCTAssertEqual(embedded.answer(for: "feature.encryptedDestination"), .deny,
                       "a module that is not compiled in must be a denial, not a maybe")
    }

    /// §3.2: the platform layer is knowable without I/O, so an unknown here is
    /// a bug rather than an outage — and a bug must never widen access.
    func testThePlatformLayerAlwaysResolvesUnknownToDeny() {
        let rc = RuntimeCapability(provided: [])
        XCTAssertEqual(rc.resolveUnknown(for: "anything"), .deny)
        XCTAssertEqual(rc.layer, .platform)
    }

    private func client(protocols: ClosedRange<Int>) -> ClientApplication {
        ClientApplication(
            id: "ltd.mwbmpartners.meedyaconverter",
            displayName: "MeedyaConverter", publisher: "MWBM Partners Ltd",
            version: SemanticVersion(major: 1, minor: 0, patch: 0),
            supportedProtocolVersions: protocols,
            requestedScopes: [.endpointUse, .transferSubmit])
    }

    func testNegotiationAgreesAVersionAndReportsWhatIsAvailable() {
        let rc = RuntimeCapability(
            provided: ["provider.s3.upload"],
            integrationProtocolVersions: 1...4)
        let result = rc.negotiate(with: client(protocols: 2...6))
        XCTAssertEqual(result?.protocolVersion, 4)
        XCTAssertEqual(result?.available, ["provider.s3.upload"])
    }

    /// §126: a client facing an incompatible runtime must fall back to its
    /// bundled runtime and say which enhanced features are unavailable — not
    /// proceed. Returning nil is what makes that path mandatory rather than
    /// optional.
    func testAnIncompatibleRuntimeNegotiatesNothingRatherThanGuessing() {
        let rc = RuntimeCapability(provided: [], integrationProtocolVersions: 1...2)
        XCTAssertNil(rc.negotiate(with: client(protocols: 4...6)))
    }

    /// The runtime is the `platform` layer of §36's intersection, and must slot
    /// into it without special-casing.
    func testItActsAsThePlatformLayerOfTheIntersection() {
        struct Permissive: CapabilitySource {
            let layer: CapabilityLayer
            func answer(for name: CapabilityName) -> CapabilityAnswer { .allow }
            func resolveUnknown(for name: CapabilityName) -> ResolvedAnswer { .allow }
        }
        let rc = RuntimeCapability(provided: ["provider.s3.upload"])

        let allowed = EffectiveCapability.evaluate(
            "provider.s3.upload",
            provider: Permissive(layer: .provider), platform: rc,
            userEntitlement: Permissive(layer: .userEntitlement),
            remotePolicy: Permissive(layer: .remotePolicy))
        XCTAssertTrue(allowed.isAllowed)

        let denied = EffectiveCapability.evaluate(
            "feature.deviceSync",
            provider: Permissive(layer: .provider), platform: rc,
            userEntitlement: Permissive(layer: .userEntitlement),
            remotePolicy: Permissive(layer: .remotePolicy))
        XCTAssertFalse(denied.isAllowed)
        XCTAssertEqual(denied.denyingLayers, [.platform])
    }
}
