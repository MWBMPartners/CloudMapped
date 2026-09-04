# 13. CloudMapped Desktop is one consumer of the runtime, not the runtime

- **Status:** Accepted
- **Date:** 2026-09-04
- **Brief:** §4, §5, §6, §7, §8, §9, §10, §13, §106, §115, §229, §239, §257

## Context

§4 draws the central distinction of the whole brief. The **CloudMapped
Technology Platform** — endpoint model, providers, transfer engine, sync engine,
verification, routing, scheduling, policy, encryption transforms, credential
abstractions, integration protocol — is one thing. **CloudMapped Desktop** —
native desktop UI, File Provider integration, account management, sync
management, transfer dashboard, advanced settings, device management,
diagnostics, global configuration — is another. §4 then states the conclusion in
one line: CloudMapped Desktop is *one first-party client of CloudMapped
Runtime/Core*, and not the sole way CloudMapped functionality is consumed.

`docs/ARCHITECTURE.md` already restates that as the rule every CloudMapped
document is written against, and offers a reviewer's test: delete CloudMapped
Desktop from the design and a coherent, shippable platform must remain. That
test is currently a matter of opinion. This ADR makes it a command that either
exits zero or does not.

### Why a prose boundary is not enough here

The distinction is not decorative. Four specific obligations collapse the moment
the runtime acquires a dependency on the application.

**§7 Mode A is a build requirement, not a diagram.** A host application ships
"whatever CloudMapped runtime components it requires" and executes transfers in
its own process, with no CloudMapped installation present. The verified survey
records that MeedyaConverter — the reference integration, and the only sibling
actually shipping working cloud transfer code, roughly 7,356 lines of it under
`Sources/ConverterEngine/Cloud/` — is **pure SwiftPM with no `.xcodeproj` at
all**. A runtime that can only be built through an Xcode project, or that pulls
in an app-extension target, is not merely inelegant for that consumer. It is
unbuildable by it. Mode A fails at the compiler, before any design argument is
reached.

**§10 lists the exclusions by name.** Its worked example says a host application
must *not* have to ship: CloudMapped Desktop UI, the Finder File Provider, the
CloudMapped menu bar, the full drive-mount UI, unrelated provider modules, or
the device-sync UI. Every item on that list is a Desktop concern. If any of them
sits on a dependency path the runtime traverses, the exclusion list is
unimplementable however carefully it is written down.

**§6 is a hard product rule with a user-visible failure.** A user installing
MeedyaConverter, MeedyaManager or any future MWBM application must never be told
to install CloudMapped separately before an advertised feature works. §9
reinforces it from the other side: the shared agent supplies efficiency,
persistence, shared state and background continuation — never the basic
functionality an application needs to launch — and a missing, stopped,
incompatible, damaged or too-old service must degrade the consumer to its
bundled runtime. Both promises are only as good as the smallest module a
consumer can actually link.

**§257 makes reuse non-negotiable.** Provider plumbing is not to be
independently reimplemented in every MWBM application; the path is host
application → CloudMapped SDK / Runtime contract → endpoint and transfer engine.
A runtime that drags the desktop product behind it is not reusable, so §257
would be honoured only by the copy-paste it exists to forbid.

### The failure mode is quiet, and it is a matter of weeks

Nothing about this erosion is dramatic. It is one `import SwiftUI` added to a
Runtime file to reach a `Color` for a status badge. It is a Core value type made
`ObservableObject` because a Desktop list needed it. It is a `TransferJob`
gaining a field that only the transfer dashboard reads. Each change is small,
locally reasonable, and invisible in review. None of them is ever reverted,
because by the time the cost is felt the dependency is load-bearing.

The estate offers exactly one precedent for holding a library boundary, and it
is instructive in both directions. MeedyaSuite-core states as written principle
4 that there is to be *no app-specific logic: no Tauri, no SwiftUI, no CLI
framework dependencies in core crates* — and it backs that with enforcing CI
covering formatting, `clippy -D warnings`, a **feature matrix**, `cargo-deny`
and a documentation-count guard. The principle is not what holds the line; the
matrix build is. Every other Apple-native codebase in the estate is a single
application with no library boundary to defend.

### The moment to decide is now

CloudMapped has zero product code. §233 places "Runtime/Core separation"
alongside CI/CD inside Foundation, and §232 requires the documentation baseline
before implementation. The boundary therefore costs almost nothing today and
compounds in cost every week thereafter. §239 schedules the *surface* — the
machine-readable CLI, the embedded Runtime API, runtime discovery, the service
protocol, protocol and capability negotiation, client identity, scoped
permissions, transfer receipts and the shared-agent fallback — at Stage 7. The
surface can wait. The boundary those items are built on cannot, because
retrofitting it means unpicking every dependency added in the interim.

## Decision

**The product/platform boundary is enforced by build structure, not by
convention.** Concretely:

**1. Two halves of the tree, with only one legal direction between them.**
Everything in `Sources/` — `CloudMappedCore`, `CloudMappedRuntime`,
`CloudMappedIntegrationSDK`, `Providers/`, `CloudMappedCLI` — is declared in
`Package.swift` and builds and tests with SwiftPM alone. Everything in `Apps/` —
`Desktop`, `FileProviderExtension`, `Agent`, `Service` — is an Xcode target
declared only in `project.yml` (D-005). Targets in `Apps/` depend on targets in
`Sources/`. **No target in `Sources/` may depend on anything in `Apps/`**, and
because `Package.swift` declares no `Apps/` target, no such dependency exists in
the current package graph.

An earlier draft of this ADR claimed the illegal direction was *unrepresentable*.
That was too strong, and it is corrected here because the overstatement is the
kind a future reader would inherit: a SwiftPM target's `path` can be pointed at
any directory in the repository, including one under `Apps/`, so the dependency
is perfectly expressible in the manifest. It is simply not expressed today. If
the stronger invariant is genuinely wanted — and *enforced by build structure*
is the whole point of this decision — it needs a manifest check: a CI step that
parses `Package.swift` and asserts every declared target `path` resolves under
`Sources/` or `Tests/`. That check does not exist yet and is work this decision
owes; until it lands, point 1 is enforced by the package graph as it stands
rather than by anything that would stop a determined edit.

**2. Desktop-only frameworks stop at the boundary.** No file under
`Sources/CloudMappedCore/` imports SwiftUI, AppKit, FileProvider or any
macOS-only framework — §206 requires Core to hold no platform assumption at all.
Files under `Sources/CloudMappedRuntime/` may import platform frameworks where
persistence, credentials, networking or process management require them, but
never SwiftUI, AppKit or FileProvider: those three are the signature of a
Desktop concern that has been placed in the wrong module. The rule is a grep,
and it runs in CI beside the §207 check that Core and Runtime name no
Meedya-family identifier.

**3. The runtime builds and passes its full test suite with no Desktop target
present, and that is a CI gate.** A required job on every pull request checks
out the repository clean, **does not run XcodeGen**, asserts that no
`.xcodeproj` is present, and then runs `swift build` followed by `swift test`
across the whole package. Green there is the operational definition of the
boundary holding. Because the generated project is gitignored under D-005, a
fresh clone is already in exactly the state the gate needs, so the gate is
cheap; what it is not is optional. It lands in Foundation with the rest of CI
(§233), not as later hardening.

**4. Three first-party consumers exist from the start, because a boundary with
one consumer is untested.** CloudMapped Desktop is the first. The headless CLI
(§115, §116) is the second: Mode C driving the runtime with no UI, human and
JSON output, stable exit codes, a non-interactive mode and an event stream. The
Agent and Service host processes (§106) are the third — the session agent owning
File Provider domain lifecycle, notifications and the menu bar, and the
background transfer service owning sync, transfers, schedules, retries,
first-party application jobs, verification and provider-to-provider work. From
Foundation the CLI is a real buildable target even while it does little more
than `cloudmapped status` and `cloudmapped providers` against `MockProvider`
(§231), because a second consumer that does not compile proves nothing.
MeedyaConverter becomes the fourth at Stage 8, where §240 requires it to be
verified as having no full CloudMapped Desktop dependency.

**5. The four version axes of §13 stay independent.** CloudMapped Product
Version, CloudMapped Runtime Version, Integration Protocol Version and Provider
Specification Version are four numbers that move for four different reasons —
§13's own example is Desktop 2.4.0 on Runtime 2.6.1 speaking Integration
Protocol v5 with Provider Specification v3. Shipping Desktop does not advance
the runtime version; advancing the runtime does not force a protocol bump; a
provider conforming to a newer specification does not oblige a product release.
A Desktop build records which runtime version it embeds, and the SDK declares
the protocol range it negotiates over (§14). Coupling any two of these would
re-create by release process precisely the dependency the build structure
removes.

**6. Duplicating a small utility across the boundary is preferred to leaking a
dependency.** Where both halves need the same trivial helper, it is written
twice. A shared `Common` or `Shared` module is exactly the bucket the boundary
dissolves into, and this project has an explicit reason to distrust it: §229's
own proposed layout puts one there. The licence to duplicate is bounded — small,
pure, no behaviour that two copies must be kept in agreement on. Anything that
fails that test belongs in Core.

### Where this departs from the brief's literal text

The brief is authoritative about intent, and this ADR serves that intent by
contradicting three of its drawings.

- **§229's layout is restructured.** Its flat tree makes `App/`,
  `FileProviderExtension/`, `Agent/`, `Service/`, `Runtime/`, `CLI/` and
  `IntegrationSDK/` siblings, and buckets the domain into a single `Shared/`
  directory. `Shared/` cannot express the Core/Runtime split that §5, §233 and
  §262 all require, and flat siblings do not say which targets a build system
  can see. The `Sources/` and `Apps/` grouping recorded in
  `docs/ARCHITECTURE.md` is adopted instead. §229 itself says *adjust
  intelligently*. This is separate from, and additional to, D-005's finding that
  the layout is unbuildable as pure SwiftPM once §44's File Provider extension
  is in scope.
- **§5's diagram is given direction.** It draws Core, Runtime and the
  Integration SDK as three siblings under the platform and hangs every consumer
  off all three at once, which does not say which layer depends on which. The
  corrected form in `docs/ARCHITECTURE.md` §2.1 points every arrow downward and
  is what this decision enforces.
- **§7's and §10's worked module list for MeedyaConverter is corrected.** Both
  include WebDAV among the capabilities that application already advertises. The
  verified survey found no WebDAV, no Bunkr and no rclone anywhere in that
  repository; S3 with a hand-written SigV4 signer and real multipart, plus SFTP
  over `scp`, are what actually ship. WebDAV therefore belongs on the provider
  roadmap rather than in the module set justified by existing promises. The same
  survey found that **verification does not exist** there — every upload result
  is constructed unverified and the cloud module contains no checksum code —
  which sharpens rather than weakens the case for this decision: verification is
  a runtime responsibility precisely because a consumer left to bolt it on
  demonstrably will not.

§10's exclusion list is treated as normative rather than illustrative. §4's
"one first-party client" is treated as a structural claim rather than a
rhetorical one.

## Consequences

**What this buys.**

- The reviewer's test in `docs/ARCHITECTURE.md` §1 becomes executable. "Could
  the platform ship without Desktop?" stops being a judgement call and becomes a
  job that is green or red.
- §6 and §257 become build facts. A change that would force a consumer to depend
  on CloudMapped Desktop fails CI in the commit that introduces it, rather than
  surfacing years later as an installer instruction nobody intended to write.
- §10's modularity is reachable. Module boundaries that already exist can be
  composed selectively; boundaries that have to be introduced later against
  working code usually are not.
- The CLI doubles as the runtime's integration harness. It exercises the same
  API a host application would, in a process with no UI, which is a materially
  better test of the boundary than any assertion about it.

**What it costs, and these are real.**

- **More modules and more build configuration than a monolith.** Two build
  systems are already in play — SwiftPM for the library half and XcodeGen for
  the application half (D-005) — and this decision commits the project to
  keeping both working permanently. A `project.yml` edit can break the SwiftPM
  path with no local symptom at all; only CI will notice.
- **The runtime needs its own tests, its own documentation and its own
  versioning discipline.** Three artefacts a monolith would not produce,
  maintained by whoever is under pressure to ship Desktop. §13's four
  independent version numbers are four things to keep straight, and there is no
  house practice to lean on: MeedyaSuite-core, the only versioned library in the
  estate, has **no release process at all** — no publishing, no release
  workflow, no semver tags, only `archive/*` branch snapshots — and both of its
  consumers pin it by git revision.
- **Small utilities get duplicated, and it will look like sloppiness.** A
  reviewer who does not know why will try to extract the duplicate into a shared
  module, which is the exact leak path this decision closes. The rule has to be
  re-explained every time, and it will occasionally be applied badly.
- **Desktop is harder to write than it would otherwise be.** A view that wants a
  Runtime type to be observable cannot have it; Desktop writes its own view
  models over runtime data instead. That is friction on every screen, paid
  continuously, in exchange for a property that is invisible when it is working.
- **The CLI and the Agent/Service are real work pulled forward.** §239 would
  have allowed them at Stage 7. The survey found nothing headless to reuse in
  the repositories it covered: MeedyaDL, the mature orchestration codebase, is
  at the surveyed revision a Tauri GUI with no CLI entry point, no daemon, no
  Dockerfile and no headless mode. That is a statement about the surveyed
  repositories at those revisions, not a claim that nobody in the organisation
  has ever built a headless tool. On the evidence available, Mode C is
  greenfield, and part of its cost is now being paid during Foundation purely to
  keep the boundary honest.
- **Cross-module boundaries cost compile time**, and occasionally cost runtime
  performance where a value must be copied across a module edge rather than
  shared.
- **The gate must actually exist, or none of the above holds.** A boundary
  enforced by intention erodes within weeks, and the erosion is not recoverable
  cheaply. Note the honest limitation: under D-002 only `main` and
  `release-candidate` carry branch protection, so during Foundation this job can
  run on pull requests into `alpha` but cannot be made a blocking required check
  there. Until the promotion cadence settles and protection extends, the gate is
  a signal that a human must read rather than a wall.
- **The gate proves less than it appears to.** It proves the runtime *compiles
  and tests* without Desktop. It does not prove the runtime is *usable* without
  Desktop — a runtime can pass its own tests and still have an API that only
  makes sense to the application it grew up beside. Only a second and third
  consumer catch that, which is why point 4 exists and why treating the CI job
  as sufficient would be a mistake.

## Open questions

- **OG-8 — the Runtime and Integration SDK licence** is deferred from D-001 as a
  commercial decision (§258), and this ADR does not touch it. It decides how
  *hard* this boundary has to be: an internal module edge between first-party
  targets can be revised in a single commit, whereas a separately distributed,
  externally supported artefact needs API-stability checking in CI on top of the
  build gate, and a deprecation policy. The build split stands either way; what
  is unresolved is the contract obligations layered on top of it.
- **The SDK's integration surface for non-Swift consumers is unsettled.** §17
  offers a Swift package, a C ABI, a stable service protocol and a CLI JSON
  protocol without choosing, and §206 warns against locking the architecture to
  one language ABI. A Swift-package-only surface is fully verified by `swift
  build`; a C ABI or a wire protocol needs its own conformance gate. This is
  partly downstream of OG-8 and is recorded as open question 9 in
  `docs/ARCHITECTURE.md`. Not settled here.
- **OG-4 — Background Transfer Service installation** (per-user launchd agent or
  system LaunchDaemon) is not decided by this ADR and is not affected by it. One
  correction is worth carrying, because the wrong version is widely believed: a
  LaunchDaemon does **not** inherently require a PKG. On the macOS 15 floor,
  `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled inside the
  app, with user approval and no installer package. A PKG — and the
  organisation-wide Developer ID **Installer** certificate that does not exist to
  sign one — is needed only for deployment models that genuinely require it, such
  as managed/MDM rollout or provisioning before the app is first launched. OG-4
  is therefore a choice of deployment model, not a question of whether a daemon
  is possible. The Service is a consumer in `Apps/` whichever answer is chosen;
  only its installation mechanism changes.
- **OG-6 — the App Group identifier shared with MeedyaConverter** blocks
  cross-process state between the Agent, the Service and the File Provider
  extension. It is worth recording that this gate falls entirely on the `Apps/`
  side: nothing under `Sources/` needs an App Group to build or to be tested,
  which is a small piece of evidence that the boundary is drawn in the right
  place.
- **How many runtime versions must a Desktop release support simultaneously?**
  §13 separates the axes and §14 requires the protocol to be negotiated over an
  overlapping range, but the equivalent support window for the embedded runtime
  itself is not specified anywhere in the brief and is not invented here.
