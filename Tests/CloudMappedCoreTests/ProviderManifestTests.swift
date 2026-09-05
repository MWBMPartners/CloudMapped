// =============================================================================
// CloudMapped — ProviderManifestTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
@testable import CloudMappedCore

final class ProviderOperationTests: XCTestCase {

    /// docs/CAPABILITY_MODEL.md §2.2 fixes the set at twenty-four. Changing it
    /// is a ProviderSpecificationVersion change (§153), because every
    /// provider's conformance suite is written against this list — so make it
    /// a deliberate act.
    func testThereAreExactlyTwentyFourOperations() {
        XCTAssertEqual(ProviderOperation.allCases.count, 24)
    }

    func testEveryGroupHasMembersAndEveryOperationHasAGroup() {
        let grouped = Dictionary(grouping: ProviderOperation.allCases, by: \.group)
        XCTAssertEqual(Set(grouped.keys), Set(ProviderOperation.Group.allCases))
        XCTAssertEqual(grouped.values.map(\.count).reduce(0, +), 24)
    }

    /// The `provider.<providerId>.<operation>` grammar is taken verbatim from
    /// §15's examples. §15 gives `provider.s3.upload` explicitly.
    func testCapabilityNameGrammarMatchesTheBrief() {
        XCTAssertEqual(
            ProviderOperation.upload.capabilityName(for: "s3").rawValue,
            "provider.s3.upload"
        )
        XCTAssertEqual(
            ProviderOperation.delete.capabilityName(for: "bunkr").rawValue,
            "provider.bunkr.delete"
        )
    }
}

final class ProviderCapabilitySourceTests: XCTestCase {

    /// An upload-only service: §31 requires the architecture to accommodate
    /// these, and D-009 requires them exercised so S3's assumptions do not leak
    /// into the model unchallenged.
    private let uploadOnly = ProviderManifest(
        id: "uploadonly",
        displayName: "Upload Only",
        supportedOperations: [.upload, .containers],
        apiProvenance: .reverseEngineered,
        supportState: .experimental
    )

    private func source(_ m: ProviderManifest) -> ProviderCapabilitySource {
        ProviderCapabilitySource(manifest: m)
    }

    func testSupportedOperationIsAllowed() {
        XCTAssertEqual(source(uploadOnly).answer(for: "provider.uploadonly.upload"), .allow)
    }

    /// Absence is denial, not silence (docs/CAPABILITY_MODEL.md §3.2).
    func testUnsupportedOperationIsDeniedNotUnknown() {
        XCTAssertEqual(source(uploadOnly).answer(for: "provider.uploadonly.delete"), .deny)
        XCTAssertEqual(source(uploadOnly).answer(for: "provider.uploadonly.rename"), .deny)
        XCTAssertEqual(source(uploadOnly).answer(for: "provider.uploadonly.remoteChecksum"), .deny)
    }

    func testUnsupportedOperationsAreEnumerable() {
        XCTAssertEqual(uploadOnly.unsupportedOperations.count, 22)
        XCTAssertTrue(uploadOnly.unsupportedOperations.contains(.delete))
        XCTAssertFalse(uploadOnly.unsupportedOperations.contains(.upload))
    }

    // MARK: - Jurisdiction

    func testAProviderIsTheAuthorityOnlyForItsOwnNames() {
        let s = source(uploadOnly)
        XCTAssertTrue(s.isAuthority(for: "provider.uploadonly.upload"))
        XCTAssertFalse(s.isAuthority(for: "provider.s3.upload"))
        XCTAssertFalse(s.isAuthority(for: "feature.encryptedDestination"))
    }

    /// The provider layer must NOT veto capabilities it does not adjudicate.
    /// A provider that denied `feature.*` would switch off every runtime
    /// feature, since one denial denies the whole intersection.
    func testProviderDoesNotVetoFeatureNames() {
        let s = source(uploadOnly)
        XCTAssertEqual(s.answer(for: "feature.encryptedDestination"), .allow)
        XCTAssertEqual(s.answer(for: "feature.backgroundContinuation"), .allow)
    }

    /// An earlier version of this test asserted that a mismatched `provider.*`
    /// name also abstained as `.allow`. Cross-review R-003 showed that was
    /// dangerous — it silently removed the provider veto — so the behaviour and
    /// this test were both corrected. A mismatched provider fails CLOSED.
    func testProviderFailsClosedOnAnotherProvidersName() {
        XCTAssertEqual(source(uploadOnly).answer(for: "provider.s3.upload"), .unknown)
    }

    /// A well-formed prefix with an operation outside §35's closed set is a bug
    /// or a version skew. It must be `unknown` — and therefore denied — never
    /// quietly permitted.
    func testUnrecognisedOperationIsUnknownAndResolvesToDeny() {
        let s = source(uploadOnly)
        XCTAssertEqual(s.answer(for: "provider.uploadonly.teleport"), .unknown)
        XCTAssertEqual(s.resolveUnknown(for: "provider.uploadonly.teleport"), .deny)
    }

    /// §3.2: the provider layer always resolves an unknown to deny. The
    /// manifest is compiled in and complete by construction.
    func testProviderLayerAlwaysResolvesUnknownToDeny() {
        XCTAssertEqual(source(uploadOnly).resolveUnknown(for: "anything.at.all"), .deny)
    }

    // MARK: - Lifecycle (§178)

    func testReadOnlyProviderRefusesWritesButPermitsReads() {
        let readOnly = ProviderManifest(
            id: "archive",
            displayName: "Archive",
            supportedOperations: Set(ProviderOperation.allCases),
            apiProvenance: .officialDocumented,
            supportState: .readOnly
        )
        let s = source(readOnly)
        XCTAssertEqual(s.answer(for: "provider.archive.upload"), .deny, "a read-only provider must refuse writes")
        XCTAssertEqual(s.answer(for: "provider.archive.delete"), .deny)
        XCTAssertEqual(s.answer(for: "provider.archive.download"), .allow, "existing data must stay retrievable")
        XCTAssertEqual(s.answer(for: "provider.archive.quota"), .allow)
    }

    /// §178's lifecycle: a provider stops accepting NEW connections well before
    /// existing ones stop working, so users are never stranded without warning.
    func testRetirementLifecycleOrdering() {
        XCTAssertTrue(ProviderSupportState.supported.acceptsNewConnections)
        XCTAssertFalse(ProviderSupportState.deprecated.acceptsNewConnections)
        XCTAssertTrue(ProviderSupportState.deprecated.permitsWrites == false)
        XCTAssertFalse(ProviderSupportState.retired.acceptsNewConnections)
        // Degraded is still fully usable — it is a health signal, not a lifecycle
        // stage. It also appears in §149's separate health enumeration.
        XCTAssertTrue(ProviderSupportState.degraded.acceptsNewConnections)
        XCTAssertTrue(ProviderSupportState.degraded.permitsWrites)

        // §2: withdrawing a provider must never strand a user's files. Only a
        // fully retired provider stops serving reads.
        for state in ProviderSupportState.allCases where state != .retired {
            XCTAssertTrue(state.permitsReads, "\(state) must keep existing data retrievable")
        }
        XCTAssertFalse(ProviderSupportState.retired.permitsReads)

        // A state that refuses writes must still be reachable for reads, or a
        // deprecation window is useless.
        for state in ProviderSupportState.allCases where !state.permitsWrites && state != .retired {
            XCTAssertTrue(state.permitsReads, "\(state) refuses writes but also refuses reads")
        }
    }

    /// §34: instability is never hidden.
    func testProvenanceFlagsUnstableIntegrations() {
        XCTAssertTrue(ApiProvenance.reverseEngineered.mayBreakWithoutNotice)
        XCTAssertTrue(ApiProvenance.officialUndocumented.mayBreakWithoutNotice)
        XCTAssertFalse(ApiProvenance.officialDocumented.mayBreakWithoutNotice)
    }

    // MARK: - Through the full intersection

    /// An upload-only provider must deny `delete` through the whole four-layer
    /// intersection, not merely at its own layer.
    func testUploadOnlyProviderDeniesDeleteThroughTheFullIntersection() {
        struct Permissive: CapabilitySource {
            let layer: CapabilityLayer
            func answer(for name: CapabilityName) -> CapabilityAnswer { .allow }
            func resolveUnknown(for name: CapabilityName) -> ResolvedAnswer { .allow }
        }
        let decision = EffectiveCapability.evaluate(
            "provider.uploadonly.delete",
            provider: source(uploadOnly),
            platform: Permissive(layer: .platform),
            userEntitlement: Permissive(layer: .userEntitlement),
            remotePolicy: Permissive(layer: .remotePolicy)
        )
        XCTAssertFalse(decision.isAllowed)
        XCTAssertEqual(decision.denyingLayers, [.provider])
    }
}
