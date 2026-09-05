// =============================================================================
// CloudMapped — ClientApplication.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Which application is asking, and what it is allowed to ask for.
//
// DETAILED:
//   §21 and §22. The rule §21 states plainly, and which this file exists to
//   enforce: **do not trust an arbitrary local process merely because it can
//   open a socket.** A shared CloudMapped service holds every provider
//   credential a user has; a local IPC endpoint that authorises by reachability
//   would hand them to any process on the machine.
//
//   §22 then applies least privilege on top of identity. Even a genuine
//   first-party application must not be able to retrieve provider passwords,
//   read all stored credentials, modify unrelated sync jobs, or delete arbitrary
//   remote data. Identity says WHO; scopes say WHAT.
// =============================================================================

import Foundation

/// A registered client application's stable identifier (§21).
public struct ClientApplicationID: Sendable, Hashable, RawRepresentable, CustomStringConvertible, Comparable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

extension ClientApplicationID: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.rawValue = value }
}

/// One permission a client application may hold (§22).
///
/// A closed set, like `ProviderOperation`: adding a scope is an integration
/// protocol change (§13), not something a consuming application can invent.
public enum ClientScope: String, Sendable, Hashable, CaseIterable, Comparable {
    case endpointList = "endpoint.list"
    case endpointUse = "endpoint.use"
    case transferSubmit = "transfer.submit"
    case transferRead = "transfer.read"
    case transferCancel = "transfer.cancel"
    case shareCreate = "share.create"
    case providerMetadataRead = "provider.metadata.read"

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public extension ClientScope {
    /// Scopes that let a client cause a change a user would notice.
    ///
    /// Used to decide what needs explicit consent at grant time: reading a list
    /// of endpoint names is not the same request as being able to submit
    /// transfers or mint share links.
    var isConsequential: Bool {
        switch self {
        case .transferSubmit, .transferCancel, .shareCreate: true
        case .endpointList, .endpointUse, .transferRead, .providerMetadataRead: false
        }
    }
}

/// A client application's identity as presented to the runtime (§21).
///
/// Every field here is a CLAIM until verified by the platform's own code-signing
/// or entitlement check. The type deliberately does not carry a "trusted" flag:
/// trust is established by the verifying layer at the IPC boundary (§114), and
/// a boolean travelling alongside the claim would invite treating the claim as
/// the verification.
public struct ClientApplication: Sendable, Hashable, Identifiable {
    public let id: ClientApplicationID
    public let displayName: String
    public let publisher: String
    public let version: SemanticVersion
    /// The integration protocol versions this client can speak (§14).
    public let supportedProtocolVersions: ClosedRange<Int>
    /// What it is asking to be allowed to do (§22).
    public let requestedScopes: Set<ClientScope>

    public init(
        id: ClientApplicationID,
        displayName: String,
        publisher: String,
        version: SemanticVersion,
        supportedProtocolVersions: ClosedRange<Int>,
        requestedScopes: Set<ClientScope>
    ) {
        self.id = id
        self.displayName = displayName
        self.publisher = publisher
        self.version = version
        self.supportedProtocolVersions = supportedProtocolVersions
        self.requestedScopes = requestedScopes
    }
}

/// The permissions actually granted to a client for a given endpoint (§22, §23).
///
/// Separate from `ClientApplication.requestedScopes` on purpose: what was asked
/// for and what was granted are different facts, and conflating them is how an
/// application ends up holding whatever it requested.
public struct EndpointGrant: Sendable, Hashable {
    public let client: ClientApplicationID
    public let endpoint: UUID
    public let scopes: Set<ClientScope>
    /// Whether the user may revoke this without breaking a first-party feature.
    /// §24 requires grants be inspectable and revocable.
    public let isRevocable: Bool

    public init(client: ClientApplicationID, endpoint: UUID, scopes: Set<ClientScope>, isRevocable: Bool = true) {
        self.client = client
        self.endpoint = endpoint
        self.scopes = scopes
        self.isRevocable = isRevocable
    }

    public func permits(_ scope: ClientScope) -> Bool { scopes.contains(scope) }
}

/// Negotiates an integration protocol version between a client and the runtime
/// (§14).
///
/// §14's whole purpose is that MWBM applications need not release in lockstep
/// whenever CloudMapped evolves.
public enum IntegrationProtocolVersion {
    /// The highest version both sides support, or `nil` when their ranges do
    /// not overlap.
    ///
    /// Returning `nil` rather than a "best effort" version is deliberate: §126
    /// requires a client facing an incompatible runtime to fall back to its
    /// bundled runtime and say which enhanced features are unavailable — not to
    /// proceed on a version neither side agreed.
    public static func negotiate(
        client: ClosedRange<Int>,
        runtime: ClosedRange<Int>
    ) -> Int? {
        let low = Swift.max(client.lowerBound, runtime.lowerBound)
        let high = Swift.min(client.upperBound, runtime.upperBound)
        return low <= high ? high : nil
    }
}
