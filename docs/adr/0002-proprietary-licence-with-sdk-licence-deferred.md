# 2. Proprietary licence, with the Runtime/SDK licence deferred

- **Status:** Accepted
- **Date:** 2026-09-04
- **Decision ID:** D-001
- **Brief:** §105, §140–§144, §183, §258

## Context

The brief never states a licence position outright. It states a commercial model
and leaves the licence to be inferred, and the inference points two ways at once
depending on whether the subject is the product or the runtime.

**The product side is not ambiguous.** §140 plans free, monthly, annual and
perpetual tiers, add-ons, provider packs, Business seats and a bundled
first-party entitlement, with prices deliberately not hard-coded. §141 makes the
grain of that model explicit — `provider.bunkr`, `feature.deviceSync`,
`feature.businessSecurity` and the rest are per-capability entitlements, not a
single unlock. §143 requires billing to sit behind an adapter so the provider can
change; §144 requires signed entitlement snapshots cached against outage. A
permissive licence on CloudMapped Desktop would grant every reader the right to
strip that machinery and redistribute the result, which contradicts the model the
brief spends five sections asking the architecture to support.

**The SDK side pulls the other way.** §142 says plainly not to assume a
MeedyaConverter user needs a separate CloudMapped licence, and requires the
architecture to support four entitlement shapes: consumer, host-app bundled,
Business, and internal or promotional. §17 anticipates consumers written in Rust,
Swift, CLI and script environments, and future Windows-native languages, over
integration surfaces that might be a Swift package, a Rust crate, a C ABI, a
stable service protocol or a CLI JSON protocol. A runtime meant to be embedded in
other people's binaries is a different licensing object from a shipped
application, and §258 explicitly reserves "first-party application licensing" and
the reusable Runtime/SDK's public name as undecided commercial questions.

**House precedent is genuinely split, and cannot settle it.** The verified survey
of the sibling estate found MeedyaSuite-core under MIT — a Rust workspace whose
whole purpose is to be consumed as a library by MeedyaDL and MeedyaManager;
iHymns, the largest sibling and a shipping product, carrying a `LICENSING.md`
that folds a proprietary position, a third-party dependency table, content rights
and trademarks into one document; and MeedyaManager, also a shipping product,
under GPL-2.0-or-later. Two of the three fit the rule "library permissive,
product proprietary" and the third contradicts even that. There is no single
house answer to copy, so CloudMapped has to reason from its own commercial model.

**§183's file list matches no sibling.** Across the five governance repositories
surveyed, `LICENSE`/`LICENSE.md`, `THIRD_PARTY_NOTICES.md` and `SUPPORT.md` each
appear in zero of five. Following §183 literally therefore means writing files the
estate does not have, alongside the one file the estate actually standardises on.

One vocabulary point, because the two meanings collide in the word "licence":
this decision is about the **software licence**, the legal terms on which
CloudMapped's code is held. It is not about `UserEntitlement`, the capability
layer in `docs/ARCHITECTURE.md` that answers whether a given user or
`ClientApplication` holds a given capability. They are different systems and
this ADR settles only the first.

## Decision

**CloudMapped is proprietary software.**

> Copyright © 2026 CloudMapped / MWBM Partners Ltd. All rights reserved.
> Proprietary and confidential.

No licence is granted, expressly or by implication, to use, copy, modify,
distribute, sub-licence, sell, reverse-engineer or derive from this software, its
source or its documentation. Access to the repository confers nothing. The
position covers all source in every language, all documentation, and all build
configuration, scripts, CI workflows and project metadata in this repository.
Third-party components remain governed by their own licences.

Three files carry it, and they are maintained as one set:

| File | Carries |
| --- | --- |
| `LICENSING.md` | The full position, the third-party register and the position on the CloudMapped name and marks. The iHymns house shape. |
| `LICENSE.md` | The short formal notice a reader or a tool expects at the repository root (§183). |
| `THIRD_PARTY_NOTICES.md` | The attribution notices and licence texts that redistribution obligations require (§105, §183). |

`docs/DEPENDENCIES.md` completes the §105 set with the engineering view —
security-update and replacement-strategy fields. It is **not yet written**,
because no dependency has been adopted and there is nothing for it to describe.

Two departures from the brief's literal text, both deliberate:

- **§183 does not list `LICENSING.md`.** It is added rather than substituted:
  every file §183 names still exists. The addition follows the estate, where a
  single `LICENSING.md` is where a reader looks for the licence position.
- **§188 places `LICENSING.md` under `docs/`; this project keeps it at the root.**
  Same reasoning as `SECURITY.md`, and recorded in `PROJECT.md` as a project
  convention rather than a platform requirement: the root is the most
  discoverable of the available locations.

**The Runtime and Integration SDK licence is deferred as open gate OG-8.** It is
a commercial decision under §258 and is not taken here, on this project's
authority or any other. Three options are on the table and none is chosen:
proprietary throughout with internal consumers only; a proprietary product with a
permissively licensed SDK; or proprietary with a per-consumer commercial licence.
Until the gate closes, the Integration SDK is built **as though its contract will
be public** — hard, versioned, documented, with the protocol-version negotiation
§13–§15 already require. That is the choice that stays reversible in both
directions.

Likewise not decided here: which of §142's four entitlement shapes apply
commercially. The architecture must be able to express all four; which are sold
is **OG-9** together with pricing, plan names and the billing provider, and
§258's "first-party application licensing" gate.

## Consequences

- **There is no external contribution model, and cannot be one.** All rights
  reserved means no outside pull requests, no fork-and-fix, and no community
  provider implementations. §31's provider roadmap must be resourced entirely
  from inside MWBM Partners Ltd. `CONTRIBUTING.md` and `CODE_OF_CONDUCT.md` exist
  because §183 asks for them, but they address an audience the licence excludes,
  and they should be read as internal process documents rather than an invitation.
- **The third-party register becomes a shipping-blocker gate, not a paperwork
  exercise.** Because CloudMapped is proprietary and ships as a signed binary, a
  strong-copyleft or network-copyleft dependency arriving *transitively* is a
  blocking defect. The estate has hit this already: MeedyaSuite-core's `deny.toml`
  is permissive-only with a single named exception for `ring`, and its written
  rationale is that MeedyaConverter and MeedyaDB are App-Store-bound, so a
  GPL/AGPL dependency arriving transitively is a shipping blocker. CloudMapped
  inherits that constraint and must build the same gate before its first
  dependency, not after. **What is not known** is whether a ready equivalent of
  `cargo-deny` exists for the Swift toolchain — the survey found an automated
  licence gate in exactly one sibling, the Rust workspace, and none in any Apple
  codebase. That must be established rather than assumed, and it is unbudgeted.
- **Four files must move in one change, forever.** `LICENSING.md`,
  `THIRD_PARTY_NOTICES.md`, `docs/DEPENDENCIES.md` and the dependency itself. A
  component present in one and absent from another is a defect, and the §105
  fields — security updates, replacement strategy — are the ones most likely to
  go stale silently.
- **OG-8 staying open constrains how the SDK can be distributed, starting now.**
  While it is open the SDK cannot be published to a public package index, cannot
  carry a public versioning or support commitment, and no third party can be
  onboarded. It also forces the more expensive engineering posture: a hard,
  versioned, publicly documented contract boundary that may turn out to have been
  unnecessary if the answer is "internal module". That cost is accepted because
  the reverse mistake — a soft internal boundary that later has to be made public
  — is far more expensive. §17's choice of integration surface is partly
  downstream of the same gate and is recorded as an open question in
  `docs/ARCHITECTURE.md` rather than answered.
- **The licence protects nothing on its own.** It is a legal position, not a
  technical control. Entitlement enforcement lives in the unbuilt `UserEntitlement`
  layer, its commercial shape is OG-9, and client-side checks in a shipped binary
  are bypassable by anyone determined enough. The licence supplies recourse, not
  prevention — and §2 outranks it in any case: licensing must never cause
  user-data loss or prevent reasonable recovery of user-owned content.
- **The repository, its issues and its documentation are confidential.** That
  applies to the §253 evidence requirement too: real-run output pasted as proof
  is proprietary material, and credentials, endpoints and account identifiers in
  it are a disclosure risk as well as a security one.
- **Relicensing later stays cheap, precisely because of the first cost.** With no
  external contributors, MWBM Partners Ltd holds every right in the codebase and
  can open any part of it by decision alone. What would not be cheap is the
  third-party review that a change of distribution posture would force, and the
  mixed-licence question that arises if the SDK ever ships permissively alongside
  a proprietary runtime. That is a design problem to be worked, not a line to be
  declared.
- **Being proprietary is consistent with the model, and that is the whole
  benefit.** No tension between the licence and paid tiers, entitlements or
  Business seats, and a reader arriving from iHymns finds the position where the
  house shape says it should be.

## Open questions

| # | Question | Gate | What it blocks |
| --- | --- | --- | --- |
| 1 | Under what licence are the CloudMapped Runtime and Integration SDK distributed to consumers? | **OG-8** | Whether the Integration SDK is an internal module or a separately distributed artefact, how hard its contract boundary must be, and whether any third party can integrate at all. |
| 2 | Which of §142's four entitlement shapes are actually sold, at what prices, under what plan names, through which billing provider? | **OG-9** | The commercial shape of the licensing subsystem (§140–§144). Not its architecture: all four shapes must be expressible regardless. |
| 3 | What is the public product name for the reusable Runtime and SDK? §258 says to use working names internally and not to invent a permanent marketing name unnecessarily. | §258 | Naming in `LICENSING.md` section 3, and any externally published artefact. Downstream of OG-8. |
| 4 | Does a licence-scanning gate equivalent to `cargo-deny` exist for the Swift toolchain, and what does it cost to run in CI? | — | The transitive-copyleft check described above. Unknown today; must be answered before the first dependency is adopted, not after. |
