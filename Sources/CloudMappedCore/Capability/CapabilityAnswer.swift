// =============================================================================
// CloudMapped — CapabilityAnswer.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Each of the four layers answers "may I?" with yes, no, or "I don't know".
//   "I don't know" is never treated as yes.
//
// DETAILED:
//   §36 intersects four layers. docs/CAPABILITY_MODEL.md §3.1 makes the answer
//   three-valued rather than boolean, because "this layer has no opinion" and
//   "this layer permits it" are different facts with different safety
//   consequences — and collapsing them is precisely how an outage turns into an
//   unintended allow.
// =============================================================================

/// What one layer says about one capability, before its unknown-resolution rule
/// is applied.
public enum CapabilityAnswer: Sendable, Hashable {
    case allow
    case deny
    /// The layer has no opinion — not yet loaded, not reachable, or silent on
    /// this name. Resolved by the layer's own rule before intersection, and
    /// **never** to an unbounded allow (docs/CAPABILITY_MODEL.md §3.1).
    case unknown
}

/// A layer's answer after its unknown-resolution rule has been applied.
///
/// A separate type from ``CapabilityAnswer`` on purpose: it is not possible to
/// intersect an unresolved answer by accident, because the intersection only
/// accepts this type.
public enum ResolvedAnswer: Sendable, Hashable {
    case allow
    case deny

    public var isAllowed: Bool { self == .allow }
}

/// The four layers of §36, in the order the brief lists them.
public enum CapabilityLayer: String, Sendable, Hashable, CaseIterable, Comparable {
    /// What the remote service can actually do (§35). Compiled in and complete.
    case provider
    /// What this build and this operating system can do. Knowable with no I/O.
    case platform
    /// What this user is licensed for (§141).
    case userEntitlement
    /// What MWBM policy currently permits (§145). The only layer sourced from
    /// outside the machine, and the only one that is untrusted input (§147).
    case remotePolicy

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}
