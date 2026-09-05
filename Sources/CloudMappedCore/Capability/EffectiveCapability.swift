// =============================================================================
// CloudMapped — EffectiveCapability.swift
// Copyright © 2026 MWBM Partners Ltd. All rights reserved.
// Proprietary and confidential.
//
// ELI5:
//   Four separate authorities each get a vote on whether CloudMapped may do a
//   thing. Any single "no" means no. "I don't know" is turned into a definite
//   answer by that authority's own rule first, and never into a "yes".
//
// DETAILED:
//   Implements §36's intersection and the four rules in
//   docs/CAPABILITY_MODEL.md §3.1:
//
//     Deny wins .......... one denial denies. No override, no priority, no
//                          administrative bypass, no debug flag.
//     Unknown never widens each layer resolves its own unknowns first (§3.2),
//                          never to an unbounded allow.
//     No short-circuit ... all four layers are evaluated even after the first
//                          denial, because §83 requires CloudMapped to explain
//                          WHICH layers refused. Short-circuiting makes the
//                          message depend on evaluation order.
//     Computed, never stored
//                          derived on demand from the four inputs; never the
//                          primary record of anything.
//
//   The four layers are separate PARAMETERS rather than an array, so omitting
//   one is a compile error rather than a silently narrower intersection.
// =============================================================================

/// One layer's view of one capability.
///
/// Conforming types must never resolve an unknown to an unbounded allow —
/// see ``resolveUnknown(for:)``.
public protocol CapabilitySource: Sendable {
    /// Which of §36's four layers this source speaks for.
    var layer: CapabilityLayer { get }

    /// This layer's raw opinion, which may be ``CapabilityAnswer/unknown``.
    func answer(for name: CapabilityName) -> CapabilityAnswer

    /// How this layer turns "I don't know" into a definite answer.
    ///
    /// docs/CAPABILITY_MODEL.md §3.2 fixes the rule per layer:
    /// `provider` and `platform` resolve to **deny**, because both are knowable
    /// without I/O and an unlisted capability is an absent one. `userEntitlement`
    /// and `remotePolicy` resolve to their last-known-good cached snapshot and
    /// then to the build's compiled default — §144 and §148 both require that a
    /// licensing or infrastructure outage never make already-authorised storage
    /// inaccessible.
    func resolveUnknown(for name: CapabilityName) -> ResolvedAnswer
}

/// What one layer concluded, and whether it had to fall back to do so.
public struct LayerVerdict: Sendable, Hashable {
    public let layer: CapabilityLayer
    /// What the layer said before its unknown-resolution rule ran.
    public let raw: CapabilityAnswer
    /// What it concluded after that rule ran.
    public let resolved: ResolvedAnswer

    /// True when this layer had no opinion and fell back to its rule.
    ///
    /// Worth surfacing: "denied because policy could not be reached and the
    /// cached snapshot did not grant it" is a materially different message from
    /// "denied because policy says no" (§83).
    public var wasUnknown: Bool { raw == .unknown }

    public init(layer: CapabilityLayer, raw: CapabilityAnswer, resolved: ResolvedAnswer) {
        self.layer = layer
        self.raw = raw
        self.resolved = resolved
    }
}

/// The result of intersecting all four layers for one capability name.
///
/// Never stored as a record of anything. Any change to any input invalidates it.
public struct CapabilityDecision: Sendable, Hashable {
    public let name: CapabilityName
    /// Every layer's verdict, in `CapabilityLayer` order — including the layers
    /// that allowed, so an explanation can say what *did* permit it.
    public let verdicts: [LayerVerdict]

    public init(name: CapabilityName, verdicts: [LayerVerdict]) {
        self.name = name
        self.verdicts = verdicts.sorted { $0.layer < $1.layer }
    }

    /// Whether exactly one verdict is present for each of §36's four layers.
    ///
    /// An incomplete decision is not a partial answer — it is a broken one, and
    /// it must never read as permission. Cross-review R-003 found that
    /// `allSatisfy` over an EMPTY verdict list returns `true`, so a decision
    /// built with no layers at all reported `isAllowed == true`. That is the
    /// worst possible default for a control that decides whether a user can
    /// reach their own files, and it is now impossible: completeness is a
    /// precondition of permission, not an assumption.
    public var isComplete: Bool {
        let present = verdicts.map(\.layer)
        return Set(present).count == CapabilityLayer.allCases.count
            && present.count == CapabilityLayer.allCases.count
    }

    /// Permitted only when the decision is COMPLETE and every layer allowed.
    ///
    /// Note the ordering: completeness first. Missing layers deny.
    public var isAllowed: Bool {
        isComplete && verdicts.allSatisfy { $0.resolved == .allow }
    }

    /// Every layer that refused — plural on purpose. More than one layer can
    /// deny, and a user told only the first reason will fix it and still be
    /// refused (§83).
    public var denyingLayers: [CapabilityLayer] {
        verdicts.filter { $0.resolved == .deny }.map(\.layer)
    }

    /// The layers that refused only because they had no opinion and fell back.
    /// These are the ones a retry might change; a hard denial is not.
    public var denialsFromFallback: [CapabilityLayer] {
        verdicts.filter { $0.resolved == .deny && $0.wasUnknown }.map(\.layer)
    }
}

/// Computes §36's `EffectiveCapability`.
public enum EffectiveCapability {

    /// Intersects all four layers for one capability name.
    ///
    /// All four layers are always evaluated. There is no early return, by
    /// design — see the no-short-circuit rule above.
    public static func evaluate(
        _ name: CapabilityName,
        provider: some CapabilitySource,
        platform: some CapabilitySource,
        userEntitlement: some CapabilitySource,
        remotePolicy: some CapabilitySource
    ) -> CapabilityDecision {
        let slots: [(expected: CapabilityLayer, source: any CapabilitySource)] = [
            (.provider, provider),
            (.platform, platform),
            (.userEntitlement, userEntitlement),
            (.remotePolicy, remotePolicy)
        ]

        let verdicts = slots.map { slot -> LayerVerdict in
            // A source must speak for the layer whose slot it occupies. Passing
            // the same permissive source four times, or crossing two slots,
            // would otherwise produce a decision that looks complete while no
            // real authority ever evaluated the capability — found by
            // cross-review R-003. Fail CLOSED and loudly rather than trusting
            // the caller.
            guard slot.source.layer == slot.expected else {
                assertionFailure(
                    "CapabilitySource for \(slot.source.layer) was passed in the \(slot.expected) slot. "
                    + "Each of §36's four layers needs its own authority."
                )
                return LayerVerdict(layer: slot.expected, raw: .unknown, resolved: .deny)
            }

            let raw = slot.source.answer(for: name)
            let resolved: ResolvedAnswer = switch raw {
            case .allow: .allow
            case .deny: .deny
            case .unknown: slot.source.resolveUnknown(for: name)
            }

            // "Unknown never widens" is a contract on each layer. For the two
            // layers whose resolution rule is fixed by
            // docs/CAPABILITY_MODEL.md §3.2 as an unconditional DENY — provider
            // and platform, both knowable without I/O — enforce it centrally so
            // a source cannot widen its own unknown into an allow.
            let enforced: ResolvedAnswer =
                (raw == .unknown && (slot.expected == .provider || slot.expected == .platform))
                ? .deny
                : resolved

            return LayerVerdict(layer: slot.expected, raw: raw, resolved: enforced)
        }

        return CapabilityDecision(name: name, verdicts: verdicts)
    }
}
