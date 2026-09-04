// =============================================================================
// CloudMapped — CloudMappedCore.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   This file says what version of the CloudMapped platform you are holding,
//   and nothing else. The interesting types live beside it.
//
// DETAILED:
//   §13 requires four version numbers that are NOT coupled to each other: the
//   product version, the runtime version, the integration protocol version and
//   the provider specification version. Conflating them is what forces every
//   consuming application to release in lockstep, which §14 explicitly sets out
//   to avoid. They are therefore declared separately, here, from the start.
// =============================================================================

/// Identifies the CloudMapped platform build a consumer has linked against.
///
/// The four version axes of §13 are deliberately independent. A consumer
/// negotiates on ``integrationProtocol`` (§14) and on capabilities (§15) — not
/// on ``runtime``, which it should never need to reason about.
public enum CloudMappedVersion: Sendable {

    /// The reusable runtime's own version (§13).
    ///
    /// Zero until the first release; there is no product code yet.
    public static let runtime = SemanticVersion(major: 0, minor: 0, patch: 0)

    /// The integration protocol a consumer negotiates against (§14).
    public static let integrationProtocol = 1

    /// The provider specification version a provider manifest declares (§153).
    public static let providerSpecification = 1
}

/// A semantic version, as §213 requires.
///
/// Deliberately minimal and `Comparable`: §126's fallback path and §127's
/// compatibility matrix both need to answer "is this new enough?" without
/// pulling in a dependency to do it.
public struct SemanticVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}
