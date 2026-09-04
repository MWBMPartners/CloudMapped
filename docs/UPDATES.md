# CloudMapped Update Model

This document governs how a CloudMapped installation learns that a newer version exists, decides whether it is permitted to take it, and applies it without losing in-flight work: the capabilities the updater must expose, the four release channels and the rule that a user is never moved between them without saying so, the separation of update *policy* from update *transport*, the ordered update transaction, who owns the update of an embedded runtime and of a shared service, the compatibility matrix continuous integration must prove, and the state of the macOS update transport. Type names are taken from [`ARCHITECTURE.md`](ARCHITECTURE.md) section 8 and are not redefined here. No CloudMapped product code exists yet and no update infrastructure has been stood up anywhere in the organisation; everything below is normative specification written in the future voice, and nothing in it describes a mechanism that has been built, signed or served.

---

## 1. Scope: four things get updated, and they have different owners

"Update" is not one problem. CloudMapped ships in three consumption modes (ARCHITECTURE section 3.1) and each has a different party responsible for keeping it current. Conflating them is how a runtime ends up rewriting components inside somebody else's signed bundle.

| What | Who owns updating it | Transport | Brief |
| --- | --- | --- | --- |
| **CloudMapped Desktop** — the first-party macOS product, its Agent, its Service and its File Provider extension. | CloudMapped's own Update Manager. | The macOS direct-distribution updater (section 8). | §119–§123, §128 |
| **CloudMapped Runtime embedded in a host application** (Mode A) — for example, the modules a first-party application bundles to fulfil its own advertised storage features. | **The host application's own update and install pipeline.** Not CloudMapped. | Whatever that application already uses. | §124 |
| **The shared Agent and Background Transfer Service** (Mode B) — installed once, used by several MWBM products. | The service itself, through its own approved lifecycle. Host applications negotiate compatibility; they do not replace it. | The same direct-distribution updater, operating on the service's own bundle. | §125, §126 |
| **Bundled external binaries** — anything CloudMapped ships alongside its own code and executes, such as an `RcloneExecutor` payload in a Direct-distribution build. | CloudMapped, as part of its own release. | Replaced wholesale with the enclosing signed bundle; never patched in place. | §102, §104, §124 |

Out of scope here, and owned elsewhere:

| Concern | Owner |
| --- | --- |
| Which third-party components may be adopted, how they are pinned, and how their versions are advanced. | [`DEPENDENCIES.md`](DEPENDENCIES.md) (§105, §218) |
| How a build is signed, notarised and packaged so that it can be updated *to*. | [`DIRECT_DISTRIBUTION.md`](DIRECT_DISTRIBUTION.md) (§128, §129) |
| Store schema versions, migration rules, snapshots and the "extensions must not migrate" constraint. | [`DATABASE.md`](DATABASE.md) (§154–§157) |
| Provider API drift and provider retirement, which are not product updates. | [`PROVIDER_SPECIFICATION.md`](PROVIDER_SPECIFICATION.md) (§150, §178) |
| Threats against the updater itself. | [`THREAT_MODEL.md`](THREAT_MODEL.md) T-08 |

---

## 2. Required capabilities (§119)

§119 lists nine capabilities. Each is restated below as a normative requirement, with the constraint that makes it honest rather than merely present.

| Capability | Requirement | The constraint that makes it honest |
| --- | --- | --- |
| **Manual check** | A user-invoked *Check for Updates* must always be available, in every build and every channel, and must remain available when automatic checking is switched off. | It must report three outcomes distinctly: an update is available, you are already current, and the check failed. A failed check reported as "you are up to date" is a lie that keeps a user on a vulnerable build. |
| **Automatic check** | A periodic background check, on by default, with a user-visible and user-changeable cadence, and an off switch. | The cadence must not be so aggressive that the check becomes a behavioural telemetry channel (§164). The check carries only what the server needs to answer it — the fields in §214's build identification — and never a user identity, a file name, an endpoint or a provider account. |
| **Optional auto-download** | A separate setting from auto-install. When on, an available update is fetched and verified in the background so that installing is fast when the user consents. | The download competes with the user's transfers for the same network. It must be governed by the same bandwidth budget as any other CloudMapped network activity, must yield to active transfers, and must respect metered-connection and scheduling policy. An updater that starves a running backup has chosen the wrong priority. |
| **Optional auto-install** | A separate setting again, off by default. When on, a verified update is applied without further prompting. | Auto-install does not shorten the update transaction (section 5). It may not install while a `TransferJob` is in `committing`, and it may not skip the checkpoint, drain, health-check or rollback stages. "Automatic" describes the absence of a prompt, not the absence of safety. |
| **Release notes** | Per-version notes, shown before installation, for **every** version being crossed — not only the newest. | Sourced from verified change data — code, Issues, Milestone (§220) — never from commit messages alone. A user upgrading from three versions back is entitled to the two intermediate sets of notes, including any behaviour change they slept through. |
| **Deferral** | A user may postpone an update. | Deferral must be genuinely available for ordinary updates and must not re-prompt on a cadence that trains dismissal. A prompt that reappears every launch teaches users to dismiss prompts, which is precisely the reflex a security update later needs them not to have. |
| **Urgent / security handling** | A distinct update class that may raise prominence and shorten (never eliminate) the deferral window. Section 9. | Urgency may change *when* and *how insistently*; it may never change *what is verified*. No urgent update skips signature verification, checksum verification, compatibility checking or draining. |
| **Staged rollout** | The ability to publish to a fraction of a channel and widen it as evidence accumulates. Section 3.4. | Whichever mechanism is chosen must be deterministic and stable for a given installation — a user must not oscillate in and out of a rollout across checks — and must not require an identity CloudMapped otherwise has no reason to collect. |
| **Revoked builds** | The ability to declare a published build unsafe, stop it being offered, and reach copies that already have it. Section 10. | Revocation must be authenticated, because a forged revocation is a denial of service against every installation and a suppressed revocation leaves users on a build known to be dangerous. Today there is no authenticated channel to carry it (**OG-2**). |

### 2.1 Two capabilities every one of these depends on

- **The updater is not gateable.** Whatever remote policy CloudMapped consults, the updater must be forced back on if a payload tries to disable it. The house precedent recorded in the verified survey does exactly this: a small set of keys — including the updater — is forced back on by a sanity floor so that a hostile or corrupt payload cannot make the fleet both blind and un-patchable. CloudMapped adopts the same rule.
- **Every stage is observable.** Update state appears in diagnostics (§162) with the current version, channel, last successful check, last failure and reason, deferral state, and the identity of the last applied update. An updater whose failures are silent is indistinguishable from one that does not run.

---

## 3. Channels (§120, §194, §212, §213)

### 3.1 The four channels, and the one branch they map to

| Channel (§120) | Branch (§194) | Example version (§213) | Who it is for | What it promises |
| --- | --- | --- | --- | --- |
| **Alpha** | `alpha` | `1.4.0-alpha.37` | Internal and consenting early testers. | Nothing. Features may be incomplete, data formats may change, migrations may be re-run. |
| **Beta** | `beta` | `1.4.0-beta.12` | Testers who accept instability but not data loss. | Feature-complete for the release, data-safety semantics honoured. |
| **Release Candidate** | `release-candidate` | `1.4.0-rc.3` | Users who want the next release early. | Believed shippable; only fixes land after this point. |
| **Stable** | `main`, at a stable tag | `1.4.0` | Everyone else. The default. | The supported product. |

`working/*` branches produce development artefacts only (§212). They are never a channel, never published to a user, and never carry an appcast entry.

### 3.2 "Stable" and "main" name the same tier

§120 names the fourth channel **Stable**. §194 names the fourth branch **main**. They are one tier described twice, and the project reads them as one — this is recorded in `PROJECT.md`'s Constraints section. The consequences are mechanical:

- The user-facing channel name is **Stable**. The branch name is **main**. Both appear, in their own contexts.
- There is no branch called `stable` and none is created.
- A document, a workflow or a settings label must not imply that Stable and main are two things that could ever diverge.

### 3.3 A user is never silently moved between channels

§120's one-line rule is the strongest constraint in this document, because every plausible violation of it looks like a convenience at the time. It resolves into the following requirements.

| Rule | What it forbids in practice |
| --- | --- |
| **Channel is explicit, persisted per installation, and visible.** It is shown in the interface and carried in §214's build identification and in diagnostics. | A channel that is inferred from the build, or from a server response, or from which artefact happened to be downloaded. |
| **Changing channel is a user action, and the confirmation states the consequence.** | A settings toggle that silently changes the update stream. Moving from Stable to Alpha means accepting pre-release builds; moving from Alpha to Stable may mean waiting on the current build for a long time, or a downgrade. Both must be said before the change, not after. |
| **A build never changes its own channel.** Not on first launch, not during migration, not on reinstall, not on restore from backup. | An installer that "helpfully" puts a returning Beta tester back on Stable. |
| **Remote policy may narrow, never reassign.** Policy may decline to offer an update on a channel — that is data (§147). Policy may not move an installation to a different channel, because that is an instruction, and the policy channel is untrusted input (**OG-2**, THREAT_MODEL T-14). | A server-side "migrate these users to Beta" flag of any kind. |
| **Reinstalling or updating never resets the channel.** | An update that ships with a default channel and applies it over the user's stored choice. |
| **A downgrade is never silent and never implicit.** Moving to a lower channel can mean the newest available version there is *older* than the one installed. | Automatically installing an older build because it is the newest on the newly selected channel, and in particular allowing a store written by a newer build to be opened or migrated downward — [`DATABASE.md`](DATABASE.md) section 2.6 forbids downward migration outright. |

The honest handling of the last row has more than one acceptable answer and this document does not choose one. The options are recorded in the open questions.

### 3.4 Staged rollout within a channel

Staged rollout (§119) is a property *within* a channel, never a way of moving someone between channels. Three mechanisms are possible and none is chosen here, because two of them depend on **OG-2**:

| Mechanism | How it works | What it needs | Status |
| --- | --- | --- | --- |
| **Server-side cohorts** | The policy service decides which installations are offered the build. | Percentage, allow/deny and segment support on the policy backend, plus a stable context value to bucket on. The verified survey found this exists only on an unmerged branch of the intended backend, whose bucketing value is an opaque, never-authenticated string. | Blocked by **OG-2**. |
| **Client-side deterministic bucketing** | The client hashes a stable, local, non-identifying installation value and compares it against a published rollout fraction carried in the update descriptor. | A rollout fraction in the descriptor, and a bucketing value that is stable across checks, unique per installation, and useless as an identifier elsewhere. | Possible without the backend, but the descriptor is unauthenticated today (**OG-2**). |
| **Publish-time phasing** | The feed itself is published progressively — the artefact is simply not listed for everyone at once. | Nothing on the client. Control lives entirely in whatever serves the feed, which does not exist (**OG-1**). | Blocked by **OG-1**. |

Whichever is chosen, the requirement is the same: bucketing must be **deterministic per installation**. An installation that is outside the rollout on Monday must still be outside it on Tuesday, or users will observe an update appearing and disappearing, and support will be unable to reproduce anything.

### 3.5 Channel and build identification (§214)

Every build embeds version, build number, Git SHA, channel, build date, platform, architecture, runtime version and integration protocol version. The updater depends on this in three places: the check request is answered against it, the compatibility stage (section 5) evaluates it, and diagnostics report it. A build whose channel is not embedded cannot honour section 3.3, because there is nothing authoritative to compare a stored preference against.

---

## 4. Policy versus transport (§121)

§121 draws the layering:

```text
MWBM-intAppsAPI
      ↓
Update Policy
      ↓
CloudMapped Update Manager
      ↓
Platform-specific update transport
```

The separation matters because the two halves have different trust properties, and collapsing them puts an unauthenticated server in the position of deciding what code executes.

| Layer | Answers | Owns | Must never |
| --- | --- | --- | --- |
| **Update Policy** (remote) | *Should this installation be offered an update at all, right now?* Minimum supported version, urgency class, rollout fraction, revocation list, a user-facing notice. | Operational decisions that MWBM changes without shipping a build. | Be the only thing standing between a user and an unverified payload. Carry anything that is interpreted rather than matched against a fixed schema (§147). Move a user between channels (section 3.3). |
| **Update Manager** (CloudMapped Runtime, `Updates/`) | *Given policy, local state and the user's preferences, what happens next?* | The update transaction (section 5), deferral state, checkpointing and draining, migration sequencing, health checks and rollback. | Delegate any stage of the transaction to the transport. Skip a stage because an update is urgent. |
| **Transport** (Sparkle on macOS; platform-specific elsewhere) | *Where is the artefact, and is it authentic?* | Feed discovery, download, and the cryptographic signature check over the downloaded artefact. | Be assumed present. §122 forbids making the architectural specification permanently dependent on any particular updater, so the Update Manager's interface is transport-neutral and the transport sits behind it. |

Three rules follow, and they are the reason the layering is worth the indirection:

1. **The transport's signature check is the authenticity boundary.** It is independent of policy and independent of transport-layer security. An artefact that fails it is not installed, regardless of what any server said.
2. **Policy is data, never instructions (§147).** It may narrow the set of updates offered, set an urgency class, supply a notice string and carry a version floor. It may not name a command, a path or a payload to execute.
3. **Policy unavailable is not policy denied.** With no answer, the Update Manager falls back to last-known-good and then to compiled defaults (§148). An MWBM infrastructure outage must never leave the fleet unable to update — that failure mode converts a routine outage into an inability to ship a security fix.

The verified survey found that the intended backend's update descriptor carries **no signature over its download URL**, and that its update channel record computes only a SemVer greater-than: no minimum version, no forced or critical flag, no staged rollout, no rollback pin. §121's "Update Policy" object, as the layering implies it, does not exist. That is **OG-2**, and this document does not settle it. What it does settle is the architectural consequence: because the policy layer cannot be trusted today, the transport's signature check must be sufficient on its own, and the Update Manager must behave correctly with the policy layer entirely absent.

---

## 5. The update transaction (§123)

§123 fixes the order. The order is not negotiable, no stage may be skipped for an urgent update, and the first failure aborts the transaction and leaves the installation on the version it already had.

| # | Stage | What it must establish | On failure |
| --- | --- | --- | --- |
| 1 | **Download** | The artefact is fetched completely, to a location the user cannot substitute mid-flight, with resumption and with the same bandwidth discipline as any other transfer. | Retry with bounded backoff; abandon quietly; nothing is installed. Nothing later in the sequence has run. |
| 2 | **Verify signature** | The artefact was signed by the key CloudMapped trusts for this channel. This is the authenticity boundary, and it is checked **before** the artefact is treated as anything but bytes. | Abort, discard the artefact, record the failure prominently, and treat a signature failure as a possible attack rather than a transient error — it is reported, not silently retried. |
| 3 | **Verify checksum / provenance** | The bytes match the digest published for this exact version, and the artefact's provenance record — version, build, Git SHA, channel — matches what was offered. | Abort and discard. A signature that verifies over content whose provenance does not match what was offered is a substitution and must be reported as one. |
| 4 | **Check compatibility** | The new build can open the stores this installation has (schema version *ranges*, [`DATABASE.md`](DATABASE.md) section 2.6); it satisfies any `IntegrationProtocolVersion` a currently-registered consumer requires (§14); and it is not below a policy-declared minimum or on a revocation list. | Abort **before** anything is drained. This ordering is deliberate: a compatibility failure discovered after a drain has stopped the user's work for nothing. |
| 5 | **Checkpoint jobs** | Every `TransferJob` is journalled to a state from which it can be resumed by the new build (§65). `TransferOperation` idempotency strategies are recorded so that an uncertain operation is reconciled rather than blindly repeated (§66). | Abort. An installation whose jobs cannot be checkpointed is not in a state to be replaced. |
| 6 | **Pause / drain** | New work is refused; in-flight operations reach a safe boundary. A job in `committing` is either completed or left in a state its idempotency strategy can reconcile. The File Provider domain is quiesced so that the system does not launch the extension into a half-replaced installation. | Restore the previous state — resume accepting work, resume paused jobs — and abort. A failed drain is a reason not to install, not a reason to install harder. |
| 7 | **Install** | The new bundle replaces the old atomically, and the previous bundle is retained as a rollback target with its location recorded. | Roll back to the retained bundle. The rollback path must appear in the error the user sees. |
| 8 | **Migrate** | Store and configuration schemas are advanced under [`DATABASE.md`](DATABASE.md) section 2.7's rules: forward-only, numbered, single-transaction, preceded by a verified snapshot, and run by exactly one component — never by an extension or a helper. | Roll back the installation and restore the snapshot. This is the one stage where "git revert undoes code, it does not undo data" is the operative fact. |
| 9 | **Health check** | The new installation starts, reaches a known-good state, opens its stores, registers its File Provider domain, and answers a liveness probe within a bounded window before the update is declared successful. | Roll back the installation and restore the snapshot; report which health assertion failed. |
| 10 | **Resume** | Checkpointed jobs are re-admitted, uncertain operations are reconciled through their idempotency strategy rather than repeated, and normal operation resumes. | A resume failure is a runtime fault, not an update failure: the update has committed. It is surfaced as a job-level error with the affected jobs named. |

### 5.1 Draining is where an update meets user data

The drain stage is the only part of the transaction that can lose work, and it is therefore the part with the strictest rules:

- **Nothing downstream of an unverified result may advance.** The safe-commit rule from ARCHITECTURE section 4 holds across an update: an update must never cause a "delete local after transfer" or a sync-state advance to happen on the strength of an operation that was interrupted.
- **The File Provider extension is system-lifecycled and cannot be told to wait.** macOS starts and stops it around demand. The update must therefore leave the domain in a state the system can safely launch the extension into at any moment, including mid-install. The extension never runs migrations ([`DATABASE.md`](DATABASE.md) section 2.7).
- **The Service refuses replacement mid-commit.** A shared Background Transfer Service that is asked to update while a commit is in flight declines and re-offers later. It does not queue behind an indefinite wait either — the drain has a bounded window, after which the update is abandoned and retried.
- **The drain is observable.** The user sees what is being waited on, and can cancel the update rather than the work.

### 5.2 Rollback and health checking are a pattern the estate already proves — in the wrong language

The strongest verified-update pattern in the organisation is a set of shell scripts in the packaging repository surveyed for this project. Its shape is what CloudMapped reimplements natively, not code to lift:

| Pattern | What it does | Where CloudMapped uses it |
| --- | --- | --- |
| A manifest of record — pinned upstream commit, per-artefact identifiers, archive SHA-256. | Makes "what exactly is this build" answerable after the fact. | Stage 3, and §214's build identification. |
| An assembly step that refuses to proceed on a hash mismatch and generates a checksum list over every file. | Fail-closed acquisition. | Release-side; see [`DEPENDENCIES.md`](DEPENDENCIES.md) section 5. |
| A layered verification script: outer hash, archive integrity, extraction, inner per-file checksums, structural validation, forbidden-file assertions. | Verification that does not stop at "the download completed". | Stage 3. |
| An install script with a strict layout assertion, a validated checksum list, a platform assertion, a bounded health gate, and **automatic rollback that preserves the backup path in the error message**. | The user is never left with a broken installation and no way back. | Stages 7, 9 and 10. |

The last item is the one worth stating as a requirement in its own right: **a rollback must name the retained bundle and the retained snapshot in the message the user sees.** A rollback the user cannot see the evidence of is indistinguishable from data loss.

---

## 6. Who owns which update (§124, §125, §126)

### 6.1 An embedded runtime is the host application's to update (§124)

When CloudMapped Runtime modules are bundled inside another application, that application's own update and install pipeline owns them. Two rules follow, and the second is the sharp one:

- CloudMapped's Update Manager is **inert or compiled out** in Mode A. A runtime embedded in a host does not check for its own updates, does not prompt the host's users, and does not install anything.
- **The runtime must never independently rewrite components inside another application's signed bundle.** This is §124's explicit prohibition and it has a mechanical consequence, not merely a governance one: modifying the contents of a signed, notarised bundle invalidates its code signature and the stapled notarisation ticket, so a runtime that "helpfully" updated itself in place would break the host application for every one of its users.

### 6.2 A shared service manages its own lifecycle (§125)

The shared Agent and Background Transfer Service update themselves through their own approved path. Host applications **negotiate compatibility** rather than replacing the service ad hoc. This ties directly to the ownership hazard in §12 and ARCHITECTURE section 3.2: a single application must never remove or downgrade a service that another application still depends on, and reference-counted consumer registration is the intended mechanism. There is no precedent for this anywhere in the estate — no IPC, no client registration, no scope model exists today — so it is design work, and its detail belongs in [`SERVICE_ARCHITECTURE.md`](SERVICE_ARCHITECTURE.md).

### 6.3 When the installed service is too old (§126)

§126's worked example is a service speaking protocol v2 and a host requiring v4 or better. The host's obligation is a sequence, not a failure:

| Step | What the host does | What it must tell the user |
| --- | --- | --- |
| 1 | Determine whether the service can be safely updated — is an update available, is the host permitted to trigger it, and are other consumers registered that would be affected? | Nothing yet. |
| 2 | If it cannot, fall back to its own bundled runtime (Mode A). The advertised feature still works. | That the operation is running in-process, and therefore that quitting the application stops it (§19). |
| 3 | Explain which enhanced background capabilities are unavailable, specifically. | The named capabilities — background continuation, shared state, cross-application job visibility — not a generic "limited functionality" string. |

**Do not simply fail the entire advertised feature.** That is §126's closing instruction and it is the whole point of the fallback design in ARCHITECTURE section 3.2. A host application that cannot reach a compatible service degrades; it does not break.

The negotiation itself is version-range based (§14): the consumer and the runtime each declare a supported range of `IntegrationProtocolVersion` and select the highest common value, and the consumer additionally queries `RuntimeCapability` values before enabling any interface that depends on one (§15).

---

## 7. Update compatibility testing (§127)

§127 requires continuous integration to test five things. Each is stated below with what a passing run must actually produce, because "the matrix is green" is not evidence unless the matrix ran the real thing.

| # | Axis | What it proves | Evidence a passing run must produce |
| --- | --- | --- | --- |
| 1 | **Current → current** | The full update transaction succeeds on the happy path: a build updates to the next build of the same channel, jobs checkpoint and resume, stores migrate, the health check passes. | Journal states before and after; the migration table showing the applied migration; the resumed job identifiers. |
| 2 | **Old runtime → new client** | A consumer built against a newer protocol range negotiates successfully with an older installed runtime, or degrades per §126 with the correct user-facing statement. | The negotiated `IntegrationProtocolVersion`; the `RuntimeCapability` set the client saw; the fallback path taken, if any. |
| 3 | **New runtime → old supported client** | A newer runtime still serves a consumer at the oldest protocol version inside the declared support window. | The same three artefacts, from the other direction. |
| 4 | **Migration from older database and configuration versions** | Every supported schema version migrates forward to current, and — per [`DATABASE.md`](DATABASE.md) section 2.7 — a store created fresh at version N is schema-identical to a version-1 store migrated forward to N. | The fresh-versus-migrated comparison; migrations run against realistic and adversarial fixtures, not ten-row toys. |
| 5 | **Failure and rollback** | Each stage of section 5 is failed deliberately — a corrupted artefact, a bad signature, a compatibility mismatch, a drain timeout, a failed migration, a failed health check — and the installation ends on the previous version with its data intact. | The rollback message including the retained bundle and snapshot paths; a post-rollback integrity check on the store. |

Two additions this document makes, because §127's list does not cover them and both are cheap:

| # | Axis | Why |
| --- | --- | --- |
| 6 | **Channel integrity** — an installation on each channel is updated repeatedly and its channel is asserted unchanged at every step, including across a migration and a reinstall. | Section 3.3 is a rule that can only be broken accidentally. An assertion is the only thing that catches an accident. |
| 7 | **The rclone-compiled-out variant** builds, signs and updates identically. | ARCHITECTURE section 6.3 requires the platform to be fully functional with `RcloneExecutor` compiled out. If only one variant is ever tested through the update path, the claim decays. |

The matrix runs on every promotion along `alpha → beta → release-candidate → main` (§194), and on any dependency change that touches the runtime, the protocol or a schema ([`DEPENDENCIES.md`](DEPENDENCIES.md) section 8).

**What the support window is — how many versions and how many protocol versions back rows 2, 3 and 4 must cover — is not settled.** It is a product decision with a real testing cost, and it is recorded in the open questions rather than guessed at here.

---

## 8. The macOS update transport (§122)

### 8.1 What §122 actually asks

> *Evaluate an appropriate secure direct-distribution updater such as a current version of Sparkle. Do not make the architectural specification permanently dependent on it until verified.*

Two instructions, and the second is the one that shapes the design. The Update Manager owns the transaction (section 5) and exposes a transport-neutral interface; a specific updater sits behind that interface as an implementation. The specification must remain true if the transport is replaced.

### 8.2 What is proven, and what does not exist

The verified survey of the sibling estate is precise about this, and the distinction between the two columns is the whole of section 8.3.

| Element | State |
| --- | --- |
| **Sparkle 2 (≥ 2.6.0) as a dependency** | **Proven.** It is wired into the most mature Apple codebase in the estate as a Direct-gated Swift Package Manager dependency, excluded from App Store builds. Integrating it is a known quantity. |
| **The appcast host** | **Specified only.** A design document in that repository describes an `update.mwbm.io` Cloudflare Worker serving an EdDSA-signed appcast. |
| **The Worker** | Does not exist. |
| **The Ed25519 keypair** | Does not exist. |
| **The DNS record** | Does not exist. |
| **The release-workflow signing wiring** | Does not exist. Tracked as an open issue in that repository. |
| **Anything ever shipped** | Nothing in the organisation has ever shipped to the App Store, and only pre-release Direct tags exist. No update has ever been served to a user by anyone here. |

So: the *library* choice is de-risked and the *infrastructure* is entirely absent. It would be a serious error to read "Sparkle is proven in MeedyaConverter" as "CloudMapped has an update path".

### 8.3 OG-1 — the feed URL is a day-one decision that cannot be taken back

> **This is the most consequential unresolved item affecting this document, and it is not settled here.**

`SUFeedURL` is baked into the signed application bundle. The precise position, as recorded in `PROJECT.md` after independent review, is worth stating exactly rather than in the stronger form it is often given:

- It is **not literally irreversible**. Sparkle supports a runtime feed override, and a later signed release can change the default.
- But it is **only changeable through the update path itself**. Any already-installed copy that cannot reach its original feed can never be updated again.

The practical consequence is the same as irreversibility and must be treated as such: **the first feed URL CloudMapped publishes must remain reachable, effectively forever.** Choosing it is a day-one decision with a permanent operational obligation attached, and it is therefore an owner decision, not an implementation detail.

The same property applies to the **trusted public key**, which also travels in the signed bundle: a new signing key can only become trusted through a build delivered under the old one. Key custody, rotation procedure and the consequences of losing the private key must be decided at the same time as the URL, not afterwards. (§122's "do not make the specification permanently dependent on it until verified" applies here too — the exact key-handling behaviour of the current Sparkle release must be confirmed against that release during implementation rather than assumed from this document.)

**What is blocked by OG-1:** the entire `Updates/` module; every statement in [`SECURITY.md`](SECURITY.md) about shipping a fix; THREAT_MODEL T-08, which records the absence of an update path as the single largest unmitigated exposure in that document; and §126 step 1's "determine whether the service can be safely updated", which currently has no mechanism behind it.

**The options, described and not chosen:**

| Option | What it means | What it costs | What must be true first |
| --- | --- | --- | --- |
| **A — stand up `update.mwbm.io` first** | Provision the Cloudflare Worker, the Ed25519 keypair and the DNS described in the sibling repository's design, and point CloudMapped at it from its first signed build. | CloudMapped's first release waits on infrastructure it does not own, on a design that belongs to another repository's backlog. | Someone owns and operates the Worker; key custody is settled; the organisation accepts a permanent obligation to keep that host reachable. |
| **B — a GitHub Releases poll first, move later** | Ship an initial appcast served from an artefact-hosting URL, and move to a permanent host later through the update path. | The "later" move is exactly the operation OG-1 warns about: every installed copy must reach the *first* URL at the moment the move ships, or it is stranded. It also means the first URL still has to stay reachable indefinitely. | Acceptance that the interim URL is itself a permanent commitment, not a temporary one. |
| **C — a CloudMapped-specific host** | A feed URL owned by CloudMapped rather than shared with the Meedya family. | A second piece of infrastructure to operate; no reuse of the sibling design. | Same custody and reachability commitments as option A, scoped to this product. |
| **D — no in-product updater for early alpha** | Alpha builds are distributed by hand with no `SUFeedURL` at all, and the updater is introduced at the first build that is expected to persist on a user's machine. | Alpha testers have no update path and must be told so explicitly. Does not solve the problem, only defers the commitment past the builds where it would be cheapest to get wrong. | An explicit statement to alpha users, and a clear boundary for the first build that carries a feed. |

Each option makes the same underlying commitment — a URL that must stay reachable indefinitely — and differs only in who operates it and when the commitment starts. **The decision is the owner's.**

### 8.4 Non-macOS transports

§129 lists Windows and Linux package formats and §48–§50 place those clients on the roadmap. They are not architected here. The single binding requirement now is that the Update Manager's interface must not assume the semantics of any one updater, so that a second transport is an implementation added behind an existing seam rather than a redesign of section 5.

---

## 9. Urgent and security updates

An urgent update is a class, not a separate mechanism. It changes prominence and timing; it changes nothing about verification.

| Aspect | Ordinary update | Urgent / security update |
| --- | --- | --- |
| Prominence | A normal notification. | Raised prominence, with the reason stated plainly and without alarm language that cannot be verified. |
| Deferral | Freely deferrable, with a cadence that does not train dismissal. | Deferral window may be shortened; it is not eliminated, because a forced immediate install of an in-flight transfer machine is itself a data-safety hazard. |
| Transaction (section 5) | All ten stages. | All ten stages. **No stage is skipped, shortened or reordered.** |
| Rollout (section 3.4) | May be staged. | Staging is a judgement call: staging limits blast radius if the fix is wrong, and delays protection if it is right. Whichever is chosen is recorded per release, not decided by default. |
| Disclosure | Release notes. | Release notes plus whatever the disclosure policy in the root `SECURITY.md` requires. |

**The honest position today:** until **OG-1** closes, there is no mechanism by which a security fix reaches an installed copy of CloudMapped. Everything in this section describes what will be true once there is a feed. [`SECURITY.md`](SECURITY.md) and [`THREAT_MODEL.md`](THREAT_MODEL.md) both record this as an open item and this document does not soften it.

---

## 10. Revoked builds

§119 requires the ability to handle revoked builds. Revocation has three distinct mechanisms with materially different reach, and CloudMapped needs to be clear about which one it means in any given case.

| Mechanism | Reach | Limitation |
| --- | --- | --- |
| **Remove the artefact from the feed** | Stops new installations and stops the build being offered as an upgrade target. | Does nothing for copies already installed. |
| **A minimum-supported-version floor in policy** | Every installation that checks in learns it is below the floor and can be told, refused service, or urged to update. | Requires the installation to check in, and requires the policy channel to be authentic. Neither is true today. |
| **An explicit deny-list of versions or build identifiers** | Precise: a single bad build can be named without floor-ing everything below it. | Same two requirements as the floor, plus a list that must itself be authenticated and monotonic — a deny-list that can be silently truncated is worse than none. |

Two constraints bind whichever is chosen:

- **Revocation must be authenticated.** A forged revocation is a denial of service against the entire installed base; a suppressed revocation leaves users on a build known to be dangerous. The verified survey found that the intended policy backend's app-facing signing, even on the unmerged branch, is symmetric HMAC with a key that ships inside the binary — which its own authors document as not a security boundary. It authenticates the channel, not the author. **OG-2.**
- **Certificate revocation is not a per-build tool.** Revoking a Developer ID certificate invalidates everything signed with it across the whole organisation. It exists, it is outside CloudMapped's control, and it is the response to a compromised signing identity — not the response to a bad release.

What a revoked installation must do is a product decision this document does not take: refuse to start, run in a reduced mode, run normally with a persistent warning, or refuse only the operations affected by the defect. The safety argument cuts both ways — a transfer engine that refuses to start may strand a user's data mid-sync. It is recorded in the open questions.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | **What is the appcast feed URL, who operates it, and where does the signing key live?** The URL is baked into the signed binary and is only changeable through the update path itself, so the first one published must stay reachable effectively forever. The intended host is specified in a sibling repository's design but has no Worker, no keypair and no DNS. Options A–D in section 8.3 are described and not chosen. | **OG-1** | The entire `Updates/` module, and therefore sections 5, 8, 9 and 10 in their entirety. Until it closes, no security fix can reach an installed copy. |
| 2 | **Can any update policy be authenticated?** The intended backend's update descriptor carries no signature over its download URL; §121's Update Policy object does not exist; response signing on the unmerged branch is symmetric HMAC with an embedded, extractable key that authenticates the channel and not the author. | **OG-2** | Section 4's policy layer, staged rollout (3.4), the minimum-version floor and the deny-list (section 10). The transport signature check in stage 2 must therefore be sufficient on its own. |
| 3 | **Which staged-rollout mechanism, and what value is bucketed on?** Server-side cohorts need backend support that exists only on an unmerged branch; client-side bucketing needs a stable per-installation value that must not become an identifier CloudMapped has no other reason to hold. | **OG-2** | Section 3.4, and §119's staged-rollout requirement. |
| 4 | **What happens on a channel downgrade?** Moving from a pre-release channel to Stable can leave a user on a build newer than anything Stable offers, holding a store whose schema version the Stable build may not support — and downward migration is forbidden. The candidate answers are: stay on the current build until Stable overtakes it; support an explicit downgrade with an export-and-reimport path; or refuse the channel change until Stable catches up. Each has a different cost and a different honesty requirement. | — | Section 3.3's last row. The rule that the change is never silent holds under all three. |
| 5 | **What is the support window?** How many prior product versions, protocol versions and schema versions must the compatibility matrix cover, and how long is a released version supported for security fixes? | — | Rows 2, 3 and 4 of section 7, and the testing cost of every release. |
| 6 | **What must a revoked installation do?** Refuse to start, reduce function, warn persistently, or refuse only the affected operations. Refusing to start may itself strand a user's data mid-sync. | **OG-2** for the mechanism; the behaviour is a product decision. | Section 10. |
| 7 | **Is the Background Transfer Service updated as part of the application bundle, or separately?** This is downstream of whether it is a per-user agent or a system daemon, which in turn is downstream of whether a PKG installer is reachable at all. | **OG-4** | Section 6.2's mechanism. The ownership rule holds either way. |
| 8 | **Where does the update artefact live during the transaction, and how is it protected between stages 1 and 7?** A verified artefact sitting in a user-writable location between verification and installation is a substitution opportunity. This is an implementation design task with a clear requirement and no chosen mechanism. | — | Stages 1–3 and 7 of section 5. |
| 9 | **Does the App Group identifier form part of any update-time state that must survive a version change?** It is case-sensitive at codesign time and is not settled. | **OG-6** | Any shared state the Agent, the Service and the File Provider extension must carry across an update. |
