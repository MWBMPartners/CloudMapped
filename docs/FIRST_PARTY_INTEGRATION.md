# First-Party Integration

This document governs how another MWBM application consumes CloudMapped: the product rule that no first-party application may require a CloudMapped installation for a feature it advertises, the three consumption modes and how a host resolves between them, the anti-fragility rule that keeps a shared service an optimisation rather than a dependency, what a host bundles and what it does not, the shared background agent and the lifecycle problem it creates, what happens when an installed service is too old, who owns updating what, durable handoff and the honesty it demands of the interface, and the procedure for migrating an existing application's own upload implementation onto the platform. No CloudMapped code exists yet and no integration has begun; everything below is normative specification in the future voice. It is written against [`ARCHITECTURE.md`](ARCHITECTURE.md) and [`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) and uses their vocabulary without redefining it, and every statement it makes about MeedyaConverter, MeedyaManager or the wider estate comes from a verified read-only survey conducted on 2026-09-04 and is marked as such.

---

## 1. The hard product rule (§6)

> **A user installing MeedyaConverter, MeedyaManager, or any future MWBM application must never be told: "Install CloudMapped separately before this advertised feature works."**

This is the first rule of the integration, and it is a product rule rather than an engineering preference. §256 lists it among the non-negotiables that override convenience. Everything else in this document exists to make it true.

### 1.1 What it forbids, concretely

| Forbidden | Why it is the same violation |
| --- | --- |
| A dialogue, banner, empty state or preference pane that asks the user to install CloudMapped Desktop before a feature the host application already advertises will function. | This is the rule stated literally. |
| A feature that appears in the host's interface but fails at use with an "install CloudMapped" error. | Worse than the previous row, because the user has already committed to the workflow. |
| A feature that silently does nothing, or degrades to a no-op, when no CloudMapped service is found. | §9 requires *safe fallback*, not silent absence. |
| Asking the user to open a Terminal, configure rclone by hand, or supply credentials on a command line to make an advertised upload work (§211). | The same rule from the user's side. §211 makes this an explicit integration test. |
| A host application shipping a module set too thin to fulfil its own advertised features, on the assumption a shared service will be there (§9, §10). | The failure is at build time rather than run time, but the user experiences the same thing. |

### 1.2 What it requires

The obligation is **bundling**: every host application ships enough approved CloudMapped functionality to fulfil its own advertised features independently (§9). CloudMapped Desktop, when installed, is an enhancement — background continuation, shared rate limiting, shared connection pools, central provider health, shared schedules, central activity (§7 Mode B). It is never a prerequisite.

The rule is symmetrical in one direction only. A host may say *"CloudMapped Desktop is installed, so this transfer will continue after you quit"*. It may never say *"install CloudMapped Desktop to make this work"* about something it already promised.

### 1.3 One correction to §6's own example

§6 illustrates the rule with *"Upload converted output to S3/SFTP/WebDAV/etc."* as something MeedyaConverter advertises. The verified survey found **no WebDAV implementation** in that application — no matches for `webdav` anywhere in its sources, tests or documentation. §6's example is conditional in form (*"if MeedyaConverter advertises…"*), so the rule is unaffected; but the WebDAV clause must not be carried forward as a statement of fact, and it must not be used to justify a WebDAV module in that application's bundled module set. WebDAV belongs on the provider roadmap (§31), not in the set of promises CloudMapped inherits.

---

## 2. Grounding: what the two named applications actually have today

The integration is designed against what exists, not against what the brief assumed. Both statements below come from the verified survey.

### 2.1 MeedyaConverter — this is replacement, not gap-fill

MeedyaConverter is the most mature Apple codebase in the estate: 310 Swift files, Swift 6 strict concurrency, macOS 15 or later, with a proven Developer ID → hardened runtime → notarisation → stapling → DMG pipeline. Under its converter engine sits roughly **7,356 lines of working cloud transfer code**.

| Capability | Status today | Consequence for CloudMapped |
| --- | --- | --- |
| **S3 upload** | **Shipping and working.** A hand-written AWS SigV4 signer and real multipart upload with abort-on-failure. | Replacement under §28, not new work. Parity is the bar, and parity is not trivial. |
| **Dropbox upload** | **Shipping and working.** Cursor-based upload sessions above a size threshold. | Replacement. |
| **Google Drive upload** | **Shipping and working.** Resumable chunked upload, correctly treating an interim status as success only for non-final chunks. | Replacement. |
| **OneDrive upload** | **Shipping and working.** Content-range upload sessions above a size threshold. | Replacement. |
| **SFTP upload** | **Shipping and working**, implemented by invoking the system `scp` binary, with separate-queue output draining to avoid a pipe deadlock. | Replacement. The implementation strategy is not one CloudMapped will adopt, which makes parity testing more important, not less. |
| **WebDAV** | **Does not exist.** Zero matches. | New work. §6, §7 and §10 all list it; none of them is describing reality. |
| **Bunkr** | **Not found in any surveyed repository.** | New work, and gated by **OG-5**. |
| **rclone** | **Does not exist** in that application. | Not part of this migration at all. |
| **Verification** | **Does not exist.** Every upload result is constructed unverified, at all five construction sites, and the cloud module contains no checksum code of any kind. | The single most important thing CloudMapped adds. It is a *new* behaviour, not a migrated one. |
| **OAuth** | **Not OAuth.** The application opens the provider's authorisation page in a browser and the user hand-pastes an access token into a text field. There is no redirect handler and no code-for-token exchange. | A real CloudMapped authorisation broker is a genuine improvement rather than a lateral swap, and must be presented to users as such. |
| **Bandwidth profiles** | **Do not exist.** Zero matches for bandwidth, throttle or rate-limit concepts. | New work. §18's mock interface shows a bandwidth control that has nothing behind it today. |
| **"Delete local after verified transfer"** | **Does not exist**, and would be actively unsafe to expose before verification is real. | Must not ship in the host's interface until verification is genuinely enforced (§254). |
| **Durable handoff** | **No foundation.** Uploads are an in-process Swift task. There is no job store, no job identifier handed back, and no agent. | Every part of §19 is new. |

The seam CloudMapped plugs into, however, **already exists**: the application has post-encode action types for SFTP and cloud upload, executed by a post-encode action chain, resolving destinations by profile identifier from two profile stores. That is exactly the shape §18 draws, and it means the integration point is an adapter behind an existing interface rather than a new user-facing concept.

Two conclusions bind the rest of this document:

- **This is a replacement exercise governed by §28**, not a gap-fill. Roughly 6,600 lines of engine code, 1,350 lines of interface code and 1,000 lines of dedicated tests are being displaced. §28's warning — *do not blindly delete existing upload implementations* — is not a formality here.
- **CloudMapped's value in this integration is verification, authorisation and durability**, not the ability to reach S3. Any pitch of the migration that implies the current uploads do not work is false, and any parity test suite that encodes today's unverified outcome as correct has encoded the bug.

### 2.2 MeedyaManager — there is no shipped promise to preserve

§6 names MeedyaManager as an application that advertises cloud upload. It advertises the opposite. Its own README and roadmap mark cloud storage as not implemented, its FAQ describes the feature as architectural scaffolding that does not work yet, and its privacy policy tells users there is no cloud storage. Its cloud crate compiles but every authenticate, upload and download path returns an unsupported error; no crate in that workspace depends on it; its three cloud interface tabs are hard-disabled.

Two consequences:

- **CloudMapped gets to define that application's cloud story rather than retrofit one.** There is no advertised feature to protect under §1, because nothing is advertised.
- **CloudMapped's documentation must never describe that application's cloud capability as existing.** On 2026-09-03 that team reopened forty issues that had been closed as complete but were found to be scaffolding, and now mandates verified-only status reporting. Repeating the brief's assumption in a CloudMapped document would import exactly the failure that team has just corrected.

There is a second, structural mismatch: that application's vocabulary is consumer-OAuth-sync — delta cursors, conflict resolution, five hard-coded providers — with no occurrence of S3, SFTP or WebDAV anywhere. Decision **D-004** makes the endpoint model protocol-first with an OAuth account layer above it, precisely so that both vocabularies are expressible; whether the mapping onto that application's three existing interface tabs is clean is [`ARCHITECTURE.md`](ARCHITECTURE.md) open question 12 and is not settled here.

---

## 3. The three modes, as a host application sees them (§7)

| Mode | What the host does | What it gets | What it must still be able to do without it |
| --- | --- | --- | --- |
| **A — Embedded / bundled runtime** | Ships the CloudMapped Runtime modules it needs and executes transfers in its own process. The default for first-party applications. | Its advertised feature, with no CloudMapped installation present (§6). | This *is* the floor. Everything else is above it. |
| **B — Shared Agent / Service** | Submits a durable `TransferJob` to a compatible CloudMapped background service, receives a job identifier, and may exit while the transfer continues (§19). | Background continuation, shared rate limiting, shared connection pools, central provider health, shared schedules, central activity, less duplicated worker execution (§7, §11). | Everything the host advertises. Mode B adds; it never enables (§9). |
| **C — Standalone headless runtime / CLI** | Drives the runtime with no desktop interface, for automation, servers, scripts, other MWBM software and future NAS deployments (§115–§118). | Full functional parity for non-interface operations. | Not applicable — Mode C is itself a consumption mode, not an enhancement of one. |

§7's Mode A diagram lists S3, SFTP and WebDAV as the modules MeedyaConverter would embed. Read with section 2.1: S3 and SFTP are replacements of working code; WebDAV is new work that does not correspond to any existing promise and therefore does not belong in the initial module set.

---

## 4. Resolution strategy (§8)

Every host resolves its execution mode through one decision, and the outcome is invisible to its business logic:

```text
              Need a CloudMapped-powered transfer
                              │
                              ▼
            Is a compatible shared service present?
                    ┌─────────┴─────────┐
                   yes                  no
                    │                   │
                    ▼                   ▼
           Use the shared service   Use the bundled runtime
                    │                   │
                    └─────────┬─────────┘
                              ▼
                    Identical logical API
```

### 4.1 What "compatible" means

Four checks, all of which must pass. Failing any one of them is a fallback, not an error:

| Check | Question | Failure behaviour |
| --- | --- | --- |
| **Present and running** | Is a CloudMapped service reachable on an authenticated local transport (§114)? | Fall back to the bundled runtime. |
| **Protocol-compatible** | Do the host's and the service's supported protocol ranges overlap ([`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) section 4)? | Follow the §126 sequence — section 9 below. |
| **Capability-sufficient** | Does the negotiated runtime advertise the `RuntimeCapability` names this operation requires (§15)? | Use the bundled runtime for this operation, or disable the specific control with an honest reason. Not both. |
| **Healthy** | Is the service in a state where submitting work to it is safe — not mid-update, not in a failed state, not out of storage for its journal? | Fall back, and report the service's state in diagnostics rather than as a user-facing failure. |

### 4.2 The rule the checks serve

**The host's business logic must not care which mode is active (§8).** The code that says *upload this converted file to the destination the user chose* is one code path. Mode selection happens in the SDK's resolution layer, and the difference reaches the host's *interface* — never its logic — as capability answers and as the honesty requirement in section 11.

A host application found with a mode enumeration in its business logic, or two upload code paths, has re-created the coupling this design exists to remove.

---

## 5. The anti-fragility rule (§9)

> **Every host application must contain enough approved CloudMapped functionality to fulfil its advertised features independently.**

§9's five failure conditions are the design's stress cases. All five resolve the same way:

| The shared service is… | Host behaviour |
| --- | --- |
| Missing | Use the bundled runtime. |
| Stopped | Use the bundled runtime. Do not attempt to start a service the host does not own. |
| Incompatible | Follow §126 — section 9 below. |
| Damaged | Use the bundled runtime, and report the condition in diagnostics. Do not attempt repair; §125 gives the service ownership of its own lifecycle. |
| Too old | Follow §126 — section 9 below. |

### 5.1 What the shared service may and may not provide

§9 draws the line and it is the load-bearing sentence of the whole integration:

| The shared service provides | The shared service must never provide |
| --- | --- |
| Efficiency — shared connection pools, shared rate-limit accounting, less duplicated worker execution. | The ability to perform an advertised transfer at all. |
| Persistence — a durable journal that outlives the host process. | The host's basic launch-time functionality. |
| Shared state — endpoints, provider health, schedules, activity, visible across applications. | The host's ability to authenticate to a provider. |
| Background execution — continuation after the host exits (§19). | Anything the host promised its user in a feature description. |

### 5.2 The bundling floor

A host's bundled module set is **sufficient by construction, and tested as such**. The test is not "does the feature work on a developer's machine" but "does the feature work on a machine with no CloudMapped installed, no CloudMapped ever installed, and no network path to any CloudMapped service". §211 makes that an explicit integration test, and §210 requires a test client for runtime fallback specifically.

The rule has a build-time consequence: if a host's advertised feature list grows, its bundled module set grows with it in the same release. A feature added on the assumption that a shared service will be present has violated §9 before a single user sees it.

---

## 6. Modular bundling (§10)

> **Host applications should not have to ship the entire CloudMapped product (§10).**

Runtime composition is by module, build feature, package or optional component, chosen to minimise binary size, attack surface and dependency count.

### 6.1 The worked example, corrected

§10's example module set for MeedyaConverter, reconciled with section 2.1:

| Included | Excluded |
| --- | --- |
| Endpoint model, transfer engine, **verification**, retries, central rate limiting, S3 transport, SFTP transport, and the transports for the three OAuth providers it already ships (Dropbox, Google Drive, OneDrive). | CloudMapped Desktop interface, File Provider extension, menu bar, drive-mount interface, device-sync interface, unrelated provider modules. |

Three departures from §10's list, each with its reason:

| Departure | Reason |
| --- | --- |
| **WebDAV removed** from the required set. | It corresponds to no existing promise (section 1.3). Adding a provider module to a host's bundle expands that host's attack surface and binary size for a capability nobody advertised. |
| **rclone removed** from the required set. | Decision **D-007** confines `RcloneExecutor` to the Background Transfer Service in Direct-distribution builds. It is not available to an embedded runtime inside a host application, and §10's "rclone worker where applicable" is not applicable here. Native Swift executors are the default everywhere. |
| **Dropbox, Google Drive and OneDrive added.** | §10's list predates the survey. Those three ship and work today; a module set that omits them cannot replace what exists, and §28 step 9 forbids removing the incumbent before a validated replacement exists. |

### 6.2 Rules

- **The module set is declared, not discovered.** A host declares which modules it embeds; the build fails if an embedded module's dependencies are absent, rather than the feature failing at run time.
- **A module a host does not embed is reported as an absent `RuntimeCapability`**, indistinguishable on the wire from any other absence ([`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) section 5.3). The host's own interface is shaped from that answer like any other consumer's.
- **Verification is never optional.** It may not be excluded from a module set to save binary size. A transfer that cannot be verified is reported as unverified (§70), and "we left verification out of this build" is not a state the platform will represent.
- **Excluding a module never changes semantics.** A smaller module set can do less; what it does still means exactly what it means in a full build.

---

## 7. The shared background agent (§11)

Where useful, several MWBM applications may share one compatible CloudMapped Transfer Agent:

```text
   MeedyaConverter ──────┐
                         │
   MeedyaManager ────────┼──►  CloudMapped Transfer Agent
                         │     job queue · provider connections · retries ·
   CloudMapped Desktop ──┤     verification · scheduling · background
                         │     continuation · bandwidth policy · provider limits
   Other MWBM app ───────┘
```

Every one of those is an enhancement of something the host can already do alone, except background continuation — which is the one thing an in-process runtime genuinely cannot offer, and therefore the one thing the interface must be honest about (section 11).

The agent is the **User Session Agent** and **Background Transfer Service** pair defined in [`ARCHITECTURE.md`](ARCHITECTURE.md) section 6.1, with the privilege rules in section 6.2 and the subprocess boundary of **D-007**. No consumer may address a specific process; a consumer addresses *a compatible CloudMapped service* and the SDK resolves which.

**No house precedent was found to reuse for any of this.** The read-only survey covered specific repositories at specific revisions and found no IPC surface, no client-registration handshake and no scope model in any of them; what exists beyond those repositories is unknown. The one plausible existing host — a sibling application's service subcommand with a launchd property list and a systemd unit — has none of §21's or §22's machinery. Every part of it is greenfield, and this document should not be read as describing an existing mechanism.

---

## 8. Lifecycle, ownership and the uninstall problem (§12)

> **Do not create a shared-component installation nightmare (§12).**

### 8.1 What must be handled

§12 lists installation, discovery, upgrades, compatibility, ownership, uninstall, application removal, and multiple installed MWBM products. The rule that makes it hard is one sentence:

> **One application must not remove the shared service if another application still relies on it (§12).**

### 8.2 The requirements

| Requirement | What it means |
| --- | --- |
| **Installation registration** | The service records that it was installed, by which product, at which version, at which path. |
| **Consumer registration** | Each application that intends to use the service registers as a consumer, with its `ClientApplication` identity (§21). Registration is not authorisation ([`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) section 6.4). |
| **Ownership and reference counting** | Removal is permitted only when the count of live registered consumers reaches zero. Uninstalling one product decrements; it never removes on its own authority. |
| **Service self-registration** | The service registers itself with the platform's own service mechanism, so that discovery does not depend on a convention every consumer must reimplement. |
| **Safe orphan detection** | A registration whose owning application is no longer installed must be detectable and reclaimable, because a stale registration that can never be decremented makes the service permanently unremovable — the mirror image of the failure §12 is trying to prevent. |

### 8.3 Two prohibitions

- **Do not invent a globally writable state directory.** §12 says to use platform-appropriate mechanisms rather than unsafe global mutable directories. A world-writable reference count is a state file any process can corrupt, and the failure mode is either an unremovable service or a service removed out from under a running transfer.
- **Do not infer a consumer from co-location, App Group membership or a code signature.** Those establish *which application this is*, not *that it depends on the service* ([`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) section 6.3). A reference count built on inference is a reference count nobody can audit.

### 8.4 What is not settled

The **installation mechanism** is unsettled, and it constrains the shape of everything above. Whether the Background Transfer Service is a per-user launchd agent registered through the platform's service-management framework, or a system-scope daemon, is **OG-4**. A daemon does not by itself require a PKG: on the macOS 15 deployment floor, `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled inside the application, with user approval and no installer package at all. A PKG — and the Developer ID Installer certificate and installer secrets that no surveyed repository was found to hold, which is why a sibling application removed its own PKG path — is needed only for deployment models that genuinely require one: managed or MDM rollout, or provisioning the service before the application is ever launched. **OG-4 is therefore a choice of deployment model rather than a question of whether a daemon may exist**, and it stays open because the installer path carries real provisioning work nobody has done. Agent-versus-daemon placement also does not by itself determine App Sandbox status. This document does not choose, and [`ARCHITECTURE.md`](ARCHITECTURE.md) section 6.4 requires the installation mechanism to sit behind a boundary so that either answer plugs in.

The **reference-counting design itself** is named as a design task and is not solved here; it is [`ARCHITECTURE.md`](ARCHITECTURE.md) open question 11.

---

## 9. When the installed service is too old (§126)

### 9.1 The worked case

```text
   Installed Agent        supports integration protocol  v2
   Host application       requires                       v4 or later

   Overlap                                               none
```

§126's sequence, in order, with the obligation each step carries:

| Step | Action | Obligation |
| --- | --- | --- |
| **1** | Determine whether the service can be **safely** updated. | "Safely" means: the service is not mid-transfer with work that would be lost, the update is one the service itself will perform (§125), and the user consents where consent is the platform's model. The host **asks**; it never replaces. See section 10.2. |
| **2** | Otherwise, use the compatible bundled runtime. | This is the §9 fallback and it is the normal outcome, not an error path. The advertised feature works. |
| **3** | Explain any missing enhanced background features. | The user is told what they lose — in practice, that the transfer will stop if they quit (section 11) — and not told that anything failed. |

> **Do not simply fail the entire advertised feature (§126).**

### 9.2 Rules

- **The refusal is typed and names both ranges** ([`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) section 4.2), so that step 1 can distinguish "too old" from "stopped" from "damaged". Those three have different correct responses and a generic connection error collapses them.
- **The same sequence runs when the host is the old one.** A host with an older protocol range than the installed service falls back to its own bundled runtime by exactly this path. Nothing about it is an error.
- **The explanation in step 3 is about capability, not about versions.** Users are told *this transfer will stop if you quit MeedyaConverter*, not *protocol v2 does not satisfy the required range of v4 or later*. Version numbers belong in diagnostics.

---

## 10. Update ownership (§124, §125)

### 10.1 An embedded runtime belongs to its host's installer (§124)

> **If the CloudMapped Runtime is shipped inside MeedyaConverter.app, MeedyaConverter's own update and install pipeline owns that embedded runtime. The runtime must not independently rewrite components inside another application's signed bundle (§124).**

The prohibition is absolute, and it has a hard technical reason as well as a governance one: modifying a file inside a signed application bundle invalidates that bundle's code signature. A runtime that updated itself in place would break Gatekeeper validation of the host application — turning a well-intentioned update into a host that will not launch.

| Rule | Detail |
| --- | --- |
| **The embedded runtime has no independent updater.** The `Updates/` module is compiled out, or inert, in an embedded deployment. | A host application ships a new runtime by shipping a new version of itself. |
| **The runtime never writes into any application bundle** — not the host's, not another MWBM application's, not CloudMapped Desktop's. | Writable runtime state lives in the host's own Application Support and container locations, never inside a bundle. |
| **CloudMapped ships the runtime to hosts as a versioned dependency**, and the host's release picks it up like any other dependency. | Which makes runtime adoption a host-side decision on the host's own schedule — the point of the separate version axes ([`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) section 3). |
| **The host's installer is responsible for the integrity of what it stages.** | There is good precedent to lift: a sibling application stages checksum-verified, pin-locked first-party helper binaries into its bundle's helpers directory, fails closed on a mismatch, and only then signs and notarises the whole bundle. That is the correct shape for an embedded runtime component. |

### 10.2 A shared service owns its own lifecycle (§125)

> **A shared CloudMapped Agent or Service manages its own approved update lifecycle. Host applications should negotiate compatibility rather than replacing the service ad hoc (§125).**

| Rule | Detail |
| --- | --- |
| **A host never installs, upgrades, downgrades, restarts or removes a shared service.** | It negotiates (section 9), and falls back if negotiation fails. |
| **A host may *request* that the service check for an update**, where the platform's model allows it; the service decides and performs it. | This is §126 step 1, and it is a request, never an action. |
| **The service's update path is its own**, subject to **OG-1** — the Sparkle appcast feed URL is unresolved, and a feed URL published in a signed binary must remain reachable effectively forever because it is only changeable through the update path itself. | Which is one more reason a host must not depend on the service being current. |
| **A service update never breaks a registered consumer without notice.** | Protocol floors are retired through the compatibility matrix in section 10.3, not by a service release. |

### 10.3 Compatibility testing is CI's job (§127)

§127 requires continuous integration to test the update matrix. It is listed here because it is the mechanism that makes sections 10.1 and 10.2 safe rather than aspirational:

| Case | What it proves |
| --- | --- |
| Current runtime → current client | The baseline. |
| **Old runtime → new client** | A host that has updated ahead of the installed service still works — the §126 path, exercised. |
| **New runtime → old supported client** | A service that has updated ahead of a host does not break it — the §125 promise, exercised. |
| Migration from older database and configuration versions | A durable journal and its configuration survive the update that §124 or §125 delivered. |
| Failure and rollback | An update that fails leaves a working system, in both ownership models. |

§210 additionally requires machine integration test clients for service discovery, runtime fallback, protocol negotiation, capability negotiation, endpoint listing, endpoint permission, job submission, progress, cancellation, application exit, durable completion, receipts, denied scope, and an incompatible shared runtime. Those are the tests that verify this document.

---

## 11. Durable handoff, and the honesty it requires (§19)

### 11.1 The flow

```text
   MeedyaConverter
         │  conversion completes
         ▼
   Submit TransferJob  ──────────►  CloudMapped Agent
         │                                │
         ▼                                │  transfer
   Receive job UUID                       ▼
         │                             Verification
         ▼                                ▼
   MeedyaConverter may exit            Committed
                                          ▼
                                   TransferReceipt
```

The host submits a `TransferIntent`, receives a `TransferJob` identifier, and may exit. The service carries the job through the journal states in §65 — surviving host exit, service restart and reboot — verifies it (§70), commits it safely (§29), and writes a `TransferReceipt` the host can retrieve by job identifier when it next runs ([`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) section 8.3).

### 11.2 The user-experience rule

> **Where no persistent agent is available, the host may continue using its embedded runtime — and the interface must clearly communicate if exiting would stop the operation (§19).**

This is a requirement, not a nicety. A progress indicator that looks the same in both modes teaches the user that quitting is safe, and then loses their transfer the one time it is not. What must be said:

| Situation | What the interface must convey | What it must not do |
| --- | --- | --- |
| **Mode B, background continuation available.** | The transfer will continue after the application is quit, and where to see its progress afterwards. | Overstate durability it has not confirmed — the claim is made only after `feature.backgroundContinuation` is confirmed present for this caller (§15). |
| **Mode A, in-process.** | Quitting will stop the transfer. Said plainly, before the user reaches for the close button, and again in the quit confirmation. | Show an identical progress interface with no difference; imply the transfer is "queued" when it is running in a process about to end. |
| **Mode B negotiated but the service is older and lacks continuation.** | The transfer is running here and quitting will stop it, and — separately and without alarm — that an enhanced background feature is unavailable (§126 step 3). | Present the version mismatch as a failure, or as something the user must fix. |
| **Any mode, transfer interrupted.** | What state the transfer is in and what will happen next. | Report a partial transfer as complete. Nothing downstream — no "delete local after verified transfer" — may act on an unverified result (§254). |

### 11.3 What the host holds afterwards

The job identifier is the whole contract. A host that exits holds a UUID; on next launch it queries job state with `transfer.read` and retrieves the receipt. It must not hold a live object reference, a file handle, an open connection or a cached progress value as its record of the job, because none of those survives the exit the feature exists to permit.

### 11.4 The honest position for the reference integration today

MeedyaConverter has none of this. Its uploads are an in-process task with no job store, no identifier handed back and no agent (section 2.1). Every part of §19 is new work for that application, and until it exists, every transfer it performs is Mode A and must say so.

---

## 12. Migrating an existing host application's cloud features (§28)

> **Do not blindly delete existing upload implementations (§28).**

§28's nine steps, in order, with what each means concretely for the one integration that has something to migrate.

| # | Step | What it means here |
| --- | --- | --- |
| **1** | **Inventory current provider functionality.** | Enumerate what actually ships: S3 with a hand-written signer and real multipart, Dropbox, Google Drive and OneDrive chunked-resumable uploads, and SFTP by way of the system `scp` binary. Record the thresholds, chunk sizes and retry rules each uses, because those are behaviour, not implementation detail. |
| **2** | **Identify app-specific behaviour.** | The post-encode action chain, destination resolution by profile identifier from two profile stores, the documented refusal to report success without a genuine success response, the bounded backoff applied only to specific retryable statuses while authorisation and conflict errors fail fast, and the split credential storage. Some of this is behaviour to preserve; some is a workaround CloudMapped removes. Which is which must be decided deliberately, per item. |
| **3** | **Compare to CloudMapped capabilities.** | Produce a matrix with three outcomes per behaviour: CloudMapped does this, CloudMapped does this differently, CloudMapped does not do this yet. The third column is a blocker list, and it must be empty before step 9. |
| **4** | **Create parity tests.** | Against the *inventory*, not against the incumbent implementation. **The trap is verification.** Today every upload result is constructed unverified; a parity test that asserts the current outcome would enshrine that as correct. Parity means "the file arrives at the same place with the same name and the same bytes", and CloudMapped additionally proves the last of those. Roughly a thousand lines of existing dedicated tests are a starting point, not the specification. |
| **5** | **Build the integration adapter.** | An adapter behind the existing post-encode action seam, translating a destination profile into an `Endpoint` and a `TransferIntent`. The host's own interface concepts stay; what changes underneath them is the executor of the work. Both implementations coexist at this step. |
| **6** | **Migrate provider plumbing.** | Move provider-by-provider, behind a switch, with the incumbent still present and still reachable. Never all five at once. |
| **7** | **Verify behaviour.** | Real runs against real destinations, with evidence pasted from those runs, per the project's definition of done. Includes the failure paths — interrupted uploads, expired credentials, quota exhaustion — because those are where the incumbent's careful behaviour lives. |
| **8** | **Deprecate duplicate code.** | Mark it, stop calling it, keep it. This step exists so that a regression found in production has somewhere to fall back to. |
| **9** | **Remove duplicate code only after a validated replacement.** | The last step, and the one that must not be pulled forward. "Validated" means steps 4 and 7 passed on real runs, not that the new path compiled. |

### 12.1 Two additional rules for this migration

- **Credentials are migrated by consent, never silently.** The import path is governed by §25 and specified in [`ENDPOINTS.md`](ENDPOINTS.md) section 8: user-initiated, per connection, fully disclosed, non-destructive, provenance-recorded, reversible, and never adopting a weaker storage form. The incumbent's store is split across two credential-store services, two user-defaults blobs and a file under its Application Support directory, and it has its own security migration in flight that the import must not disturb.
- **The authorisation change is user-visible and must be explained.** Replacing a hand-pasted access token with a real authorisation broker changes what the user does when connecting an account. That is an improvement, and it is also a change to a working workflow; it needs release notes, not a silent swap.

---

## 13. Sequencing: do not touch the reference integration yet (§209, §208)

### 13.1 The instruction

> **Use MeedyaConverter as a controlled proving ground once the CloudMapped Integration SDK is stable enough. Do not modify MeedyaConverter prematurely before the reusable contract is sound (§209).**

§209 is right, and the survey gives it a stronger reason than the brief does: that application does not have a gap waiting to be filled. It has approximately 7,356 lines of working, tested, continuously-integrated cloud transfer code. Modifying it before the contract is sound trades working software for unproven software, in the estate's most mature Apple codebase, for no user-visible gain.

### 13.2 What "sound enough to begin" means

The gate is not a feeling. Before any change lands in MeedyaConverter, all of the following must hold:

| Precondition | Why |
| --- | --- |
| `MockProvider` passes the full conformance suite (§231, [`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md)). | A contract with no conforming implementation has not been shown to be a contract. |
| A second provider has been written against the same contract, so `ProviderSpecificationVersion` can reach `1.0.0` ([`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) section 1.1). | A specification with exactly one implementation is a description of that implementation. |
| The integration protocol has a published version, and negotiation and capability negotiation are exercised by the §210 test clients. | Otherwise the host is integrating against something that can still change under it. |
| Verification works end to end, at the levels §70 defines, with evidence from real runs. | Verification is the entire reason for the migration (section 2.1). Migrating before it works would replace working unverified uploads with unproven unverified uploads. |
| The §28 parity matrix (step 3) has an empty "CloudMapped does not do this yet" column for the providers being migrated. | Step 9 cannot otherwise be reached. |
| The language and linkage question for non-Swift hosts is not a blocker for *this* host. | MeedyaConverter is Swift, so Mode A is a package link and [`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) open questions 1 and 2 do not gate it. They do gate the Rust hosts. |

### 13.3 The cross-repository procedure (§208)

When the gate is passed, §208 governs how the change is made across repositories:

1. Inspect the actual repository architecture — not its documentation, and not this document's summary of it.
2. Inventory existing storage functionality (which is §28 step 1, and must be re-run rather than assumed from the 2026-09-04 survey).
3. Create a cross-repository integration issue.
4. Define the compatible runtime and protocol requirements.
5. Integrate through the shared contract.
6. **Avoid source copying** — the failure mode this whole platform exists to prevent (§257).
7. Test.
8. Document.
9. Coordinate releases.

Step 9 is the one the four version axes make possible: MeedyaConverter's product release, the runtime version it embeds, and the protocol version it speaks move independently ([`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) section 3), so "coordinate" means agreeing a sequence rather than shipping simultaneously.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | Is the Background Transfer Service a per-user launchd agent or a system-scope daemon? On the macOS 15 floor `SMAppService.daemon(plistName:)` registers a bundled LaunchDaemon with user approval and no installer package, so this is a choice of deployment model rather than a blocker on daemons existing; a PKG — and the Developer ID Installer certificate and installer secrets that no surveyed repository was found to hold — is needed only for managed or MDM rollout, or for provisioning before first launch. The gate stays open on that provisioning work. | **OG-4** | The installation half of section 8, and — through it — whether background continuation survives a user logout, which is what section 11.2 promises users. |
| 2 | How is shared-service ownership reference-counted across multiple installed MWBM products, so that uninstalling one never removes a service another still uses (§12)? No house precedent was found to reuse: the survey found no IPC, client registration or scope model in any surveyed repository, and history beyond those repositories is unknown. | — | Section 8.2. Named as a design task, not solved. Also [`ARCHITECTURE.md`](ARCHITECTURE.md) open question 11. |
| 3 | What is the App Group identifier shared with MeedyaConverter? It is case-sensitive at codesign time and the estate already carries two bundle identifiers differing only by case. | **OG-6** | Whether the §25 import path in section 12.1 can read that application's credential store directly, or must fall back to a user-mediated export and import. |
| 4 | Can a Rust first-party host achieve Mode A at all, or is it limited to Modes B and C? If limited, the shared service becomes a dependency for its advertised features, which section 1 forbids. | — | Section 1 for MeedyaManager and any future Rust host. MeedyaConverter is unaffected. See [`INTEGRATION_SDK.md`](INTEGRATION_SDK.md) open questions 1 and 2. |
| 5 | Does MeedyaManager's existing consumer-OAuth-sync vocabulary and its three shipped cloud interface tabs map cleanly onto the protocol-first endpoint model (D-004)? | — | What integrating that application actually looks like. It has no advertised cloud feature to preserve (section 2.2), so the constraint is its existing interface contract rather than §6. Also [`ARCHITECTURE.md`](ARCHITECTURE.md) open question 12. |
| 6 | Where does a `TransferReceipt` live durably for a Mode A host, given that the runtime storing it is inside that host's own bundle and disappears with it? | — | The durability claim in section 11.3 for embedded deployments. Interacts with question 3. |
| 7 | What is the update path for the shared service, and what feed URL does it publish? A feed URL baked into a signed binary is only changeable through the update path itself, so an installed copy that cannot reach its original feed can never be updated again. | **OG-1** | Section 10.2, and therefore whether §126 step 1 — "determine whether the service can be safely updated" — has any mechanism behind it at all. |
| 8 | Does MeedyaConverter's team accept the migration sequence in section 13, and on what release schedule? §208 step 3 requires a cross-repository issue and step 9 requires coordinated releases; neither has been raised. | — | The start of section 13. Nothing in CloudMapped's own Foundation work. |
