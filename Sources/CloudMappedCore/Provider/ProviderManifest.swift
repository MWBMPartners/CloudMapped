// =============================================================================
// CloudMapped — ProviderManifest.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   A provider's honest self-description: which of the twenty-four operations
//   it can do, how well-founded its integration is, and how supported it is.
//
// DETAILED:
//   §32's provider manifest, §33's support states and §34's API provenance.
//
//   §34 exists because instability must never be hidden. A provider built on a
//   reverse-engineered web endpoint and one built on a documented, versioned
//   API are both usable — but a user deciding where to keep their files, and an
//   engineer debugging a failure, are entitled to know which they are dealing
//   with. The manifest is where that is said out loud.
// =============================================================================

/// How a provider integration was built (§34). Instability is never hidden.
public enum ApiProvenance: String, Sendable, Hashable, CaseIterable {
    /// A documented, published API with stated compatibility guarantees.
    case officialDocumented
    /// An API the provider operates but does not document for third parties.
    /// It may change without notice.
    case officialUndocumented
    /// Behaviour observed from a web client or network traffic. Expect breakage.
    case reverseEngineered
    /// Delegated to an external engine such as rclone, whose own provenance
    /// applies in turn.
    case externalExecutionEngine

    /// True when the integration may break without warning from the provider.
    ///
    /// Drives the honesty surface: a user should be told before trusting such a
    /// provider with data they cannot afford to lose.
    public var mayBreakWithoutNotice: Bool {
        self == .officialUndocumented || self == .reverseEngineered
    }
}

/// A provider's support state (§33, §178).
///
/// §33's list mixes three different concerns, because the brief's list does:
/// **maturity** (`beta`, `experimental`, `community`), **lifecycle**
/// (`deprecated`, `readOnly`, `retired`) and **operational health**
/// (`degraded`, `temporarilyDisabled`). The derived properties below have to
/// judge each state on its own terms rather than assuming a single ordering,
/// and `degraded` in particular is a *health* signal that also appears in
/// §149's separate health enumeration — it does not mean the provider is on
/// its way out.
public enum ProviderSupportState: String, Sendable, Hashable, CaseIterable {
    case supported, certified, beta, experimental, community
    case degraded, temporarilyDisabled, deprecated, readOnly, retired

    /// Whether a new connection may be created against this provider.
    ///
    /// §178's retirement lifecycle: a provider stops accepting NEW connections
    /// well before existing ones stop working, so users are never stranded
    /// without warning.
    ///
    /// `degraded` deliberately still accepts connections. It means "currently
    /// impaired", not "being withdrawn" — refusing new connections during a
    /// transient provider problem would be a surprising over-reaction, and the
    /// impairment is surfaced through §149's health state and §83's
    /// explainability instead.
    public var acceptsNewConnections: Bool {
        switch self {
        case .supported, .certified, .beta, .experimental, .community, .degraded: true
        case .temporarilyDisabled, .deprecated, .readOnly, .retired: false
        }
    }

    /// Whether existing data can still be written to.
    ///
    /// `deprecated` permits no writes: §178 gives users a window in which their
    /// data remains retrievable and migratable, and continuing to accept new
    /// writes into a provider being withdrawn would enlarge the problem the
    /// window exists to solve.
    public var permitsWrites: Bool {
        switch self {
        case .supported, .certified, .beta, .experimental, .community, .degraded: true
        case .temporarilyDisabled, .deprecated, .readOnly, .retired: false
        }
    }

    /// Whether existing data remains retrievable.
    ///
    /// True for every state except `retired`. §2's rule that licensing and
    /// lifecycle must never prevent reasonable recovery of user-owned content
    /// applies here too: withdrawing a provider must not strand a user's files.
    public var permitsReads: Bool { self != .retired }
}

/// A provider's self-description (§32).
public struct ProviderManifest: Sendable, Hashable {
    public let id: ProviderIdentifier
    public let displayName: String
    /// The operations this provider supports, from §35's closed set.
    ///
    /// **Absence is denial**, not silence: docs/CAPABILITY_MODEL.md §3.2 makes
    /// an undeclared capability a denial, because attempting an unsupported
    /// operation would fail at the provider anyway — later, more expensively,
    /// and possibly half-way through a write.
    public let supportedOperations: Set<ProviderOperation>
    public let apiProvenance: ApiProvenance
    public let supportState: ProviderSupportState
    /// The provider-specification version this manifest is written against (§153).
    public let specificationVersion: Int

    public init(
        id: ProviderIdentifier,
        displayName: String,
        supportedOperations: Set<ProviderOperation>,
        apiProvenance: ApiProvenance,
        supportState: ProviderSupportState = .experimental,
        specificationVersion: Int = CloudMappedVersion.providerSpecification
    ) {
        self.id = id
        self.displayName = displayName
        self.supportedOperations = supportedOperations
        self.apiProvenance = apiProvenance
        self.supportState = supportState
        self.specificationVersion = specificationVersion
    }

    public func supports(_ operation: ProviderOperation) -> Bool {
        supportedOperations.contains(operation)
    }

    /// The operations this provider explicitly does not offer.
    ///
    /// Useful for surfacing an honest capability list to a user, and for the
    /// conformance suite (§151), which must verify that an unsupported
    /// operation is *refused cleanly* rather than failing arbitrarily.
    public var unsupportedOperations: Set<ProviderOperation> {
        Set(ProviderOperation.allCases).subtracting(supportedOperations)
    }
}

// MARK: - The provider layer of §36's intersection

/// Presents a ``ProviderManifest`` as the `provider` layer of the capability
/// intersection.
public struct ProviderCapabilitySource: CapabilitySource {
    public let layer: CapabilityLayer = .provider
    public let manifest: ProviderManifest

    public init(manifest: ProviderManifest) { self.manifest = manifest }

    /// Whether this source is the authority for a given capability name.
    ///
    /// A provider adjudicates `provider.<its own id>.<operation>` and nothing
    /// else. It is deliberately **not** the authority for `feature.*` names —
    /// those belong to the platform, entitlement and policy layers.
    public func isAuthority(for name: CapabilityName) -> Bool {
        name.rawValue.hasPrefix("provider.\(manifest.id.rawValue).")
    }

    public func answer(for name: CapabilityName) -> CapabilityAnswer {
        // Not this provider's jurisdiction. Abstaining as `.allow` is
        // deliberate and is NOT a violation of "unknown never widens".
        //
        // That rule governs a layer that SHOULD have an opinion but could not
        // form one — an outage, a cache miss, a module not loaded. This is a
        // different situation: the provider layer is definitionally not the
        // authority for `feature.encryptedDestination`, and a layer that vetoes
        // names it does not adjudicate would deny every runtime feature outright.
        // The layers that DO own those names still decide.
        guard isAuthority(for: name) else { return .allow }

        let suffix = String(name.rawValue.dropFirst("provider.\(manifest.id.rawValue).".count))
        guard let operation = ProviderOperation(rawValue: suffix) else {
            // Well-formed prefix, unrecognised operation. This is a name outside
            // §35's closed set — a bug or a version skew — so it is `unknown`
            // and resolves to denial rather than being quietly permitted.
            return .unknown
        }

        // §178: a provider in a read-only or retired state must not accept
        // writes even for operations its manifest lists.
        if !manifest.supportState.permitsWrites, operation.isWrite {
            return .deny
        }
        return manifest.supports(operation) ? .allow : .deny
    }

    /// docs/CAPABILITY_MODEL.md §3.2: the provider layer resolves an unknown to
    /// **deny**. The manifest is compiled in and complete by construction, so an
    /// unlisted capability is one the provider does not offer.
    public func resolveUnknown(for name: CapabilityName) -> ResolvedAnswer { .deny }
}

public extension ProviderOperation {
    /// Whether this operation modifies remote state.
    ///
    /// Used to enforce §178's read-only and retired states, where existing data
    /// must remain retrievable but must not be changed.
    var isWrite: Bool {
        switch self {
        case .upload, .rename, .move, .delete, .trash, .restore,
             .providerSideCopy, .providerSideIngest, .chunkRepair:
            true
        case .download, .containers, .nestedFolders, .versions, .shareLinks,
             .deltaFeed, .push, .polling, .multipart, .resumableUpload,
             .resumableDownload, .ranges, .remoteChecksum, .quota,
             .retentionInformation:
            false
        }
    }
}
