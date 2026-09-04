# CloudMapped Platform Portability

This document governs how CloudMapped stays portable to Windows, Linux and — eventually — mobile, without paying for that portability in the initial macOS implementation. It sets out §206's governing rule and what follows from it, names the seams where a platform binds and what each seam's contract is, records the roadmap targets for Windows and Linux and the future-only position on mobile, and states the design rules that keep each platform feeling native without forcing a shared user interface. No CloudMapped code exists yet on any platform. Everything below is normative specification written in the future voice. It is subordinate to [`ARCHITECTURE.md`](ARCHITECTURE.md) and uses that document's component names and type vocabulary without redefining them.

---

## 1. The governing rule (§206)

§206 says three things, and they must be read together:

1. **Do not force Rust, C++ or Electron into the initial CloudMapped implementation merely for future portability.**
2. **Maintain platform-independent specifications.**
3. **Use the most appropriate implementation language per platform if necessary.**

The first is a prohibition on a specific, common and expensive mistake: choosing a portable implementation language for a product that currently ships on one platform, and paying the cost — worse platform integration, an FFI boundary through every call, a second toolchain, a smaller pool of platform expertise — for years before the second platform arrives, if it ever does. §3 independently forbids the Electron or WebView shell, and §43 commits the first product to native Swift and SwiftUI.

The second is what makes the first affordable. **Portability lives in these documents, not in a forced shared-language core.** The macOS implementation is not the specification; it is one conformant implementation of a specification that exists independently of it. A second platform is then a re-implementation against a written contract, not a reverse-engineering of Swift.

The third settles that the answer may legitimately be different per platform, and that the decision is deferred to implementation time rather than pre-committed here.

**The consequence, stated as a rule:** every artefact CloudMapped produces is either *specification* (portable, written down, versioned, conformance-testable) or *implementation* (per platform, idiomatic, native, replaceable). Anything that is neither — a de facto contract that exists only as the behaviour of the Swift code — is a portability defect and should be treated as one in review.

---

## 2. What is portable and what is not

| Portable — belongs in specification, and must be re-implementable from the documents alone | Per platform — implemented natively, idiomatically, and differently |
| --- | --- |
| The endpoint model and `Endpoint` types (§30, D-004). | Filesystem integration: File Provider, Cloud Filter, FUSE. |
| The provider protocol, `ProviderManifest` schema and provider-specification version (§32, §153). | The user interface, in the platform's own framework and design language (§51, §52). |
| Capability names, and the four-layer intersection producing `EffectiveCapability` (§35, §36). | The credential store behind `CredentialReference` (§24, §117). |
| Limits, `ProviderPolicy` and the limit-precedence model (§37–§39). | The background service host and its installation (§108, §109, §110). |
| The transfer pipeline, `TransferIntent`, `RoutePlan` and route preferences (§29, §85, §86). | The local IPC transport behind the authentication requirement (§114). |
| The durable transfer journal state machine (§65) and idempotency and reconciliation rules (§66). | Packaging, signing, notarisation or equivalent, and the update mechanism (§119–§129). |
| Verification strategies and the automatic repair sequence (§70, §71). | Notification, menu bar or tray, and status presentation (§130). |
| Content comparison and file identity (§72, §73). | Concurrency and process primitives. |
| Filesystem-semantics policy — Unicode, case, reserved names, path limits, symlinks (§74, §75). | Executor availability, which is a `PlatformCapability` and differs by platform *and* distribution channel (D-007). |
| Sync types, selective sync, conflicts, destructive-change protection and safe delete (§76–§80). | |
| Portable job definitions: serialisable, versioned, exportable (§177). | |
| The integration protocol and its negotiated version (§13, §14). | |
| The error and explainability taxonomy (§83). | |
| The provider conformance suite (§151). | |

Two tests keep this honest, and both belong in review:

- **The Apple-type test.** If a Core concept cannot be stated without naming an Apple type, it has been specified wrongly. `ContentVersion` and `MetadataVersion` are the worked example: they exist because change detection needs them (§72, §73), and they happen to map onto a File Provider item version. The mapping is an implementation detail of the macOS Runtime. The concepts are not.
- **The second-implementation test.** Could a competent engineer who has never seen the Swift code build a conformant provider, or a conformant client, from `docs/` alone? Where the answer is no, the gap is in the documents.

---

## 3. Portability is expressed at runtime as honest capability, not as uniformity

The mechanism that lets platforms differ without lying to users already exists in the architecture: `PlatformCapability`, one of the four layers whose intersection produces `EffectiveCapability` (ARCHITECTURE section 5).

```text
      ProviderCapability      what this provider can do
    ∩ PlatformCapability      what this build, on this OS, in this process can do
    ∩ UserEntitlement         what this licence grants
    ∩ RemotePolicy            what MWBM operationally permits
    ─────────────────────
    = EffectiveCapability
```

Rules that follow for portability specifically:

- **A platform declares less capability; it never fakes more.** Where a platform has no equivalent of a feature, the capability is absent and the interface built from it does not offer the feature — with a reason (§83).
- **`RuntimeCapability` is how a consuming application discovers this** (§15). A host application shapes its own interface from queried capability, so a MeedyaConverter build on a platform with fewer capabilities degrades correctly without shipping platform conditionals of its own.
- **The integration protocol version is negotiated from an overlapping supported range** (§14), so platforms may reach parity at different times without forcing simultaneous releases.
- **Portable job definitions are the portability contract for user data** (§177). A job exported on one platform must be meaningful on another, which means the job format may not embed platform-specific paths, identifiers or executor names.

This is the substantive answer to "how does portability work if there is no shared core": it works because the capability model was designed to describe differences rather than to hide them.

---

## 4. The three filesystem-integration models are genuinely different

This is the most important asymmetry in the document, and the one most likely to produce a bad abstraction if it is glossed over.

| Platform | Who owns the local files | What the OS asks CloudMapped for | Failure mode if it is got wrong |
| --- | --- | --- | --- |
| **macOS** — replicated File Provider | **The system.** macOS materialises, evicts and coordinates the replica. | Metadata, deltas since a sync anchor, and bytes on demand. | The domain appears stale or items vanish; the system's replica diverges from the remote. |
| **Windows 11** — Cloud Files / Cloud Filter API | **CloudMapped.** Placeholder files live on a real NTFS volume and CloudMapped creates, updates and dehydrates them. | Hydration and placeholder-population callbacks through a filter driver. | Real files on a real volume are left in a wrong or orphaned state, which the user can see and delete. |
| **Linux** — FUSE, where appropriate | **CloudMapped is the filesystem.** Every operation is a call into CloudMapped's own implementation. | The full filesystem operation set. | Any bug is a filesystem bug, with the blast radius that implies. |

Three different ownership models mean three different consistency problems and three different sets of things that can go wrong. **The platform-independent specification must therefore be written in terms of CloudMapped's obligations to a consistent remote view — enumerate, compare, materialise, mutate, verify, reconcile — and never in terms of any one platform's mechanism.** Section 6's mapping table is a translation aid for implementers; it is not an abstraction layer, and it must not become one until at least two implementations exist to abstract over.

**No such integration was found in any surveyed repository, on any platform.** The evidence is a read-only survey of specific repositories at specific revisions: it found no macFUSE, no kernel extension and no FUSE mount, and no Cloud Filter work. What exists beyond those repositories, or has existed historically, is unknown — but there is nothing to reuse. The cross-platform user-interface precedent the survey did find — one sibling product carries SwiftUI, WinUI 3 and GTK 4 interfaces over a shared Rust core, and another repository maintains PowerShell twins of its POSIX shell packaging scripts — is real, but it is precedent for cross-platform *user interface and packaging*, not for filesystem integration.

---

## 5. Windows 11 roadmap (§48)

**Status: roadmap. Not in scope for the initial release, and not being architected as present-day capability.**

| Item | Position |
| --- | --- |
| Targets | Windows 11, x64 and ARM64 (§48). |
| Filesystem integration | The current Cloud Files / Cloud Filter API: sync roots, hydration and placeholders (§48). |
| Explorer integration | Registration of the sync root so Explorer presents CloudMapped as a storage provider, with sync status and custom states surfaced through the platform's own provider-status mechanism rather than by drawing icons over Explorer. |
| Background execution | Windows Service architecture (§109), fulfilling the same role as the Background Transfer Service (§106, §107). |
| IPC | Local and authenticated (§114). The transport is Windows-native; the authentication requirement is not negotiable and the ability to open a channel is never identity (§21). |
| Design language | Current native Windows and Fluent guidance at implementation time (§52). |
| Implementation language | **Undecided, deliberately.** §206 defers this to implementation time and forbids pre-committing the macOS implementation to a portable language on its behalf. |

Concept mapping — a translation aid for implementers, not an abstraction:

| CloudMapped concept | macOS | Windows 11 | Note |
| --- | --- | --- | --- |
| Surfaced root | `NSFileProviderDomain` | A registered sync root | Windows registration also declares the provider's identity and display properties to the shell. |
| Placeholder | A system-owned replica item with metadata only | A placeholder file on NTFS carrying a reparse point | On Windows the file object is real and user-visible from the moment it is created. |
| Directory listing | Enumerator paging | A placeholder-population callback answered with a batch of placeholders | Both must page; neither may require fetching bytes. |
| Materialisation | Content fetch | A data-fetch callback answered by transferring the range the system asked for | Windows requests *ranges*; the macOS surface requests a whole version. This difference is real and affects the transfer model's chunking. |
| Change push | Signal the container and the working set | CloudMapped updates or creates placeholders directly | Windows has no working-set analogue; the provider walks and updates. |
| Pin / Keep Downloaded | A content policy on the item | A pin state set on the file | Both are durable CloudMapped state reflected onto the platform. |
| Eviction | Request eviction of an item | Dehydrate the placeholder | Both must refuse when unsynchronised local edits exist. |
| Background host | launchd agent or daemon, subject to OG-4 | Windows Service | §107's "runs with nobody logged in" requirement is answered natively on Windows. |
| Credential store | Keychain | The Windows credential store | Behind `CredentialReference` either way; secret material never moves (§24). |

Two constraints that do **not** transfer from macOS and must be re-derived rather than assumed:

- **D-007's subprocess boundary is an Apple-specific resolution.** It exists because of App Sandbox inheritance semantics — a child signed `com.apple.security.inherit` receives the parent's *static* entitlements, while dynamic access acquired at runtime, such as a security-scoped bookmark or a user-selected file grant, must be handed over explicitly and therefore designed — together with the app-extension lifecycle and Apple's distribution-channel policy. Library validation is not part of that reasoning: it governs the libraries and frameworks loaded *into* a process, not whether a process may launch a separately signed executable, which runs as its own process under its own signature. Windows has different packaging and integrity mechanisms, so the executor availability matrix must be derived from Windows' own constraints — and whatever it turns out to be, it is expressed as `PlatformCapability` and remains invisible to consumers (§27).
- **The range-oriented hydration model interacts with §69's distinction between multipart, resume and delta.** A platform that asks for ranges wants a provider that can serve ranges. Which providers can is a `ProviderCapability` question the manifest must already answer.

---

## 6. Linux roadmap (§49)

**Status: roadmap. Not in scope for the initial release.**

| Item | Position |
| --- | --- |
| Distributions | Plan initially around Ubuntu, Debian and Fedora (§49). |
| Architectures | x86_64 and ARM64 (§49). |
| Filesystem integration | Appropriate Linux-native integration, **likely FUSE where appropriate** (§49). |
| Background execution | System-level `systemd` or the appropriate current mechanism (§110). One sibling product already ships a `systemd` unit alongside its macOS launchd property list, which is the closest precedent found in any surveyed repository. |
| Desktop integration | Respect GNOME, KDE and system conventions (§52). There is no single cross-desktop API for sync-status emblems or file-manager actions; each environment has its own. |
| Headless operation | **Called out in §49 as important**, and it is the most consequential difference from the other platforms. See below. |
| Implementation language | **Undecided, deliberately** (§206). |

### 6.1 FUSE on Linux does not contradict §45

§45 forbids macFUSE, kernel extensions and FUSE mounts **as the primary Finder integration on macOS**, unless File Provider demonstrably cannot satisfy a documented requirement. It is a macOS rule with a macOS reason: Apple supplies a supported, notarisable, non-kernel alternative. Linux does not, and FUSE is the ordinary, supported, unprivileged answer there. Naming FUSE as the likely Linux mechanism is therefore consistent with §45, not an exception to it, and [`FILE_PROVIDER.md`](FILE_PROVIDER.md) records the same reading.

An alternative worth evaluating rather than pre-empting is a desktop virtual-filesystem backend, which integrates well with GTK and Qt file dialogues but is invisible to applications that use plain POSIX calls. Whether CloudMapped ships a FUSE mount, a desktop virtual-filesystem backend, or both, is undecided.

### 6.2 Headless is a first-class Linux shape, not a degraded one

§49 calls headless server operation important; §107 requires transfer and synchronisation to run with no user interactively logged in; §115–§118 define the CLI and the future server or NAS deployment. Taken together, the Linux target has **two separable products**:

```text
   Linux desktop                          Linux server / NAS
   ─────────────                          ──────────────────
   FUSE mount (or VFS backend)            no mount at all
   + desktop integration                  + CLI (§115–§117)
   + systemd user service                 + systemd system service
   + Runtime                              + Runtime
                                          + optional secure management surface (§118)
```

Rules:

- **The mount is optional.** A server build must be fully functional — endpoints, transfers, synchronisation, verification, scheduling, jobs — with no filesystem integration compiled in at all. If the Runtime cannot be built without a mount, the layering has failed.
- **The CLI is the primary interface there**, in both human-readable and JSON machine modes, with stable exit codes, a non-interactive mode and an event stream (§116). §117's secret-safety rule binds absolutely: a password as a command-line argument is never the preferred credential mechanism, because arguments leak.
- **Mode C in ARCHITECTURE section 3.1 is this shape.** Linux headless is not a new consumption mode; it is the existing one, on a different operating system.

---

## 7. Mobile — future only (§50)

**§50 states plainly that mobile is not an initial release requirement. This document records it as future-only and nothing in the current architecture may assume it exists.**

| Platform | Named mechanism (§50) | What is genuinely transferable | What is not |
| --- | --- | --- | --- |
| **iOS / iPadOS** | Native Files integration via File Provider. | The most transferable target of all three roadmap platforms: the same replicated File Provider family, the same item, version, enumeration and sync-anchor concepts, and the same Swift Core and Runtime. | Everything around it. There is no Finder, so §132's Finder actions have no home as written. Extension memory and time limits are tighter. There is no subprocess story at all, so any executor that is not native Swift is simply absent. Background execution is governed by the system rather than by a long-lived service, which invalidates Mode B's shared-service assumption in its current form. |
| **Android** | Storage Access Framework and `DocumentsProvider` (§50). | The endpoint model, the provider protocol, verification, the journal and the job format — the whole specification half of section 2. | The core promise. The Storage Access Framework has **no placeholder or hydration model**: a document provider answers directory queries and opens document streams, but the system does not maintain a materialised replica that applications see as ordinary files. "Cloud storage as a native drive" therefore degrades on Android, and *how* it degrades is a product decision nobody has made. Long-running work must run under the platform's own background-work constraints. |

Because mobile is future-only, the obligation on today's work is narrow and specific: **do not preclude it, and do not pretend it exists** (ARCHITECTURE section 9). Concretely, that means keeping executor availability expressed as `PlatformCapability` rather than assumed, keeping the job format free of desktop assumptions (§177), and not writing any Core concept that requires a long-lived background process to be meaningful.

---

## 8. Native feel without a shared user interface (§51, §52)

§51: CloudMapped must feel native on each operating system, and **pixel-identical user interfaces must not be forced across platforms**. §52 names the current design guidance per platform and adds one instruction that is easy to violate: **do not hard-code today's design language forever.**

| Platform | Guidance to follow (§52) | Framework |
| --- | --- | --- |
| Apple | Current Human Interface Guidelines and the current Apple visual design language. At the time the brief was written that includes Liquid Glass. | Native SwiftUI with AppKit interoperability where required (§43). |
| Windows | Current native Windows and Fluent guidance at implementation time (§48, §52). | The current native Windows user-interface framework. |
| Linux | Respect GNOME, KDE and system conventions (§52). | Per desktop environment. |

### 8.1 The rule against hard-coding a design language

§52's instruction is a maintenance rule, and D-006 is CloudMapped's mechanism for honouring it on Apple platforms: **a macOS 15 deployment floor, with newer design language adopted behind `#available(macOS 26, *)` gates.** Adopting a new visual language then becomes a gated addition rather than a rewrite, and dropping an old floor becomes a deletion of gates rather than an archaeology exercise.

No consensus was found to inherit here — the three sibling applications the survey covered take three different positions, from a hard macOS 26 floor with unconditional API use, through macOS 15 with availability gating, to macOS 14 with a bespoke styling system. D-006 chose deliberately among them.

The generalisation for every platform: **visual and interaction decisions go through a platform style layer, and product code never names a specific design language.** A view that hardcodes today's material, blur or corner treatment will have to be found and rewritten when the platform moves; a view that asks the style layer will not.

### 8.2 What "native feel" forbids

| Anti-goal | Why |
| --- | --- |
| A shared cross-platform widget toolkit for the desktop products | It is the Electron or WebView shape §3 forbids, arrived at by a different route, and it guarantees that no platform feels native. |
| A lowest-common-denominator feature set, so that every platform can show the same interface | Contradicts §3's capability model, which exists to let platforms differ honestly. |
| Pixel-identical layouts | Explicitly forbidden by §51. |
| Identical terminology where the platform's own terminology differs | Users read the platform's vocabulary, not CloudMapped's. |
| A forced portable core adopted before a second platform exists | Explicitly forbidden by §206, and the whole reason this document exists. |

What native feel does **not** excuse: the four capability layers, the verification and safe-commit rules, the journal state machine, the error taxonomy and the data-safety non-negotiables (§254–§257) are identical everywhere. Only the presentation differs.

---

## 9. The discipline that makes the second platform cheap

Portability that lives in documents only works if the documents are maintained as a first-class artefact. Four practices follow, and they cost something on every change:

1. **Specification changes land in the same change as the code** (definition of done, item 6). A behaviour that changes in Swift without changing the specification has made the Swift the specification.
2. **The provider conformance suite (§151) is written against the specification, not against the macOS implementation.** It is the executable half of this document, and it is what a second platform runs to prove itself.
3. **Core is checked mechanically for platform leakage.** ARCHITECTURE already requires CI to prove that Core and Runtime contain no Meedya-family identifiers; the same discipline applies to macOS-only assumptions in Core, which §3 forbids and which are otherwise invisible until someone tries to port.
4. **The second platform is where an abstraction is designed, not the first.** Writing a three-way filesystem abstraction now, with one implementation and two guesses, would produce an abstraction shaped by the guesses. The specification is written first so that the second platform is a re-implementation rather than a redesign; the abstraction, if one is ever warranted, is extracted when there is something real to extract it from.

---

## Open questions

| # | Question | Gate | What it blocks |
| --- | --- | --- | --- |
| 1 | **What implementation language does each non-Apple platform use?** §206 defers this to implementation time and forbids pre-committing now. Windows candidates include a native Windows managed stack, C++ against the Cloud Filter API directly, or Rust; Linux candidates include Rust, C, C++ or Go. Not settled, and deliberately not settled here. | — | Sections 5 and 6. Nothing in the macOS work. |
| 2 | **Is a shared non-UI core in a portable language ever adopted, and on what trigger?** §206 forbids forcing one into the initial implementation; it does not forbid one later. The criteria — how many platforms, how much duplicated logic, what the FFI cost would be — have not been written down, so the decision would currently be taken on instinct. | — | Nothing today; it becomes urgent the moment a second platform is funded. |
| 3 | **Which integration surface does the SDK expose to non-Swift consumers** — a Swift package, a C ABI, a stable service protocol, or a CLI JSON protocol (§17)? §206 warns against locking the architecture to one language ABI, and §17 lists four options without choosing. Carried forward from ARCHITECTURE's open questions because it is a portability decision as much as an SDK one. | Partly downstream of **OG-8** | Whether a non-Swift platform consumes a shared artefact or re-implements against the specification. |
| 4 | **Under what licence are the Runtime and Integration SDK distributed?** Deferred from D-001 as a commercial decision. | **OG-8** | How hard the specification boundary must be, and therefore how much of section 2's portable column must be publishable rather than internal. |
| 5 | **Do the portable specifications get machine-checkable schemas** — for `ProviderManifest`, for the §177 job format, for the capability catalogue — so that a second implementation can be conformance-tested rather than reviewed by eye? Proposed by section 9 as the mechanism; not commissioned. | — | The credibility of the whole "portability lives in the documents" position. |
| 6 | **Windows packaging and distribution shape:** a modern package format with its own integrity model, or a traditional installer? It determines sync-root registration, the service installation story, and the Windows executor availability matrix. No Windows application precedent was found in any surveyed repository. | — | Section 5. |
| 7 | **Linux filesystem mechanism:** FUSE, a desktop virtual-filesystem backend, or both — and does the desktop build differ from the server build by more than a compile flag? | — | Section 6.1. |
| 8 | **Linux packaging:** distribution packages, a sandboxed application format, a portable single-file bundle, or a container for the server shape? Each has different consequences for the credential store and for filesystem access. | — | Section 6. |
| 9 | **How does the "cloud storage as a native drive" promise degrade on Android**, given that the Storage Access Framework has no placeholder or hydration model? Options range from a document-provider-only experience with explicit downloads, through a sync-a-chosen-subset model, to not shipping Android at all. Undecided, and not urgent — §50 puts it beyond the initial release. | — | Section 7. Nothing today. |
| 10 | **Is mobile ever in scope, or is §50 a permanent aspiration?** The brief says future; nobody has committed to a version. | — | Nothing today, but it changes how hard rule 4 in section 9 must be enforced. |
| 11 | **How is "current design guidance" (§52) actually tracked per platform,** so that the instruction not to hard-code today's design language is honoured in practice rather than only in principle? D-006 supplies the Apple mechanism; there is no equivalent process for Windows or Linux, and no owner. | — | Section 8.1. |
