# CloudMapped Dependency Register and Policy

This document is the §105 third-party register and the policy that governs entry to it: the order in which alternatives must be considered before anything is adopted, the criteria a candidate must satisfy, the register itself and what each column means, the rules for locating and trusting any binary CloudMapped executes, the specific conditions rclone and rsync must meet, how dependency versions are advanced through the release channels, and what a release must publish so that its supply chain can be checked by someone who did not build it. Type names and component boundaries are taken from [`ARCHITECTURE.md`](ARCHITECTURE.md) and are not redefined here. No CloudMapped product code exists yet, so **nothing in the register has been adopted**; every row records a candidate and its status, and the document is written in the future voice throughout.

---

## 1. Scope and companion documents

| This document owns | Owned elsewhere |
| --- | --- |
| The decision order before any dependency is added (§99). | **Legal notices and attribution text** — `THIRD_PARTY_NOTICES.md` at the repository root (§183), with the project's licence position in `LICENSING.md` (D-001). |
| The register: what is depended on, why, at what version, under what licence, from what source, bundled or external, on which platforms, how security updates reach it, and how it would be replaced (§105). | **Where a subprocess may run at all** — [`ARCHITECTURE.md`](ARCHITECTURE.md) section 6.3 (D-007). This document does not reopen it. |
| Binary location, version and hash rules (§104), and the invocation hygiene that goes with them. | **The hard security rules** a dependency must not break — [`SECURITY.md`](SECURITY.md), in particular H-7 on never executing arbitrary shell strings. |
| rclone's bundling conditions (§100, §102) and rsync's blocked status (§103). | **How the product itself is signed and packaged** — [`DIRECT_DISTRIBUTION.md`](DIRECT_DISTRIBUTION.md) (§128, §129). |
| Dependency update policy (§218) and supply-chain evidence (§219, §216, §217). | **How an installed copy is updated** — [`UPDATES.md`](UPDATES.md) (§119–§127). |

---

## 2. The decision order (§99)

§99 fixes three steps and requires that major choices be recorded. The steps are a sequence, not a menu.

| Step | Question | What must be established to move past it | What disqualifies the answer |
| --- | --- | --- | --- |
| **1** | **Is there an OS-native API?** | That the platform API genuinely does not do the job, or does it in a way that fails a stated requirement — not that it is unfamiliar, verbose, or less pleasant than an alternative. | "It exists but the third-party option is nicer." An OS-native API carries no supply-chain risk, no licence question, no update obligation and no size cost. Those advantages are large and are frequently undervalued. |
| **2** | **Is there a mature, maintained dependency?** | That it satisfies section 3's admission criteria in full, and that the maintenance signal is real rather than a high star count on an archived repository. | An unmaintained project; an incompatible licence; a dependency that would force an entitlement relaxation (section 3, criterion 6); one with no plausible replacement strategy. |
| **3** | **Custom implementation.** | That steps 1 and 2 were actually attempted and the reasons they failed are written down. | Reaching step 3 by default, without having asked the first two questions. |

**"Record major choices" means an ADR.** Under D-008, significant decisions are recorded at `docs/adr/NNNN-slug.md`, superseded and never deleted, with the `PROJECT.md ## Decision log` row as the index. A choice is **major**, and needs an ADR, if any of the following is true:

- It is bundled and shipped to users.
- It touches credentials, user data, cryptography, networking or the update path.
- It becomes an external process.
- Its licence is anything other than permissive.
- Removing it later would require a migration rather than a deletion.

Everything else is recorded in the register (section 4) and nowhere else.

### 2.1 "Prefer a dependency" is not "replace working code with a dependency"

Step 2 sits above step 3 for *new* work. It says nothing about existing, tested, shipping code. The verified survey found roughly 7,356 lines of working cloud transfer code in a sibling application — a hand-written AWS SigV4 signer, real S3 multipart, chunked resumable uploads for three consumer providers, and SFTP — with roughly a thousand lines of dedicated tests, all currently green. That is step-3 work that already exists.

§28 requires that such implementations are not blindly deleted, and sets out a migration procedure for replacing them. So a decision to adopt a dependency covering ground that working code already covers is a **§28 migration**, with characterisation tests first, not a §99 step-2 shortcut. The two rules are complementary and it would be a serious misreading to use this section to justify skipping that one.

The same survey also found that **verification does not exist** in that codebase: every upload result is constructed unverified and the cloud module contains no checksum code. That is a genuine gap, and filling it is new work rather than replacement.

---

## 3. Admission criteria

Every candidate is assessed against all seven before it enters the register with a status of anything other than *candidate*.

| # | Criterion | Requirement | Evidence |
| --- | --- | --- | --- |
| 1 | **Licence** | Compatible with D-001's proprietary product position. A strong-copyleft component linked into the shipped product is a blocker. A separately-distributed component invoked as a process is a **different question** and is not assumed to be acceptable either — it is exactly what §103's legal review exists to answer. | The licence text, recorded in `THIRD_PARTY_NOTICES.md` and summarised in the register. |
| 2 | **Maintenance** | An active maintainer, a release history that is not stale, and a demonstrated response to security reports. | Named, with dates, in the ADR. |
| 3 | **Security posture** | A known CVE history, checked at adoption and re-checked at every version advance. A component with no security contact is a component whose vulnerabilities reach CloudMapped through the news. | The check, recorded per version in the register's security-updates column. |
| 4 | **Platform reach** | Does not lock the architecture to one operating system or one language ABI (§206). Core must remain platform-neutral; a macOS-only dependency belongs in the Runtime or in an `Apps/` target, never in Core. | The layer it is permitted in, stated in the register. |
| 5 | **Pinnability** | An exact version and an exact artefact digest can be pinned, and the artefact can be re-obtained at that exact digest later. A "latest" pointer is not a pin (section 5.4). | The pin, committed. |
| 6 | **Entitlement cost** | Adding it must not force a Hardened Runtime relaxation or a sandbox exception on any component other than the one target D-007 permits. If it does, it is a §128 distribution decision as well as a dependency decision, and both must be taken together. Third-party provenance **alone** does not force one: library validation governs the libraries and frameworks loaded *into* a process, not whether a process may launch a separate executable, and a separately launched helper is its own process with its own signature. Any claimed exception is justified per-helper against what that helper actually loads into itself — never by pointing at a sibling application's relaxed entitlements, which evidence that application's configuration and needs and nothing more. | Assessed in the ADR; verified by the per-binary entitlement assertion in [`DIRECT_DISTRIBUTION.md`](DIRECT_DISTRIBUTION.md) section 9. |
| 7 | **Replacement strategy** | §105 requires the column, so the answer must exist before adoption. If a component cannot be replaced, it is not a dependency — it is an architecture decision wearing a dependency's clothes, and it needs an ADR that says so. | The register's replacement-strategy column, filled with something specific. |

---

## 4. The register (§105)

> **Status of this register: nothing has been adopted.** No CloudMapped code exists. Every row below is a **candidate** carried from the brief or from the verified survey of the estate, recorded so that the decision is visible before it is taken. A row's status changes only when its ADR lands.

§105 requires nine tracked fields. They are split across two tables for readability; the component name joins them.

### 4.1 Identity and status

| Component | Purpose | Layer it may live in | Status | ADR |
| --- | --- | --- | --- | --- |
| **Apple system frameworks** — FileProvider, CryptoKit, Security/Keychain, Network, ServiceManagement, XPC, OSLog, Foundation | The §99 step-1 answers for the File Provider surface, cryptography, credential storage, networking, service registration (`SMAppService`, including `SMAppService.daemon(plistName:)`, which on the macOS 15 floor registers a LaunchDaemon bundled inside the application, with user approval and no installer package), inter-process communication and logging. | Runtime and `Apps/` targets only. Never Core (§206). | **Assumed.** First-party platform APIs, not third-party dependencies. Listed so that step 1 is visible rather than skipped silently. | — |
| **rclone** | Optional `TransferExecutor` for providers, transfers, checksums, sync, provider-to-provider copy, bandwidth, multipart and retries (§100). | Runtime, `Executors/Rclone/` only. | **Candidate.** Permitted only inside the Background Transfer Service in Direct-distribution builds (D-007). Not adopted. | Required before adoption. |
| **rsync** | Candidate `TransferExecutor` for remote and block-level functionality (§103). | Runtime, executors. | **Blocked.** Pending the legal and security review §103 requires. Section 7. | Required; cannot be written before the review. |
| **Sparkle 2** | macOS update transport (§122). | Runtime, `Updates/`, behind a transport-neutral interface. | **Candidate.** The library is proven in the estate as a Direct-gated dependency; the infrastructure it needs does not exist. Blocked by **OG-1**. | Required before adoption. |
| **A billing / entitlement provider** (RevenueCat is §143's named candidate) | Licensing and entitlement (§140–§144), behind a Billing/Entitlement Adapter so the provider is replaceable. | Runtime, `Licensing/`, behind the adapter only. | **Candidate.** Blocked by **OG-9** — pricing, plan names and billing provider are undecided. | Required before adoption. |
| **XcodeGen** | Generates the `.xcodeproj` from a committed `project.yml` (D-005). | Build-time only. Not shipped. | **Adopted as a build tool** by D-005, which is forced: SwiftPM cannot build app-extension targets and §44 requires one. | Covered by D-005's ADR. |
| **MeedyaSuite-core** | — | — | **Not a dependency.** D-003 places the Meedya connector in CloudMapped's own `IntegrationSDK/`. The dependency runs the other way (§207). Recorded here so the question is not re-asked. | D-003. |

No test-only or continuous-integration dependencies are listed yet. They enter the register when they are chosen, under the same rules — the register covers everything shipped **and** everything that participates in producing a shipped artefact, because a compromised build tool is a compromised product.

### 4.2 Operational fields

| Component | Version | Licence | Source | Bundled / external | Platforms | Security updates | Replacement strategy |
| --- | --- | --- | --- | --- | --- | --- | --- |
| **Apple system frameworks** | Bound by the macOS 15 deployment floor (D-006), with newer APIs behind availability gates. | Platform. | The SDK. | Platform. | macOS now; equivalents to be identified per platform on the roadmap (§48–§50). | Delivered by macOS updates. | Not replaceable; substitution is a platform-portability question, not a dependency one ([`PLATFORM_PORTABILITY.md`](PLATFORM_PORTABILITY.md)). |
| **rclone** | To be pinned exactly at adoption — an exact version **and** an exact artefact digest, not a floor (section 5.4). The estate's existing acquisition code uses a `1.60.0` floor, which is not a pin. | To be confirmed and recorded at adoption. Already licence-cleared in a sibling repository's third-party licence file, which is a starting point and **not** a substitute for CloudMapped's own clearance under D-001's different distribution position. | Upstream release artefacts, per platform and architecture. | **Bundled** if adopted. Never discovered on `$PATH` (section 5). | macOS in Direct builds only. | Monitored for advisories; a new version enters through section 8's chain like any other dependency. | Native Swift executors are the default everywhere and the platform must build and function with `RcloneExecutor` compiled out. Removal is a build-flag change, not a migration. |
| **rsync** | Not applicable until the review completes. | To be established by the review. | To be established by the review. | Undecided. Bundling *and* invoking a system-provided copy both raise questions the review must answer. | Undecided. | Undecided. | `RsyncExecutor` remains in the executor vocabulary (§101) and unimplemented. Removal is deletion of an unbuilt component. |
| **Sparkle 2** | Version floor and exact pin to be recorded at adoption; the estate wires `≥ 2.6.0`. | To be confirmed and recorded at adoption. | Swift Package Manager, pinned in `Package.resolved`. | **Linked**, in Direct builds only. | macOS. | Advisories monitored; the updater is security-critical and its version advances take priority. | The Update Manager's interface is transport-neutral (§122), so replacing the transport does not change [`UPDATES.md`](UPDATES.md) section 5. |
| **Billing / entitlement provider** | Undecided. | Undecided. | Undecided. | Linked SDK, most likely. | macOS first. | Undecided. | The §143 adapter is the whole point: `CloudMapped Licensing Service → Billing/Entitlement Adapter → provider`. Replacement is an adapter implementation. |
| **XcodeGen** | Pinned exactly in CI and documented for local use. | To be confirmed and recorded. | Package manager or release artefact, pinned. | Build-time. | Development and CI machines. | Advances through section 8 like any dependency; a change is verified by diffing the generated project. | The `project.yml` is the source of truth. Replacement means generating the project some other way, or committing the project file — a reversible change. |

### 4.3 Register discipline

- **The register is updated in the same change that adds, advances or removes a dependency.** This is item 6 of the project's definition of done, and a register that lags is worse than none because it is trusted while wrong.
- **`THIRD_PARTY_NOTICES.md` is updated in the same change.** The register is engineering's record; the notices file is the legal one. They must not drift.
- **A removed dependency keeps a row**, marked removed, with the version it was removed at. "Why is this not here any more" is a question that gets asked.

---

## 5. Executing binaries: the §104 posture

### 5.1 The rule

§104 is short and absolute: **do not trust the first executable on `$PATH`.** It then distinguishes two cases.

| | Bundled binary | External binary |
| --- | --- | --- |
| **§104 requires** | Known location; known version; known hash. | Explicit discovery; version validation. |
| **CloudMapped's position** | This is the only case CloudMapped currently plans to support. A bundled binary lives at a fixed path inside the signed bundle, at a pinned version, verified against a pinned digest before first execution. | **Not supported in version 1.** No CloudMapped feature will depend on a binary the user supplies. If an external binary is ever supported, it is opt-in, explicitly located by the user, version-validated, and the feature degrades cleanly when it is absent. |
| **Never** | Resolved through `$PATH` at call time. Patched in place after signing (which invalidates the bundle signature — [`DIRECT_DISTRIBUTION.md`](DIRECT_DISTRIBUTION.md) section 4). | Adopted automatically because it happened to be found. Trusted because its parent directory is not world-writable. |

### 5.2 What "known hash" must actually mean

The phrase is easy to write and easy to satisfy in name only. For CloudMapped it means all five of these:

1. **An exact version and an exact artefact digest are pinned**, as compiled-in constants or a committed manifest read by both the runtime and the release workflow. A minimum version is a floor, not a pin.
2. **Verification happens before first execution and fails closed.** Not warn-and-continue. A digest mismatch aborts the operation and reports it as a possible tampering event, not as a transient error.
3. **The digest is part of the release manifest and the SBOM** (section 9), so that a published build's bundled binaries are checkable by someone outside the build.
4. **The pin is advanced deliberately**, through section 8's chain, with the new digest recorded in the register and the change reviewed. A pin that is bumped automatically is not a pin.
5. **Defence in depth is understood as such.** Inside a Developer ID signed bundle, the code signature already covers a bundled helper, so the hash check is a second layer for the in-bundle case. It becomes the *primary* control for anything staged outside the bundle, which is precisely why staging outside the bundle should be avoided.

### 5.3 The deliberate divergence from the house pattern

> **This is a recorded, deliberate break from how the rest of the estate works, and it has a cost that must be stated rather than discovered.**

The verified survey found that a sibling application's dependency manager does the opposite of §104, on purpose:

- Its discovery step runs `which` / `where` **first** and adopts the binary it finds, in place, via an external-path pointer file and a source marker such as `brew:ffmpeg`.
- An internal audit document in that repository makes reusing system-installed tools an **explicit product goal**, not an accident.
- The guard is a trust predicate checking that the path is absolute, that the file exists, and that its parent directory is not world-writable — and it returns `true` unconditionally on Windows.

**CloudMapped rejects this posture.** The reason is specific to what CloudMapped is: that application downloads media, and CloudMapped **moves the user's data**. A substituted transfer binary can exfiltrate, corrupt or destroy the very bytes the product exists to protect, and it does so holding whatever credentials the transfer needs. The same survey found 73 subprocess-spawn sites in that codebase with no environment clearing anywhere, so children inherit the parent's environment verbatim — which is exactly what a process handling provider credentials must not do.

**The cost of the divergence, stated plainly:**

| What can be reused | What cannot |
| --- | --- |
| The **shape** of the two-registry, configuration-as-code approach: tool and engine registries compiled into the binary and read by both the runtime and release CI, so adding an engine is a data edit plus an adapter. | `dependency_manager.rs` **cannot be reused unmodified.** Its acquisition, discovery and trust model is the part CloudMapped rejects, and it is not a small corner of that file. |
| The platform-and-architecture URL resolver pattern. | Its `$PATH` discovery step and its adopt-in-place mechanism. |
| The command-builder split — a builder that supplies arguments and absolute paths and must **not** set stdio, with a generic runner owning stdio piping, concurrent line readers, per-line parsing and exit handling. This is directly transplantable and is a good design. | Its trust predicate, which is not a trust decision by CloudMapped's standard. |

This divergence is recorded in `PROJECT.md`'s *Deliberate divergences from house convention* so that it reads as a choice rather than as drift.

### 5.4 Hash pinning is new work, not a pattern to copy

It would be comfortable to assume the §104 posture is already solved somewhere in the estate. It is not solved in any repository the survey covered.

**What the survey found:**

- In the sibling application that manages external binaries, **no external binary is hash-pinned**. The asset-hash tables are commented-out templates with all-zero placeholders. The **primary** download path is called with no hash argument at all; only the mirror fallback passes an expected digest, and that value is always absent. Release-CI checksum verification is explicitly opportunistic — it warns and continues when no checksum is published.
- "Known version" there is a floor plus a runtime resolution of the upstream *latest* release, against a mirror whose own release tag is the mutable string `latest`.

**The one genuine precedent, and its limit:** the most mature Apple codebase in the estate does stage SHA-256-verified, pin-locked binaries into its bundle's helpers directory, fails closed on mismatch, and signs and notarises the whole bundle afterwards. That is the right shape — but those are **first-party binaries it builds itself**, not third-party artefacts acquired from an upstream project. It is not a solved instance of the problem §104 poses.

**Conclusion: for a third-party binary, §104's posture is new work for CloudMapped.** It is not lifted from any surveyed repository. What *can* be lifted is the shape of the strongest verified-artefact pattern in the estate, which lives in a packaging repository as shell scripts and must be reimplemented natively:

| Pattern | What it does |
| --- | --- |
| A manifest of record — pinned upstream commit, per-artefact identifiers, archive digest. | Makes "what exactly is in this build" answerable afterwards. |
| An assembly step that **refuses to assemble on hash mismatch** and generates a checksum list over every file. | Fail-closed acquisition. |
| A verification script performing a layered check: outer hash, archive integrity, extraction, inner per-file checksums, structural validation, forbidden-file assertions. | Verification that does not stop at "the download finished". |
| Version-pinning precedent in code: a hard-pinned interpreter version **and** release tag as constants; and a validated `[minimum_version, maximum_tested_version]` window for a tool whose upstream moves fast. | Two honest pinning shapes — an exact pin, and a tested window with both ends declared. |

### 5.5 Invocation hygiene

Where a subprocess is permitted at all — the Background Transfer Service in Direct-distribution builds, and the CLI (D-007) — every invocation obeys the following. These restate and extend [`SECURITY.md`](SECURITY.md)'s rule H-7 in dependency terms.

| Rule | Reason |
| --- | --- |
| **An argument vector, never a composed shell string.** No shell interposition, and no interpolation of any remote-, policy- or user-supplied value into a command line. | Quoting bugs in a composed command line are a code-execution vector, and filenames are attacker-influenced input in a product that syncs other people's files. |
| **An absolute path to the bundled binary**, resolved once from the bundle, never through `$PATH` at call time. | Section 5.1. |
| **A minimal, explicitly constructed environment.** The inherited environment is cleared and only the variables the child genuinely needs are set. | A transfer process handling credentials must not inherit whatever the parent happened to be started with. The estate's counter-example — 73 spawn sites, no environment clearing — is the pattern being avoided. |
| **Credentials never on the command line.** Process arguments are visible to other processes on the machine. Use a pipe, an inherited file descriptor, or a restrictive-permission ephemeral file removed immediately after use. | Argument visibility is not a subtlety; it is the default. |
| **The argument builder does not own stdio; the runner does.** | The estate's engine-runner split, which is a genuinely good design and is worth copying. It keeps stream draining, line parsing and exit handling in one tested place, and avoids the pipe-deadlock class of bug the same estate has already hit and fixed elsewhere. |
| **Configuration and credentials are ephemeral** and are never written to disk in cleartext. | §102, and [`SECURITY.md`](SECURITY.md). |
| **The child is supervised**: bounded lifetime, killed on drop, stall detection owned by the runtime root rather than by the task tree that may itself be wedged. | The estate has a documented incident — a silent hang lasting nearly two hours that defeated every in-tree safety net simultaneously — which is why the watchdog belongs outside the tree it watches. |

---

## 6. rclone (§100, §102)

§100 names rclone a strong candidate for providers, transfers, checksums, sync, provider-to-provider copy, bandwidth, multipart and retries, and states that **CloudMapped owns orchestration**. §102 sets seven conditions on bundling it. Each is answered below.

| §102 condition | CloudMapped's requirement |
| --- | --- |
| **Known version** | An exact pinned version, recorded in the register and in the release manifest. Not a floor (section 5.4). |
| **Known path** | A fixed path inside the signed application bundle. Never `$PATH`, never a user-supplied location, never a downloaded-at-runtime location outside the bundle. |
| **Hash / signature** | The pinned digest is verified before first execution and fails closed (section 5.2). Inside the signed bundle the code signature covers it as well. |
| **Security monitoring** | Advisories tracked for the pinned version; a security advance takes priority over an ordinary one and moves through section 8's chain. |
| **No public RC API** | rclone's remote-control server is **not enabled on any network-reachable address**. The safe default is not to enable it at all. If it is ever used, it is over a restricted local channel with an ephemeral credential — and §114's prohibition on an unauthenticated localhost management server applies with full force. |
| **Restricted IPC** | Any control channel to the process is local, authenticated, and scoped to the single job it exists to run. |
| **Ephemeral credentials and config** | Configuration and credentials are constructed per invocation, passed without touching disk in cleartext, and destroyed with the process. No persistent rclone configuration file holding provider secrets, ever. |

Four further constraints, from decisions this project has already taken:

- **Confinement (D-007).** `RcloneExecutor` runs only in the Background Transfer Service, and only in Direct-distribution builds. Not in the File Provider extension, not in the Agent, not in an embedded runtime inside a host application.
- **Optionality is testable.** The platform must build, sign and function with `RcloneExecutor` compiled out, and CI must produce that variant — the entitlement assertion in [`DIRECT_DISTRIBUTION.md`](DIRECT_DISTRIBUTION.md) section 9 is the mechanical proof.
- **No consumer names it (§27).** A host application requests a transfer to an endpoint; it never requests an rclone invocation. Which executor ran appears in the `TransferReceipt` as provenance and nowhere in the request path. This is what makes rclone replaceable.
- **CloudMapped is not a GUI wrapper around rclone (§3).** Native Swift executors are the default everywhere. rclone is an optimisation in one process in one channel.

**What the estate gives us, and what it does not.** The verified survey found the *acquisition* half already exists in a sibling repository: a platform-and-architecture URL resolver, a version floor, licence clearance and third-party licence and acknowledgement entries. It also found **no invocation code in any surveyed repository** — no subprocess spawn, no setting, no inter-process command, no interface — with the work deferred to a later milestone. The evidence is a read-only survey of specific repositories at specific revisions, so what it supports is "nothing was found to reuse"; whether anything outside those repositories ever existed is unknown. So orchestration is entirely new work, and the acquisition code that does exist is the part section 5.3 says cannot be reused unmodified.

---

## 7. rsync (§103)

§103 says two things: evaluate rsync for remote and block-level functionality, and **do not bundle it automatically without a current legal and security review**.

**CloudMapped's position: `RsyncExecutor` stays in the executor vocabulary (§101, [`ARCHITECTURE.md`](ARCHITECTURE.md) section 8) and is neither implemented nor bundled until that review completes.** Naming a thing is not adopting it.

What the review must cover, so that it can be commissioned rather than described:

| Question | Why it is not obvious |
| --- | --- |
| **What is the licence position for a proprietary product (D-001)?** | The answer differs between linking a library, bundling a separately-licensed executable, and invoking a copy the operating system already provides. These are three distinct legal questions and only the review can answer them for the specific implementation proposed. |
| **Which implementation?** | "rsync" names a protocol and more than one implementation. The licence, the CVE history and the maintenance posture are properties of the implementation, not of the name. |
| **What is the CVE history and the current maintenance posture** of that implementation? | It is long-lived, widely deployed software with a real security history. That is not a disqualification; it is a thing to have read before adopting. |
| **Which transport, and what trust boundary does it create?** | Daemon mode and transport over SSH are materially different exposures. One of them means CloudMapped is speaking to a network service; the other means it is spawning a remote shell. |
| **Can a system-provided copy satisfy §104's version validation?** | The system copy's version is whatever the operating system ships and is not under CloudMapped's control. Section 5.1 does not support external binaries in version 1, so this question is really "does using it require reopening that position?" |
| **Does block-level delta actually pay?** | Most object stores cannot accept a delta at all — they take a whole object or a multipart upload. The routing benefit may be confined to endpoints CloudMapped reaches over SSH, which may be a small enough set that the whole dependency is not worth its cost. This is the question most likely to make the answer "no". |

Two constraints hold regardless of the review's outcome: §3's review criterion that **CloudMapped is not a GUI wrapper around rsync**, and D-007's confinement — if it is ever adopted, it runs where `RcloneExecutor` runs and nowhere else.

---

## 8. Dependency update policy (§218)

§218 fixes the chain and closes with three words that are the whole policy: **do not blindly upgrade.**

```text
Update → Security/change review → Tests → Alpha → Beta → RC → Stable
```

| Stage | What happens | What stops the promotion |
| --- | --- | --- |
| **Update** | A version advance is proposed — by Dependabot, by a security advisory, or by a person who needs a fix. | Nothing yet; a proposal is not a change. |
| **Security / change review** | A human reads what changed. See 8.1 for what that means per dependency class. | A new transitive dependency nobody assessed; a new network destination; a new entitlement requirement; a licence change; an unexplained binary-size jump; an advisory that the new version does not actually fix. |
| **Tests** | The full suite, plus §127's update compatibility matrix if the change touches the runtime, the integration protocol or a schema. | Any failure. A dependency advance is never the reason to relax a gate. |
| **Alpha → Beta → RC → Stable** | The change rides the normal promotion chain (§194) and is exposed for a real interval at each tier. | Any regression observed at a tier sends it back, it does not carry forward with a note. |

### 8.1 What "security / change review" means per class

| Class | What is actually read |
| --- | --- |
| **A Swift package** | The diff of the changed sources, not just the release notes. New transitive dependencies. New network destinations. New entitlement or capability requirements. Anything touching credentials, cryptography or the update path gets a closer read and an ADR if the change is behavioural. |
| **A bundled binary** | The new digest, recorded. The upstream changelog. Advisories affecting the old and new versions. A re-run of whatever conformance and verification suites exercise it. |
| **A build tool** | Whether the generated output changes. For XcodeGen specifically: the generated project is diffed, because a build-tool change that silently alters a target's entitlements is a distribution change. |
| **A GitHub Action** | Pinned by commit SHA, so an "update" is a deliberate SHA change and its diff is reviewable. The estate enforces SHA pinning with a check script and CloudMapped adopts the same enforcement (§216). |

### 8.2 Mechanics

- **Dependabot is declared four times per ecosystem, once per `target-branch`.** This is house practice across the estate, so that routine version updates reach every channel branch. Security updates go only to the default branch, grouped into one pull request per ecosystem; `security-backport.yml` carries them to the others.
- **CodeQL and dependency review (§217) are not running.** On a private repository both need GitHub Code Security, a paid feature that is off.
- **A security-backport path is required.** A fix raised against `main` has to reach the other three branches. Cherry-picking onto the chain is universal house practice and CloudMapped follows it.
- **Everything shipped is pinned exactly**, and `Package.resolved` is committed. A floor is not a pin (section 5.4).
- **Emergency path:** a security update may skip *waiting* — the dwell time at each tier — but never skips review, never skips tests, and never skips any stage of the update transaction in [`UPDATES.md`](UPDATES.md) section 5. Urgency changes timing, not verification.

---

## 9. Supply chain (§219, §216, §217)

### 9.1 What a release publishes

§219 asks for these "where possible". That qualifier is honest about tooling maturity; it is not permission to skip them.

| Artefact | What it is | Status |
| --- | --- | --- |
| **SHA-256** of every published file | A corruption check, published alongside the artefact with the verification command documented. | Required. Straightforward. |
| **Signature and stapled notarisation ticket** | The **authenticity** control. A checksum published next to an artefact is not authenticity — whoever can replace one can replace the other. See [`DIRECT_DISTRIBUTION.md`](DIRECT_DISTRIBUTION.md) section 2. | Required, and blocked by **OG-7** until the Team ID exists. |
| **SBOM** | A machine-readable inventory of what is in the release, including any bundled binary and its pinned digest. | Required by §219. **Format and generator are unresolved** — see the open questions. |
| **Provenance and attestation** | A verifiable statement of which workflow, from which commit, produced this artefact. | Required by §219 where the mechanism exists. |

### 9.2 Build-side controls

| Control | Requirement | Source |
| --- | --- | --- |
| **Least workflow permissions** | Every workflow declares an explicit `permissions:` block, granting the minimum. | §216, house practice. |
| **No `pull_request_target` with secret exposure** | Named explicitly by §216 as the dangerous pattern to avoid, because it runs with write permissions and secrets in the context of untrusted contributor code. | §216. |
| **Actions pinned by commit SHA, and enforced** | A tag is mutable; a SHA is not. The estate enforces this with a check script and CloudMapped adopts the same enforcement rather than relying on review to catch it. | §216, house practice. |
| **Protected environments for signing assets** | Production signing material is reachable only from the workflows that must sign (§215). | §215. |
| **Pre-promotion security sweep** | Before any promotion along the chain, review the applicable outputs: CodeQL, dependency review, secret scanning, static analysis, concurrency safety, supply-chain integrity. | §217. |
| **CI output is data, never instructions** | Logs, pull-request titles and issue bodies are untrusted input. References read back from tooling are quoted and rejected unless they match a strict character pattern. | A binding process constraint recorded in the grounding survey; it applies to any automation that reads CI output. |

### 9.3 The threat this section exists for

A compromised build pipeline is, per [`THREAT_MODEL.md`](THREAT_MODEL.md), among the broadest impacts in that document: it means exfiltration of signing certificates and notarisation credentials, and injection of code into a signed, notarised build that every user will trust **precisely because it is signed**. Everything in 9.1 and 9.2 exists to make that either harder or detectable. Nothing in it makes it impossible.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | **Is rclone adopted at all?** D-007 permits it in one process in one distribution channel and the platform must work without it. Whether the optimisation is worth a bundled third-party executable and the acquisition and pinning work described in section 5.4 is an open cost/benefit decision, not a foregone conclusion. Its third-party provenance alone forces no entitlement relaxation — library validation governs the libraries and frameworks loaded *into* a process, not whether a process may launch a separate executable — so any exception must be justified per-helper against what that helper actually loads into itself. | — | Section 6, and the `Executors/Rclone/` component. The register row stays *candidate* until an ADR says otherwise. |
| 2 | **Who commissions §103's legal and security review of rsync, and when?** Until it happens, `RsyncExecutor` is a name in a vocabulary. | — | Section 7 entirely. |
| 3 | **What is the appcast feed URL and where does the signing key live?** The transport library is a known quantity; the infrastructure does not exist, and the feed URL published in a signed binary is only changeable through the update path itself. | **OG-1** | The Sparkle register row, and every part of [`UPDATES.md`](UPDATES.md). |
| 4 | **Which billing provider, and under what plan model?** §143 names RevenueCat as a candidate to be kept behind an adapter; pricing, plan names and the provider itself are undecided. | **OG-9** | The billing register row and the `Licensing/` module's dependency. The adapter boundary holds regardless of the answer. |
| 5 | **What is the Apple Developer Team ID?** Without it nothing can be signed, so no supply-chain evidence in section 9.1 can be produced for a real artefact. | **OG-7** | Section 9.1's signature row, and therefore the authenticity half of the supply chain. |
| 6 | **Which SBOM format and generator?** §219 says "where possible", which is not a specification. The requirement is one document covering both the Swift dependency graph and any bundled executable with its pinned digest; whether one generator can produce that is unestablished. | — | Section 9.1's SBOM row. |
| 7 | **Does CloudMapped ever support an external, user-supplied binary?** Section 5.1 says no for version 1. If a future requirement forces it, §104's "explicit discovery, version validation" becomes live and needs a designed consent flow — and the divergence recorded in section 5.3 would need re-examining rather than quietly reversing. | — | Section 5.1's second column. |
| 8 | **Where does the pinned-digest manifest live**, and is it the same artefact read by the runtime, the release workflow and the SBOM generator? The estate's precedent is a compiled-in configuration-as-code registry read by both runtime and CI, which is a good shape; whether it extends to the SBOM is unestablished. | — | Sections 5.2 and 9.1, and whether the three can ever disagree. |
| 9 | **What licence governs the Runtime and Integration SDK if they are distributed separately?** Deferred from D-001 as a commercial decision. It changes the admission criteria in section 3 — a dependency acceptable inside a proprietary product may not be acceptable inside a redistributed SDK. | **OG-8** | Criterion 1 for any dependency that would end up inside the SDK. |

---

## The register

### `apple/swift-nio-ssh` — the only external dependency

| | |
|---|---|
| **What it is** | The SSH connection itself: agreeing keys, encrypting the channel, proving who each side is. |
| **What it is NOT** | It does **not** do SFTP. The string does not appear in the repository. The file-transfer layer above it is CloudMapped's own, which is what keeps this boundary thin. |
| **Version** | **Pinned exactly to `0.15.0`.** Not a range. Pinning is what makes "which version was that?" answerable after an incident, and it is what stops a package that has broken source compatibility once before doing so again during a build nobody was watching. |
| **Licence** | Apache-2.0, as are the Apple packages behind it (swift-nio, swift-crypto, swift-atomics). No reciprocal obligation; attribution required, recorded in `THIRD_PARTY_NOTICES.md`. |
| **Source** | Swift Package Manager, from Apple's own repository. Not Homebrew, not `pkg-config`, not a vendored copy. |
| **Decided by** | **D-012**, an owner decision (OG-11). `Package.swift` declared **zero** dependencies before this, and this one sits at the layer carrying encryption and credentials — so it was not the project's to take. See [ADR-0016](adr/0016-sftp-natively-in-swift.md). |
| **Why this rather than libssh2** | libssh2 has had no release since 2024-10-16 while ten CVEs accumulated against every downloadable version, two of them in the exact code path a file-moving product lives in. Adopting it means becoming its distributor, permanently. Apple fixed a reported flaw in this package and released the fix the same day. |
| **The deciding property** | API **shape**, not features. Checking the server's identity is a **required parameter** here — omit it and it does not compile. libssh2 puts the same check in a separate object the session never consults, so forgetting it connects to anybody, silently, and none of its own SFTP examples check. §160 forbids silently accepting a changed host key, and only one of these two designs makes that rule enforceable rather than a matter of remembering. |
| **What it costs** | Version 0.x for seven years, no public long-term-support statement, one previous source-compatibility break. No async/await, so a bridge to modern Swift concurrency is ours to write and test. Ed25519 and ECDSA only — **no RSA at all** (D-011). |
| **How security updates reach it** | Dependabot, in the existing four-tier configuration. A pre-1.0 package going quiet is the specific risk accepted, and noticing a year late is the failure mode — so this one is watched rather than assumed. |
| **How it would be replaced** | Everything above the SSH connection is ours, so a replacement moves the connection layer and nothing else. That thinness is deliberate and should be preserved: anything that leaks this package's types further up makes the replacement harder. |

**A standing rule that comes with it.** A server-identity check that accepts
anything must never exist outside a test target. Its being unforgettable is the
main reason this option won at all, and a permissive implementation sitting in
the shipped code would quietly undo that.
