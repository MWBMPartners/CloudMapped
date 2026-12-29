// =============================================================================
// CloudMapped — RuntimeCapability.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   What this particular build of the runtime can actually do, so a host
//   application can switch its own features on and off truthfully.
//
// DETAILED:
//   §15's capability negotiation, and the `PlatformCapability` layer of §36's
//   intersection. This is the layer that answers "is the module even compiled
//   in?" — knowable at build and process start with no I/O, which is why
//   docs/CAPABILITY_MODEL.md §3.2 resolves ITS unknowns to deny: a module that
//   is not present cannot be discovered at runtime.
//
//   §10 is why this has to be dynamic rather than a constant. A host
//   application embeds only the runtime modules it needs — MeedyaConverter has
//   no reason to carry the File Provider or device sync — so two builds of the
//   same runtime version legitimately have different capabilities, and §15
//   requires a consumer to shape its UX from what is actually present rather
//   than from a version number.
// =============================================================================

import Foundation
import CloudMappedCore

/// What this build of the runtime supports.
public struct RuntimeCapability: Sendable, Hashable, CapabilitySource {
    public let layer: CapabilityLayer = .platform

    /// Capability names this build provides. Compiled in, complete by
    /// construction — absence is denial, not uncertainty.
    public let provided: Set<CapabilityName>
    public let runtimeVersion: SemanticVersion
    public let integrationProtocolVersions: ClosedRange<Int>

    public init(
        provided: Set<CapabilityName>,
        runtimeVersion: SemanticVersion = CloudMappedVersion.runtime,
        integrationProtocolVersions: ClosedRange<Int> =
            CloudMappedVersion.integrationProtocol...CloudMappedVersion.integrationProtocol
    ) {
        self.provided = provided
        self.runtimeVersion = runtimeVersion
        self.integrationProtocolVersions = integrationProtocolVersions
    }

    public func answer(for name: CapabilityName) -> CapabilityAnswer {
        provided.contains(name) ? .allow : .deny
    }

    /// docs/CAPABILITY_MODEL.md §3.2: the platform layer resolves an unknown to
    /// **deny**. It is knowable without I/O, so an unknown here is a bug rather
    /// than an outage — and a bug must not widen access.
    public func resolveUnknown(for name: CapabilityName) -> ResolvedAnswer { .deny }

    /// Answers §15's negotiation for a consuming application.
    ///
    /// Returns the agreed protocol version and the subset of the requested
    /// capabilities this build actually provides. A consumer shapes its UX from
    /// the result — §6's rule that a host application must never advertise a
    /// feature it cannot deliver depends on this being honest about absence.
    public func negotiate(
        with client: ClientApplication
    ) -> (protocolVersion: Int, available: Set<CapabilityName>)? {
        guard let version = IntegrationProtocolVersion.negotiate(
            client: client.supportedProtocolVersions,
            runtime: integrationProtocolVersions
        ) else { return nil }
        return (version, provided)
    }
}
