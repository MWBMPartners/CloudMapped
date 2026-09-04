# 7. macOS 15 deployment floor, with Liquid Glass behind availability checks

- **Status:** Accepted
- **Date:** 2026-09-04
- **Decision ID:** D-006
- **Brief:** §43, §44, §51, §52, §128

## Context

The brief never names a minimum operating system. §43 fixes native Swift,
SwiftUI, AppKit interoperability where required, Apple Silicon primary and
direct distribution, and says nothing about a floor. §52 requires the current
Human Interface Guidelines and the current Apple visual design language, notes
that at the time of writing that language includes Liquid Glass, and then adds
the sentence that does the real work: **do not hard-code this forever.**

Choosing the floor is what settles the Liquid Glass question, because a floor at
macOS 26 makes Liquid Glass unconditional and any lower floor makes it optional.

**The estate has three incompatible answers and the brief picks none of them.**
From the verified survey:

| Repository | Floor | Liquid Glass strategy |
| --- | --- | --- |
| `iHymns` | macOS 26, hard | The APIs are used unconditionally, with no fallback. |
| `MeedyaManager` | macOS 15 | Gated behind `#available(macOS 26, *)` plus a `LIQUID_GLASS_AVAILABLE` compile-time define. |
| `MAChiver` | macOS 14 | Its own styling system. |

Four forces bear on the choice.

**The integration targets set a ceiling.** §6 forbids telling a user to install
CloudMapped before another first-party application's advertised storage feature
works, and §209 names MeedyaConverter the reference integration. MeedyaConverter
is **macOS 15+**, and it is the only sibling shipping working cloud transfer
code — roughly 7,356 lines of it. A Runtime built for macOS 26 could not be
embedded in that application at all, which would breach §6 at the build level
rather than merely in the installer copy. MeedyaManager's macOS target is also
macOS 15.

One of the brief's premises here is wrong and the decision has to be made
without it. §6 lists MeedyaManager among applications that already advertise
cloud upload; the survey found the opposite — every `authenticate`,
`download_file` and `upload_file` in `mm-cloud` returns `CloudError::Unsupported`,
no crate in that workspace depends on it, and all three cloud UI tabs are
hard-disabled. There is no shipped promise to preserve there, so the integration
argument rests principally on MeedyaConverter. MeedyaManager still constrains
the floor, but as a future host, not a live one.

**§44 makes the floor a functional decision, not a cosmetic one.** The
deployment floor determines which replicated File Provider APIs exist at all —
`NSFileProviderReplicatedExtension`, working set, change enumeration, sync
anchors, content and metadata versions. A macOS 14 floor buys install base at
the cost of an older surface; macOS 26 buys the newest surface at the cost of
both install base and the integration targets.

**§51 and §52 pull against a hard 26 floor.** CloudMapped must feel native on
each OS. On a macOS 15 machine the native look is not Liquid Glass, so adopting
it unconditionally is wrong there, and pinning the product to it is exactly what
§52's second sentence warns against.

**§128 removes the usual forcing function.** Direct distribution under
Developer ID, hardened runtime, notarisation and stapling means no App Store
review process will compel an SDK or floor bump on someone else's schedule.

`docs/ARCHITECTURE.md` §5.1 also names the deployment floor as one of the four
sources of **`PlatformCapability`**, alongside distribution channel, sandbox
status and module set. The floor is therefore an input to `EffectiveCapability`
and belongs in the capability model, not scattered through UI code as version
literals.

## Decision

**CloudMapped ships with a deployment target of macOS 15** — the Runtime, the
Desktop product, the Agent, the Service and the File Provider extension alike.
The Runtime carries the same floor deliberately, so that a host application
embedding it (§7 mode A) is never forced above its own floor.

**Liquid Glass, and any later Apple design language, is adopted behind
`#available(macOS 26, *)` — never by raising the floor.** This is not a fourth
estate answer; it adopts MeedyaManager's existing pattern.

Three rules follow:

1. **Every gated surface has a designed pre-26 appearance**, built from standard
   SwiftUI and AppKit materials. The fallback path is specified and reviewed, not
   whatever is left when the gate fails.
2. **Availability gating is concentrated**, in one design-language layer inside
   CloudMapped Desktop rather than at every call site. Nothing below the UI layer
   is permitted to branch on OS version for appearance.
3. **The floor is declared in two build manifests and nowhere else.** An earlier
   formulation named `project.yml` alone; that is wrong, because standalone
   SwiftPM reads neither `project.yml` nor `PlatformCapability`. A package's
   deployment target comes from the `platforms:` setting in `Package.swift`, and
   ADR-0013 requires the Runtime to build and test with SwiftPM alone, without
   the generated Xcode project present. So `Package.swift` carries the floor for
   the SwiftPM graph and `project.yml` carries it for the generated Xcode
   project; **the two must agree**, and `PlatformCapability` surfaces that single
   value to the rest of the code rather than defining it. No other file carries a
   version literal for this. Keeping the two manifests in step is a real
   maintenance obligation, not a formality — a divergence compiles cleanly on one
   path and fails or silently drifts on the other — so a CI check asserts that
   the declared floors match.

**Where this departs from the brief's literal text.** §52 lists the current
Apple visual design language among Apple's requirements, and at the time of
writing that is Liquid Glass. On a macOS 15 machine CloudMapped will not present
Liquid Glass, because the operating system does not have it. Reading that list
as a mandate for unconditional adoption would require a macOS 26 floor and would
contradict §52's own next sentence. The intent — look current, look native,
do not calcify — is followed; the literal reading is not. The brief specifies no
floor at all, so on the floor itself this ADR fills a gap rather than overruling
one.

## Consequences

- **Two visual paths exist permanently.** Every gated surface is built,
  reviewed, screenshotted and accessibility-checked twice, against both §135 and
  item 5 of the definition of done. UI checks must run on a macOS 15 image and a
  macOS 26 image, because a regression can appear on one path only. Whether
  anything comparable already runs anywhere in the estate is not known to this
  project.
- **Availability gating accumulates.** Every Apple API introduced between
  macOS 15 and macOS 26 that CloudMapped wants needs its own gate and its own
  fallback. Concentrating the gates limits the mess; it does not remove it.
- **A smaller addressable install base than a macOS 14 floor.** MAChiver reaches
  machines CloudMapped will not. The size of that excluded population has not
  been measured and is not known to this project.
- **A toolchain pin follows.** Gated code only compiles against an SDK that
  contains the macOS 26 symbols, so the Xcode version becomes a recorded build
  input. MeedyaManager pairs its runtime check with a `LIQUID_GLASS_AVAILABLE`
  compile-time define; the survey records that the define exists but not why, and
  the obvious explanation — tolerating an older SDK — is inference, not a
  verified fact. CloudMapped adopts the runtime check now and will add a
  compile-time guard only if a build environment forces one.
- **Reversible upward, not downward, once shipped.** Raising the floor later is a
  supported move — ADR-0001's worked example of superseding is literally this
  ADR — but it drops installed macOS 15 copies off the update path, and the
  appcast must then carry a minimum-system-version constraint so those machines
  are offered the last compatible build rather than one that will not launch.
  That appcast infrastructure does not exist (**OG-1**). Lowering the floor to
  macOS 14 after shipping is materially worse: every API used freely on the
  assumption of macOS 15 would have to be found and gated retroactively.
- **The decision is coupled to the highest-risk item in the brief.** §44 has no
  precedent in any surveyed repository: the source-tree survey found no
  `NSFileProviderReplicatedExtension`, no extension target and no
  `com.apple.developer.fileprovider` entitlement at the revisions examined. That
  establishes there is nothing to reuse — scoped deliberately, because a search
  of specific repositories at specific revisions cannot establish that nobody in
  the organisation has ever shipped one. The floor decides which of §44's listed
  APIs are available, so it is being fixed before its riskiest consumer is
  understood.
  **Revisit condition: if a File Provider capability §44 requires proves to be
  macOS 26-only, this ADR is superseded rather than amended.**
- **Divergence from iHymns**, the largest Apple codebase in the estate at 451
  Swift files under `appApple/`. Its unconditional Liquid Glass UI code cannot be
  lifted into CloudMapped unchanged. That cost is accepted, not overlooked.
- **In exchange:** the Runtime stays embeddable in MeedyaConverter, §6 holds at
  the build level, the replicated File Provider surface is a mature one, and the
  next Apple design language can be adopted without another floor decision —
  which is what §52 asked for.

## Open questions

- **Is the full §44 API set available at macOS 15?** Unknown until a replicated
  File Provider extension is actually prototyped. This is the revisit condition
  above, and it is the only thing that would supersede this ADR on its own.
- **Is a compile-time define needed alongside `#available`?** Decided when the CI
  images and the Xcode version are pinned, not before.
- **OG-7 — Apple Developer Team ID.** Not supplied. No signed, notarised,
  Gatekeeper-validated build has been produced at any floor, so §128's pipeline
  has not been exercised and the floor has not been proven through the real
  distribution path. Not closed here.
- **OG-6 — App Group identifier shared with MeedyaConverter.** Unaffected by this
  decision, but co-residency of the two applications assumes a machine both can
  run on, which a shared macOS 15 floor preserves. Still open; still blocks
  cross-process state (§23–§25). Not closed here.
- **§43's Apple Silicon primary and Universal 2 question is not settled here.**
  This ADR decides the operating-system floor and the design-language strategy
  only.
