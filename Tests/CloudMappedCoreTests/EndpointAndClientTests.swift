// =============================================================================
// CloudMapped — EndpointAndClientTests.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
// =============================================================================

import XCTest
@testable import CloudMappedCore

final class CredentialReferenceTests: XCTestCase {

    /// §161 requires redaction in logs, and the reliable way to get that is to
    /// make the SAFE rendering the default — so nobody has to remember. A key
    /// name routinely leaks the account or host it belongs to.
    func testDescriptionNeverLeaksTheKey() {
        let ref = CredentialReference(store: "keychain", key: "sftp://backup.example.com/alice")
        XCTAssertFalse("\(ref)".contains("alice"))
        XCTAssertFalse("\(ref)".contains("backup.example.com"))
        XCTAssertFalse(ref.debugDescription.contains("alice"))
        XCTAssertTrue("\(ref)".contains("keychain"), "the store is safe and useful to see")
    }

    /// String interpolation into a log line must be safe by construction.
    func testInterpolationIntoALogLineIsSafe() {
        let ref = CredentialReference(store: "keychain", key: "super-secret-account")
        let line = "resolving credential \(ref) for transfer"
        XCTAssertFalse(line.contains("super-secret-account"))
    }

    /// R-004 finding 6. `Mirror` and `dump()` bypassed the custom description
    /// entirely — and `dump` is exactly what somebody reaches for while
    /// debugging a failing transfer, which is when a credential is most likely
    /// to end up pasted into an issue.
    func testReflectionAndDumpDoNotExposeTheKey() {
        let ref = CredentialReference(store: "keychain", key: "TOP-SECRET-ACCOUNT")

        let mirrored = Mirror(reflecting: ref).children
            .map { "\($0.label ?? ""): \($0.value)" }.joined(separator: ", ")
        XCTAssertFalse(mirrored.contains("TOP-SECRET-ACCOUNT"), "Mirror leaked the key: \(mirrored)")
        XCTAssertTrue(mirrored.contains("redacted"))

        var dumped = ""
        dump(ref, to: &dumped)
        XCTAssertFalse(dumped.contains("TOP-SECRET-ACCOUNT"), "dump() leaked the key")
    }

    /// The guarantee is about LOGGING, not secrecy from code: the component
    /// that resolves a credential still needs the key. Stating that plainly in
    /// a test stops anyone mistaking redaction for access control.
    func testTheKeyRemainsAvailableToCodeThatLegitimatelyNeedsIt() {
        let ref = CredentialReference(store: "keychain", key: "k")
        XCTAssertEqual(ref.key, "k")
    }
}

final class EndpointTests: XCTestCase {

    private func connection() -> AccountConnection {
        AccountConnection(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000A001")!,
            provider: "s3",
            remoteAccount: "alice",
            friendlyName: "Archive",
            credential: CredentialReference(store: "keychain", key: "k"))
    }

    /// §42: multi-account from day one. Two accounts on one provider must be
    /// wholly distinct — retrofitting this later is expensive.
    func testTwoAccountsOnOneProviderAreDistinct() {
        let a = connection()
        let b = AccountConnection(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000A002")!,
            provider: "s3", remoteAccount: "bob", friendlyName: "Bob's",
            credential: CredentialReference(store: "keychain", key: "k2"))
        XCTAssertEqual(a.provider, b.provider)
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertNotEqual(a.credential, b.credential)
    }

    func testOnlyLocalEndpointsAvoidRequiringCredentials() {
        for kind in EndpointKind.allCases {
            let e = Endpoint(id: UUID(), kind: kind, displayName: "e")
            XCTAssertEqual(e.requiresCredentials, kind != .localFilesystem,
                           "\(kind) got the wrong credential requirement")
        }
    }

    /// §23: an application-private endpoint is not usable by others unless
    /// explicitly shared, and the distinction must be legible in the model.
    func testApplicationPrivateEndpointsAreDistinguishable() {
        let shared = Endpoint(id: UUID(), kind: .provider, displayName: "CloudMapped SFTP",
                              connection: connection())
        let private_ = Endpoint(id: UUID(), kind: .provider, displayName: "Converter S3",
                                connection: connection(),
                                owningApplication: "ltd.mwbmpartners.meedyaconverter")
        XCTAssertFalse(shared.isApplicationPrivate)
        XCTAssertTrue(private_.isApplicationPrivate)
    }
}

final class ClientScopeTests: XCTestCase {

    /// §22's list, closed. Adding one is an integration protocol change (§13),
    /// not something a consuming application can invent.
    func testTheScopeSetMatchesTheBrief() {
        XCTAssertEqual(
            Set(ClientScope.allCases.map(\.rawValue)),
            ["endpoint.list", "endpoint.use", "transfer.submit", "transfer.read",
             "transfer.cancel", "share.create", "provider.metadata.read"])
    }

    /// §22 names things a host application must NEVER be able to do. The
    /// guarantee here is structural: there is no scope that grants them, so the
    /// capability cannot be requested at all.
    func testNoScopeGrantsCredentialAccessOrArbitraryDeletion() {
        let forbidden = ["credential", "password", "secret", "key.read", "delete.any", "admin"]
        for scope in ClientScope.allCases {
            for word in forbidden {
                XCTAssertFalse(scope.rawValue.contains(word),
                               "\(scope.rawValue) looks like it grants something §22 forbids")
            }
        }
    }

    func testConsequentialScopesAreTheOnesThatChangeSomething() {
        XCTAssertTrue(ClientScope.transferSubmit.isConsequential)
        XCTAssertTrue(ClientScope.shareCreate.isConsequential)
        XCTAssertFalse(ClientScope.endpointList.isConsequential)
        XCTAssertFalse(ClientScope.providerMetadataRead.isConsequential)
    }

    /// What was REQUESTED and what was GRANTED are different facts. Conflating
    /// them is how an application ends up holding whatever it asked for.
    func testAGrantIsNarrowerThanTheRequestWhenTheUserSaysSo() {
        let requested: Set<ClientScope> = [.endpointList, .endpointUse, .transferSubmit, .shareCreate]
        let grant = EndpointGrant(client: "app", endpoint: UUID(), scopes: [.endpointList, .endpointUse])

        XCTAssertTrue(grant.permits(.endpointList))
        XCTAssertFalse(grant.permits(.shareCreate), "a scope requested but not granted must not be permitted")
        XCTAssertTrue(grant.scopes.isSubset(of: requested))
    }
}

final class IntegrationProtocolVersionTests: XCTestCase {

    /// §14's worked example: a client supporting 3–5 against a runtime
    /// supporting 4–6 negotiates 5.
    func testNegotiatesTheHighestMutuallySupportedVersion() {
        XCTAssertEqual(IntegrationProtocolVersion.negotiate(client: 3...5, runtime: 4...6), 5)
        XCTAssertEqual(IntegrationProtocolVersion.negotiate(client: 1...1, runtime: 1...9), 1)
        XCTAssertEqual(IntegrationProtocolVersion.negotiate(client: 2...8, runtime: 2...8), 8)
    }

    /// §126: a client facing an incompatible runtime must fall back to its
    /// bundled runtime and say which features are unavailable — NOT proceed on
    /// a version neither side agreed. Returning nil rather than a best guess is
    /// what makes that path mandatory.
    func testNonOverlappingRangesNegotiateNothing() {
        XCTAssertNil(IntegrationProtocolVersion.negotiate(client: 4...6, runtime: 1...2))
        XCTAssertNil(IntegrationProtocolVersion.negotiate(client: 1...2, runtime: 4...6))
    }

    func testAdjacentButDisjointRangesDoNotOverlap() {
        XCTAssertNil(IntegrationProtocolVersion.negotiate(client: 1...3, runtime: 4...6))
        XCTAssertEqual(IntegrationProtocolVersion.negotiate(client: 1...4, runtime: 4...6), 4)
    }
}
