# 8. Sandboxed File Provider extension; subprocesses only in the Transfer Service

- **Status:** Accepted
- **Date:** 2026-09-04
- **Decision ID:** D-007
- **Brief:** §44, §100, §101, §102, §104, §106, §112, §128, §129, §229

## Context

Three parts of the brief pull against each other.

- **§44 requires a replicated File Provider extension** —
  `NSFileProviderReplicatedExtension`, domains, the working set, sync anchors,
  `fetchContents`, `ContentVersion` and `MetadataVersion`. macOS will not host
  that extension unless it is sandboxed. This is not a preference the project can
  trade away.
- **§128 says "prefer sandbox where practical"** for the directly distributed
  macOS product, on top of Developer ID, hardened runtime, notarisation and
  stapling.
- **§100 names rclone a strong candidate** for providers, transfers, checksums,
  sync, provider-to-provider work, bandwidth, multipart and retries; **§101**
  lists `RcloneExecutor` among the seven `TransferExecutor` backends; and
  **§229** puts `Executors/Rclone/` in the source tree. An rclone executor is, by
  definition, a subprocess.

### What the constraint is *not*

It is tempting — and it has been written down in this organisation — to state the
conflict as "App Sandbox and `Foundation.Process` are incompatible".
**That claim is false**, and an independent Codex review caught it in the draft
architecture before it reached any code. A sandboxed application *may* execute a
helper it ships inside its own bundle, and a helper signed with
`com.apple.security.inherit` runs under the parent's sandbox. Recording the
correction here matters more than the embarrassment: the false version is the
kind of premise that quietly forecloses designs nobody re-examines.

### What the constraint actually is

The real constraints are narrower, and still decisive.

1. **An inherited sandbox grants nothing new.** A child signed with
   `com.apple.security.inherit` inherits the parent's restrictions *exactly*. An
   rclone subprocess launched from a sandboxed component therefore reaches only
   what the parent already holds — the container, plus whatever arrived through
   user selection or a security-scoped bookmark — and never arbitrary user paths.
   A transfer engine that cannot see the user's files is useless. The subprocess
   is permitted; it is simply blind.
2. **Library validation blocks third-party binaries.** Shipping an executable
   built by someone else generally requires relaxing
   `cs.disable-library-validation`, and sometimes
   `cs.allow-unsigned-executable-memory` and
   `cs.allow-dyld-environment-variables`. **MeedyaConverter sets exactly those
   three in its Direct build.** Its App Store variant carries only `app-sandbox`,
   `network.client`, `files.user-selected.read-write`, `files.bookmarks.app-scope`
   and `files.downloads.read-write`, and cannot ship such a binary at all. The
   distinction is third-party provenance, not subprocesses as such: that same
   codebase performs SFTP by shelling out to the system's own `/usr/bin/scp`,
   which raises none of these questions.
3. **A File Provider extension is an app *extension*, not an app.** Its sandbox
   is tighter than an application's and its lifecycle is short and
   system-managed — the system starts and stops it around demand. That is a poor
   host for supervising a long-running transfer subprocess even where the
   entitlements would permit one.
4. **App Store review adds further restriction** on shipping and executing
   bundled executables, independently of the technical sandbox.

### What the estate shows

- **MAChiver split into two targets and two bundle identifiers** over exactly
  this tension, recorded in its own
  `.claude/memory/project_dual_distribution.md`. The split is real house
  precedent and the shape to reach for if App Store distribution becomes a
  requirement. That file states the reason in the blunt "`Foundation.Process` is
  incompatible with App Sandbox" form corrected above; the *conclusion* it
  reached — separate the subprocess-using variant from the sandboxed one — holds
  under the accurate constraints too.
- **MeedyaDL has done the licence and acquisition work for rclone and none of the
  execution work.** rclone is registered in `src-tauri/tool-versions.toml` and in
  `dependency_manager.rs` with a version floor of 1.60.0, and cleared in
  `THIRD_PARTY_LICENSES.md`. There is **zero invocation code** — no spawn, no
  setting, no IPC command, no UI — deferred to its M11 milestone. Nothing in the
  estate has ever run rclone, so no working integration is being displaced here.
- **§44 has zero precedent anywhere in the organisation**, which is why the
  extension gets the most conservative posture available rather than the most
  capable one.

### The seam already exists

**§106 already splits the User Session Agent from the background Transfer
Service.** The subprocess boundary can therefore land on a seam the brief drew
for other reasons, instead of inventing a new one. **§27** makes the boundary
safe to move later: a host application asks to *transfer this item to endpoint X*
and never to *run rclone with these flags*, so which executor ran is
CloudMapped's business alone.

## Decision

**The File Provider extension is sandboxed and never spawns a subprocess. Native
Swift executors are the default everywhere. An `RcloneExecutor` is permitted only
inside the background Transfer Service, and only in Direct-distribution builds.**

| Component | Sandboxed | May spawn a subprocess | Executors available |
| --- | --- | --- | --- |
| **File Provider extension** | Yes, mandatory | **Never** | Native Swift only |
| **User Session Agent** | Yes | No | Native Swift only |
| **Background Transfer Service** | Distribution-dependent | Only in Direct builds | Native Swift always; `RcloneExecutor` only here, only in Direct builds |
| **CLI (Mode C)** | No | Yes, under the same binary-trust rules | Native Swift always; rclone where the build includes it |
| **Embedded runtime in a host app (Mode A)** | Inherits the host's status | Only if the host is unsandboxed and has opted in | Native Swift is the only universally available set |

Four rules follow, and they are the operative part of this decision.

- **Native Swift executors are the default, not the fallback.** rclone is an
  optimisation available in one process in one distribution channel. The platform
  must build, test and function fully with `RcloneExecutor` compiled out
  entirely, and CI must prove that configuration rather than assume it.
- **No consumer may observe which executor ran (§27).** The executor appears in
  the `TransferReceipt` as provenance (§20) and nowhere in the request path. This
  is what permits rclone to be replaced, or a native provider implementation to
  supersede it, without touching a consuming application.
- **If rclone is bundled, it is bundled strictly (§102, §104):** a known version,
  a known bundled location, a verified hash or signature, security monitoring, no
  public remote-control API, restricted IPC, and ephemeral credentials and
  configuration that never persist to disk in cleartext. **The first executable
  found on `$PATH` is never trusted** — §104 — which is a deliberate divergence
  from MeedyaDL, where PATH-discovered binaries are a stated product goal;
  CloudMapped moves user data, so its `dependency_manager.rs` cannot be reused
  unmodified.
- **The privilege rules hold regardless of executor (§112).** No component runs
  as root; a subprocess in the Transfer Service inherits that service's identity
  and credential scope and gains nothing by being a subprocess. `RsyncExecutor`
  is out of scope until §103's legal and security review happens.

### Where this departs from the brief's literal text

- **§229 places `Executors/Rclone/` in the tree as an unqualified sibling of
  `Executors/Native/`.** Both directories exist under this decision, but they are
  not peers: `Native/` is linked into every component, `Rclone/` into exactly one
  component in one distribution channel. The brief's intent — that rclone is
  available as a backend — is preserved; its implication of symmetry is not.
- **§100 calls rclone a strong candidate for checksums, sync and
  provider-to-provider transfer.** Those capabilities must exist natively anyway,
  because the File Provider extension and the Agent can never call rclone. rclone
  can accelerate them; it can never be the only implementation of them.
- **§128's "prefer sandbox where practical" is read as mandatory for the
  extension and the Agent**, and as distribution-dependent for the Service. That
  is stricter than the brief's wording for two components and honest about the
  third.

## Consequences

**Costs, and the things this project would rather not have:**

- **Two behaviour profiles to document, build and test.** A Direct build with
  rclone available in the Service and a build without it are different products
  with different `PlatformCapability` sets. Both need CI coverage, both need
  their own acceptance runs, and any transfer bug now carries "which profile?"
  as its first triage question. This is a permanent tax on every test matrix.
- **The native Swift executors must be genuinely good, not a compatibility
  shim.** They are the *only* option in the sandboxed components, which is to say
  the only option on the path every Finder interaction takes. Multipart, resume,
  bandwidth control, retry semantics and checksum verification all have to be
  written properly in Swift regardless of what rclone could have done. The
  survey found no verification code to inherit — MeedyaConverter constructs every
  `UploadResult` with `verified: false` and its Cloud module contains no checksum
  code — so this is new work, not a port.
- **rclone may end up carrying its weight badly.** If the native executors are
  good enough, an optional second backend that runs in one process in one channel
  is pure maintenance: a pinned version, a hash to re-verify on every upgrade, a
  third-party licence obligation, entitlement relaxations that weaken the
  hardened runtime, and a code path most users never exercise. Deleting
  `RcloneExecutor` later must stay cheap, and §27 is what keeps it cheap.
- **Relaxed entitlements are a real security cost.** `cs.disable-library-validation`
  and friends exist to be load-bearing; switching them off in the Direct build to
  host a third-party binary weakens the process that moves user data most.
- **App Store distribution is foreclosed without rework.** Shipping to the App
  Store would force the MAChiver-style two-target, two-bundle-identifier split,
  with a second entitlement set, a second signing path and a second support
  matrix. **That is the named revisit condition on D-007**, and it is recorded as
  a known future expense rather than a surprise.
- **The Service becomes the only place a whole class of bug can live.** Process
  supervision, stdio draining, stall detection and orphan cleanup are
  concentrated in one component that also has the longest lifetime and the least
  user visibility. MeedyaDL's `engine_runner.rs`, `companion_supervisor.rs` and
  `queue_watchdog.rs` are the estate's evidence that this is where the hard bugs
  are — its stall watchdog exists because of a real 1h50m silent hang.
- **The File Provider extension gets the hardest requirements and the fewest
  tools.** It is the highest-risk item in the brief, it has no precedent
  anywhere in the organisation, and this decision denies it the escape hatch of
  shelling out. That is the correct trade and it is still a constraint the
  extension's authors will feel.

**Benefits that are real, not consolation:**

- **The boundary is on an existing seam.** §106's Agent/Service split already
  exists for lifecycle reasons; this decision adds a rule to it rather than a new
  process, so the process count and the IPC surface (§114) are unchanged.
- **§3's "not a GUI wrapper around rclone" becomes mechanically checkable.**
  A build with `RcloneExecutor` compiled out either passes the suite or it does
  not. The prohibition stops being a slogan.
- **The blast radius of a compromised or misbehaving third-party binary is one
  process, in one distribution channel, holding one credential scope.** It never
  touches the extension that Finder talks to.
- **The backend stays replaceable.** Because §27 keeps executor selection out of
  the request path, a native provider implementation can supersede rclone, or
  rclone can be dropped entirely, without a single consuming application
  changing.

## Open questions

- **OG-4 — PKG and the Developer ID Installer certificate.** Whether the
  Transfer Service is a per-user launchd agent or a system LaunchDaemon decides
  its sandbox status, and therefore whether "Direct build" is even sufficient to
  make the rclone path reachable. A LaunchDaemon normally needs a PKG installer,
  and no `APPLE_INSTALLER_*` secrets or Developer ID Installer certificate exist
  organisation-wide — MeedyaConverter removed its `.pkg` path for that reason.
  Named here; **not closed here**.
- **OG-7 — Apple Developer Team ID.** The entitlement sets this decision
  describes cannot be signed or notarised without it. Scaffolding is unaffected;
  every real build is blocked. Not closed here.
- **OG-6 — App Group identifier shared with MeedyaConverter.** The Agent, the
  Service and the extension coordinate through shared container state, and App
  Group identifiers are case-sensitive at codesign time in an estate that already
  carries two bundle identifiers differing only by letter case. Must be agreed
  with that repository before either side signs. Not chosen here.
- **Whether rclone is bundled at all in version 1 is not settled by this ADR.**
  This decision fixes *where* it would be permitted to run; it does not commit to
  shipping it. That call needs a measured comparison against the native
  executors, and no such measurement exists — CloudMapped has no product code
  yet, and nothing in the estate has ever executed rclone.
- **Which rclone control surface would be used is unknown.** §102 forbids a
  public remote-control API and requires restricted IPC, which rules out the
  obvious `rclone rcd` shape, but whether the integration is one-shot commands
  with parsed output or a locally bound RC endpoint with an ephemeral credential
  has not been designed. We do not know yet, and this ADR does not pretend to.
- **The `PlatformCapability` reporting of executor availability needs a
  specification.** The capability layer must express "this build, in this
  process, can spawn a subprocess" so that `EffectiveCapability` narrows
  correctly, and the user-facing reason string (§83) must not leak the executor
  name in a way that contradicts §27. The seam is named in
  `docs/ARCHITECTURE.md` §5; its contents are not yet written.
