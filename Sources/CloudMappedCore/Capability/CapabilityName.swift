// =============================================================================
// CloudMapped — CapabilityName.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   A capability name is a short string like "provider.upload" that names one
//   thing CloudMapped might be allowed to do. Everything else in this folder
//   answers questions about names of this shape.
//
// DETAILED:
//   §35 lists the provider operation set and §141 lists entitlement keys. They
//   are deliberately two registries that map onto one another (docs/
//   CAPABILITY_MODEL.md §2.3) rather than one merged namespace, because a
//   provider capability is a statement of fact about a remote service while an
//   entitlement is a commercial grant, and conflating them makes it impossible
//   to say why something was refused (§83).
// =============================================================================

/// The name of one thing CloudMapped might be permitted to do.
///
/// Deliberately a wrapper around `String` rather than a closed `enum`: §237 and
/// §153 both anticipate providers and capabilities arriving after this type is
/// compiled, and a closed enum would make a new provider a breaking change to
/// Core.
public struct CapabilityName: Sendable, Hashable, RawRepresentable, CustomStringConvertible, Comparable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

extension CapabilityName: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.rawValue = value }
}
