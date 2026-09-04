# 10. rclone is an execution backend, never the architecture

- **Status:** Accepted
- **Date:** 2026-09-04
- **Brief:** §3, §27, §99, §100, §101, §102, §103, §104, §105

## Context

The brief says two things about rclone that are read as a contradiction and are
not one.

**§100 is enthusiastic.** rclone is named a strong candidate for providers,
transfers, checksums, sync, provider-to-provider, bandwidth, multipart and
retries — eight of the hardest things CloudMapped has to do. The section then
ends with the sentence that governs the rest of it: *CloudMapped owns
orchestration.*

**§3 is prohibitive.** Among the seven shapes CloudMapped must not take is
*a GUI wrapper around rclone*, sitting beside *a GUI wrapper around rsync* and
*a set of provider-specific hacks*.

The prohibition is not on using rclone. It is on letting rclone's model become
CloudMapped's model. The wrapper shape has recognisable symptoms: an `Endpoint`
that is really an rclone remote; `ProviderCapability` derived from which flags a
given rclone version accepts; a `RoutePlanner` that is a command-line builder;
verification that is an exit code; and a product whose ceiling is whatever
rclone happens to support this year. Every one of those is a place where
orchestration has quietly moved out of CloudMapped, which is exactly what §100's
last sentence forbids.

**§99 puts rclone on a specific rung.** The reuse ladder is OS-native API, then
mature maintained dependency, then custom implementation, and it instructs that
major choices are recorded — this ADR is that record. Rung one is not empty for
a native macOS product: URLSession, the Apple cryptography and file-coordination
APIs and the provider HTTP surfaces are all directly available, which is why
`NativeExecutor` is where the ladder points first. rclone sits on rung two, and
has to earn its place against a native implementation rather than displace one.

**§101 has already settled the shape.** It lists seven possible backends —
`NativeExecutor`, `RcloneExecutor`, `RsyncExecutor`, `FXPExecutor`,
`ProviderServerSideExecutor`, `PeerToPeerExecutor`, `RelayExecutor`. rclone is
one of seven, in a slot named for a role rather than for a tool, and
`docs/ARCHITECTURE.md` section 8 fixes `TransferExecutor` as *the swappable
engine that performs an operation*. Swappable is the operative word.

**§27 is what makes swappability real rather than aspirational.** Host
applications request *transfer this item to Endpoint X*; they must never request
*run rclone command XYZ with these flags*. §27 states plainly what that buys:
rclone replacement, native provider migration and server-side transfer
improvements, all without modifying every consuming app. This is the load-bearing
rule of this ADR. As long as no consumer can name an executor, the choice of
executor stays reversible for the life of the product.

### What the estate actually contains

From the verified survey, and from nowhere else:

- **MeedyaDL has the acquisition half of rclone and none of the execution
  half.** rclone is registered in `src-tauri/tool-versions.toml` under
  `[rclone]` and in `dependency_manager.rs` (`get_rclone_url()`, around line
  1164), with a platform-and-architecture URL resolver, a version floor of
  `1.60.0`, and licence clearance recorded in that repository's
  `THIRD_PARTY_LICENSES.md` and `ACKNOWLEDGEMENTS.md`. There is **zero
  invocation code**: no subprocess spawn, no setting, no IPC command, no user
  interface. The work is deferred to that project's M11, issue #859.
- **No other sibling touches it.** MeedyaConverter — the reference integration
  under §209 and the only repository shipping working cloud transfer code —
  has no rclone, no WebDAV and no Bunkr anywhere in `Sources/`, `Tests/`,
  `docs/` or its root Markdown. MeedyaManager has no occurrence of `rclone`
  at all.

So nothing in the organisation has ever driven rclone. §27 is trivially
satisfied by the estate today because nothing invokes it, and every line of an
`RcloneExecutor` is new work.

### The house pattern for external binaries is the opposite of §104

This matters more than the rclone gap, because it is where CloudMapped will be
tempted to reuse code that does not fit.

- **`$PATH` is trusted first, by design.** `dependency_manager.rs` Step 0 and
  `adopt_system_tool_if_available()` run `which`/`where` **first** and adopt the
  discovered binary in place, recording it through a `.external-path` pointer
  and a `.source` marker such as `brew:ffmpeg`. That repository's own audit
  document, `.github/audits/package-manager-abstraction-design-2026-08-10.md`,
  makes reuse of system-installed tools an **explicit product goal**. It is a
  considered position, not an oversight.
- **The guard is thin, and absent on one platform.** `is_trusted_binary()`
  checks that the path is absolute, that the file exists, and that its parent
  directory is not world-writable (Unix `& 0o002`). On Windows it returns
  unconditionally `true`.
- **"Known hash" is aspirational everywhere.** **No external binary is
  hash-pinned anywhere in MeedyaDL.** The `[mirror.asset_hashes]` and
  `[gpac.windows_installer]` tables are commented-out templates carrying
  all-zero placeholders; the active tables carry no hashes. The **primary**
  download path calls `archive::download_and_extract()` with no hash argument at
  all, and only the mirror fallback passes an `expected_sha256` that is always
  `None`. Release CI checksum verification is explicitly opportunistic —
  warn-and-continue when the mirror publishes no checksum.
- **"Known version" is a floor, not a pin.** `minimum_version` plus GitHub
  `latest` resolution at runtime, against a mirror whose own `release_tag` is
  the mutable string `"latest"`.
- **Child processes inherit the environment verbatim.** Across 73
  `Command::new` sites in 15 files there is not one `.env(`, `env_clear` or
  `env_remove`.

For a media-download tool the worst outcome of a wrong binary is a failed
download. CloudMapped moves user data and resolves credentials, so the worst
outcome is data loss or credential disclosure, and §104 is unambiguous: the
first executable found on `$PATH` is never trusted; bundled means known
location, known version, known hash. The postures cannot be reconciled, and
CloudMapped takes the strict one.

### The estate's genuinely strong pattern is in the packaging repository

`dockerWrapperForMeedyaDL` already does fail-closed supply-chain verification
properly, and it is the shape worth reimplementing:

- `portable-template/BUILD-INFO.json` — a manifest of record carrying the
  pinned upstream commit, per-architecture image identifiers and the archive
  SHA-256.
- `scripts/assemble-bundle.sh` — **refuses to assemble on a hash mismatch**, and
  generates a `SHA256SUMS` covering every file.
- `scripts/verify-release.sh` — six layers: outer hash, `unzip -t`, extract,
  inner `sha256sum -c`, `jq empty`, `sh -n` over every script, `gzip -t`, then
  forbidden-file assertions.

There is a Swift-side precedent too: MeedyaConverter's `scripts/bundle-ffmpeg.sh`
stages SHA-256-verified, pin-locked binaries into `Contents/Helpers` and fails
closed, and its `scripts/codesign.sh` signs nested Mach-O recursively with
`--options runtime --timestamp`, deliberately not `--deep`. That is the shape a
bundled rclone would have to follow.

### Placement is already decided

**ADR-0008** (decision **D-007**) fixes where a subprocess may run: the File
Provider extension and the User Session Agent never spawn one; `RcloneExecutor`
is permitted only in the Background Transfer Service, only in
Direct-distribution builds; native Swift executors are the default everywhere.
This ADR does not reopen that and does not restate its reasoning.

**This ADR claims no `Decision ID`.** The placement half of the rclone question
is **D-007**, recorded in ADR-0008; the architectural role of an execution
backend is not carried as a separate row in `PROJECT.md ## Decision log`. One
row keeps one ADR.

## Decision

**rclone is one `TransferExecutor` among the seven §101 names, and nothing
else.** CloudMapped owns orchestration, route planning and provider policy.
Specifically, and non-negotiably:

1. **The `RoutePlanner` selects the executor; nothing requests one.** A
   `TransferIntent` carries a desired outcome. The `RoutePlan` names the route
   and the executor, and is inspectable in dry-run. Which executor ran appears
   afterwards, in the `TransferReceipt`, as provenance under §20.
2. **§27 is enforced as a contract, not a habit.** No `ClientScope`, no
   Integration SDK method, no IPC message and no configuration key permits a
   consumer to name an executor, pass a flag, or express a preference for
   rclone. A host application that wishes to influence routing does so through
   §86's route preference, which is expressed in CloudMapped's vocabulary.
3. **Nothing rclone owns is allowed to become CloudMapped's model.** An rclone
   remote is never an `Endpoint`; rclone's flag surface is never a source of
   `ProviderCapability`; a `ProviderManifest` is never generated from an rclone
   backend list; an exit code is never verification evidence; and the
   `TransferJob` journal, the transform pipeline and safe commit are CloudMapped's
   regardless of which executor moved the bytes.
4. **The platform must build, test and ship with `RcloneExecutor` compiled
   out.** This is the mechanical test of this whole ADR: a build flag, exercised
   in CI, not a stated intention. If the product cannot pass its suite without
   rclone, it has become the thing §3 forbids.
5. **Placement follows D-007 exactly** — Background Transfer Service only,
   Direct-distribution builds only. Never the File Provider extension, never the
   User Session Agent, never an embedded runtime inside a sandboxed host.

**If rclone is ever bundled, §102 applies in full, and every clause of it:**

| §102 requirement | How it is satisfied |
| --- | --- |
| **Known version** | An exact version pinned in committed configuration, resolved at build time. Never a floor, never `latest`, never runtime resolution. |
| **Known path** | A fixed location inside the signed application bundle, resolved from the bundle, never searched for. |
| **Hash or signature** | A recorded SHA-256 verified at staging time by a script that **fails closed**, and the executable signed and notarised as part of the bundle. |
| **Security monitoring** | A named owner tracking upstream advisories and releases, recorded in `docs/DEPENDENCIES.md` under §105. |
| **No public RC API** | The remote-control server is never enabled. Not defaulted off — not available. |
| **Restricted IPC** | Communication is over the process's own pipes within the Background Transfer Service. No listening socket, no localhost management surface; §114 already forbids an unauthenticated one. |
| **Ephemeral credentials and configuration** | Configuration and credentials are supplied per job and never persist to disk in cleartext. A `CredentialReference` is resolved as late as possible and the resolved secret is never written to a configuration file. |

**Two additions this ADR makes to §102**, both motivated by the survey rather
than by the brief:

- **The child's environment is constructed, never inherited.** The subprocess is
  launched with an explicitly built environment, because the estate's convention
  is verbatim inheritance and a process holding resolved credentials must not
  pass the parent's environment on.
- **Failures are translated.** An executor's diagnostics are mapped into
  CloudMapped's own error taxonomy before they reach a user or a receipt, so
  that §83's explainability requirement holds on the rclone path as it does on
  the native one.

**`$PATH` is never searched (§104).** CloudMapped ships no discovery step. §104
permits an external binary with explicit discovery and version validation;
version 1 does not exercise that branch at all — there is no supported external
rclone. If one is ever supported it will be an absolute path nominated
explicitly by an administrator, version-validated and hash-recorded, and the
executor will still be optional.

**Nothing is bundled before §105's registers carry it.** `LICENSING.md`,
`THIRD_PARTY_NOTICES.md` and `docs/DEPENDENCIES.md` are updated in the same
change as the adoption, with component, purpose, version, licence, source,
bundled-or-external status, platforms, security-update posture and replacement
strategy. rclone is a *candidate* in `LICENSING.md` today and must not be moved
into `THIRD_PARTY_NOTICES.md` on the strength of being considered.

**§103 governs rsync identically and more strictly.** `RsyncExecutor` stays a
named seam with no implementation, and is not bundled without a current legal
and security review. No such review exists.

### Where this departs from the brief's literal text

**§100's list is taken as a description of rclone's strengths, not as a
partition of CloudMapped's responsibilities.** Three entries on that list are
declined outright:

- **Providers.** Provider identity, the `ProviderManifest`, capability
  declaration and the conformance suite (§32, §151) remain CloudMapped's. A
  "provider" that existed only as an rclone remote could not carry a manifest,
  could not declare a `ProviderSpecificationVersion` and could not pass
  conformance — and the set of providers would become rclone's set, which is
  §3's forbidden shape stated precisely.
- **Sync.** The sync model, its state machine and its conflict semantics are
  CloudMapped's (§72). rclone may perform a byte-moving operation *within* a
  sync; it does not become the sync engine.
- **Checksums.** Verification is a journal state, not a step inside an executor.
  An executor may *supply* checksum evidence; the verifier that decides whether
  a job may reach `committed` is CloudMapped's, because §254 makes that the
  difference between a safe commit and a plausible one.

The remaining entries — transfers, provider-to-provider, bandwidth, multipart,
retries — are genuine executor concerns and are exactly where an
`RcloneExecutor` may be worth its cost. §100's closing sentence, *CloudMapped
owns orchestration*, is the part of the section this ADR follows literally.

**§104 is exceeded rather than followed.** Its external branch permits a
discovered binary with version validation; CloudMapped supports no external
binary at all in version 1. Stricter than the text, in the direction the text
points.

## Consequences

- **Bundling adds supply-chain surface that CloudMapped would rather not
  own.** A third-party executable inside a signed, notarised bundle makes its
  vulnerabilities CloudMapped's vulnerabilities and its release cadence
  CloudMapped's triage queue. §102's security-monitoring clause is a standing
  obligation with a named owner, not a one-off check, and nobody currently owns
  it. A pinned version also ages: the pin that makes the build reproducible is
  the pin that leaves a known defect in the field until someone re-pins it.
- **§105's register obligations slow every adoption, deliberately.** Three files
  in one change, plus a licence assessment, plus a security review. Adoption
  becomes a piece of work rather than a dependency line, which is the point and
  is also a real cost in time.
- **rclone's licence has not been assessed and this ADR does not assess it.** It
  must be read from the pinned version's own licence file and evaluated for
  compatibility with proprietary distribution — **including transitive
  dependencies** — under `LICENSING.md` section 2.4 and D-001, before a single
  byte is bundled. A sibling repository recorded its own clearance for its own
  product under its own licence posture; that clearance is not transferable and
  is not evidence for CloudMapped. **If the assessment fails, this ADR still
  stands** and rclone simply never ships: the executor remains a
  compiled-out seam. That is a real possible outcome.
- **Native executors must be good enough to stand alone, so rclone can never be
  a schedule shortcut.** The File Provider extension, the User Session Agent and
  every sandboxed build have no rclone at all, so every capability the product
  advertises must be delivered natively anyway. rclone cannot be the reason a
  provider ships or a feature is promised. At best it is a breadth or
  performance optimisation on one path in one channel — which means the engineering
  work is not reduced by having it, only supplemented.
- **Two executor paths mean two test paths.** Any behaviour reachable through
  both `NativeExecutor` and `RcloneExecutor` is tested twice, and a defect can
  exist on one only. The Direct and sandboxed builds diverge in mechanism and
  must be shown to converge in outcome. This is duplicated work with no
  user-visible benefit.
- **§104 compliance is new work, not a pattern to copy.** `dependency_manager.rs`
  cannot be reused unmodified: its discovery order, its `.external-path`
  adoption, its `is_trusted_binary()` guard — which is unconditionally `true` on
  Windows — and its absent hash pinning all fail CloudMapped's posture. Hash
  pinning, an immutable version pin, environment construction, remote-control
  suppression and ephemeral credential handling must all be built here. The
  strongest available precedents are in POSIX shell in a packaging repository
  and in one Swift staging script, not in a reusable runtime component.
- **Divergence from house practice has a maintenance cost.** The organisation's
  binary-adoption code cannot be shared with CloudMapped in either direction,
  and an engineer moving between MeedyaDL and CloudMapped meets the opposite
  convention with the same vocabulary. Accepted, and already recorded under
  deliberate divergences in `PROJECT.md`.
- **Shipping a third-party executable weakens the hardened runtime in the one
  channel that carries it.** Library validation must generally be relaxed for a
  binary built by someone else; a sibling's directly distributed build sets
  `cs.disable-library-validation`, `cs.allow-unsigned-executable-memory` and
  `cs.allow-dyld-environment-variables` for exactly that reason, while its App
  Store variant, carrying only sandbox, network and file-access entitlements,
  cannot ship such a binary at all. Paying that in one process in one
  distribution channel for a performance option is the trade this ADR accepts,
  and it is a security cost, not a neutral one.
- **In exchange, and this is the whole point:** §100's breadth becomes reachable
  without pretending it is native, the `RoutePlanner` gains a real alternative to
  weigh, and because §27 holds, removing rclone later is a Runtime change with
  zero consumer impact. The reversibility is the asset; the executor is
  incidental.

## Open questions

- **Is rclone bundled in version 1 at all?** Not decided here. This ADR fixes
  the role, the placement constraints and the conditions of entry; adoption is a
  separate decision requiring the licence assessment, the §105 registers and a
  security review, and it should be recorded as its own ADR.
- **Where would rclone actually beat a native Swift executor?** Unmeasured. No
  benchmark exists in this project or anywhere in the estate, and nothing in the
  organisation has ever executed rclone. Adopting on the strength of §100's
  adjective, without measurement, would turn §99's *record major choices* into a
  rationalisation rather than a record.
- **rclone's licence at the pinned version.** Not assessed. Blocks bundling
  outright.
- **§103's rsync review.** No legal or security review of rsync exists anywhere
  in the organisation. `RsyncExecutor` therefore stays a named seam with no
  implementation, and remote and block-level functionality that might have used
  it is unevaluated.
- **OG-7 — Apple Developer Team ID.** Not supplied. No signed, notarised,
  Gatekeeper-validated build has been produced, so the bundled-helper path — the
  staging script, the recursive nested signing, the stapled result — has never
  been exercised end to end. Blocks all signing and notarisation. Not closed
  here.
- **OG-4 — PKG and Developer ID Installer certificate.** The Background Transfer
  Service is the only process permitted to host `RcloneExecutor`, and how that
  Service is installed is unsettled: no `APPLE_INSTALLER_*` secrets and no
  installer certificate exist organisation-wide. This does not change the
  executor's placement, but it blocks shipping the Service at all (§106–§110).
  Not closed here.
- **What supervises the subprocess?** MeedyaDL's `engine_runner.rs`,
  `companion_supervisor.rs` and `queue_watchdog.rs` are the estate's most
  developed shapes for stdio piping, idle watchdogs, soft-error detection and
  stall escalation — but they are Rust, and none of them has ever driven rclone.
  Whether CloudMapped reimplements that shape in Swift or designs fresh is not
  decided here.
