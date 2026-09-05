# CloudMapped Architecture

This document governs the shape of CloudMapped: the split between the technology platform and the desktop product, the layers the platform is built from and the direction dependencies are permitted to run between them, the three ways the runtime may be consumed, the transfer pipeline every operation passes through, the capability model that decides what an operation is allowed to do, the process and privilege boundaries, the initial source layout, and the type vocabulary that all later code and documentation must use. No CloudMapped product code exists yet; everything below is normative specification written in the future voice, and nothing in it should be read as describing something that has been built.

---

## 1. Product and platform (§4)

Two things are being built at once and the documentation must never conflate them.

| | CloudMapped Technology Platform | CloudMapped Desktop |
| --- | --- | --- |
| **What it is** | The reusable runtime: endpoint model, provider implementations, transfer engine, sync engine, verification, routing, scheduling, bandwidth policies, concurrency, provider rate limiting, encryption transforms, credential abstractions, external executors, persistent transfer jobs, the integration protocol. | The first-party macOS end-user product: native desktop UI, File Provider integration, account management, sync management, transfer dashboard, advanced settings, device management, diagnostics, global configuration. |
| **Who consumes it** | CloudMapped Desktop, CloudMapped CLI, the CloudMapped Agent and Service, MeedyaConverter, MeedyaManager, future MWBM applications. | End users. |
| **Ships when** | Continuously, as a versioned runtime and SDK (§13). | As a signed, notarised macOS application (§128). |

The rule that follows from this, and that every other CloudMapped document is written against:

> **CloudMapped Desktop is one first-party consumer of the CloudMapped Runtime. It is not the runtime, and it is never a prerequisite for another application's advertised storage feature (§6, §256).**

A reviewer should be able to delete CloudMapped Desktop from the design entirely and still have a coherent, shippable platform. If a piece of platform behaviour cannot be described without referring to the desktop UI, it has been placed in the wrong layer.

---

## 2. Layered architecture (§5, §262)

### 2.1 The corrected layer diagram

§5's diagram draws Core, Runtime and Integration SDK as three siblings and then hangs every consumer off all three at once, which does not say which layer depends on which. §262 draws the same picture with Core containing providers, transfer/sync, routing, verification, policy and security. The corrected form below preserves both readings and adds the one thing neither shows: **which way the arrows point**.

```text
                ┌──────────────┬───────────────┬──────────────────┬─────────────────┐
   CONSUMERS    │ CloudMapped  │ CloudMapped   │ MeedyaConverter  │ Other MWBM apps │
                │ Desktop      │ CLI           │ MeedyaManager    │ (future)        │
                └──────┬───────┴───────┬───────┴────────┬─────────┴────────┬────────┘
                       │               │                │                  │
                       │               │                ▼                  ▼
                       │               │        ┌───────────────────────────────────┐
   INTEGRATION         │               │        │  CloudMapped Integration SDK      │
   SDK                 │               │        │  protocol contract · client ·     │
                       │               │        │  Meedya connector (D-003)         │
                       │               │        └────────────────┬──────────────────┘
                       ▼               ▼                         ▼
                ┌───────────────────────────────────────────────────────────────────┐
   RUNTIME      │  CloudMapped Runtime                                              │
                │  composition root · persistence · credential stores · scheduling  │
                │  concurrency · bandwidth · executors · background continuation ·  │
                │  updates · diagnostics · licensing · remote-policy client         │
                └───────────────────────────────┬───────────────────────────────────┘
                                                ▼
                ┌───────────────────────────────────────────────────────────────────┐
   CORE         │  CloudMapped Core                                                 │
                │  endpoint model · provider protocol · capability algebra ·        │
                │  transfer & sync model · route planning · policy evaluation ·     │
                │  verification strategy · journal state machine · security types   │
                └───────────────────────────────────────────────────────────────────┘
```

An arrow means *depends on*. Arrows only ever point downward. There is no arrow from Core to Runtime, from Core or Runtime to the Integration SDK, or from any layer to any consumer.

### 2.2 What each layer is

| Layer | Definition | May depend on | Must not contain |
| --- | --- | --- | --- |
| **CloudMapped Core** | The platform-neutral domain model and the algorithms over it. Pure in the sense that it decides *what should happen* and returns that decision as data. It defines the provider protocol but implements no provider transport; it defines verification strategies but performs no reads; it defines the journal state machine but owns no database. | The standard library and platform-neutral primitives only. | UI, process management, subprocess spawning, filesystem or network I/O ownership, Keychain access, any Meedya-specific type, any macOS-only assumption (§206). |
| **CloudMapped Runtime** | The composition root that turns Core's decisions into effects. It owns persistence, the durable transfer journal (§65), credential storage and resolution, the scheduler, concurrency and bandwidth budgets, provider transports, the executor set (§101), background continuation, updates and diagnostics. It is what is embedded in Mode A, hosted in Mode B and driven in Mode C. | Core, and platform frameworks. | UI, and any knowledge of a specific consuming application beyond a `ClientApplication` identity (§21). |
| **CloudMapped Integration SDK** | The stable, versioned surface a consuming application links against. It presents one logical API (§8) that resolves either to an in-process bundled Runtime or to a shared service over authenticated IPC, and the caller's business logic cannot tell which. It also houses the Meedya connector (D-003). | Core and Runtime, and the integration protocol. | Provider transports of its own, credential material, or any behaviour that differs by resolution mode. |
| **Consumers** | CloudMapped Desktop, CloudMapped CLI, the Agent and Service host processes, MeedyaConverter, MeedyaManager, future MWBM applications. | The Integration SDK; first-party CloudMapped processes may additionally link the Runtime directly. | Provider plumbing of their own (§257). |

### 2.3 Dependency direction is a hard rule (§207)

§207 states the permitted direction explicitly, and this document restates it as a rule that reviews must enforce:

```text
        Meedya Applications
                 │  depends on
                 ▼
      MeedyaSuite-core Connector
                 │  depends on
                 ▼
        Integration Contract
                 │  depends on
                 ▼
       CloudMapped Technology
```

The forbidden inversion is:

```text
            CloudMapped
                 │
                 ▼
          MeedyaSuite-core        ✗  for core storage functionality
```

Practically: no file under Core or Runtime may import, name, special-case or branch on anything from the Meedya product family. The connector knows about CloudMapped; CloudMapped does not know about the connector. A grep of Core and Runtime for Meedya-family identifiers must return nothing, and that check belongs in CI.

### 2.4 Why the connector lives here, not in MeedyaSuite-core (D-003)

§16 proposed a `meedya-cloudmapped` crate inside MeedyaSuite-core carrying service discovery, the integration protocol, job submission, job status, transfer receipts and endpoint selection. Decision **D-003** places that connector in CloudMapped's own `IntegrationSDK/` instead. The reasons are drawn from the verified survey of that repository, not from preference:

- **§207 already mandates it.** The correct direction is CloudMapped Technology ← Integration Contract ← MeedyaSuite-core Connector ← Meedya applications. A connector living inside core, with core as the shared dependency of the Meedya apps, points the arrow the wrong way for core storage functionality.
- **Every responsibility on §16's list is an I/O side effect**, and MeedyaSuite-core's own written principle 2 is *"results only, not side effects — crates return data; consumers handle I/O."* Principle 4 forbids app-specific logic in core crates.
- **There is no abstraction to slot into.** That workspace's `providers` module defines *metadata* providers with `search` and `lookup`, and capability flags such as music search, cover art and lyrics. There is nothing resembling put, get, list, delete or stat, and an exhaustive search of the workspace for storage vocabulary returns zero functional hits. The module name invites the misreading; the trait cannot express a storage provider.
- **No crate there is named after a sibling product.** All nine follow `meedya-<capability-domain>`.
- **It would reach no Swift application.** The Swift bindings are two placeholder READMEs; the workspace's own API documentation states that MeedyaConverter cannot currently consume it. There is also no publishing or release process, only branch snapshots.
- **Blast radius.** Both real consumers depend on core with the full feature set, so a connector crate would enter both dependency graphs whether used or not, and every CloudMapped change would require manual revision bumps in two repositories.

§16's *exclusion* half remains correct and is retained: MeedyaSuite-core must not contain independent implementations of S3, FTP, SFTP or WebDAV. If core is ever touched for CloudMapped's benefit, it is limited to pure data types under that repository's documented new-crate procedure, with an issue opened there first.

---

## 3. Consumption modes and runtime resolution

### 3.1 The three modes (§7)

| Mode | Name | What it is | Who uses it | Guarantee |
| --- | --- | --- | --- | --- |
| **A** | Embedded / bundled runtime | The host application ships the Runtime modules it needs and executes transfers in its own process. | The default for first-party MWBM applications. | Works with no CloudMapped installation present (§6). |
| **B** | Shared Agent / Service | The host submits a durable job to a compatible CloudMapped background service, receives a job identifier, and may exit while the transfer continues (§19). | Any consumer, when a compatible service is present. | An optimisation, never a dependency (§9). |
| **C** | Standalone headless runtime / CLI | The Runtime driven with no desktop UI, for automation, servers, scripts, other MWBM software and future NAS deployments (§115–§118). | Operators, scripts, CI, future server deployments. | Full functional parity for non-UI operations. |

### 3.2 Resolution and fallback (§8, §9)

Every consumer resolves its execution mode through the same decision, and the outcome is invisible to the caller's business logic:

```text
              Need a CloudMapped-powered transfer
                              │
                              ▼
            Is a compatible shared service present?
              (running · protocol-compatible ·
               capability-sufficient · healthy)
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

The fallback is the point of the design, not an error path. §9 requires that a shared service which is missing, stopped, incompatible, damaged or too old degrades the consumer to its bundled runtime rather than breaking it. Two consequences bind the implementation:

- **Every host application must bundle enough approved CloudMapped functionality to fulfil its own advertised features independently.** The shared service supplies efficiency, persistence, shared state and background continuation — never basic launch-time functionality.
- **The UX must state the difference honestly.** Where no persistent agent is available and the host is running the transfer in-process, the interface must make clear that quitting the application stops the operation (§19). It must not imply background continuation it cannot deliver.

Discovery, registration, upgrade, ownership and uninstall of a shared service are a genuine hazard (§12). A single application must never remove a service another application still depends on; reference-counted consumer registration through platform-appropriate mechanisms is the intended approach, and inventing a globally writable state directory is forbidden.

### 3.3 The bundled runtime is modular (§10)

A host application must not have to ship the whole product to get one capability. Runtime composition is by module, build feature or optional component, chosen to minimise binary size, attack surface and dependency count. Taking MeedyaConverter as the worked example, and correcting §7 and §10 against what that application actually contains today:

| Included | Excluded |
| --- | --- |
| Endpoint model, transfer engine, verification, rate limiting, retries, S3 transport, SFTP transport. | CloudMapped Desktop UI, File Provider extension, menu bar, drive-mount UI, device-sync UI, unrelated provider modules. |

§6, §7 and §10 list WebDAV among the capabilities MeedyaConverter already advertises. The verified survey of that repository found no WebDAV implementation, no Bunkr and no rclone; S3 (with a hand-written SigV4 signer and real multipart) and SFTP are what actually ship. WebDAV therefore belongs on CloudMapped's provider roadmap (§31) but not in the module set justified by MeedyaConverter's existing promises. The same survey found that **verification does not exist** in that codebase — every upload result is constructed unverified and the cloud module contains no checksum code — which is precisely why verification is a Runtime responsibility here and not something a consumer is expected to bolt on.

### 3.4 Four version axes (§13, §14, §15)

These are separate numbers and must not be coupled:

| Axis | Meaning |
| --- | --- |
| CloudMapped Product Version | The version of a shipping product, for example CloudMapped Desktop. |
| CloudMapped Runtime Version | The version of the embedded or hosted runtime. |
| Integration Protocol Version | The negotiated wire contract between a consumer and a runtime. |
| Provider Specification Version | The contract a provider implementation conforms to (§32, §153). |

Consumers negotiate a protocol version from an overlapping supported range (§14), so CloudMapped can evolve without forcing every MWBM application to release simultaneously. Protocol compatibility alone is insufficient: a consumer must additionally query `RuntimeCapability` values such as `provider.s3.upload`, `feature.remoteChecksum`, `feature.backgroundContinuation`, `feature.serverSideCopy`, `feature.encryptedDestination` and `feature.deltaTransfer`, and enable or disable its own interface from the answers (§15).

---

## 4. The core transfer pipeline (§29)

Every transfer, sync operation, provider-to-provider copy and device-to-device move passes through the same pipeline. The pipeline is defined in Core; the Runtime supplies the effects at each stage.

```text
  SOURCE ENDPOINT
        ↓          resolve identity, permissions and stability of the source
  TRANSFER / SYNC INTENT
        ↓          a declarative, serialisable statement of desired outcome
  CAPABILITY + POLICY EVALUATION
        ↓          EffectiveCapability = provider ∩ platform ∩ entitlement ∩ policy
  ROUTE PLANNER
        ↓          choose the cheapest safe route the capability set permits
  EXECUTION BACKEND
        ↓          the selected TransferExecutor performs the work
  OPTIONAL TRANSFORMS
        ↓          encryption, compression, chunking, hashing, filename mapping
  DESTINATION ENDPOINT
        ↓          write, with idempotent retry semantics
  VERIFICATION
        ↓          prove the bytes arrived intact, to the requested strength
  SAFE COMMIT
                   only now is the operation durable and its effects visible
```

| Stage | Owns | Notes |
| --- | --- | --- |
| **Source endpoint** | Resolving an `Endpoint` to a concrete readable source; establishing source stability. | On macOS, a file being actively written must pass `ACTIVE → QUIESCING → STABLE → UPLOADABLE` using native coordination and version mechanisms. A fixed delay is explicitly not acceptable (§47). |
| **Transfer / sync intent** | A declarative `TransferIntent`: what outcome is wanted, not how to achieve it. | Must be serialisable and portable (§177), and must be expressible by a host application that knows nothing about executors (§27). |
| **Capability and policy evaluation** | Computing `EffectiveCapability` (section 5) and running preflight (§64). | Preflight validates source stability, authentication, entitlement, policy, provider status, size, filename, quota, destination, duplicate policy, encryption key and local temporary space before any bytes move. |
| **Route planner** | Selecting a route from the permitted set. | Preference order (§85): provider-native server-side copy, provider remote ingest, secure direct server-to-server, direct peer-to-peer, encrypted relay, local relay. Weighed against capability, security, privacy, speed, cost, bandwidth, data residency and verification support, and steered by the user's route preference (§86). Dry-run must use the real planner (§81). |
| **Execution backend** | Performing the operation via a `TransferExecutor`. | The executor set (§101) is `NativeExecutor`, `RcloneExecutor`, `RsyncExecutor`, `FXPExecutor`, `ProviderServerSideExecutor`, `PeerToPeerExecutor`, `RelayExecutor`. Which one ran is CloudMapped's business alone (§27) — see section 6. |
| **Optional transforms** | The transform pipeline (§98): encryption, compression, chunking, hashing, filename mapping, future deduplication. | Encryption is a transform, never a separate encrypted provider implementation (§93). Only justified transforms are implemented. |
| **Destination endpoint** | The write, and its idempotency strategy. | Every retry-sensitive operation needs a reconciliation strategy; uncertain operations are never blindly repeated (§66). |
| **Verification** | Proving arrival at the requested strength: automatic, basic, standard, strong or maximum (§70). | Evidence may include size, a meaningful ETag, MD5, SHA, CRC, a provider checksum, a remote hash or a read-back. Failure enters the repair sequence (§71): confirm the source is unchanged, identify the affected segment, attempt partial repair, otherwise safe full retry, verify, bounded retries, terminal failure. |
| **Safe commit** | Making the result durable and only then visible; emitting a `TransferReceipt` (§20). | Nothing downstream — no "delete local after transfer", no sync-state advance — may act on an unverified result. This is the mechanical expression of the non-negotiable in §254: never sacrifice user data to preserve the illusion of seamless sync. |

The whole pipeline is journalled. `TransferJob` state is persisted through the states in §65 — queued, validating, waitingForPolicy, waitingForNetwork, waitingForSourceStability, transferring, finalising, verifying, committing, committed, paused, retryableFailure, terminalFailure, cancelled — and must survive UI crash, service restart, worker restart, reboot and network loss.

---

## 5. The capability model (§35, §36)

### 5.1 Four independent layers

CloudMapped keeps four questions separate and never collapses them into one boolean.

| Layer | Question it answers | Source of truth | Changes when |
| --- | --- | --- | --- |
| **ProviderCapability** | Can this provider, at this API version, do this at all? | The `ProviderManifest` and the provider implementation (§32, §35). | A provider implementation or its upstream API changes. |
| **PlatformCapability** | Can this build, on this operating system, in this process, do this? | The compiled runtime and its host process. | Distribution channel, deployment floor, sandbox status, module set. |
| **UserEntitlement** | Does this user or application possess the licence entitlement? | The licensing subsystem (§140–§144), with an offline last-known state (§144). | Purchase, expiry, plan change. |
| **RemotePolicy** | Is this operationally available right now, as a matter of MWBM policy? | The remote policy client (§145–§148). | An operator toggles a flag, disables a provider or trips a kill switch. |

§146 is the discipline that keeps them apart: policy answers *is this operationally available*, licence answers *does this user possess the entitlement*. A provider disabled by policy and a provider the user has not paid for are different states with different user-facing messages, and conflating them produces support tickets nobody can diagnose.

### 5.2 The intersection

```text
      ProviderCapability
    ∩ PlatformCapability
    ∩ UserEntitlement
    ∩ RemotePolicy
    ─────────────────────
    = EffectiveCapability
```

Rules that follow:

- **`EffectiveCapability` is computed, never stored as the primary record.** It is derived on demand from the four inputs, and any change to any input invalidates it.
- **Every layer answers per capability name**, not globally. A layer may answer allow, deny, or unknown for a given name; the intersection is over allows.
- **All user-facing behaviour derives from `EffectiveCapability`**, including which controls a consuming application shows (§15). A control the effective set does not permit is not shown disabled with a shrug — it carries the reason from the layer that denied it (§83).
- **An unknown from RemotePolicy resolves to last-known-good, then to compiled defaults (§148)** — never to an unbounded allow, and never to a hard stop that a network outage can trigger. An MWBM infrastructure outage must not break safe existing operations. The house precedent for this shape is a client that caches stickily on disk with no expiry, fails open on a missing key, fails silently on a fetch error, and forces a small set of ungateable keys back on so that a hostile or corrupt payload cannot make the fleet both blind and un-patchable.
- **RemotePolicy is data, never instructions (§147).** It may narrow a capability set, adjust limits within a defined schema and carry a notice string. It may never cause CloudMapped to delete local data, export keys or credentials, or execute anything. Any design in which a policy payload is *interpreted* rather than *matched against a fixed schema* has become the command channel §147 forbids.

The verified survey found that the intended policy backend supports two of the ten capabilities §145 lists on its released branch, and that response signing, conditional polling and staged rollout exist only on an unmerged branch which also moves the production hostname; that branch's signing is symmetric HMAC with a key that ships inside the binary, so it authenticates the channel and not the policy author. §148's word "validated" is therefore not currently satisfiable. This is **open gate OG-2** and this document does not settle it. The architectural consequence to design for now is that the `RemotePolicy` layer must be a clean seam with a compiled-default implementation that works with no server at all.

### 5.3 Limits are separate from capabilities (§37–§39)

A capability says *whether*; a limit says *how much*. Limits — maximum file size, chunk size, concurrency, request rate, timeouts — are carried by `ProviderPolicy` and resolved by a precedence model. The third tier of that precedence, a remote compatibility override, has no typed field to live in on the current backend and would have to ride in an unschematised metadata blob that CloudMapped alone would interpret. That is **open gate OG-3** and it is not settled here; the architecture must keep the limit-resolution seam explicit so that whichever answer is chosen plugs into one place.

---

## 6. Process architecture and least privilege (§106, §112)

### 6.1 Two process layers (§106)

| Layer | Scope | Responsibilities |
| --- | --- | --- |
| **User Session Agent** | The logged-in desktop session. | File Provider domain lifecycle, UI-linked interactions, notifications, menu bar, user-visible prompts. |
| **Background Transfer Service** | Longer-lived, potentially independent of an interactive login (§107). | Sync, transfers, schedules, retries, first-party application jobs, verification, provider-to-provider operations, device sync. |

Alongside these sits the **File Provider extension**, which macOS hosts in its own sandboxed process on the system's terms, and which is user-session scoped where the operating system requires (§108).

### 6.2 The privilege rule (§111–§114)

- **Nothing runs as root or SYSTEM** (§112). Privileged operations, if any prove necessary, are isolated into the smallest possible component rather than raising the privilege of the engine.
- **User credentials and service credentials are distinct** (§111). Background execution never justifies bypassing Keychain or equivalent user security protections.
- **Jobs record their provenance** (§113): owning user, submitting application, credential scope, source permission, destination grant.
- **IPC is authenticated and local** (§114): XPC on macOS, Unix-domain sockets or named pipes elsewhere. An unauthenticated localhost management server is forbidden, and the ability to open a socket is not identity (§21).
- **Client applications hold scopes, not keys to everything** (§22): `endpoint.list`, `endpoint.use`, `transfer.submit`, `transfer.read`, `transfer.cancel`, `share.create`, `provider.metadata.read`. A host application must never be able to retrieve provider passwords, read all stored credentials, modify unrelated sync jobs or delete arbitrary remote data. Credentials are shared as an `EndpointGrant` plus a `CredentialReference` — never as copied secret material (§24).

### 6.3 The subprocess boundary (D-007)

This is the sharpest architectural constraint in the whole design, and it is forced by the platform rather than chosen.

**The real constraint.** It is tempting to state this as "App Sandbox and `Foundation.Process` are incompatible". That is false, and an independent review caught it before it reached the code. It took a second review to correct the reasoning that replaced it, which leaned on library validation blocking third-party binaries — also false, for the reason given in point 2 below. A sandboxed application *may* execute a helper it ships inside its own bundle, and a helper signed with `com.apple.security.inherit` runs under the parent's sandbox. What actually binds CloudMapped is narrower than either of those framings, and still sufficient to force the same answer:

1. **An inherited sandbox does not carry runtime access with it.** `com.apple.security.inherit` transfers the parent's **static** entitlements. It does not transfer the dynamic access the parent acquired at runtime: a security-scoped bookmark the user granted, and user-selected file access, do not reach the child automatically. They must be handed over **explicitly** — by passing an open file descriptor, or a bookmark the child resolves for itself. So an rclone subprocess is not intrinsically blind; but giving it sight of exactly the right files is real engineering that has to be designed, budgeted and tested, not a free consequence of inheriting.
2. **Library validation governs loading, not launching.** Library validation controls the libraries and frameworks loaded *into* a process; it does not control whether a process may *launch* a separate executable. A separately launched helper is its own process with its own signature, so third-party provenance **alone** requires no entitlement exception. Where an exception is genuinely needed — `cs.disable-library-validation`, `cs.allow-unsigned-executable-memory`, `cs.allow-dyld-environment-variables` — it must be justified **per helper**, against what that helper actually loads into itself. A sibling application in this estate sets those entitlements in its directly distributed build; that evidences *its* configuration and *its* needs. It does not establish a general necessity, and it does not prove that bundling such a binary for the App Store is categorically impossible. What decides the App Store question is what a specific helper loads and what review permits (point 4), not the fact that someone else built it.
3. **A File Provider extension is an app *extension*, not an app.** Its sandbox is tighter than an application's, and its lifecycle is short and system-managed: the system starts and stops it around demand. That is a poor host for supervising a long-running transfer subprocess even where the entitlements would permit one.
4. **App Store review adds further restriction** on shipping and executing bundled executables, independent of the technical sandbox.

§128 prefers the sandbox where practical. §44 requires a File Provider extension, and that extension **must** be sandboxed — the system will not host it otherwise. §229 places an rclone executor in the tree, and an rclone executor is by definition a subprocess. The tension is real; it is simply not the blunt incompatibility it is often described as.

**The resolution.** Decision **D-007** places the subprocess boundary on the seam §106 already draws, so no new boundary is invented:

| Component | Sandboxed | May spawn a subprocess | Executors available |
| --- | --- | --- | --- |
| **File Provider extension** | Yes, mandatory. | **Never.** | Native Swift only. |
| **User Session Agent** | Yes. | No. | Native Swift only. |
| **Background Transfer Service** | Distribution-dependent. | Only in Direct-distribution builds. | Native Swift always; `RcloneExecutor` permitted only here, only in Direct builds. |
| **CLI (Mode C)** | Not sandboxed. | **No** — asks the Transfer Service to run rclone. | Native Swift in-process; rclone only via the Service. |
| **Embedded runtime in a host application (Mode A)** | Inherits the host's sandbox status. | **No** — asks the Transfer Service to run rclone. | Native Swift is the only universally available set. |

> **Corrected 2026-09-05.** These two rows previously said the CLI and an
> opted-in host *may* spawn a subprocess. [ADR-0008](adr/0008-subprocess-boundary-and-sandboxing.md)
> says they may not, `PROJECT.md`'s D-007 row says the same, and ADR-0008 itself
> records having been corrected on precisely this point — this document was not
> updated to match. Anybody planning from the old rows would have built a second
> place that supervises a child process, drains its output, notices when it
> stalls, cleans up after it and holds resolved credentials while it runs. One
> place owning that is the whole reason for the rule.

**Native Swift executors are the default everywhere.** rclone is an optimisation available in one process in one distribution channel, never a dependency. The platform must be fully functional with `RcloneExecutor` compiled out entirely.

**No consumer may observe the difference (§27).** A host application requests *transfer this item to endpoint X*; it never requests *run rclone with these flags*. The executor that ran appears in the `TransferReceipt` as provenance (§20) and nowhere in the request path. This is what permits rclone to be replaced, or a native provider implementation to supersede it, without touching a single consuming application.

**If rclone is bundled it is bundled strictly (§102, §104):** a known version, a known bundled location, a verified hash or signature, no public remote-control API, restricted IPC, and ephemeral credentials and configuration that never persist to disk in cleartext. The first executable found on `$PATH` is never trusted. This is a deliberate divergence from the house pattern in a sibling repository which adopts PATH-discovered binaries as a stated product goal; CloudMapped moves user data, so the strict posture stands and that repository's dependency manager cannot be reused unmodified.

### 6.4 Service installation is not settled

§107 requires transfer and sync to be capable of running with no user interactively logged in. Whether that is satisfied by a per-user launchd agent registered through ServiceManagement, or by a system-scope LaunchDaemon, is undecided. What is *not* in doubt is that a LaunchDaemon can exist at all without an installer: on the macOS 15 deployment floor (D-006), `SMAppService.daemon(plistName:)` registers a LaunchDaemon **bundled inside the application**, subject to user approval, with no installer package of any kind. A PKG — and therefore a Developer ID Installer certificate — is required only for deployment models that genuinely need one: managed or MDM rollout, and provisioning the service before the application has ever been launched. No Developer ID Installer certificate or `APPLE_INSTALLER_*` secrets were found in any surveyed repository, and a sibling repository removed its PKG path; what exists elsewhere in the organisation's history is unknown.

**Open gate OG-4** is therefore **narrowed, not closed**: it is a choice of *deployment model*, not a question of whether a background daemon may exist. It stays open because the installer path, if chosen, carries real provisioning work that nobody has done, and this document does not choose. Two consequences bind the architecture regardless of the answer. First, agent-versus-daemon placement does not by itself determine App Sandbox status — the sandbox question in section 6.3 is settled on its own terms, not by where the Service is registered. Second, the Service's installation mechanism must sit behind a boundary so that either answer can be adopted without redesigning the process model.

---

## 7. Initial source layout

### 7.1 Why §229's layout cannot be built as written (D-005)

§229 proposes a flat tree with `App/` and `FileProviderExtension/` as sibling directories, which reads as a pure SwiftPM package in the style of the most mature Apple codebase in the estate. **SwiftPM cannot build app-extension targets.** The moment §44's File Provider extension is in scope, the pure-SwiftPM layout is unavailable. Decision **D-005** therefore adopts XcodeGen: a `project.yml` committed to git, and a generated `.xcodeproj` that is gitignored. Precedent exists in two sibling repositories. This is forced, not preferred.

### 7.2 Recommended layout

```text
CloudMapped/
├── project.yml                     # XcodeGen source of truth — committed
├── CloudMapped.xcodeproj/          # generated — gitignored (D-005)
├── Package.swift                   # the library half, buildable without Xcode
├── Configs/                        # xcconfig layering, one per configuration
│
├── Sources/                        # everything SwiftPM can build and test
│   ├── CloudMappedCore/
│   │   ├── Models/
│   │   ├── Endpoint/
│   │   ├── Providers/              # the provider protocol, not transports
│   │   ├── Transfer/
│   │   ├── Sync/
│   │   ├── Routing/
│   │   ├── Policy/
│   │   ├── Security/
│   │   └── Logging/
│   │
│   ├── CloudMappedRuntime/
│   │   ├── Persistence/
│   │   ├── Credentials/
│   │   ├── Scheduling/
│   │   ├── Executors/
│   │   │   ├── Native/             # the default everywhere (D-007)
│   │   │   └── Rclone/             # Direct builds, Service process only
│   │   ├── Transforms/
│   │   ├── Updates/
│   │   ├── Licensing/
│   │   └── Diagnostics/
│   │
│   ├── CloudMappedIntegrationSDK/
│   │   ├── Protocol/               # the versioned wire contract
│   │   ├── Client/                 # resolution, negotiation, fallback (§8)
│   │   └── Connectors/
│   │       └── Meedya/             # D-003 — lives here, not in core
│   │
│   ├── Providers/
│   │   ├── MockProvider/           # built first (§231)
│   │   └── BunkrProvider/          # gated by OG-5
│   │
│   └── CloudMappedCLI/
│
├── Apps/                           # Xcode-only targets
│   ├── Desktop/
│   ├── FileProviderExtension/      # sandboxed, never spawns (D-007)
│   ├── Agent/
│   └── Service/
│
├── Tests/
├── IntegrationTests/
├── UITests/
├── docs/
│   └── adr/                        # NNNN-slug.md, superseded never deleted (D-008)
├── scripts/
├── .github/
├── .claude/
├── .openai/
└── .codex/
```

### 7.3 Where this departs from §229, and why

| Departure | Reason |
| --- | --- |
| `project.yml` plus a gitignored `.xcodeproj`, rather than a pure package. | D-005 — SwiftPM cannot build app-extension targets and §44 requires one. |
| `Shared/` replaced by `CloudMappedCore/` and `CloudMappedRuntime/`. | §229's single `Shared/` bucket cannot express the Core/Runtime boundary that §5, §233 and §262 all require. Naming the two modules makes the dependency rule mechanically checkable. |
| `App/`, `FileProviderExtension/`, `Agent/`, `Service/` grouped under `Apps/`. | These are Xcode targets; everything under `Sources/` must remain buildable and testable with SwiftPM alone so that CI can run the library test suite without an Xcode project. The directory split makes that boundary visible. |
| `Executors/Rclone/` sits inside the Runtime rather than as a top-level peer of `Executors/Native/`. | D-007 — rclone is a build-flagged, single-process, single-distribution-channel component, not a co-equal backend. Placing it at the top level would misrepresent its status. |
| `Transforms/` added. | §93 and §98 make encryption a transform in the pipeline; it needs a home and must not become a parallel set of encrypted provider implementations. |
| `docs/adr/` added. | D-008 — §189 mandates ADRs, no sibling repository has any, and the tooling writes none, so CloudMapped establishes the convention. |
| `MockProvider` listed before `BunkrProvider`. | §231 requires a deterministic mock before anything depends on Bunkr, and Bunkr's scope and terms-of-service position is unassessed (**OG-5**). |

Settled build inputs: the deployment floor is macOS 15 with any newer design language adopted behind availability gates (D-006); the bundle identifier prefix is `ltd.mwbmpartners.cloudmapped`, with `.fileprovider`, `.agent` and `.service` extensions. The App Group identifier shared with MeedyaConverter is **not** settled (**OG-6**), and the Apple Developer Team ID has not been supplied (**OG-7**); neither blocks scaffolding, both block signing.

---

## 8. Architectural type vocabulary (§230)

These names are the project's naming contract. Later code, ADRs and documents use these words for these meanings and no others.

| Type | One-line definition |
| --- | --- |
| `ProviderCapability` | What a specific provider implementation can do at its current API version (§35). |
| `PlatformCapability` | What this build, on this operating system, in this process can do — including sandbox status and compiled-in modules. |
| `UserEntitlement` | What the user's or application's licence grants (§140–§144). |
| `RemotePolicy` | What MWBM operationally permits at this moment, as data and never as instructions (§145–§148). |
| `ProviderManifest` | A provider's static self-description: stable identifier, display name, icon, type, authentication, terminology, capabilities, limits, retention, support URL, implementation version, API provenance, provider-specification version, health and support status (§32). |
| `ProviderPolicy` | The operational rules scoped to one provider — limits, rate ceilings, concurrency, support state — resolved through the limit-precedence model (§37–§39). |
| `Endpoint` | An addressable source or destination for a transfer: local filesystem, provider, remote server, CloudMapped device or service (§30). |
| `EndpointGrant` | A scoped, inspectable, revocable authorisation for a named client application to use a specific endpoint (§22–§24). |
| `AccountConnection` | An authenticated relationship with a provider account, carrying identity and connection state but never secret material (§42, D-004). |
| `CredentialReference` | An opaque handle to a secret held in an operating-system credential store; it is passed around in place of the secret, which is never copied (§24, §117). |
| `RemoteItem` | A file, folder or container as it exists at a provider, with provider-native identity. |
| `ContentVersion` | The identity of an item's bytes at a point in time, used for change detection and File Provider content versioning (§44, §72). |
| `MetadataVersion` | The identity of an item's metadata at a point in time, versioned independently of its content (§44). |
| `TransferJob` | The durable, addressable unit of work a user or application submits; it survives process and machine restarts and carries the journal state (§19, §65). |
| `TransferOperation` | A single step within a job — one upload, one part, one verification pass — with its own idempotency strategy (§66). |
| `TransferExecutor` | The swappable engine that performs an operation: native, rclone, rsync, FXP, provider server-side, peer-to-peer or relay (§101). |
| `TransferReceipt` | Durable evidence of a completed job: job identifier, client application, source identity and content generation, destination endpoint and remote identifier, size, route, executor, verification method, checksum, start, completion and result (§20). |
| `RoutePlanner` | The component that selects a route for an intent from the routes the effective capability set permits, weighing capability, security, privacy, speed, cost, bandwidth, residency and verification (§85, §86). |
| `ClientApplication` | The authenticated identity of a process consuming a shared runtime: client identifier, display name, publisher, version, requested scopes, protocol version (§21). |
| `ClientScope` | One named permission a `ClientApplication` may hold, such as `transfer.submit` or `endpoint.use` (§22). |
| `RuntimeCapability` | A queryable feature string a runtime advertises so a consumer can shape its own interface from real capability (§15). |
| `IntegrationProtocolVersion` | The negotiated wire-contract version between a consumer and a runtime, ranged and negotiated rather than pinned (§13, §14). |

Four further names are fixed here because the pipeline and the capability model need them and §230 does not list them. They are additions by this document, not part of §230:

| Type | One-line definition |
| --- | --- |
| `EffectiveCapability` | The computed intersection of `ProviderCapability`, `PlatformCapability`, `UserEntitlement` and `RemotePolicy` for a given capability name (§36). |
| `TransferIntent` | The declarative, serialisable statement of a desired outcome that enters the pipeline, expressed with no knowledge of routes or executors (§29, §177). |
| `RoutePlan` | The `RoutePlanner`'s output — the ordered route and executor selection, inspectable in dry-run before anything is executed (§81, §83). |
| `ProviderSpecificationVersion` | The version of the CloudMapped provider contract a `ProviderManifest` declares conformance to (§13, §153). |

---

## 9. What CloudMapped is explicitly not (§3)

§3 lists seven shapes the architecture must not take. They are reproduced here as review criteria, because each is a plausible failure mode rather than a strawman.

| Not this | What avoiding it requires |
| --- | --- |
| **BunkrDrive** | Bunkr is the first provider, not the model. No Bunkr concept may leak into Core, the endpoint model or the type vocabulary. |
| **A Bunkr-specific application** | `MockProvider` is built first (§231) so that nothing in the platform can accidentally depend on Bunkr's behaviour. |
| **A GUI wrapper around rclone** | Native Swift executors are the default everywhere; rclone is optional, single-process and single-channel (D-007); consumers never name it (§27); the platform must build and function with it compiled out. |
| **A GUI wrapper around rsync** | The same rule applies to `RsyncExecutor`, which additionally must not be bundled without a current legal and security review (§103). |
| **A macOS-only architecture** | Core holds no macOS assumption; platform specifics live in the Runtime and in the `Apps/` targets. Specifications stay platform-independent even while the first implementation is Apple-native (§206). |
| **An Electron or WebView shell** | The desktop product is native Swift and SwiftUI with AppKit interoperability where required (§43, §51). |
| **A set of provider-specific hacks** | Provider behaviour is declared in a `ProviderManifest` and validated by a conformance suite (§151); API provenance is documented honestly rather than hidden (§34). |

Additionally, the following are on the roadmap and are **not** being architected as present-day capability: Windows, Linux and mobile clients (§48–§50); device-to-device sync (§91); the organisation and managed-deployment control plane (§180, §181); and the headless server or NAS deployment (§118). The architecture must not preclude them, and must not pretend they exist.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | Can the `RemotePolicy` layer be sourced at all for version 1, and does "validated policy" (§148) mean symmetric HMAC or an asymmetric signature over a versioned envelope that nobody has planned? The intended backend supports two of §145's ten capabilities on its released branch; the rest exist only on an unmerged branch that also moves the production hostname. | **OG-2** | One of the four capability layers in section 5. The seam is specified; its implementation is not. |
| 2 | Where do numeric limit overrides live, and who owns their schema? The only available vehicle is an unschematised metadata blob, and interpreting it as instructions is the exact vector §147 forbids. | **OG-3** | The third tier of limit precedence referenced in section 5.3. |
| 3 | Is the Background Transfer Service a per-user launchd agent, or a daemon — and if a daemon, is it a bundled daemon registered through `SMAppService.daemon(plistName:)` or one installed by PKG? A bundled daemon needs no installer on the macOS 15 floor; the PKG path is required only for managed/MDM rollout or pre-launch provisioning, and no Developer ID Installer certificate or `APPLE_INSTALLER_*` secrets were found in any surveyed repository. | **OG-4** — narrowed to a deployment-model choice, still open | The installation mechanism behind section 6.4; the process model itself is unaffected either way. |
| 4 | Is Bunkr genuinely in scope for version 1, and has its terms-of-service position been assessed? §40 forbids CAPTCHA and Cloudflare circumvention and inactivity-policy evasion. | **OG-5** | Whether `Sources/Providers/BunkrProvider/` in section 7.2 is populated at all. |
| 5 | What is the App Group identifier shared with MeedyaConverter? It is case-sensitive at codesign time and the estate already carries two bundle identifiers differing only by case. | **OG-6** | Cross-process state between the Agent, the Service and the File Provider extension, and any shared state with MeedyaConverter (§23–§25). |
| 6 | What is the Apple Developer Team ID? | **OG-7** | Nothing in scaffolding; all signing, notarisation, App Group prefixes and Keychain access groups. |
| 7 | Under what licence is the Runtime and Integration SDK distributed? Deferred from D-001 as a commercial decision. | **OG-8** | Whether the Integration SDK in section 2.2 is an internal module or a separately distributed artefact, and therefore how hard its contract boundary must be. |
| 8 | What is the Sparkle appcast feed URL? It is baked into the signed binary and unchangeable for installed copies. | **OG-1** | The `Updates/` module in section 7.2 only; no other layer. |
| 9 | Which integration surface does the SDK actually expose to non-Swift consumers — a Swift package, a C ABI, a stable service protocol, or a CLI JSON protocol (§17)? §206 warns against locking the architecture to one language ABI, and §17 lists four options without choosing. | — | The shape of `CloudMappedIntegrationSDK/Protocol/`. Partly downstream of **OG-8**. Not settled here. |
| 10 | Does the shared-service IPC surface use XPC alone, or additionally a Unix-domain socket for the CLI and future non-Apple hosts (§114, §118)? | — | The transport half of Mode B. The authentication requirement holds either way; the transport choice does not. |
| 11 | How is shared-service ownership reference-counted across multiple installed MWBM products, so that uninstalling one never removes a service another still uses (§12)? No house precedent was found to reuse — no IPC, client registration or scope model appears in any surveyed repository at the revisions surveyed, and what exists beyond them is unknown. | — | Section 3.2's lifecycle guarantees. Named as a design task, not solved here. |
| 12 | Does the endpoint model's protocol-first shape (D-004) map cleanly onto MeedyaManager's existing consumer-OAuth-sync vocabulary and its three shipped user-facing cloud tabs? D-004 commits to protocol-first with an OAuth account layer above it; the mapping onto that application's existing interface contract has not been designed. | — | The `AccountConnection` layer's obligations in section 8. |
