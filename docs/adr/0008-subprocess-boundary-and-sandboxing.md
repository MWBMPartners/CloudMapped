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

1. **An inherited sandbox grants nothing new, and transfers less than it
   looks.** A child signed with `com.apple.security.inherit` inherits the
   parent's restrictions exactly, and it inherits the parent's **static**
   entitlements — *not* the dynamic access the parent acquired at runtime. An
   earlier draft of this ADR concluded from that the subprocess was simply
   "blind"; the accurate position is narrower and more demanding. A
   security-scoped bookmark the parent resolved, or a path the user chose in an
   open panel, does not cross the process boundary on its own: it has to be
   handed over deliberately, as an already-open file descriptor or as a bookmark
   the child is given and resolves for itself. So a subprocess *can* be given
   sight of the right files — but doing so is real engineering that must be
   designed, tested and kept correct for every path a transfer touches, and it
   never widens the inherited sandbox to arbitrary user paths.
2. **Entitlement exceptions must be justified per helper, every time.** A second
   premise worth correcting: library validation governs the libraries and
   frameworks loaded **into** a process, not whether a process may launch
   another executable. Third-party provenance alone therefore requires no
   entitlement exception, and bundling rclone does not by itself imply
   `cs.disable-library-validation`, `cs.allow-unsigned-executable-memory` or
   `cs.allow-dyld-environment-variables`. Each of those is justified — or
   refused — per helper, against what that helper actually loads: a binary that
   loads only its own statically linked code is a different case from one that
   `dlopen`s plugins or allocates executable memory. **MeedyaConverter sets
   exactly those three in its Direct build**, while its App Store variant
   carries only `app-sandbox`, `network.client`,
   `files.user-selected.read-write`, `files.bookmarks.app-scope` and
   `files.downloads.read-write`. That evidences how one sibling configured one
   helper; it is not evidence that the exceptions are generally necessary, nor
   that an App Store build could categorically never carry a bundled
   executable. The cost this decision actually accepts is a recurring review
   burden: every executor, and every upgrade of one, has to re-establish which
   exceptions it needs and why. At the other end of the range, that same
   codebase performs SFTP by shelling out to the system's own `/usr/bin/scp`,
   which needs no exception at all.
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
  setting, no IPC command, no UI — deferred to its M11 milestone. No rclone
  invocation was found in any of the repositories surveyed, at the revisions
  surveyed, so no working integration is being displaced here. That is a
  statement about the survey's coverage, not proof that nobody in the
  organisation has ever executed rclone.
- **§44 has zero precedent in any surveyed repository** — again, a scoped
  finding rather than a claim that nobody has ever shipped one — which is why
  the extension gets the most conservative posture available rather than the
  most capable one.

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
| **CLI (Mode C)** | No | **No** — delegates rclone to the Service | Native Swift in-process; rclone only via the Service |
| **Embedded runtime in a host app (Mode A)** | Inherits the host's status | **No** — delegates rclone to the Service | Native Swift is the only universally available set |

Five rules follow, and they are the operative part of this decision.

- **rclone runs in exactly one process; every other consumer delegates to it.**
  The CLI, and an embedded runtime inside an unsandboxed host that has opted in,
  are not additional places rclone may be spawned. They issue a transfer request
  and the background Transfer Service executes it, exactly as any other consumer
  does. Delegation is the rule because one place must own process supervision,
  stdio draining, stall detection, orphan cleanup, credential resolution and
  §102's bundling constraints; a second copy of that machinery in a CLI would be
  a second home for the same class of bug and a second surface holding resolved
  credentials. An earlier version of the table above read as though the CLI and
  an opted-in host could spawn rclone themselves — they may not, and ADR-0010's
  placement clause and `PROJECT.md`'s D-007 row state the same rule.
- **Native Swift executors are the default, not the fallback.** rclone is an
  optimisation available in one process in one distribution channel. The platform
  must build, test and function fully with `RcloneExecutor` compiled out
  entirely, and CI must prove that configuration rather than assume it.
- **No consumer may observe which executor ran (§27).** The executor appears in
  the `TransferReceipt` as provenance (§20) and nowhere in the request path. This
  is what permits rclone to be replaced, or a native provider implementation to
  supersede it, without touching a consuming application.
- **If rclone is bundled, it is bundled strictly (§102, §104):** a known version,
  a known bundled location, a verified hash or signature, security monitoring,
  **no remote-control server at all**, restricted IPC, and ephemeral credentials
  and configuration that never persist to disk in cleartext. ADR-0010 settles
  the control surface and this ADR does not reopen it: communication is over the
  subprocess's own pipes, with no listening socket and no localhost management
  endpoint, so §102's "no public RC API" is read as *not available* rather than
  *defaulted off*. **The first executable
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
  third-party licence obligation, whatever entitlement exceptions its loading
  behaviour turns out to require, and a code path most users never exercise.
  Deleting `RcloneExecutor` later must stay cheap, and §27 is what keeps it
  cheap.
- **Every entitlement exception is a real security cost, and one that has to be
  re-argued rather than inherited.** `cs.disable-library-validation` and its
  neighbours exist to be load-bearing. Bundling a third-party binary does not
  automatically require them — but where a particular helper's loading
  behaviour does, switching them off in the Direct build weakens the process
  that moves user data most, and the justification has to be re-established for
  that helper and for every upgrade of it rather than copied from a sibling's
  entitlement file.
- **App Store distribution costs rework, and this ADR does not claim it is
  impossible.** Confining rclone to Direct builds is this project's rule; it is
  not a finding that App Store review would categorically refuse a bundled
  executable, which is a question that would have to be tested against review
  rather than asserted from an entitlement file. Either way, shipping to the App
  Store would mean the MAChiver-style two-target, two-bundle-identifier split,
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
  tools.** It is the highest-risk item in the brief, no precedent for it was
  found in any surveyed repository, and this decision denies it the escape hatch
  of shelling out. That is the correct trade and it is still a constraint the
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

- **OG-4 — the Transfer Service's deployment model.** **Narrowed after
  independent review.** The earlier framing here was wrong twice over: a
  LaunchDaemon does *not* require a PKG — on the macOS 15 floor,
  `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled inside the
  application, with user approval and no installer package — and
  agent-versus-daemon placement does not by itself determine whether the Service
  is sandboxed. A PKG and a Developer ID **Installer** certificate are needed
  only for deployment models that genuinely require one: managed or MDM rollout,
  or provisioning the Service before the application is first launched. What is
  open is therefore *which deployment model the Service ships under*, not
  whether a daemon can exist. It stays open because no `APPLE_INSTALLER_*`
  secrets and no Developer ID Installer certificate were found anywhere in the
  surveyed configuration — MeedyaConverter removed its `.pkg` path for that
  reason — so the installer path carries provisioning work the
  bundled-registration path does not. Named here; **not closed here**.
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
  yet, and the survey found no rclone invocation in any of the repositories it
  covered to measure against.
- **The `PlatformCapability` reporting of executor availability needs a
  specification.** The capability layer must express "this build, in this
  process, can spawn a subprocess" so that `EffectiveCapability` narrows
  correctly, and the user-facing reason string (§83) must not leak the executor
  name in a way that contradicts §27. The seam is named in
  `docs/ARCHITECTURE.md` §5; its contents are not yet written.
