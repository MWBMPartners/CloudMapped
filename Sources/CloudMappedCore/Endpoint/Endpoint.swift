// =============================================================================
// CloudMapped — Endpoint.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   An endpoint is somewhere data can come from or go to: a folder, a bucket,
//   an SFTP server, another device. An account connection is the credentials
//   and settings used to reach one.
//
// DETAILED:
//   §30's endpoint types under decision D-004: PROTOCOL-FIRST, with an OAuth
//   account layer above it. The two applications CloudMapped must serve speak
//   different vocabularies — MeedyaConverter is protocol-first and is the only
//   cloud code actually shipping, while MeedyaManager's UI is consumer-drive
//   shaped — so one model has to express both without making either
//   second-class.
//
//   §24 is the rule that shapes this file most: raw credentials are NEVER
//   copied between applications. An endpoint carries a `CredentialReference`,
//   which is a POINTER into a credential store, not the secret. Nothing in Core
//   can hold a password, which is enforced by there being no field to put one in.
// =============================================================================

import Foundation

/// What kind of place an endpoint is (§30).
public enum EndpointKind: String, Sendable, Hashable, CaseIterable {
    /// A directory on this machine.
    case localFilesystem
    /// Storage reached through a provider implementation — S3, Bunkr, a
    /// consumer drive.
    case provider
    /// A server addressed by protocol rather than by provider — SFTP, FTPS,
    /// WebDAV.
    case remoteServer
    /// Another CloudMapped installation (§91).
    case device
    /// A CloudMapped service rather than storage — used for routing and
    /// delegation, not for holding user files.
    case service
}

/// An opaque handle to a secret held in a credential store.
///
/// **Never the secret itself.** §24 forbids copying raw credentials between
/// applications; §117 forbids putting them on a command line; §160 forbids
/// logging or storing them in plaintext. Passing a reference around is safe,
/// which is the entire point — the value can only be resolved by a component
/// holding the right platform permission, and Core has no way to resolve one.
public struct CredentialReference: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Which store holds it — an OS keychain, a service-scoped store, an
    /// environment-provided value for headless use (§111).
    public let store: String
    /// The key within that store.
    public let key: String

    public init(store: String, key: String) {
        self.store = store
        self.key = key
    }

    /// Deliberately does NOT include the key.
    ///
    /// A reference is not a secret, but a key name routinely leaks the account
    /// or host it belongs to, and §161 requires redaction in logs. Making the
    /// safe rendering the DEFAULT means nobody has to remember to redact:
    /// interpolating one into a log line simply cannot expose the key.
    public var description: String { "CredentialReference(store: \(store))" }
    public var debugDescription: String { description }
}

extension CredentialReference: CustomReflectable {
    /// Redacts the key under reflection as well as in `description`.
    ///
    /// Cross-review R-004 found that `Mirror(reflecting:)` and `dump()` exposed
    /// the stored key regardless of the custom description — and `dump` is
    /// exactly what somebody reaches for while debugging a failing transfer,
    /// which is when a credential is most likely to be on screen and pasted
    /// into an issue.
    ///
    /// This is a LOGGING guarantee, not secrecy from code: `key` remains public
    /// because the component that resolves it needs it. What this removes is
    /// accidental disclosure through the generic printing paths.
    public var customMirror: Mirror {
        Mirror(self, children: ["store": store, "key": "<redacted>"])
    }
}

/// An account at a provider or server (§42).
///
/// Multi-account from day one. §42 is explicit that there is never a singleton
/// `bunkrAccount`, and retrofitting multi-account onto a single-account model is
/// one of the more expensive mistakes available.
public struct AccountConnection: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let provider: ProviderIdentifier
    /// The account's identity at the provider — a username, an account ID, an
    /// email. Display and disambiguation only; never an authorisation decision.
    public let remoteAccount: String?
    /// What the user calls it. Two accounts on one provider are otherwise
    /// indistinguishable in a picker.
    public let friendlyName: String
    public let credential: CredentialReference
    public let isEnabled: Bool

    public init(
        id: UUID,
        provider: ProviderIdentifier,
        remoteAccount: String? = nil,
        friendlyName: String,
        credential: CredentialReference,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.provider = provider
        self.remoteAccount = remoteAccount
        self.friendlyName = friendlyName
        self.credential = credential
        self.isEnabled = isEnabled
    }
}

/// Somewhere data can be read from or written to (§30).
public struct Endpoint: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let kind: EndpointKind
    public let displayName: String
    /// The account used to reach it. `nil` for a local filesystem endpoint, and
    /// for genuinely anonymous endpoints such as a public share link — the
    /// cardinality rule is provisional, see ADR-0005.
    public let connection: AccountConnection?
    /// The container within the account that this endpoint denotes: a bucket, a
    /// path prefix, an album, a directory. Opaque to Core.
    public let containerPath: String?
    /// Which application owns this endpoint. `nil` means CloudMapped itself, and
    /// the endpoint may be shared with approved applications (§23).
    public let owningApplication: ClientApplicationID?

    /// Whether reaching this endpoint requires credentials.
    ///
    /// Stored rather than inferred from `kind`. Cross-review R-004 found that
    /// deriving it made ANONYMOUS provider endpoints unrepresentable — a public
    /// share link is a real §31 case, and §64's preflight using an inferred
    /// value would have rejected a perfectly valid endpoint. The default still
    /// comes from `kind`, so the common case needs no thought and the unusual
    /// one is possible.
    public let requiresCredentials: Bool

    public init(
        id: UUID,
        kind: EndpointKind,
        displayName: String,
        connection: AccountConnection? = nil,
        containerPath: String? = nil,
        owningApplication: ClientApplicationID? = nil,
        requiresCredentials: Bool? = nil
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.connection = connection
        self.containerPath = containerPath
        self.owningApplication = owningApplication
        self.requiresCredentials = requiresCredentials ?? (kind != .localFilesystem)
    }

    /// An endpoint private to one application (§23) versus one CloudMapped owns
    /// and may share.
    public var isApplicationPrivate: Bool { owningApplication != nil }

}
