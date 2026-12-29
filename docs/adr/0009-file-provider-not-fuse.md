# 9. Use the replicated File Provider extension, not FUSE

- **Status:** Accepted
- **Date:** 2026-09-04
- **Brief:** §43, §44, §45, §46, §47, §132

## Context

§44 requires Apple's current **replicated** File Provider architecture and names
the surface it expects CloudMapped to use: `NSFileProviderReplicatedExtension`,
`NSFileProviderEnumerator`, `NSFileProviderEnumerating`, `NSFileProviderManager`,
domains, item lookup, root enumeration, the working set, change enumeration, sync
anchors, placeholders, `fetchContents`, create/modify/delete, content versions,
metadata versions and `signalEnumerator`. §45 then forbids macFUSE, kernel
extensions and FUSE mounts **as the primary Finder integration**, with one narrow
escape: unless File Provider demonstrably cannot satisfy a documented requirement.

**There is nothing to unwind.** The verified survey found no macFUSE, no kernel
extension and no FUSE mount in any surveyed repository. This is not a migration
away from something; it is a first build.

### The risk, stated plainly

**§44 has no precedent in any surveyed repository, and it is the single
highest-risk item in the brief.** The survey's grep for
`NSFileProvider|FileProviderExtension|com.apple.fileprovider`
across the surveyed repositories returned CloudMapped's own brief and two prose
mentions in MeedyaManager's documentation. Nothing else: no
`NSFileProviderReplicatedExtension`, no app-extension target of any kind, no
`com.apple.developer.fileprovider` entitlement and no domain code were found.

That is a source-tree search of specific repositories at specific revisions, and
the claim is scoped to what such a search can support. It establishes that there
is **nothing internal to reuse** — which is the whole of the risk. It does not
establish that nobody in the organisation has ever shipped a File Provider
extension; organisational history beyond the surveyed repositories is simply
unknown, and this ADR makes no claim about it. The conclusion is unchanged: this
project starts the extension from zero.

The only Finder-integration file found anywhere in the survey —
`MAChiver/MAChiver/Extensions/FinderExtension/FinderActionExtension.swift` — says
in its own header that it is a stub requiring a target that does not exist in that
project's `project.yml`.

The contrast with the rest of the Apple-native work is stark, and it is worth
being precise about, because it explains why this one ADR carries so much of the
project's schedule risk:

| Concern | Precedent available | Residual risk |
| --- | --- | --- |
| §43 native Swift, SwiftUI, AppKit interoperability | CloudMapped would be the **fifth** Swift/SwiftUI macOS codebase, after the four already in the estate: MeedyaConverter (310 Swift files), `iHymns/appApple` (451), MAChiver (44), `MeedyaManager/macos` (26). | Near zero. |
| §128 Developer ID, hardened runtime, notarisation, stapling | A proven pipeline to lift: `codesign.sh`, `notarize.sh`, `create-dmg.sh` and a release workflow in MeedyaConverter, with the organisation-level signing secrets verified present. | Near zero, pending **OG-7**. |
| §129 DMG packaging | Same pipeline. (`PKG` is a separate matter — **OG-4**.) | Near zero. |
| **§44 replicated File Provider** | **None found.** | **The whole of it.** |

Every other Apple-native concern has three or four working implementations to
copy. This one has none, and no colleague known to have built one.

### Why File Provider anyway

Even without §44's mandate, the alternatives are worse for a consumer product:

- **Kernel extensions are a dead end.** Apple has deprecated them in favour of
  system extensions. Installing one requires the user to approve it in System
  Settings and, on Apple Silicon, to reboot into recoveryOS and reduce the
  machine's security policy. Asking a user to weaken their Mac's security to see
  their files in Finder is not a product CloudMapped is willing to ship.
- **macFUSE's licence and installation burden are hostile here.** It is a
  separate third-party install the user must perform before CloudMapped works at
  all, and its current licence terms have not been assessed against D-001's
  proprietary position. That assessment has not been done and this ADR does not
  assume its outcome — it simply notes that the FUSE route carries a legal
  question the File Provider route does not.
- **File Provider is the only Apple-supported path to genuine Finder
  integration** — placeholders that appear as real files without occupying disk,
  on-demand hydration through `fetchContents`, native download and eviction state,
  and Finder's own progress and error presentation. A FUSE mount is a foreign
  volume wearing a costume; a File Provider domain is a first-class part of the
  system's file model.

### What the decision drags with it

The File Provider extension is not a leaf component. Three decisions already
recorded exist substantially because of it: **D-005** (XcodeGen, because SwiftPM
cannot build app-extension targets), **D-006** (the macOS 15 floor, which
determines which of §44's APIs exist at all), and **D-007** (the sandbox and
subprocess boundary — see **ADR-0008**). Choosing File Provider is therefore also
choosing a build system, a floor and an executor policy.

## Decision

**CloudMapped Desktop integrates with Finder through a single
`NSFileProviderReplicatedExtension`, and ships no kernel extension, no macFUSE
dependency and no FUSE mount.**

1. **The extension implements §44's named surface.** Domains, root and working-set
   enumeration, change enumeration against sync anchors, item lookup,
   placeholders, `fetchContents`, create/modify/delete, `signalEnumerator`, and
   both content and metadata versions. `ContentVersion` and `MetadataVersion` are
   the vocabulary from `docs/ARCHITECTURE.md` §8, versioned independently, and
   they are the same values §72's layered comparison consumes — the File Provider
   surface and the sync engine share one notion of item identity rather than
   inventing two.
2. **The extension is sandboxed and never spawns a subprocess** (D-007,
   ADR-0008). Native Swift executors only. It is a client of the platform, not a
   second implementation of it: enumeration and hydration go through the Runtime,
   and the durable `TransferJob` journal lives in the Background Transfer Service.
3. **Domain lifecycle belongs to the User Session Agent** (§106, §108), which
   registers, removes and signals domains through `NSFileProviderManager`. The
   extension owns no state that must survive its own process.
4. **§47's `ACTIVE → QUIESCING → STABLE → UPLOADABLE` model is implemented with
   real file coordination and version mechanisms** — coordinated reads and
   presenters, item and content versions, and observed change quiescence. **A
   fixed sleep is not an acceptable implementation and will not pass review**, in
   line with §47's own explicit prohibition. Nothing enters the transfer pipeline
   until it reaches `UPLOADABLE`.
5. **§46 direct-save acceptance is a gate, not a nice-to-have.** Real saves from
   TextEdit, Preview, Finder, Microsoft Office where available and representative
   image editors, exercising the atomic patterns §46 names: write to a temporary
   file, rename, replace.
6. **§132's Finder actions are built on the effective capability set.** View
   Online, Copy Share Link, Refresh, Download and Keep Downloaded appear only
   where `EffectiveCapability` permits them, and an absent action carries the
   reason from the layer that denied it (§83). **Copy Share Link produces a
   durable share created through the provider's own share facility, never a
   temporary signed URL** — §132 forbids exposing one as the other. Where a
   provider can only mint a time-limited URL, that is a different, clearly
   labelled action with its expiry stated, and it is never called a share link.
7. **§45's escape hatch stays shut unless it is opened on the record.** Adopting
   FUSE later requires a *documented* requirement that File Provider
   demonstrably cannot satisfy, written up as a superseding ADR under ADR-0001 —
   not a quiet dependency added because something proved difficult on a Friday.
8. **The extension is prototyped against `MockProvider` before Bunkr.** §231
   requires a deterministic mock and §259 puts deep provider work last (step 15
   before step 18); the highest-risk component is therefore proven against a
   provider whose latency, failures, pagination and checksums are controllable,
   rather than against an unassessed one (**OG-5**).

**Where this departs from the brief's literal text.** It does not, on the
substance: §44 and §45 are followed as written. Two things are added. First, §44
introduces its list with "appropriate APIs include", and this ADR treats that list
as the intended surface rather than an implementation checklist — a member of it
is used where the design needs it, not to tick it off. Second, §45's escape hatch
is procedurally narrowed: the brief permits reconsideration, and this ADR requires
that reconsideration to take the form of a superseding ADR naming the requirement.
The brief is silent on the precedent risk recorded above, because the brief was
written before the survey; that risk is an addition to the brief's account, not a
contradiction of it.

## Consequences

- **A steep, unavoidable learning curve with no internal help in reach.** Every
  other Apple-native problem in this project can be solved by reading a sibling
  repository. This one cannot. Estimates for the extension are unreliable in a way
  the rest of the schedule is not, and the first honest measurement will come from
  the `MockProvider` spike rather than from planning. The project should expect
  the spike to take longer than it looks and should not sequence provider work
  behind an optimistic date.
- **Diagnosis is harder than for ordinary application code.** A File Provider
  extension is a system-hosted process with a short, system-managed lifecycle;
  investigation runs through unified logging and the system's own File Provider
  diagnostics rather than a debugger attached to a process CloudMapped controls.
  No use of that toolchain was found in any surveyed repository, so no worked
  example exists to follow.
- **The extension's constraints propagate architecturally.** They are the reason
  for XcodeGen (D-005), they set the floor's revisit condition (D-006), and they
  fix the sandbox and subprocess boundary (D-007, ADR-0008). A future wish to
  relax any of those has to be argued against this ADR first. The extension may be
  terminated at any moment, so every operation it starts must be resumable and
  crash-safe, and no in-memory state may be assumed to survive an activation —
  a discipline that costs real design effort in code that would otherwise be
  simple.
- **§46 acceptance testing becomes essential rather than optional, and it is
  expensive.** Real applications performing real saves is not a cheap suite: it
  needs licensed copies of Microsoft Office to be meaningful for the Office case,
  it is substantially manual or UI-scripted, and D-006's two visual paths mean it
  wants running on both a macOS 15 and a macOS 26 image. The definition of done
  requires evidence pasted from a real run, so this cost is recurring, not
  one-off. A silent failure here corrupts a user's document, which is precisely
  what §254 forbids.
- **§47 is genuinely hard and both failure modes are bad.** Declaring stability
  too early uploads a half-written file; declaring it too late stalls sync and
  looks broken. Real coordination is more code, more tests and more edge cases
  than a timer would be — and the timer is explicitly not permitted, so the cost
  is not avoidable by accepting a worse product.
- **Finder integration is macOS-only and reusable nowhere.** A FUSE layer could in
  principle have been shared with the §49 Linux roadmap. File Provider cannot:
  §48's Windows client and §49's Linux client will each need their own
  platform-native integration, written from scratch. §45's ban is on FUSE as the
  *primary macOS* solution and does not decide anything for Linux, where it may
  well be the right answer.
- **Some §132 actions may simply be unavailable on the first provider.** If a
  provider offers no durable share facility, Copy Share Link is absent with a
  stated reason rather than quietly returning a temporary signed URL. Users will
  read that as a missing feature. That is the correct trade — §132 is
  unambiguous — but it is a cost, and it lands hardest on Bunkr, whose scope is
  itself unassessed (**OG-5**).
- **The extension cannot be run at all until signing exists.** The
  `com.apple.developer.fileprovider` entitlement and domain registration require a
  real Apple Developer Team, which the project does not have (**OG-7**). Design
  and unit-level work can proceed; nothing can be demonstrated end to end.
- **In exchange:** CloudMapped gets placeholders, on-demand hydration, native
  download and eviction state and Finder's own progress and error surfaces, with
  no third-party install, no security downgrade, no kernel code, and no licence
  question — on the only integration path Apple actually supports.

## Open questions

- **Is the full §44 API set available at the macOS 15 floor?** Unknown until a
  replicated extension is prototyped. This is D-006's stated revisit condition,
  and it would supersede ADR-0007 rather than this one.
- **How do `ContentVersion` and `MetadataVersion` map onto a provider that offers
  neither a stable version token nor a meaningful ETag?** Not known. It is a
  per-provider question answered in the `ProviderManifest` and validated by the
  conformance suite, and `MockProvider` must be able to simulate the degenerate
  case.
- **Do Microsoft Office's save patterns pass §46?** Genuinely unknown. Only real
  testing against real Office answers it, and no such test was found in any
  surveyed repository.
- **OG-7 — Apple Developer Team ID.** Not supplied. Blocks the
  `com.apple.developer.fileprovider` entitlement, domain registration and every
  end-to-end demonstration of this decision. Not closed here.
- **OG-6 — App Group identifier shared with MeedyaConverter.** The extension, the
  Agent and the Service need shared state (§23–§25), and App Group identifiers are
  case-sensitive at codesign time in an estate that already carries two bundle
  identifiers differing only by case. Not closed here.
- **OG-5 — Bunkr scope and terms-of-service position.** Determines whether the
  first real provider behind this extension can supply durable share links,
  versions or checksums at all. Not closed here; `MockProvider` is what makes the
  extension buildable in the meantime.
