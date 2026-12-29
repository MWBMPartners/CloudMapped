# CloudMapped macOS File Provider

This document governs how CloudMapped presents remote storage inside Finder on macOS: the replicated File Provider architecture it must use, the domain and item model, the enumeration and change-signalling contract, materialisation and eviction, mutation and atomic-save handling, the acceptance testing that decides whether the integration is fit to ship, the Finder actions exposed at the item level, and the sandbox and subprocess rules the extension operates under. No CloudMapped code exists yet. Everything below is normative specification written in the future voice, and nothing in it describes something that has been built. It is subordinate to [`ARCHITECTURE.md`](ARCHITECTURE.md) and uses that document's component names and type vocabulary without redefining them.

---

## 1. Risk statement — read this before planning any of it

**The macOS File Provider integration is the single highest-risk item in the entire brief, and it is the only one for which no reusable scaffolding was found in any surveyed MWBM repository.**

This is not a cautious framing. It is the finding of a read-only survey of specific sibling repositories at specific revisions — what exists outside those repositories, and what the organisation may have built and discarded before them, is unknown — and it should shape scheduling, staffing and the order in which Foundation work is sequenced.

| Question | Surveyed answer |
| --- | --- |
| Was a shipped `NSFileProviderReplicatedExtension` found in any surveyed repository? | No. |
| Does any surveyed repository contain File Provider code? | No. A search across the surveyed repositories for `NSFileProvider`, `FileProviderExtension` and `com.apple.fileprovider` returns CloudMapped's own brief and two prose mentions in another repository's documentation. Nothing else. |
| Is there an existing app-extension target to copy? | No. The only Finder-integration file found in the surveyed repositories is a self-declared stub whose build target does not exist in its own project file. |
| Is there prior art for the surrounding Apple work? | Yes, and it is strong. CloudMapped would be the fifth Swift/SwiftUI macOS codebase in the estate — after MeedyaConverter, iHymns/appApple, MAChiver and MeedyaManager/macos — and there is a proven Developer ID → hardened runtime → `notarytool` → `stapler` → DMG pipeline to lift. |
| Has any surveyed repository shipped to the App Store? | No. Every release found in the surveyed repositories is a pre-release Direct-distribution tag; whether anything outside them ever reached the App Store is unknown. |

The consequence is asymmetric risk. §43, §128 and §129 — native Swift, Apple Silicon, Universal 2, signing, notarisation, direct distribution — carry near-zero delivery risk because the surveyed repositories have done all of it before, with artefacts to copy. **Essentially all remaining macOS risk is concentrated in §44.** Two structural decisions already trace back to it:

- **D-005 (XcodeGen).** Swift Package Manager cannot build app-extension targets. The moment a File Provider extension is in scope, the pure-SwiftPM layout used elsewhere in the estate becomes unavailable. This is forced, not preferred.
- **D-007 (sandbox and the subprocess boundary).** The extension must be sandboxed, which pushes every subprocess-based executor out of it and onto the seam §106 already draws. Section 13 below sets out the accurate version of that constraint.

Two further consequences follow for how this work is planned:

1. **Nothing may be estimated from analogy.** No comparable task was found in any surveyed repository to estimate against, and the surveyed repositories are the only history available to estimate from. Section 16 defines a proving sequence whose purpose is to convert unknowns into measurements before any product surface depends on them.
2. **This is a `models=max` area.** `.dev-team/config.yml` already names File Provider work as one of the areas that must be run at maximum model capability rather than the balanced default, and §248 is the reason.

---

## 2. Where the extension sits

The File Provider extension is a distinct process, hosted by macOS on the system's terms, alongside the two process layers §106 defines. It is not the Agent and it is not the Service.

```text
   ┌──────────────────────┐   ┌──────────────────────────┐   ┌───────────────────────────┐
   │  CloudMapped Desktop │   │  User Session Agent      │   │  Background Transfer      │
   │  (UI)                │   │  domain lifecycle,       │   │  Service                  │
   │                      │   │  notifications, menu bar │   │  jobs, sync, verification │
   └──────────┬───────────┘   └───────────┬──────────────┘   └─────────────┬─────────────┘
              │                           │                                │
              │                     authenticated local IPC (§114)          │
              │                           │                                │
              └───────────────┬───────────┴────────────────┬───────────────┘
                              │                            │
                    ┌─────────┴────────────────────────────┴─────────┐
                    │  CloudMapped Runtime  →  CloudMapped Core      │
                    └───────────────────────┬───────────────────────-┘
                                            │  reduced composition
                                            │  (native executors only, D-007)
                    ┌───────────────────────┴───────────────────────┐
                    │  File Provider extension                      │
                    │  com.apple.fileprovider-nonui                 │
                    │  sandboxed · system-managed lifecycle         │
                    └───────────────────────┬───────────────────────┘
                                            │  system calls in
                    ┌───────────────────────┴───────────────────────┐
                    │  macOS File Provider subsystem  ·  Finder     │
                    └───────────────────────────────────────────────┘
```

Three properties of this arrangement are binding:

- **The system owns the local replica.** In the replicated architecture, macOS materialises, evicts and coordinates the on-disk representation. CloudMapped's extension answers questions and performs remote mutations; it does not manage a directory of its own on the user's behalf. Any design that reasons about the replica as if CloudMapped owned it is wrong for this platform.
- **The extension links a reduced Runtime composition.** It may execute native Swift transfers in-process. It must never spawn a subprocess (section 13), and it must not assume it can run for long.
- **Long or heavy work should be delegated to the Background Transfer Service where one is present, and must degrade to in-process native execution where one is not.** This is the same resolution rule §8 and §9 apply to every other consumer — the shared service is an optimisation, never a dependency. The extension's lifecycle is short and system-managed, which makes delegation the preferred path rather than merely a tidy one.

---

## 3. Domains

A `NSFileProviderDomain` is the unit macOS registers, presents in the Finder sidebar, and tears down. `NSFileProviderManager` adds, removes, enumerates and signals domains, and the User Session Agent owns that lifecycle (§106, §108). File Provider remains user-session scoped where the operating system requires it (§108), which means the Finder presence and the §107 requirement that transfers continue with nobody logged in are answered by different components: the Service continues jobs; the domain simply is not present until a session exists.

Obligations:

| Obligation | Requirement |
| --- | --- |
| Registration | Domains are added through `NSFileProviderManager` by the Agent after the user has connected an `AccountConnection` and chosen to surface it in Finder. A domain is never registered speculatively at first launch. |
| Identity | A domain identifier must be stable for the life of the connection and must not encode a credential, a path, or anything that changes when the user renames things. It maps to CloudMapped's own persistent identifier for the surfaced `Endpoint`. |
| Removal | Removing a domain destroys the local replica. It must therefore be a deliberate, confirmed user action with an honest description of what is deleted locally and what is not deleted remotely, and it must interact correctly with §79 destructive-change protection and §80 safe delete. |
| Degradation | Where a provider is unhealthy or disabled by `RemotePolicy` (§149, ARCHITECTURE section 5), the domain must be placed into a disconnected state with a user-visible reason rather than left to fail every operation with an opaque error. Silent failure is not acceptable (§83). |
| Multiplicity | §42 requires multiple accounts from day one. How that maps onto domains is **not settled** — see Open questions. |

---

## 4. The API surface CloudMapped must implement (§44)

§44 names the current replicated architecture and lists the appropriate APIs. The table maps each named item to the obligation it creates. The Apple symbols are named exactly; the *behaviour* column is CloudMapped's contract, not Apple's documentation.

| §44 item | Apple symbol | CloudMapped obligation |
| --- | --- | --- |
| Replicated extension | `NSFileProviderReplicatedExtension` | The single entry point, hosted at the `com.apple.fileprovider-nonui` extension point. Constructed per domain. Must be safe to construct and invalidate repeatedly and at arbitrary times, and must hold no state that cannot be rebuilt from persistent storage. |
| Enumerators | `NSFileProviderEnumerator` | One enumerator per enumerated container, plus one for the working set. Must tolerate being created, paged and invalidated concurrently. |
| Enumeration protocol | `NSFileProviderEnumerating` | Implemented by the extension to vend enumerators for a given item identifier. |
| Management | `NSFileProviderManager` | Used by the Agent for domain lifecycle, by the extension for change signalling, temporary directory access, eviction, re-import and disconnection. |
| Domains | `NSFileProviderDomain` | Section 3. |
| Item lookup | `item(for:request:completionHandler:)` | Answer for any identifier the system has ever been told about, including items that have since been deleted remotely — the honest answer for those is a "no such item" error, not a fabricated placeholder. |
| Root enumeration | the root container identifier | The top of the surfaced hierarchy for the domain. Must be enumerable before any content has been fetched. |
| Working set | the working-set container identifier | The set macOS tracks for Spotlight, Recents and materialised items. It is enumerated for *changes*, and it is the container CloudMapped signals when remote state moves. Getting this wrong is the most common cause of a provider that "works until the user leaves the folder". |
| Change enumeration | `enumerateChanges(for:from:)` | Deltas since a sync anchor, terminated with the new anchor and a more-coming flag. |
| Sync anchors | `NSFileProviderSyncAnchor`, `currentSyncAnchor(completionHandler:)` | An opaque, provider-defined token. Must be durable across extension restarts and reboots, must be comparable to CloudMapped's own change cursor for that `Endpoint`, and must fail cleanly with an anchor-expired error when it cannot be honoured, so the system falls back to a full enumeration rather than silently missing changes. |
| Placeholders | item metadata without content | Every enumerated item is metadata-only until materialised. Enumeration must never require fetching bytes. |
| Content fetch | `fetchContents(for:version:request:completionHandler:)` | Materialise one item's bytes at a specified version into a temporary file the system then adopts. Must report progress, must be cancellable, and must fail honestly rather than returning a truncated file. |
| Create | `createItem(basedOn:fields:contents:options:request:completionHandler:)` | Create a remote item from a local one. Must handle name collisions explicitly rather than overwriting. |
| Modify | `modifyItem(_:baseVersion:changedFields:contents:options:request:completionHandler:)` | Apply a content and/or metadata change against a stated base version. The base version is the conflict-detection mechanism and must never be ignored. |
| Delete | `deleteItem(identifier:baseVersion:options:request:completionHandler:)` | Remove remotely, subject to §79 and §80. A provider that cannot delete must reject the deletion rather than pretend. |
| Content versions | `ContentVersion` carried in `NSFileProviderItemVersion` | Section 5. |
| Metadata versions | `MetadataVersion` carried in `NSFileProviderItemVersion` | Section 5. |
| Change signalling | `signalEnumerator(for:completionHandler:)` | The push half of the contract. When the Runtime learns of remote change, it signals the affected container and the working set so the system re-enumerates. Without this the integration is poll-only and feels broken. |

Optional surfaces CloudMapped may adopt, and which are **not** decided here: thumbnail provision, item decoration, a `FileProviderUI` extension for actions that need their own interface, service vending to the containing application, and partial or incremental content fetching. Each is additive and each should be justified separately rather than adopted because it exists.

---

## 5. Identity, versions and the item model

§73 is unambiguous: **never use path alone**. The File Provider surface makes that rule mechanical rather than advisory, because the system addresses everything by an opaque item identifier and expects that identifier to survive renames and moves.

### 5.1 Identifier mapping

CloudMapped maintains a persistent mapping in the Runtime's storage:

```text
  NSFileProviderItemIdentifier  ←→  CloudMapped item UUID
                                     ├─ provider
                                     ├─ account (AccountConnection)
                                     ├─ remote ID
                                     ├─ logical item
                                     ├─ parent
                                     ├─ content generation
                                     ├─ metadata generation
                                     └─ checksum state          (§73)
```

Rules:

- **The File Provider identifier is CloudMapped's own stable identifier, not the provider's remote ID.** A provider's remote identifier may be unstable, may be reissued on move, or may not exist at all. Interposing CloudMapped's identifier keeps the Finder surface stable when the provider is not, and is what makes the mapping table the place where provider weirdness is absorbed.
- **A rename or a move changes the parent or the filename, never the identifier.**
- **A save that replaces a file with a new inode is still the same logical item** where the system tells us so. Section 8 covers what happens when it does not.
- **The mapping table is durable and must be rebuildable.** Where it is lost or found inconsistent, the correct recovery is to ask the system to re-import the affected subtree rather than to guess, and to surface the reconciliation honestly.

### 5.2 Content and metadata versions

`NSFileProviderItemVersion` carries two opaque byte strings: a content version and a metadata version. They map directly to `ContentVersion` and `MetadataVersion` in the architectural vocabulary. Four rules govern them:

1. **They are versioned independently.** A tag change, a permission change or a rename must move the metadata version without moving the content version, or the system will re-download unchanged bytes.
2. **They must be cheap to compute.** §72's layered comparison — stable identifiers and versions, then metadata version, then size, then timestamps, then provider checksum, then local checksum, then chunk map — exists precisely so that unnecessary hashing is avoided. A content version that requires downloading and hashing the file defeats the entire architecture.
3. **They are opaque and length-limited.** Apple documents a hard maximum length for each. CloudMapped must therefore store a compact digest of its version state, never a serialised manifest, and the digest must be stable for identical state and different for different state.
4. **A provider that offers nothing usable is a design problem, not an implementation detail.** Where a provider exposes no stable identifier, no version, no ETag and no checksum, the layered comparison collapses to size and timestamp, which is not sufficient to drive a File Provider domain safely. Whether such a provider may be surfaced in Finder at all is a `ProviderCapability` question that the `ProviderManifest` must answer honestly (§32, §34), and it must be answered before the domain is offered — not after the user has trusted it with data.

---

## 6. Enumeration, sync anchors and change signalling

```text
   FIRST SIGHT                          STEADY STATE
   ───────────                          ────────────
   enumerator(for: container)           Runtime learns of remote change
        │                                        │
        ▼                                        ▼
   enumerateItems(for:startingAt:)      signalEnumerator(for: container)
        │  pages of items                 signalEnumerator(for: workingSet)
        ▼                                        │
   finishEnumerating(upTo: page)                 ▼
        │                               enumerateChanges(for:from: anchor)
        ▼                                        │  updates + deletions
   currentSyncAnchor ──────────────────▶ finishEnumeratingChanges(upTo:moreComing:)
```

Requirements:

| Requirement | Detail |
| --- | --- |
| Paging | Enumeration must page. A container with a hundred thousand children must not be answered in one response, and a page token must survive extension restart or fail with the documented page-expired error. |
| Anchor durability | An anchor issued before a reboot must still be honoured after it, or must be rejected as expired. It must never be silently accepted and answered with an incomplete delta. |
| Deletion completeness | Change enumeration must report deletions. A provider that only reports additions produces an accumulating phantom hierarchy, which is a data-trust failure, not a cosmetic one. |
| Working set | The working set must be signalled on every remote change that affects any item the system may be tracking, not only on changes inside the currently open folder. |
| Push, not poll | Where a provider supports change notification, the Runtime uses it and signals. Where it does not, the Runtime polls on the provider's `ProviderPolicy` rate budget (§39) and signals from the poll result. Polling frequency is a limit, resolved by the limit-precedence model, not a constant compiled into the extension. |
| Idempotency | The system may re-enumerate at any time for reasons CloudMapped cannot observe. Every enumeration path must be free of side effects beyond caching. |

---

## 7. Materialisation, placeholders and eviction

- **Everything starts as a placeholder.** Metadata is enumerated; bytes are not. This is the property that makes "cloud storage as a native drive" possible on a laptop with less local disk than the remote account holds.
- **Materialisation happens through content fetch.** The system calls the extension when something reads the file. The extension resolves the request into a `TransferIntent`, which passes through the standard pipeline in ARCHITECTURE section 4 — capability and policy evaluation, route planning, execution, verification — and returns a completed temporary file. A fetch that cannot complete returns an error; it never returns a partial file dressed as a whole one (§254).
- **Verification is not optional here.** ARCHITECTURE's safe-commit rule applies: the file handed back to the system must have passed verification at the configured strength (§70), because once the system adopts it, applications will read it as authoritative.
- **Eviction is the system's decision, and CloudMapped's request.** The extension can request eviction of an item through `NSFileProviderManager`, and the item's capabilities declare whether eviction is permitted. An item with unsynchronised local edits must not be evictable, and the correct behaviour when eviction is attempted on one is to refuse with the specific error, not to discard the edits.
- **Pinning is state CloudMapped owns.** "Keep Downloaded" (§132) is a durable per-item preference stored by the Runtime and reflected back to the system in the item's content policy on the next lookup or enumeration, followed by a signal. It is not a transient flag held in the extension's memory, because the extension's memory does not survive the system stopping it.
- **Free-space behaviour must be honest.** Where a fetch would exceed available local space, preflight (§64) must fail it with a clear reason before bytes move, rather than filling the disk and failing at the end.

---

## 8. Mutations, atomic saves and conflicts

Applications do not simply write files. They perform safe-save dances, and the File Provider surface is where those dances become CloudMapped's problem.

| Pattern | What the application does | What the extension must do |
| --- | --- | --- |
| In-place write | Opens, writes, closes. | Receive a modify with changed content against a base version. |
| Temporary file plus rename | Writes a sibling temporary file, then renames it over the original. | Recognise that the logical item is the same item, and apply the change as a modification rather than as a delete-and-create that loses history, tags and identity. |
| Replacement | Uses the platform's atomic replacement facility, producing a new inode with the original's metadata. | The same, plus preserve extended attributes, Finder tags and timestamps per §74. |
| Lock and companion files | Writes hidden lock or owner files alongside the document. | Handle them as ordinary items, or exclude them by policy — and never let one block the document's own upload. |
| Autosave and versioning | Writes repeatedly during an editing session. | Coalesce. A per-keystroke upload is a rate-limit and cost failure as well as a battery one. |

Conflict handling is governed by base versions. The system supplies the version the change is based on; the provider compares it against the current remote state. Where they differ, the conflict is real and must be resolved by §78's rules and surfaced — never resolved by "last writer wins" silently. §66's idempotency requirement applies to every retry: an uncertain modify is reconciled, not blindly repeated.

Two further constraints from §74 apply at every mutation: Unicode normalisation and case behaviour must be handled explicitly rather than inherited by accident, and names the provider cannot represent must be mapped through a documented, reversible filename mapping in the transform pipeline (§98) rather than being silently mangled.

---

## 9. Source stability — §47 inside and outside the domain

§47 requires the state model:

```text
ACTIVE → QUIESCING → STABLE → UPLOADABLE
```

and explicitly forbids the shortcut of waiting a fixed interval and assuming stability.

There is an important distinction that must not be lost:

- **Inside a File Provider domain, the system supplies the stability signal.** macOS coordinates access and hands the extension an immutable snapshot for the version it is asking about. That *is* the native mechanism §47 demands, and the extension must use it rather than reimplementing its own quiescence detector on top of it.
- **Outside a domain — for folder-based synchronisation of ordinary local directories — CloudMapped must implement the state model itself**, using native file coordination and document-versioning mechanisms, plus write-activity observation. This is where §47's prohibition bites, and it is where a naive implementation would reach for a timer.

Both paths converge on the same rule: an item does not enter `UPLOADABLE` until the platform's own coordination mechanism says the writer has finished. A timer is evidence of nothing.

---

## 10. Direct-save acceptance testing (§46)

§46 requires testing direct saves from real applications, and the applications it names are named because they exercise genuinely different save machinery. This is an **acceptance gate**, not a smoke test: the File Provider integration is not fit to ship until every row passes, and each row's evidence must be pasted from a real run rather than asserted (definition of done, item 1).

| Application | What it actually exercises | Pass criterion |
| --- | --- | --- |
| **TextEdit** | The document architecture's safe-save and autosave path, including in-place versioning. | Repeated saves produce one logical item with a monotonic content version, no duplicates, and no orphaned temporary files left in the domain. |
| **Preview** | Annotation and in-place modification of PDFs and images, including revert. | Modifications upload and verify; revert does not resurrect a stale remote version; identity is preserved across the whole session. |
| **Finder** | Copy in, move within, move out, duplicate, rename, compress, move to Trash, drag between a domain and a local volume, and drag between two domains. | Every operation completes with correct identity and parentage; a move out of the domain does not silently delete the remote item without the user understanding it; Trash behaviour matches §80's safe-delete model. |
| **Microsoft Office** *(where available)* | The most demanding pattern in the list: temporary and lock files, owner files, rename-over-original saves, and long-held file handles. | The document saves, the lock and owner files do not break enumeration or block the document's upload, and no conflict is created by Office's own housekeeping. |
| **Representative image editors** | Large binary writes, sidecar files, and export-alongside patterns. | Large files materialise and upload with progress and verification, and sidecars remain associated with their originals. |

Additional acceptance dimensions that §46 implies but does not enumerate, and which must be covered because each is a plausible field failure:

| Dimension | Why it must be tested |
| --- | --- |
| Offline and reconnection | Edits made offline must reconcile on reconnection without loss and without duplicate creation. |
| Interrupted materialisation | Killing the network mid-fetch must leave a placeholder, never a truncated file the system believes is complete. |
| Extension termination mid-operation | The system stops extensions. Every operation must be resumable or safely abandonable from durable state. |
| Reboot with pending work | The `TransferJob` journal (§65) must carry pending File Provider work across a reboot. |
| Very large hierarchies | Paging, anchor durability and enumeration cost under a container with a very large child count. |
| Names macOS and the provider disagree about | Unicode normalisation, case collisions, reserved characters, trailing whitespace and length limits (§74). |
| Two domains at once | Multiple accounts (§42) surfaced simultaneously, with a drag between them. |
| Slow provider | A provider whose latency is high enough that Finder's own timeouts become visible. |

---

## 11. No FUSE as the primary solution (§45)

§45 is explicit: macFUSE, kernel extensions and FUSE mounts must **not** be used as the primary Finder integration **unless File Provider demonstrably cannot satisfy a documented requirement**.

The position CloudMapped takes:

- **File Provider is the solution.** There is nothing to unwind — the survey found no macFUSE, no kernel extension and no FUSE mount in any surveyed repository — and the replicated architecture is the supported, non-deprecated, notarisable path. A kernel extension additionally requires user approval flows and a reduced-security posture on Apple Silicon that are unacceptable for a consumer product.
- **The escape clause is a procedure, not an opinion.** Before any FUSE-based approach may even be evaluated, the requirement it would satisfy must be written down, the specific File Provider mechanism that fails to satisfy it must be named, and the failure must be demonstrated with evidence from a real run. That evidence, the alternatives considered, and the security and distribution consequences must then be recorded as an ADR under D-008. Anything less is preference dressed as necessity.
- **Nothing in the platform may assume FUSE semantics.** Core holds no macOS assumption at all (ARCHITECTURE section 9), and the Runtime's macOS integration must be expressible entirely through the File Provider contract. Note that this restriction is about *macOS*: §49 names FUSE as the likely native answer on Linux, and that is not a contradiction — see [`PLATFORM_PORTABILITY.md`](PLATFORM_PORTABILITY.md).

---

## 12. Deployment floor (D-006)

**D-006 sets a macOS 15 deployment floor**, with any newer Apple design language adopted behind `#available(macOS 26, *)` gates. The reasoning is recorded in `PROJECT.md`: it matches the two applications CloudMapped integrates with, and it provides a mature replicated File Provider surface rather than the earliest one.

Consequences that belong to this document:

- **The floor determines which File Provider APIs are available.** The replicated architecture has existed for several releases and its surface has grown with each. Before any symbol in section 4 is used, its availability must be checked against the floor, and anything newer must be gated with `#available` and must have a defined behaviour when the gate is not taken.
- **A gated API must never be load-bearing for data safety.** If a capability is only present above the floor, the behaviour below the floor must be correct and honest, not merely degraded.
- **D-006 carries an explicit revisit condition**: *if the File Provider capabilities needed prove to be macOS 26-only*. This document is the place that condition would be triggered from. Discovering such a dependency during the proving sequence in section 16 is a decision to escalate to the owner, not one to absorb quietly by raising the floor.
- **The estate offers no consensus to fall back on.** Three sibling applications take three different positions — a hard macOS 26 floor with unconditional API use, macOS 15 with availability gating, and macOS 14 with a bespoke styling system. D-006 chose deliberately among them; it is not house default.

---

## 13. The sandbox and the subprocess rule (D-007)

**D-007: the File Provider extension is sandboxed and never spawns a subprocess. Native Swift executors are the default everywhere. `RcloneExecutor` is permitted only inside the Background Transfer Service, and only in Direct-distribution builds.**

### 13.1 The claim that is commonly made, and why it is imprecise

A sibling repository's own recorded conclusion — from a codebase that split into two distribution targets over it — is that `Foundation.Process` is incompatible with the App Sandbox. **That framing is not accurate, and an independent review caught it before it reached any CloudMapped code.** A sandboxed process may execute a helper it ships inside its own bundle, and a helper signed with `com.apple.security.inherit` runs under the parent's sandbox.

The first correction was not the last word. Its replacement reasoning leaned on library validation blocking third-party binaries, and a second, independent cross-model review found that to be wrong in its own right. It took two reviews to arrive at the constraints recorded below, which is itself a reason to treat every claim in this section as testable rather than settled.

### 13.2 The accurate constraints, which are narrower and still decisive

1. **An inherited sandbox transfers static entitlements, not runtime access.** A child signed `com.apple.security.inherit` receives the parent's **static** entitlements. It does not receive the dynamic access the parent acquired at runtime: security-scoped bookmarks and user-selected file grants do not travel with inheritance, and must be handed over explicitly — by passing an open file descriptor, or a bookmark the child resolves for itself. Such a child is therefore not automatically blind. But giving it sight of the right files is real engineering that has to be designed, implemented and proven, not a free consequence of inheriting.
2. **Library validation governs loading, not launching.** Library validation controls which libraries and frameworks may be loaded **into** a process. It does not control whether a process may **launch** a separate executable: a separately launched helper is its own process, judged on its own signature. Third-party provenance alone therefore requires no entitlement exception. Any exception — `cs.disable-library-validation`, `cs.allow-unsigned-executable-memory`, `cs.allow-dyld-environment-variables` — must be justified per helper, against what that helper actually loads into itself. A sibling application sets exactly those entitlements in its Direct build; that evidences **its** configuration and **its** needs. It does not establish a general necessity, and it does not establish that bundling such a binary in an App Store build is categorically impossible. What that would take has not been determined here, and must not be asserted either way without evidence.
3. **A File Provider extension is an app *extension*, not an app.** Its sandbox is tighter than an application's and its lifecycle is short and system-managed: the system starts and stops it around demand. That is a poor host for supervising a long-running transfer subprocess even where entitlements would permit one.
4. **App Store review adds further restriction** on shipping and executing bundled executables, independent of the technical sandbox.

### 13.3 What follows for this extension

| Question | Answer |
| --- | --- |
| Is the extension sandboxed? | Yes, mandatorily. The system will not host it otherwise. |
| May it spawn a subprocess? | Never. |
| Which executors are available to it? | Native Swift only. |
| Where does rclone live? | In the Background Transfer Service, in Direct-distribution builds only. §106 already draws that seam, so no new boundary is invented. |
| Must the product work with rclone compiled out entirely? | Yes. rclone is an optimisation, never a dependency (§100, §101, ARCHITECTURE section 6.3). |
| Can a consuming application tell which executor ran? | No (§27). The executor appears in the `TransferReceipt` as provenance and nowhere in the request path. |

### 13.4 How the extension reaches the rest of CloudMapped

A sandboxed extension needs a sanctioned route to the Agent and the Service. The intended route is authenticated local IPC over XPC (§114), using a mach service name derived from the shared App Group identifier — which is the mechanism sandboxed processes are permitted to look up. **That identifier is not settled: it is OG-6**, it is case-sensitive at codesign time, and the estate already contains two bundle identifiers differing only by case. It must be agreed with MeedyaConverter before either side signs anything, and it must be validated by the proving sequence rather than assumed to work.

The extension must also degrade correctly when no Service is reachable: it falls back to in-process native execution (§9), and it must never block Finder waiting for a service that is not there.

---

## 14. Finder actions (§132)

§132 lists the item-level actions to expose where supported, and states one prohibition that this document treats as a hard rule.

Actions are declared by the extension and presented by Finder; where an action needs its own interface, a separate UI-bearing File Provider extension is the mechanism. Every action must be conditional on `EffectiveCapability` for that item — the intersection of `ProviderCapability`, `PlatformCapability`, `UserEntitlement` and `RemotePolicy` (ARCHITECTURE section 5) — and an action that is not permitted carries the reason from the layer that denied it (§83) rather than appearing greyed out with no explanation.

| Action | Mechanism | Rules |
| --- | --- | --- |
| **View Online** | Open the provider's durable web location for the item in the default browser. | Requires a provider capability for a durable item URL. If the provider only produces a temporary signed URL, this action is not offered. |
| **Copy Share Link** | Ask the provider to create or retrieve a share link, then place it on the pasteboard. | Governed by section 14.1. Requires the `share.create` scope where the request originates from a client application (§22). |
| **Refresh** | Invalidate CloudMapped's cached view of the container, re-query the provider, then signal the container and the working set. | Must be rate-limited by `ProviderPolicy` (§39). A user holding down Refresh must not be able to exhaust a provider's request budget. |
| **Download** | Force materialisation of the item now, rather than on next read. | Runs the ordinary content-fetch path with verification. Reports progress. Must be cancellable. Fails honestly on insufficient local space. |
| **Keep Downloaded** | Set a durable pin on the item so the system does not evict it, and clear it on the inverse action. | Stored by the Runtime, reflected in the item's content policy, then signalled (section 7). Clearing it makes the item evictable again but does not immediately delete local bytes. |

### 14.1 Temporary signed URLs are never durable share links

> §132: *"Do not expose temporary signed URLs as durable share links."*

This is a data-exposure and a user-trust rule at once, and it is easy to violate by accident, because many providers make a presigned URL the cheapest thing to produce.

| Situation | Required behaviour |
| --- | --- |
| Provider supports genuine, durable share links | Create or retrieve one, copy it, and describe its scope to the user (who can access it, and whether it expires at all). |
| Provider only produces time-limited signed URLs | **Do not present it as a share link.** Either the action is not offered for that provider, or — if a temporary link is genuinely useful — it is offered under a distinct name that says what it is, with the expiry stated in the interface at the moment of copying and recorded alongside it. It must never be silently placed on the pasteboard as though it were permanent. |
| Provider supports neither | The action is not offered. |

Two supporting rules: a signed URL must never be persisted into activity history, diagnostics or logs as though it were a durable artefact, because it is a bearer credential with a lifetime; and the distinction between a durable link and a temporary one is a `ProviderCapability` the `ProviderManifest` must declare honestly (§32, §34), not something inferred at the call site.

---

## 15. Errors and honest user-facing states

The File Provider surface has a defined error vocabulary, and using it correctly is what makes Finder behave sensibly rather than appearing broken. Mapping CloudMapped's conditions onto it is a design obligation, not a formality.

| Condition | Required surface behaviour |
| --- | --- |
| Not authenticated / token expired | The specific authentication error, so the system prompts, plus an Agent-level notification that names the affected `AccountConnection`. Never a generic failure. |
| Provider unreachable | The specific server-unreachable error. Transient, retryable, and not a reason to mark items deleted. |
| Quota exhausted | The specific insufficient-quota error, with the provider's own limit surfaced (§83). |
| Item gone remotely | A no-such-item answer, and a change enumeration that reports the deletion — never a fabricated placeholder that fails on every read. |
| Sync anchor no longer valid | The anchor-expired error, so the system performs a full re-enumeration. |
| Deletion refused by policy | The deletion-rejected error, with the §79 or §80 reason carried to the user. |
| Provider disabled by `RemotePolicy` | The domain is disconnected with a reason string, not left to fail every operation individually (§149). |
| Verification failed | The operation fails. Nothing is committed, nothing downstream advances, and the repair sequence (§71) runs. Under no circumstances is an unverified file handed to the system as complete (§254). |

The general principle, from §83: every failure a user can see must be able to say which layer produced it and what would change it.

---

## 16. What must be proven before anything else is built

Because no precedent was found in any surveyed repository, the first File Provider work is a **proving sequence**, not a feature. Its purpose is to convert the unknowns above into measurements, using `MockProvider` (§231) so that nothing depends on Bunkr's unassessed behaviour (OG-5). Each step produces evidence pasted from a real run.

| # | Prove | Why it is first |
| --- | --- | --- |
| 1 | An empty extension builds, signs and is hosted by the system, and a domain appears in Finder, from the XcodeGen project (D-005). | Everything else is blocked on this, and D-005 itself is untested in this repository. Establishes whether the containing application's install location and launch state affect domain registration. |
| 2 | Root and working-set enumeration against `MockProvider`, with paging. | The minimum viable domain. |
| 3 | Content fetch and eviction round-trip. | Proves the placeholder model end to end. |
| 4 | Change enumeration with durable sync anchors across an extension restart and a reboot. | The most common source of silent data divergence. |
| 5 | Create, modify and delete with base-version conflict detection. | The mutation contract. |
| 6 | Authenticated IPC from the sandboxed extension to the Agent and the Service over an App-Group-derived mach service. | Validates the D-007 arrangement and exposes OG-6 as a concrete blocker rather than an abstract one. |
| 7 | The §46 acceptance matrix in section 10, application by application. | The ship gate. |

Steps 1–6 should be treated as a spike whose output is knowledge and an ADR; step 7 is acceptance. If any step fails in a way that cannot be worked around, that is the trigger for either D-006's revisit condition or §45's escape-clause procedure — and both are owner decisions, not implementation choices.

---

## Open questions

| # | Question | Gate | What it blocks |
| --- | --- | --- | --- |
| 1 | **How do domains map onto accounts and endpoints?** §42 requires multiple accounts from day one. The options are one domain per `AccountConnection`, one domain per surfaced `Endpoint`, one domain per provider with accounts as top-level folders, or a single CloudMapped domain containing everything. Each trades sidebar clarity against enumeration cost, per-domain failure isolation and the blast radius of removing a domain. Not settled here. | — | Section 3, and the shape of the identifier mapping in section 5.1. |
| 2 | **What is the App Group identifier shared with MeedyaConverter?** It is case-sensitive at codesign time, the estate already carries two bundle identifiers differing only by case, and the extension's XPC route to the Agent and Service depends on it. | **OG-6** | Section 13.4 — the extension cannot reach the rest of CloudMapped without it. Proving step 6. |
| 3 | **What is the Apple Developer Team ID?** | **OG-7** | Nothing in scaffolding; all signing, notarisation, App Group prefixes, Keychain access groups and the File Provider testing-mode entitlement. Proving step 1 cannot complete on real hardware without it. |
| 4 | **Can Bunkr supply stable remote identifiers, content versions and change detection at all?** If it cannot, §72's layered comparison collapses to size and timestamp, which is not safe enough to drive a Finder domain. Its terms-of-service position is also unassessed, and §40 forbids CAPTCHA and Cloudflare circumvention and inactivity-policy evasion. | **OG-5** | Whether the first real provider can be surfaced in Finder at all, and therefore what the first non-mock acceptance run tests. |
| 5 | **Which deployment model does the Background Transfer Service use — a per-user launchd agent, or a system LaunchDaemon?** At the macOS 15 floor (D-006), `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled **inside the application**, with user approval and no installer package at all. A PKG and a Developer ID Installer certificate are needed only for deployment models that genuinely require one — managed or MDM rollout, or provisioning before the application is ever launched. So the open question is a choice of deployment model, not whether a daemon may exist; it stays open because no Developer ID Installer certificate or `APPLE_INSTALLER_*` secrets were found in any surveyed repository, and choosing the installer path incurs provisioning work nobody has done. Note also that agent-versus-daemon placement does not by itself determine App Sandbox status. | **OG-4** | Not the extension's own design, but it determines what the extension can rely on being present, and therefore how often it falls back to in-process execution. |
| 6 | **Are all §44 APIs available at the macOS 15 floor?** Unvalidated. D-006 carries an explicit revisit condition for exactly this case. | — (D-006 revisit) | Section 12. Answered by proving steps 1–5. |
| 7 | **Does the containing application's install location or launch state gate domain registration for a Direct-distribution build?** Widely reported as a constraint; unverified in any surveyed repository. | — | Section 3 and the distribution story. Answered by proving step 1. |
| 8 | **How does the Finder Trash interact with §79 destructive-change protection and §80 safe delete?** The system offers a trash container; CloudMapped has its own safe-delete model; whether a Finder trash is a remote delete, a remote move, or a local-only action per provider is undecided. | — | Section 8, section 15, and the Finder row of the §46 acceptance matrix. |
| 9 | **Does version 1 ship a UI-bearing File Provider extension?** Some §132 actions — anything needing confirmation, a picker or an expiry warning — cannot be expressed as a silent action. Adding one is additive but doubles the extension surface. | — | Section 14, specifically the temporary-link case in 14.1. |
| 10 | **Is a durable share link a `ProviderCapability` in its own right, distinct from a temporary signed URL?** This document requires the manifest to declare them separately; the capability names have not been fixed. | — | Section 14.1, and the capability catalogue in the provider specification. |
| 11 | **What is the pin (Keep Downloaded) persistence model when a domain is removed and re-added?** Pins are CloudMapped state, not system state, so they can outlive the replica — whether they should is undecided. | — | Section 7. |
