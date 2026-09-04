# CloudMapped Service Architecture

This document governs the process model of CloudMapped: the two conceptual layers §106 draws, the concrete processes that realise them, which work belongs in which process and why, what "running with no interactive user logged in" (§107) actually requires and what it cannot deliver, the platform mechanisms each operating system offers (§108–§110), the privilege and isolation rules the processes operate under (§111–§113), the authenticated local IPC that joins them (§114), where the subprocess boundary falls (D-007), the lifecycle of a shared service across several installed products (§12), the menu bar (§130), and the three environmental realities a long-lived transfer process must survive: proxies (§165), sleep, wake and network transitions (§166), and finite disk (§167). No CloudMapped code exists yet. Everything below is normative specification in the future voice, and it uses the vocabulary and component boundaries fixed by [`ARCHITECTURE.md`](ARCHITECTURE.md) without redefining them.

---

## 1. The two process layers (§106)

### 1.1 The split

§106 divides CloudMapped's background execution into two conceptual layers. This document treats that division as binding, because every other constraint in the design lands cleanly on it: the sandbox boundary (D-007), the credential-scope boundary (§111), the login boundary (§107) and the privilege boundary (§112) all fall on the same seam.

| Layer | Scope | Owns (§106) |
| --- | --- | --- |
| **User Session Agent** | One logged-in desktop session. Dies with the session. | File Provider domain lifecycle, desktop session integration, UI-linked interaction, notifications, the menu bar. |
| **Background Transfer Service** | Longer-lived, potentially independent of an interactive login. | Synchronisation, transfers, schedules, retries, first-party application jobs, verification, provider-to-provider operations, device sync. |

The test that decides which layer a responsibility belongs to is a single question: **does a human have to be present for this to be meaningful?** A notification with nobody to read it is meaningless, so notifications are session work. A verification pass proving that bytes arrived intact is meaningful whether or not anyone is watching, so verification is service work. Where the answer is genuinely "both" — pause and resume, for example — the *state* lives in the Service and the *control* is exposed by the session layer, never duplicated.

### 1.2 The process inventory

Five distinct process kinds may run CloudMapped code, plus embedded runtimes inside consuming applications. Identifier prefixes below use the settled `ltd.mwbmpartners.cloudmapped` root; the App Group that would let them share one on-disk view is **not** settled (**OG-6**).

| Process | Identifier | Lifetime | Layer | Sandboxed |
| --- | --- | --- | --- | --- |
| **CloudMapped Desktop** | `ltd.mwbmpartners.cloudmapped` | While the user has it open. | Session (presentation only). | Yes. |
| **User Session Agent** | `…cloudmapped.agent` | Login to logout, restarted by the supervisor if it dies. | Session. | Yes. |
| **File Provider extension** | `…cloudmapped.fileprovider` | Started and stopped by the operating system around demand. Short and system-managed. | Session, mandatorily (§108). | Yes, mandatorily. |
| **Background Transfer Service** | `…cloudmapped.service` | Undecided — see section 3.3 (**OG-4**). | Background. | Distribution-dependent (D-007). |
| **CloudMapped CLI** | `…cloudmapped.cli` as a `ClientApplication` | One invocation, usually seconds. | Neither; a Mode C consumer. | No. |
| **Embedded runtime (Mode A)** | The host's own identity | The host application's lifetime. | Neither; inside a consumer. | Inherits the host's status. |

Two clarifications that the table cannot carry:

- **CloudMapped Desktop is not the User Session Agent.** Desktop is presentation. It attaches to state the Agent and the Service own, renders it, and detaches. Closing every window must never affect a transfer, and §65's durability requirement already states that a UI crash loses nothing but the presentation. Whether the Agent is a *separate executable* or whether Desktop runs in an accessory mode that also serves as the Agent is a packaging question this document does not settle — see the open questions.
- **The File Provider extension is a third process, not a part of either layer.** macOS hosts it on its own terms, in its own sandbox, with a lifecycle CloudMapped does not control. §106 does not name it because §106 is about CloudMapped's own background execution; the extension is the operating system's. It is listed under the session layer only because that is where the operating system scopes it.

```text
   ┌──────────────────────────── logged-in session ────────────────────────────┐
   │                                                                           │
   │   CloudMapped Desktop            User Session Agent                       │
   │   (presentation, attaches)  ◄──► (File Provider domains, notifications,   │
   │            │                      menu bar, UI-linked interaction)         │
   │            │                              │                               │
   │            │                              │  authenticated local IPC      │
   │   File Provider extension ────────────────┤  (§114)                       │
   │   (OS-hosted, sandboxed,                  │                               │
   │    never spawns — D-007)                  │                               │
   └───────────────────────────────────────────┼───────────────────────────────┘
                                               │
   CloudMapped CLI ────────────────────────────┤
   MeedyaConverter / MeedyaManager ────────────┤   (Mode B — an optimisation,
   (via the Integration SDK)                   │    never a dependency, §9)
                                               ▼
                          ┌──────────────────────────────────────┐
                          │  Background Transfer Service         │
                          │  journal · scheduler · executors ·   │
                          │  verification · retries · device sync│
                          └──────────────────────────────────────┘
```

### 1.3 What the split buys, and what it costs

It is worth stating the cost honestly, because a single process would be simpler and the reasons for rejecting it are specific rather than stylistic.

| The split buys | Because |
| --- | --- |
| Background continuation that survives a quit (§19). | A host application may submit a `TransferJob`, receive an identifier and exit. A session-scoped process cannot promise that. |
| A place to put a subprocess (D-007). | The File Provider extension can never spawn one, and the Agent should not. §106 already draws a seam where an `RcloneExecutor` can live without inventing a new boundary. |
| A single owner for the journal and the scheduler. | Effective concurrency, bandwidth budgets and provider rate limits are global properties. Enforcing them from several equal processes requires distributed agreement over a resource that has no natural arbiter. |
| A candidate answer to §107. | Only a process that can outlive a session can even attempt headless operation. |
| A smaller blast radius. | The process holding provider credentials and long-lived network connections is not the process rendering user interface. |

| The split costs | Mitigation |
| --- | --- |
| Every state change crosses a process boundary, so latency and failure modes multiply. | The journal is authoritative; the session layer renders it and never holds a competing copy. An IPC failure degrades presentation, never correctness. |
| Two supervised processes to install, upgrade, discover and uninstall. | Section 9, and §12's explicit warning against a shared-component installation nightmare. |
| Shared on-disk state needs a container all three processes can reach. | Constrained by **OG-6**; unresolved. |
| A single-writer discipline is now mandatory rather than incidental. | The journal lease in [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 3.3 rule 4. |

---

## 2. Operating with no interactive user logged in (§107)

### 2.1 What the requirement says, precisely

§107: *"CloudMapped transfer/sync functionality should be capable of running when no user is interactively logged in, subject to credential/access configuration."*

The final clause is the whole of the difficulty. The capability is conditional on configuration that a human must first perform, and CloudMapped must never behave as though that configuration happened by default. Three statements follow, and the design must hold all three at once:

1. **Transfer and synchronisation must be *capable* of running with no interactive session.** This is a requirement on the architecture: no part of the transfer pipeline may depend on a window server, a foreground application, a user notification being seen, or a browser being openable.
2. **It is conditional.** Where the credential or access configuration for a job has not been made, that job does not run headless. It waits. It does not fail, and it does not fall back to a weaker credential.
3. **Meeting it may never weaken user security** (§111). Background execution is never a justification for bypassing Keychain or an equivalent protection. A design that "solves" §107 by copying a user secret somewhere it can be read without the user present has not solved §107; it has broken §255.

### 2.2 Credential scope is the binding constraint (§111)

§111 requires two distinct kinds of credential, and this is where §107 is won or lost.

| | User Credential | Service Credential |
| --- | --- | --- |
| **Whose authority** | A specific human user's. | The installation's, for work that user has explicitly delegated. |
| **Where it lives** | The user's own operating-system credential store, protected by that user's login. | A store the Service can reach in the security context it actually runs in. |
| **Available when nobody is logged in** | **No**, on every platform CloudMapped targets. A user credential store that is readable without the user present is not protecting anything. | Yes, if and only if it has been deliberately configured to be. |
| **Configured by** | Ordinary use — connecting an account. | An explicit, separate act with its own consent, naming which endpoints it covers. |
| **Represented as** | A `CredentialReference` (§24, §117). | A `CredentialReference`. The material is never copied between scopes. |

The rules this imposes:

- **Promotion from user scope to service scope is an explicit, revocable act, never an inference.** CloudMapped must never silently re-store a user credential in a broader scope because a job wanted to run overnight. The user is asked, told what it means, and can withdraw it.
- **A service credential is narrower than a user credential, not broader.** It authorises named endpoints for named operations, and it is recorded on every job it authorises (§113).
- **Nothing is decrypted early.** A credential that cannot be resolved right now leaves its job in `waitingForPolicy`, which is exactly what that state is for. Preflight check 2 in [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) already requires authentication to be established before bytes move.
- **Provider re-authentication that requires a human is not a background operation.** An expired OAuth refresh token, a multi-factor challenge or a consent screen means the job waits for a session and says so.

### 2.3 Three classes of job

Every `TransferJob` therefore falls into one of three classes, and the class is a property of the job recorded at submission — not a runtime surprise.

| Class | Runs when | Requires | Honest UI statement |
| --- | --- | --- | --- |
| **Session-bound** | Only while the owning user's session is active. | A user credential only. | "This runs while you are logged in." |
| **Unattended-capable** | Whenever the machine is running and the Service is running. | A configured service credential covering the endpoints involved, plus a Service that starts without a session (section 3.3, **OG-4**). | "This continues when you are logged out." |
| **Interaction-required** | Never headless. | A human: consent, a challenge, a conflict decision, a destructive-change confirmation (§79). | "This needs you." |

The classification must be computed and shown at submission, and re-computed on each preflight, because credentials expire and configuration changes. §19's honesty requirement generalises: an interface must never imply continuation it cannot deliver.

### 2.4 What can never run without a session

Stated plainly so that no later document has to guess:

- **The File Provider surface.** A File Provider domain is a per-user construct hosted in a user's session. With nobody logged in there is no domain, no working set and no placeholder to materialise. The "drive" half of CloudMapped is session-scoped by definition (§108), and no amount of service architecture changes that.
- **Anything requiring the window server, a notification anyone will see, or a browser redirect.**
- **Any operation whose credential is user-scoped and whose store is locked.**

§107 is therefore satisfiable for the *job* surface — submit, transfer, verify, commit, retry, synchronise between configured endpoints — and is not satisfiable for the *drive* surface. Both halves must be described accurately in user-facing material.

---

## 3. macOS mechanisms (§108)

### 3.1 The three mechanisms, and what each is for

§108 names ServiceManagement, launchd and XPC, "depending on component requirements". They are not alternatives; they are three different jobs.

| Mechanism | What it actually does | CloudMapped's use |
| --- | --- | --- |
| **ServiceManagement** | Registers and unregisters login items, per-user launch agents (`SMAppService.agent(plistName:)`) and system launch daemons (`SMAppService.daemon(plistName:)`) that are declared *inside* a signed application bundle, with user approval and without an installer package, and surfaces them to the user in the system's Login Items and Extensions settings, where they can be disabled. It also reports registration status. | The installation and enablement mechanism for the User Session Agent, and a candidate mechanism for the Background Transfer Service (section 3.3). Registration is the only supported way CloudMapped adds a background component; nothing is written into a launchd directory by hand. |
| **launchd** | The supervisor. It owns start conditions, restart behaviour, throttling, on-demand launch by socket or by IPC endpoint, and the distinction between a per-session agent and a system daemon. | Supervises both the Agent and the Service. The property list declares the endpoint the IPC connection is made on, so the Service can be launched on demand by a first connection rather than kept resident. |
| **XPC** | The authenticated local IPC transport, and a lifecycle model for on-demand services. Connections carry the peer's audit identity, so the receiver can determine who is calling rather than trusting a claim. | The transport for every macOS IPC boundary in section 7, and the mechanism by which the Service is woken. |

Two properties of launchd matter to the design and should not be re-derived later:

- **On-demand launch is preferable to a resident process.** A Service that is launched by a connection and exits when idle consumes nothing when CloudMapped is not in use. It must therefore be written to be startable at any moment and to be killable between operations — which is the same discipline the journal already imposes, since recovery must run before new work is admitted regardless.
- **A restarted process is normal, not exceptional.** launchd will restart a crashed job, subject to throttling. Recovery is a routine path exercised on every start, and §169's crash testing must cover it.

### 3.2 The File Provider extension stays user-session scoped

§108 states this directly, and it is not negotiable by CloudMapped: the operating system hosts the File Provider extension, in the user's session, in its own sandbox, with its own short lifecycle. The consequences that bind the rest of the design:

- The extension holds **no** long-running work. It answers the system's questions — enumerate, look up, fetch contents, create, modify, delete, signal — and delegates anything durable to the Service by submitting a `TransferJob`.
- The extension **never spawns a subprocess** (D-007), and therefore only `NativeExecutor` is reachable from work it initiates directly.
- An interactive save through the File Provider is `Interactive` priority ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 8.3) precisely because a human is blocked on it, and the reserved-capacity rule exists so that it does not queue behind a bulk job the Service is running.
- Anything the extension needs that outlives its own process — journal state, credentials, provider connections — is reached through shared state or through IPC, both of which are constrained by **OG-6**.

### 3.3 Per-user agent or system daemon — OPEN GATE OG-4

**What is blocked.** Whether the Background Transfer Service is registered as a **per-user launch agent** or as a **system-scope launch daemon** is undecided, and this document does not decide it. The gate is **OG-4**.

**Why it is blocked.** Not because a daemon needs an installer. On the settled macOS 15 deployment floor (D-006), `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled *inside* the signed application, with user approval and no installer package at all. A PKG and a Developer ID Installer certificate are required only for deployment models that genuinely need one — a managed or MDM rollout, or provisioning the Service before the application is ever launched. What is undecided is therefore the **deployment model**, not whether a daemon may exist. The installer path is the expensive one: no Developer ID Installer certificate and no `APPLE_INSTALLER_*` secrets were found in any surveyed repository — a sibling repository removed its own `.pkg` path for exactly that reason — so taking it means provisioning a certificate and building a signed-installer path nobody has built. That is an owner action with cost and process implications, so it is not an engineering choice to make quietly. (The evidence is a read-only survey of specific repositories at specific revisions; whether such a certificate has existed elsewhere in the organisation's history is unknown.)

**The options, without a recommendation.**

| Option | Satisfies §107 headless? | Installer implication | Cost |
| --- | --- | --- | --- |
| **A — per-user launch agent** | Partially. The Service starts at that user's login and stops at logout. Work continues with the screen locked and with the application quit, but not with nobody logged in. | None. Registered from the application bundle through ServiceManagement. | §107's headless requirement is met only in the weaker reading. A machine sitting at the login window transfers nothing. |
| **B — system-scope launch daemon placed by an installer** | Yes, in principle. Starts at boot, independent of any session, and can be provisioned before the application is first launched. | A PKG, needed only for this deployment model — managed or MDM rollout, or pre-launch provisioning. It requires the Developer ID Installer certificate and secrets that no surveyed repository holds (**OG-4**). Multi-user isolation (§113) becomes mandatory rather than incidental, because one process now serves every user. | Certificate provisioning, installer engineering, a signed-installer CI path, and a genuinely multi-tenant Service. |
| **C — daemon bundled in the application and registered through ServiceManagement** | Yes, in principle, with the same properties as B, except that the daemon exists only once the application has been launched and approved. | **No PKG.** `SMAppService.daemon(plistName:)` on the settled macOS 15 floor (D-006) registers a daemon declared inside the signed application bundle, with user approval, with no separate installer and no installer certificate. | **Documented, but unexercised here.** No surveyed repository has shipped it, and no File Provider or daemon precedent was found in any surveyed repository to check it against, so the packaging constraints — bundle location, approval flow, update behaviour — are untested against a CloudMapped build. Multi-user isolation (§113) is mandatory here too. |

Option C **narrows** OG-4 rather than closing it. The inference "system daemon therefore PKG therefore blocked" does not hold on the current deployment floor: a bundled daemon needs no installer package, so the absence of an installer certificate does not prevent a daemon existing. What remains genuinely open is the **choice of deployment model** — whether CloudMapped needs the managed, MDM or pre-launch provisioning that only option B delivers, which carries certificate provisioning and installer engineering nobody has done. Two further points the gate should weigh rather than assume: the choice between an agent and a daemon does not by itself determine App Sandbox status, which remains the distribution decision D-007 records; and **whoever closes OG-4 should still exercise option C on a real signed build** — not to establish that the mechanism exists, but to settle bundle location, the approval flow and update behaviour for CloudMapped's own packaging.

**What the architecture must do meanwhile.** Keep the installation mechanism behind a boundary, exactly as [`ARCHITECTURE.md`](ARCHITECTURE.md) section 6.4 requires, so either answer can be adopted without redesigning the process model. Concretely:

- The Service's code must not assume it is running as any particular user. Every job carries its owning user (§113) and every file access is performed with that user's authority, not the Service's.
- Nothing user-facing may promise unattended continuation before the gate closes. The honest statement while OG-4 is open is option A's: work continues while you are logged in.
- Recovery latency differs between the options — at boot under B and C, at login under A — and [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 3.4 already records that the journal is correct either way and only the latency is unsettled.

---

## 4. Windows (§109)

The Windows client is roadmap, not present-day capability (§48, and [`ARCHITECTURE.md`](ARCHITECTURE.md) section 9). Nothing here is being built now. It is specified only to the depth needed to prevent the macOS implementation from foreclosing it, as §206 requires.

| Concern | Requirement |
| --- | --- |
| **Hosting** | A Windows Service under the Service Control Manager, fulfilling the Background Transfer Service layer. The session layer remains a per-session process, because Windows services run in session 0 and cannot present user interface. |
| **Service account** | Never LocalSystem (§112). The least-privileged account that can do the work — a service-specific virtual account or a dedicated low-privilege account — with the file access it needs granted explicitly rather than inherited from an over-powerful identity. |
| **IPC** | A named pipe with an explicit security descriptor restricting connection to authorised callers, and per-connection caller identification (§114). |
| **Credentials** | The operating system's credential store, with the user-scope and service-scope distinction of §111 preserved. Service-scope material is protected at machine scope only where the user has explicitly configured unattended operation. |
| **Session 0 isolation** | The Service raises no dialogue and shows no window. Everything user-facing is the session layer's, reached over IPC. |
| **Filesystem semantics** | Case-insensitivity, reserved device names, path length limits and alternate data streams are §74 concerns and are handled by preflight check 7, not by the service layer. |

## 5. Linux (§110)

Also roadmap, and specified for the same reason. §110 names `systemd` "or appropriate current mechanism", which is the right hedge: a NAS-class target (§118) may not run `systemd` at all.

| Concern | Requirement |
| --- | --- |
| **Hosting** | A `systemd` unit. The distinction that matters is between a **system unit**, which starts at boot independently of any login, and a **user unit** under the per-user instance, which by default stops when the user's last session ends. |
| **The §107 analogue** | A user unit only survives logout where lingering has been enabled for that user. That is the direct Linux equivalent of the OG-4 question, and it is a deliberate administrator action — which fits §107's "subject to credential/access configuration" clause well. |
| **Privilege** | Not root (§112). Unit hardening — a dedicated user, no new privileges, a private temporary directory, a read-only system view with an explicitly writable state directory — is the mechanism by which "isolate privileged operations" is expressed on this platform. |
| **IPC** | A Unix-domain socket, optionally socket-activated, with peer credentials read from the connection itself rather than claimed by the caller (§114). Filesystem permissions on the socket are a second layer, never the only one. |
| **Credentials** | The platform secret service where a session exists; for a headless installation, a store the unit can read in its own security context, configured deliberately. The user/service scope split of §111 holds. |

Neither §109 nor §110 changes anything in sections 1, 2, 6, 7 or 8. That is the test of whether the process model is platform-neutral, and it is a test the design must keep passing.

---

## 6. Privilege (§112, §113)

### 6.1 Nothing runs as root or SYSTEM

§112 is a rule, not a preference: the engine does not run with elevated privilege, and privileged operations — if any prove necessary — are isolated into the smallest component that can perform them.

It is worth enumerating what CloudMapped believes does **not** need privilege, because the list is nearly everything and it removes the usual excuses:

| Operation | Privilege needed | Why not |
| --- | --- | --- |
| Reading and writing the user's files | None | The user's own rights suffice. Where a sandbox is involved, a security-scoped bookmark carries the grant. |
| Network input and output | None | Ordinary sockets. |
| Provider credentials | None | The user's own credential store, under that user's authority. |
| File Provider domains | None | The domain API is user-scope by construction. |
| The journal, the scheduler, staging | None | Application-support and container storage the process already owns. |
| Bandwidth and concurrency budgets | None | Enforced in CloudMapped's own scheduler, not by kernel resource controls. |
| Installing or removing a background component | **Yes, at registration only** | Registering a system-scope service requires administrator approval. This is a one-off act at install and uninstall — not a capability the running engine holds. |

That table has one entry in its privileged column, and it is not the engine. If a second entry is ever proposed, it needs its own ADR (D-008) arguing why the operation cannot be performed unprivileged, and a design isolating it in a component with a narrow, typed, auditable interface that cannot be persuaded to act on an arbitrary path.

### 6.2 Multi-user isolation and the confused deputy (§113)

§113 requires every job to record its owning user, submitting application, credential scope, source permission and destination grant. Those five fields are not bookkeeping; they are what makes a shared Service safe.

| Field | Recorded value | What it prevents |
| --- | --- | --- |
| **Owning user** | The operating-system identity on whose behalf the job runs. | One user's job reading another user's files or credentials on a shared machine. |
| **Submitting application** | The authenticated `ClientApplication` (§21). | An unattributable job. Provenance is also an §83 explainability requirement. |
| **Credential scope** | User or service, and which `CredentialReference` (section 2.2). | A job silently escalating from session-bound to unattended. |
| **Source permission** | The evidence that the owner could read the source — a security-scoped bookmark, a path the owner holds rights to, an `EndpointGrant`. | The Service reading a file the requester could not have read. |
| **Destination grant** | The `EndpointGrant` (§22–§24) authorising the write. | Writing to an endpoint the requester was never granted. |

The rule that binds them together, and the one most likely to be got wrong under a system-scope Service:

> **A shared Service is a confused deputy by construction.** It holds more authority than any of its callers. Every request is therefore evaluated against **the caller's** rights, never against the Service's own. The Service's ability to open a file is not evidence that the requester was entitled to it.

Three consequences:

- Path arguments arriving over IPC are untrusted input. They are canonicalised and checked against the caller's recorded grants before use, and symbolic links are resolved before the check, not after (§74, §75, and path traversal in §159's threat list).
- A job's owning user is fixed at submission and is never altered by a later message.
- Journal rows, receipts, logs and diagnostics are partitioned by owning user. A user must not be able to enumerate another user's jobs, endpoints or errors, and a diagnostics bundle (§162) must not aggregate across users.

---

## 7. Inter-process communication (§114)

### 7.1 Transports

§114 requires platform-appropriate **authenticated local** IPC, and forbids unauthenticated localhost management servers.

| Boundary | macOS | Windows (roadmap) | Linux (roadmap) |
| --- | --- | --- | --- |
| File Provider extension ↔ Service | XPC | — | — |
| User Session Agent ↔ Service | XPC | Named pipe | Unix-domain socket |
| Desktop ↔ Agent | XPC | Named pipe | Unix-domain socket |
| CLI ↔ Service | XPC, or a Unix-domain socket — see the open questions | Named pipe | Unix-domain socket |
| Host application (Mode B) ↔ Service | Through the Integration SDK, over the same transport | Same | Same |

Whether the macOS CLI path uses XPC alone or additionally a Unix-domain socket is carried forward from [`ARCHITECTURE.md`](ARCHITECTURE.md) open question 10 and is not settled here. The authentication requirement holds identically either way, which is why the choice can be deferred.

### 7.2 Peer authentication comes before anything else

> **The ability to open a connection is not identity (§21).**

A connection is authenticated before a single request on it is honoured, and the authentication uses evidence the operating system supplies about the peer — not a name the peer asserts.

- **macOS.** The connection carries the peer's audit identity, from which its code signature can be evaluated. Where the platform provides a means to constrain a connection to peers satisfying a code-signing requirement, it is used in preference to comparing bundle identifiers, because a bundle identifier is a claim and a signature is evidence. A first-party consumer is recognised by its signing identity and team, and an unrecognised peer is refused before its message is parsed.
- **Windows.** The caller's token is obtained from the pipe and evaluated; the pipe's security descriptor is a second layer, not the only one.
- **Linux.** Peer credentials are read from the socket itself. Filesystem permissions on the socket path are, again, a second layer.

Only after the peer is authenticated is it resolved to a `ClientApplication` and its `ClientScope` set (§22). Scope evaluation is per request. Holding `transfer.submit` is not holding `transfer.cancel`, and no scope grants credential material.

### 7.3 What travels, and what never does

| Travels | Never travels |
| --- | --- |
| `TransferIntent`, `TransferJob` identifiers, journal state, `PreflightReport`, `RoutePlan`, `TransferReceipt`, `RuntimeCapability` answers, `EffectiveCapability` results with the layer that denied, progress and event records, redacted errors. | Provider passwords, tokens, keys, or any other secret material. Credentials cross the boundary as a `CredentialReference` and an `EndpointGrant`, and the referent is resolved only inside the process that will use it (§24, §117, §255). |
| An `EndpointGrant`, which is scoped, inspectable and revocable. | An executor name in a request. A consumer asks for an outcome; which `TransferExecutor` ran appears in the receipt as provenance and never in the request path (§27). |
| A negotiated `IntegrationProtocolVersion` and a message `schemaVersion`. | Anything interpreted as a command by the receiver beyond the fixed, versioned message schema. §147's prohibition on a command channel applies to local IPC as much as to remote policy. |

Every message is validated against a versioned schema (§157), and an unknown incompatible version fails safely rather than being partially understood. §14's protocol negotiation is what prevents that being a routine occurrence, and §126's fallback is what prevents it being fatal: a caller whose required protocol version the installed Service cannot serve falls back to its bundled runtime and explains which enhanced background features are unavailable — it does not fail the whole advertised feature.

### 7.4 Forbidden shapes

Stated as prohibitions because each is a plausible shortcut:

- **No unauthenticated localhost management server** (§114), on any port, in any build, behind any flag.
- **No management surface reachable from off the machine** without an explicit, separately designed and separately authenticated remote-management story. §118's "secure web UI" is a future item, not a licence to open a port now.
- **No trust granted by process name, executable path, or a claimed identifier.**
- **No shared writable directory used as an ad-hoc IPC channel or as a global registry.** §12 forbids inventing unsafe global mutable directories, and a world-writable rendezvous point is exactly that.
- **No debugging back door** that relaxes authentication in a Direct build, a beta build, or under an environment variable.

---

## 8. The subprocess boundary lives here (D-007)

### 8.1 What each process may run

Decision **D-007** places the subprocess boundary on the seam §106 already draws, so no new boundary is invented. [`ARCHITECTURE.md`](ARCHITECTURE.md) section 6.3 carries the full reasoning; what follows is the service-architecture consequence.

| Process | May spawn a subprocess | Executors available |
| --- | --- | --- |
| File Provider extension | **Never.** | `NativeExecutor` only. |
| User Session Agent | No. | `NativeExecutor` only. |
| **Background Transfer Service** | **Only in Direct-distribution builds.** | Native always; `RcloneExecutor` permitted **only here**, and only in Direct builds. |
| CLI | Yes, subject to the same binary-trust rules. | Native always; rclone where the build includes it. |
| Embedded runtime (Mode A) | Only if the host is unsandboxed and has opted in. | Native is the only universally available set. |

**This is the record that the Background Transfer Service is where an rclone executor may live.** The reason is not preference. A File Provider extension is an app *extension*: its sandbox is tighter than an application's and its lifecycle is short and system-managed, which makes it a poor supervisor for a long-running subprocess even where entitlements would permit one. Sandbox inheritance is also weaker help than it looks: a child signed `com.apple.security.inherit` receives the parent's **static** entitlements and not the dynamic access the parent acquired at runtime, so a security-scoped bookmark or a user-selected file grant reaches the child only when it is handed over **explicitly** — as an open file descriptor, or as a bookmark the child resolves. The child is not automatically blind, but giving it sight of the right files is real engineering that has to be designed rather than a free consequence of inheriting, and an extension with a short system-managed lifecycle is the worst place to design it. Library validation is not the obstacle it is often taken for, and the record should not repeat that error: library validation governs the libraries and frameworks loaded **into** a process, not whether a process may **launch** a separate executable, and a separately launched helper is its own process with its own signature. Third-party provenance alone therefore requires no entitlement exception; any exception must be justified per-helper against what that helper actually loads into itself, and a sibling application's relaxed entitlements evidence *its* configuration and *its* needs rather than a general necessity. The placement stands on the other grounds: the Service is the only CloudMapped process whose sandbox status is a distribution decision rather than an operating-system requirement, and the only one whose lifecycle is long enough to supervise a child properly, so it is the only place the option belongs.

**Native Swift executors are the default everywhere, and the platform must build and function with `RcloneExecutor` compiled out entirely.** rclone is an optimisation in one process in one distribution channel. It is never a dependency, and §3's "not a GUI wrapper around rclone" is enforced by that property being testable.

### 8.2 Obligations if an external executor is bundled (§102, §104)

These apply to any bundled executable, not only rclone, and they apply in the Service or nowhere.

| Obligation | Source | Requirement |
| --- | --- | --- |
| **Known location** | §104 | Inside CloudMapped's own signed bundle. The first executable found on `$PATH` is never trusted — a deliberate divergence from a sibling repository that adopts PATH-discovered binaries as a stated product goal, recorded because CloudMapped moves user data. |
| **Known version** | §104 | Pinned, not a floor with runtime resolution against a mutable upstream tag. The estate's existing pattern resolves "latest" at runtime; CloudMapped does not. |
| **Known hash** | §104 | Verified before execution, fail-closed. The estate's strongest precedent for this is a shell-based release verifier; the pattern is sound and must be reimplemented in Swift rather than left aspirational, because the estate's Rust download path currently passes no expected hash at all. |
| **No remote-control API** | §102 | The child exposes no network-reachable control surface. Its control channel is a pipe CloudMapped owns. |
| **Restricted IPC** | §102 | The child talks to its parent and to nothing else. |
| **Ephemeral configuration and credentials** | §102 | Never written to disk in cleartext, never left behind after the operation, never placed in a location another process can read. |
| **A controlled environment** | §102, §160 | The child's environment is **constructed**, not inherited. A sibling codebase has seventy-three process-spawn sites and not one that clears or filters the environment, so children inherit everything verbatim. A process handling credentials must not. Proxy credentials in particular are never passed through environment variables (section 11.1). |
| **No arbitrary shell strings** | §160 | Arguments are passed as an argument vector. Nothing is composed into a shell command line. |
| **Legal review before bundling** | §103, §105 | `RsyncExecutor` additionally requires a current legal and security review, and every bundled component is catalogued with purpose, version, licence, source, bundled-or-external status, platforms, security-update route and replacement strategy. |

---

## 9. Service lifecycle across several products (§12, §125, §126)

§12's instruction is blunt: *do not create a shared-component installation nightmare.* The hazard is concrete — several MWBM products may come to rely on one Background Transfer Service, and the naive behaviours (each installs its own copy; each upgrades the shared one; uninstalling one removes it) each break the others.

| Stage | Requirement | Note |
| --- | --- | --- |
| **Installation** | Registered through the platform mechanism from a signed bundle (section 3.1). Never by writing into a supervisor's directory by hand. | Constrained by **OG-4** on macOS. |
| **Discovery** | A consumer discovers the Service through a platform-appropriate mechanism and verifies it is running, protocol-compatible, capability-sufficient and healthy before using it ([`ARCHITECTURE.md`](ARCHITECTURE.md) section 3.2). | Absence is a normal outcome, not an error. |
| **Consumer registration** | Each consuming product registers its reliance on the Service, so that reliance is countable. | No globally writable registry (§12). |
| **Ownership and reference counting** | The Service is removed only when no registered consumer remains. **One application must never remove a service another still relies on** (§12). | No house precedent was found in any surveyed repository — no IPC, client-registration or scope model to copy, and what exists elsewhere in the organisation's history is unknown. This is genuine design work. |
| **Upgrade** | **The Service manages its own approved update lifecycle** (§125). A host application negotiates compatibility; it never replaces the Service ad hoc. | §127 requires CI to test current→current, old runtime→new client, new runtime→old supported client, migration from older database and configuration versions, and failure and rollback. |
| **Incompatibility** | §126's ladder: determine whether the Service can be safely updated; otherwise use the compatible bundled runtime; and explain which enhanced background features are missing. **Never fail the entire advertised feature.** | This is §9 restated at the lifecycle level. |
| **Orphan detection** | A Service with no registered consumers is detectable and safely removable. | Safely means: no non-terminal jobs outstanding, or those jobs migrated or reported. |
| **Uninstall** | Deregisters, drains or hands back outstanding jobs, removes its own scheduled work, and leaves no credential material behind. It does not delete user data. | A job that cannot be completed is reported, not silently dropped. |

---

## 10. The menu bar (§130)

§130 makes the menu bar optional and lists what it may carry. §106 places it in the User Session Agent, which is where this document puts it.

| Item | Behaviour |
| --- | --- |
| **Status** | Current aggregate state derived from the journal — not an optimistic local guess. Where the Service is unreachable, it says so rather than showing stale state as current. |
| **Transfer activity** | Active jobs with real progress, and a truthful representation of jobs that are waiting, including which term of the intersection is holding them (§83). |
| **Pause / resume** | The same operations the CLI exposes, over the same authenticated IPC path, at the same scopes — global, provider, account, job. Not a private shortcut into the scheduler. |
| **Settings** | Opens the relevant surface in CloudMapped Desktop. |
| **Open app** | Launches or activates CloudMapped Desktop. |

Three rules:

- **Nothing is reachable only from the menu bar.** §131 states this for the Touch Bar; the same principle applies here, and it is also an accessibility requirement (§135).
- **The menu bar holds no state of its own.** It renders the Service's state. If the Agent and the Service disagree, the Service is right.
- **It is optional and removable.** A user who disables it loses no capability, and the Service's behaviour does not change.

---

## 11. Networks and machines the Service must survive

### 11.1 Proxies (§165)

§165 requires planning for HTTP and HTTPS proxies, authenticated proxies, PAC where practical, IPv6, VPN changes and restrictive corporate networks.

| Concern | Requirement |
| --- | --- |
| **Configuration source** | System proxy configuration is resolved through platform APIs, per destination, and re-resolved when the network path changes. It is never cached for the process lifetime. |
| **The Service sees a different world** | A process that may run outside a user session cannot rely on user-scope proxy configuration, and PAC evaluation and proxy credentials may be user-scoped. Where the Service cannot resolve a proxy that the session layer can, that is a *known* limitation to surface, not a silent direct connection attempt. |
| **Proxy credentials** | A `CredentialReference` like any other. **Never** an environment variable containing a URL with embedded credentials, and never a string in a configuration file — both leak to child processes and to logs, which is precisely what section 8.2's constructed-environment rule exists to stop. |
| **PAC** | Supported where the platform provides evaluation. CloudMapped does not implement a JavaScript engine to evaluate PAC scripts itself; where the platform cannot evaluate one, the limitation is reported honestly. |
| **IPv6 and dual stack** | Both address families are attempted with a dual-stack connection strategy so that a broken path in one family degrades latency rather than failing the transfer. Provider endpoints, allow-lists and diagnostics must all be written for both families. |
| **TLS** | Validation is **never** disabled, weakened, or made toggleable (§160). Trust decisions use the platform trust store, which is also how an enterprise-managed root reaches CloudMapped: the administrator installs it at the system level and the platform honours it. CloudMapped ships no "ignore certificate errors" option in any build. |
| **SSH host keys** | A host-key mismatch is never silently accepted (§160). It stops the operation and is surfaced. |
| **Restrictive networks** | Blocked ports, transparent interception and captive portals are diagnosed as themselves. An unexpected response that is not the provider's is a failure to classify, not a partial success — and verification (§70) is the backstop that prevents an intercepted response ever being committed as a completed transfer. |

### 11.2 Sleep, wake and network transitions (§166)

§166 requires transfers to respond safely to sleep, wake, Wi-Fi changes, Ethernet, hotspot, VPN reconnect and IP change. "Safely" is the operative word: the failure mode to design against is not a slow transfer, it is a job caught in `finalising` when the interface disappears, which is the one journal state where the outcome becomes genuinely ambiguous.

| Event | Required behaviour |
| --- | --- |
| **Impending sleep** | Register for the platform's sleep notification and use the notice to reach a journal-safe point: finish or abandon the current chunk, record the outcome, release connections. Do not be killed mid-`finalising` or mid-`committing` if it can be avoided — those are the states [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 4 exists to recover from, and not manufacturing the ambiguity is cheaper than reconciling it. |
| **Wake** | Assume nothing survived. Connections, signed URLs and provider sessions are all suspect. Affected jobs re-enter `validating` and re-run preflight; quota, tokens, policy, source stability and free space have all had time to decay. |
| **Network path change** | Distinguish *changed* from *lost*. A change — Wi-Fi to Ethernet, hotspot, VPN up or down, a new address — invalidates in-flight connections and may invalidate signed URLs, but the network is present, so the job re-validates rather than entering `waitingForNetwork`. |
| **Network loss** | `waitingForNetwork`, resources released, resumable state retained. Expired provider sessions are reconciled as ambiguous on return, never assumed dead. |
| **Metered, constrained or expensive links** | §59's network policy applies: a hotspot or a metered connection may hold a job in `waitingForNetwork` by policy rather than by reachability, and the reason shown must be the policy, not a fake network error. |
| **Power assertions** | A Service may ask the system to defer sleep while genuinely transferring. That assertion is bounded, tied to actual in-flight work, released the moment the work stops or pauses, and explainable — a user must be able to find out why their machine stayed awake. An unbounded or idle assertion is a defect. |
| **Schedules across transitions** | §58 requires 7×24 schedule windows to survive daylight-saving changes, timezone changes, travelling devices, missed windows and sleep. A window missed because the machine was asleep is *detected and reported*, and whether it runs late is a policy the user set — never an accident of which clock was read. |

Recovery correctness here is not provable by inspection. §169 requires processes to be killed during upload, download, synchronisation, verification, encryption and provider-side copy, and §170 requires fault injection; sleep, wake and interface changes belong in that matrix alongside them.

### 11.3 Disk space (§167)

§167 asks for preflight of temporary and local space where practical, and states the rule negatively: **do not silently exhaust disk.** Preflight check 12 in [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) is the per-job half. This section is the process-wide half, because a per-job check alone is insufficient.

| Requirement | Detail |
| --- | --- |
| **Reservation, not a one-shot check** | Ten concurrent jobs can each pass an individual free-space check and collectively fill the volume. The Service maintains a reservation ledger: a job's staging, chunk buffers, download temporaries and any read-back verification space are reserved at admission and released at commit, cancellation or failure. Admission control ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 8.3) is where the reservation is taken. |
| **A headroom floor** | A configurable floor below which no new job is admitted, expressed as both an absolute figure and a proportion, so that neither a small volume nor a very large one is mishandled. Breaching the floor pauses admissions; it does not fail work already in flight. |
| **Free space is not a single number** | On modern volumes, reported free space is affected by snapshots and by purgeable content, and the naive figure can be either optimistic or pessimistic depending on which measure is read. CloudMapped must use the platform's measure of capacity available for *important* usage rather than the raw figure, and must record which measure it used so that a disputed preflight can be diagnosed. |
| **Multiple volumes** | Staging, the destination for a download and the journal may be on different volumes with different free space, different filesystems and different semantics. Each is checked separately. |
| **Never make room by deleting user data** | If space cannot be found, the job waits and the user is told. CloudMapped may reclaim only its own reclaimable artefacts — and even then only under §168's proof-of-obsolescence rule, because uncertainty resolves to quarantine and never to deletion. |
| **Quarantine is accounted for** | Quarantined partials (§168) consume space and can accumulate. They are counted, surfaced, and never silently discarded to relieve pressure. |
| **Disk pressure feeds the scheduler** | §60 lists disk-space pressure alongside Low Power Mode, battery, CPU, memory and thermal state as inputs to resource awareness. Effective concurrency falls as space tightens rather than the volume filling. |
| **Where staging lives** | A durable area CloudMapped controls, not anywhere the operating system may clear between boots — otherwise reboot recovery finds the journal referring to files that no longer exist. Its location is constrained by **OG-6**. |

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | Is the Background Transfer Service a per-user launch agent, a daemon bundled in the application and registered through ServiceManagement (`SMAppService.daemon(plistName:)`, no installer), or a daemon placed by a PKG for a managed rollout? The gate is a choice of deployment model, not a question of whether a daemon may exist: the bundled path needs no installer certificate, while the PKG path needs a Developer ID Installer certificate and installer secrets that no surveyed repository holds, plus installer engineering nobody has done. The bundled path has not been exercised against a real CloudMapped build. | **OG-4** | Section 3.3 in full, and with it: whether §107's headless requirement is met in its strong or weak reading, whether reboot recovery begins at boot or at login, whether the Service is multi-tenant, and what the user interface may honestly promise about unattended continuation. |
| 2 | Which container do the User Session Agent, the Background Transfer Service and the sandboxed File Provider extension share, so that all three reach one consistent journal, one staging area and one credential view? On macOS this is an App Group identifier, case-sensitive at codesign time, not yet agreed with MeedyaConverter — and the estate already carries two bundle identifiers differing only by case. | **OG-6** | Sections 1.2, 3.2 and 11.3. The process model is correct either way; the shared store cannot be created. |
| 3 | Is the User Session Agent a separate executable, or does CloudMapped Desktop run in an accessory mode that also serves as the Agent? §106 names the layer, not the packaging. | — | Section 1.2's process count, the number of components to register and upgrade in section 9, and where the menu bar of section 10 is hosted. Both shapes satisfy §106; neither has been chosen. |
| 4 | Does the CLI reach the Service over XPC alone, or additionally over a Unix-domain socket for parity with future non-Apple hosts (§118)? | — | The transport row in section 7.1 only. Carried forward from [`ARCHITECTURE.md`](ARCHITECTURE.md) open question 10; the authentication requirement holds either way. |
| 5 | How is consumer registration and reference counting implemented across several installed MWBM products, so that uninstalling one never removes a Service another still uses (§12)? No IPC, client-registration or scope model was found in any surveyed repository to build on. | — | Section 9's ownership and orphan-detection rows. Named as design work, not solved here. |
| 6 | What is the promotion flow by which a user authorises a service-scope credential for unattended operation — what is asked, what is shown, what is recorded, and how is it revoked? | — | Section 2.2's promotion rule and section 2.3's unattended-capable class. The prohibition on silent promotion is settled; the affirmative design is not. |
| 7 | Can a `RemotePolicy` source be reached at all for version 1, and does §148's "validated" mean symmetric HMAC or an asymmetric signature over a versioned envelope? The intended backend supports two of §145's ten capabilities on its released branch, and that branch's signing authenticates the channel rather than the policy author. | **OG-2** | Whether the Service ever holds a job in `waitingForPolicy` for a remote reason, and what section 10's status surface can honestly report about a remotely disabled provider. |
| 8 | Where do numeric limits — per-dimension concurrency ceilings, the disk headroom floor, rate ceilings, timeouts — come from when remotely overridden? The only vehicle is an unschematised metadata blob CloudMapped alone would interpret, which is the vector §147 forbids. | **OG-3** | The configurable floor in section 11.3 and the resource-awareness inputs feeding the scheduler. |
| 9 | What is the Apple Developer Team ID? | **OG-7** | Nothing in the process model. All signing, notarisation, App Group prefixes, Keychain access groups and any peer code-signing requirement used for IPC authentication in section 7.2. |
| 10 | Does the Service require a power assertion API on non-Apple platforms to satisfy §166, and what is the equivalent guarantee where none exists? | — | The power-assertion row of section 11.2 on the roadmap platforms of sections 4 and 5. Not needed for the first shipping target. |
| 11 | What are the default values for the disk headroom floor, the reservation safety margin, and the idle timeout after which an on-demand Service exits? | — | Deliberately not chosen. Numbers invented in a design document become constants nobody revisits; these belong in configuration with defaults justified against measurement. |
