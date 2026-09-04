# CloudMapped Threat Model

This document is the threat model §159 requires. It records what CloudMapped is worth attacking for, where its trust boundaries fall, which inputs are untrusted, and — for each of the threats §159 enumerates — the attacker's capability, what they are attacking, what happens if the attack succeeds, and the control CloudMapped will rely on to stop it. It also raises §147's rule to a first-class control in its own right, because a remote policy channel that can issue commands is not one threat among several; it is a mechanism by which several of the others become trivial. No CloudMapped product code exists yet, so **every mitigation named below is specified and none is implemented**; this document is a design contract and a review checklist, not an assurance statement.

---

## 1. Scope, method and how to read an entry

### 1.1 Scope

In scope: the CloudMapped Technology Platform and CloudMapped Desktop as described in [`docs/ARCHITECTURE.md`](ARCHITECTURE.md) — Core, Runtime, the Integration SDK, the File Provider extension, the User Session Agent, the Background Transfer Service, the CLI, provider implementations, the local IPC surface, the build and release pipeline, the update path, and the remote-policy channel.

Out of scope: the security of third-party provider services themselves (§228 — their terms are controlling and CloudMapped does not speak for them); sibling MWBM repositories, which have their own policies; and the security of the user's own operating system and hardware, which CloudMapped depends on and cannot repair.

The engineering controls referenced throughout are specified in [`docs/SECURITY.md`](SECURITY.md). Reporting, disclosure, supported versions and the kill-switch policy are in the root [`SECURITY.md`](../SECURITY.md).

### 1.2 Method

Each threat entry states four things, in this order:

| Field | Meaning |
| --- | --- |
| **Attacker capability** | What the attacker must already be able to do. An entry that requires an implausible starting position is worth less than one that requires none; stating the precondition makes that judgeable rather than rhetorical. |
| **What it targets** | The asset and the trust boundary being crossed. |
| **Impact** | What the user loses if the attack succeeds — stated in terms of their data and their credentials, not in terms of CVSS. |
| **Mitigation** | The control CloudMapped will rely on, named specifically enough to be checked in review. Where the control does not exist or cannot yet be built, that is said plainly rather than papered over. |

Every entry also carries a **residual** note where something is genuinely unresolved. A threat model whose every row ends "fully mitigated" is a threat model nobody has read carefully.

### 1.3 Two standing assumptions

- **CloudMapped assumes the user's machine is not already compromised.** An attacker with code execution as the user, on an unlocked machine, has already lost the user their credentials by other means. Controls here aim at containment and at not *amplifying* such a compromise — a distinction that matters most for T-06, T-10, T-11 and T-12.
- **CloudMapped does not assume any remote party is honest.** Providers, the policy backend, the update feed and any peer in a server-to-server route are treated as potentially hostile or, far more commonly, as merely broken in ways indistinguishable from hostility.

---

## 2. Assets worth protecting

| Asset | Why an attacker wants it | Where it lives |
| --- | --- | --- |
| **User file content** | It is the user's data. This is the whole product. | The local filesystem, provider storage, and in flight. |
| **Provider credentials** | They are the keys to somebody else's storage account, and frequently to more than CloudMapped uses them for. | The operating-system credential store only (`docs/SECURITY.md` section 3.2). |
| **Encryption key material** | Loss of confidentiality for every encrypted object, permanently and retroactively. | The credential store; wrapped subordinate keys alongside data. |
| **Transfer journal and receipts** | Reveals what the user has, where, and when; corrupting it can cause data loss without any file being touched. | Runtime persistence, partitioned by owning user. |
| **Endpoint grants and scopes** | Forging or widening one turns a limited application into an unlimited one. | Runtime persistence. |
| **The integrity of what CloudMapped executes** | The highest-value target of all: the shipped binary, the bundled helpers, the update path and the build pipeline. Compromise here yields everything above at once, on every installation. | The build system, the signing chain, the update feed. |
| **The integrity of what CloudMapped *decides*** | Slightly subtler and equally valuable: capability decisions, route selection, verification outcomes and policy. An attacker who can change a decision does not need to touch a byte of code. | Core's evaluation logic, and the policy channel. |
| **The user's privacy** | Filenames, folder structure, sizes, timings and which providers a user holds accounts with are all disclosive even when content is not. | Logs, diagnostics, provider metadata, network observability. |

---

## 3. Trust zones and boundaries

```text
 ┌──────────────────────────────────────────────────────────────────────────┐
 │ ZONE 0 — THE USER'S MACHINE, AS THE USER                                 │
 │                                                                          │
 │  ┌────────────────────┐   ┌──────────────────┐   ┌────────────────────┐  │
 │  │ File Provider ext. │   │ Session Agent    │   │ CLI (Mode C)       │  │
 │  │ sandboxed          │   │ sandboxed        │   │ not sandboxed      │  │
 │  │ never spawns       │   │ never spawns     │   │ may spawn          │  │
 │  └─────────┬──────────┘   └────────┬─────────┘   └─────────┬──────────┘  │
 │            │                       │                       │             │
 │            └──────────────┬────────┴───────────────────────┘             │
 │                           ▼   B1 authenticated local IPC (§114)          │
 │            ┌──────────────────────────────────┐                          │
 │            │ Background Transfer Service      │    B2 credential store   │
 │            │ user privilege, never root       │───────────────────────▶  │
 │            │ rclone only in Direct builds     │       (OS-guarded)       │
 │            └───────┬───────────────────┬──────┘                          │
 │                    │ B3 subprocess     │                                 │
 │                    ▼                   │                                 │
 │            ┌───────────────┐           │                                 │
 │            │ bundled helper│           │                                 │
 │            └───────────────┘           │                                 │
 └────────────────────────────────────────┼─────────────────────────────────┘
                                          │ B4 network
      ┌───────────────────────┬───────────┴─────────┬──────────────────────┐
      ▼                       ▼                     ▼                      ▼
 ┌──────────┐        ┌─────────────────┐   ┌────────────────┐   ┌────────────────┐
 │ Provider │        │ Policy backend  │   │ Update feed    │   │ Peer / relay   │
 │ ZONE 3   │        │ ZONE 2          │   │ ZONE 2         │   │ ZONE 3         │
 │ hostile- │        │ first-party but │   │ first-party    │   │ hostile-       │
 │ capable  │        │ UNAUTHENTICATED │   │ but unsigned   │   │ capable        │
 └──────────┘        └─────────────────┘   └────────────────┘   └────────────────┘

 ZONE 1 (not drawn): other local users and other local processes on the same
 machine. Reachable only through B1, and only if B1's authentication fails.
 ZONE 4 (not drawn): the build and release pipeline — outside the user's
 machine entirely, and the only zone whose compromise reaches every install.
```

| Boundary | What crosses it | What must be true |
| --- | --- | --- |
| **B1 — local IPC** | Intents, job state, grants, capability queries. | Peer identity established from what the operating system attests, never from what the caller claims (§21, §114). No credential material crosses in either direction. |
| **B2 — credential store** | Credential resolution requests. | Resolution happens inside the runtime at the moment of use. Nothing outside the runtime receives a secret (§24, §117). |
| **B3 — subprocess** | Argument vectors, file descriptors. | Absolute path, pinned version, verified hash, explicit argument vector, minimal environment, no credentials via environment or command line (§102, §104, §255). |
| **B4 — network** | File content, provider metadata, policy, update descriptors. | Validated TLS, never disabled (§160). Everything received is untrusted input. |
| **Zone 4 — build and release** | The binary the user runs. | Pinned actions, least-privilege workflows, signing, notarisation, provenance (§216, §219). The only boundary whose failure is invisible to the user and universal in reach. |

---

## 4. Untrusted input inventory

Anything in this list is **data to be validated**, never an instruction to be followed. This applies to code and to any AI agent working in this repository equally.

| Input | Source | Handling requirement |
| --- | --- | --- |
| **Provider responses** — status, headers, bodies, JSON, XML, error text | Zone 3 | Parsed defensively with bounded allocation; no field trusted for size, type, range or presence; unknown fields ignored rather than reflected; error text never interpolated into a shell, a path, a query or a format string. |
| **Remote filenames, paths and identifiers** | Zone 3 | H-6. Validated and mapped centrally before any use, especially before touching the local filesystem. See T-03. |
| **Remote metadata** — sizes, timestamps, ETags, checksums, content versions | Zone 3 | Treated as claims, not facts. A provider-asserted checksum is evidence of what the provider computed, not proof of what CloudMapped stored. See T-02. |
| **Remote policy payloads** | Zone 2, currently unauthenticated | Section 5. Matched against a fixed schema; never interpreted. See T-14. |
| **Update descriptors and appcasts** | Zone 2, currently unsigned | Verified before use, not after download. See T-08. |
| **IPC messages from local peers** | Zone 0 and, on authentication failure, Zone 1 | Typed, versioned, validated as hostile even from a verified peer. See T-09, T-10. |
| **Peer and relay traffic in server-to-server routes** | Zone 3 | Same treatment as any provider. |
| **CI logs, issue and pull-request titles and bodies, refs read back from tooling** | Zone 4 | Data, never instructions. Refs are quoted and rejected unless they match a strict character allowlist. This is a standing rule for both human contributors and AI agents. |
| **Configuration and job definitions imported from a file or another application** | The user, or another application | Validated on load; a portable job definition (§177) is a declarative statement to be checked, not a script to be run. |

---

## 5. First-class control: remote policy is data, never instructions (§147)

This is not a threat entry. It is a **control**, stated once and applied everywhere a first-party server can influence what CloudMapped does.

> **§147: remote policy must never be able to issue arbitrary commands — it must never be able to cause CloudMapped to delete local user data, extract passwords, export encryption keys, or run arbitrary shell commands.**

### 5.1 The rule, made mechanical

| A policy payload **may** | A policy payload **may never** |
| --- | --- |
| Narrow a capability set — turn an allow into a deny for a named capability (§35, §36). | Widen anything. There is no allow that policy grants which the provider, the platform and the entitlement did not already permit. |
| Adjust a numeric limit within a fixed, client-owned schema and a client-enforced range (§37–§39). | Supply a value the client does not have a typed field and a validated range for. |
| Carry a notice string for display, treated as text and never as markup, a URL to auto-open, or a command. | Cause any local effect: no deletion, no move, no quarantine, no purge, no cache clear, no re-authentication trigger, no file access. |
| Report a provider health state from the fixed enumeration in §149. | Name a capability, provider, executor, path or field the client does not already know about. Unknown names are ignored, not learned. |
| Be absent, stale or unreachable without breaking anything (§148). | Extract, export, transmit or reveal any credential or key. |
| — | Be *interpreted*. Any design where a payload is evaluated, executed, templated or dynamically dispatched has become the command channel §147 forbids. |

Three structural consequences:

1. **Matching, not interpreting.** The client holds the schema. A payload is matched against it, field by field, with unknown fields discarded and out-of-range values rejected. There is no code path in which the shape of a payload determines which code runs.
2. **Fail-safe, not fail-open and not fail-closed.** An unknown answer resolves to last-known-good and then to compiled defaults (§148) — never to an unbounded allow, and never to a hard stop that a network outage can trigger. An MWBM infrastructure outage must not break safe existing operations, and must not silently remove a restriction either.
3. **A small set of keys is ungateable.** Policy must not be able to disable the mechanisms by which CloudMapped is fixed — the policy client itself and the updater. Otherwise a single hostile or merely corrupt payload makes the fleet simultaneously blind and un-patchable. The house precedent for this shape is a client that caches stickily on disk with no expiry, fails open on a missing key, fails silently on a fetch error, and forces the ungateable keys back on.

### 5.2 Why this control is load-bearing right now

The policy channel must be treated as **untrusted input**, not as a trusted first-party instruction source, and this is not a hypothetical posture:

- The intended backend supports two of the ten capabilities §145 lists on its released branch. Response signing, conditional polling and staged rollout exist only on an unmerged branch, which also moves the production hostname.
- **Even on that branch, response signing is symmetric HMAC keyed with a per-application secret that ships inside the binary and is extractable.** Its own authors document it as "attribution and abuse filtering, not a security boundary." It authenticates the *channel*, not the *policy author*. Anyone who extracts the key can sign a payload that the client will accept as genuine.
- §148's requirement to cache *validated* policy is therefore **not currently satisfiable**, and `docs/SECURITY.md` H-5 forbids treating the embedded key as a boundary in the first place.

This is **open gate OG-2** and this document does not settle it. What it does settle is the design posture that holds under either answer: because the payload cannot be authenticated today, the client's schema-matching, range-checking and ungateable-key discipline are the *only* things standing between a spoofed policy response and CloudMapped's behaviour. They must therefore be strong enough that a fully attacker-controlled payload is merely useless rather than dangerous. A related gate, **OG-3**, covers where numeric limit overrides would live: the only available vehicle is an unschematised metadata blob, and client-side interpretation of a blob is precisely the vector §147 forbids.

---

## 6. The threat catalogue (§159)

### T-01 — Hostile remote provider

| | |
| --- | --- |
| **Attacker capability** | Full control of the responses a provider endpoint returns. This includes a genuinely malicious service, a compromised one, a misconfigured one, and — most often in practice — a merely broken one whose output is indistinguishable from malice. Requires no access to the user's machine. |
| **What it targets** | Boundary B4. Everything downstream of parsing: the local filesystem (via names and paths), the transfer journal, verification outcomes, the user interface, and CloudMapped's own control flow. |
| **Impact** | Files written outside the intended location; local files overwritten or destroyed; corrupt data accepted as verified and then propagated by synchronisation to every device; denial of service through unbounded allocation; user interface spoofing through control characters or bidirectional overrides in displayed names. |
| **Mitigation** | Every provider response is untrusted input (section 4). Defensive parsing with bounded allocation and no field trusted for type, range or presence. Central name and path validation before any filesystem use (T-03). Verification evidence is weighed for what it actually proves, not accepted because the provider offered it (T-02). Provider implementations declare their behaviour in a `ProviderManifest` and are gated by a conformance suite (§151), and `MockProvider` is built first (§231) so hostile shapes can be injected deliberately. Fuzzing of provider JSON, URLs, metadata and numeric boundaries (§171). Failure classification distinguishes retryable from terminal so that a hostile response cannot drive an unbounded retry storm. |
| **Residual** | A provider that returns *plausible but wrong* data — correct-looking sizes and checksums for content it has altered — is only caught by end-to-end verification against a hash CloudMapped computed itself. Where a provider offers no usable checksum and read-back is impractical, the achievable verification strength is genuinely lower, and that must be reported to the user rather than hidden (§70, §83). |

### T-02 — Malformed metadata

| | |
| --- | --- |
| **Attacker capability** | Ability to influence any metadata field CloudMapped consumes: size, timestamp, ETag, checksum, content version, MIME type, quota figures, listing pagination cursors, or the metadata of an encrypted object. Overlaps T-01 but is called out separately because metadata is trusted more casually than content. |
| **What it targets** | Verification (§70), change detection, `ContentVersion` and `MetadataVersion` (§44, §72), the journal state machine, quota and preflight decisions (§64), and — where present — encrypted metadata. |
| **Impact** | Integer overflow or negative-size arithmetic producing a bad allocation or a bad range request; a forged ETag causing a changed file to be treated as unchanged, so a synchronisation silently skips it; a forged content version causing a *newer* local file to be overwritten by an older remote one; a pagination cursor that never terminates; a timestamp far in the future or past corrupting conflict resolution; parser crashes in the File Provider extension, which the system will restart repeatedly. |
| **Mitigation** | Metadata is a *claim*, not a fact. Every numeric field is range-checked against a plausible domain before use, with explicit handling of absent, zero, negative and out-of-range values. Verification evidence is graded: a provider-computed checksum over an algorithm CloudMapped can reproduce is strong evidence; an opaque ETag whose derivation is undocumented is weak evidence and must never be presented as a checksum (`docs/TRANSFER_MODEL.md` section 7.2). Change detection never rests on a single provider-asserted field where a second signal is available. Enumeration and pagination are bounded. Fuzzing covers metadata, encrypted metadata and numeric boundaries (§171); fault injection covers checksum mismatch and clock skew (§170). |
| **Residual** | Where encryption is in use, a provider checksum covers ciphertext only. It proves the ciphertext arrived intact; it says nothing about plaintext. Both must be recorded and the distinction must never be collapsed in a user-facing claim (`docs/SECURITY.md` section 5.5). |

### T-03 — Path traversal

| | |
| --- | --- |
| **Attacker capability** | Ability to choose a name, path or identifier that CloudMapped will map onto the local filesystem. Reachable from a hostile provider, a shared folder another party can write to, an archive or listing, or an imported job definition. No local access required. |
| **What it targets** | Boundary B4 into the local filesystem, and specifically the File Provider extension's mapping between remote items and local paths. |
| **Impact** | The most severe of the remote-only threats. Writing outside the synchronisation root — into the user's home directory, launch agents, shell profiles, application support directories — turns a storage product into an arbitrary-write primitive and, from there, into code execution as the user. Lesser variants overwrite unrelated user files, or cause two distinct remote items to collide on one local path and destroy one of them. |
| **Mitigation** | H-6, enforced at one place. A single, centrally owned validation and mapping function in Core between `RemoteItem` identity and any local path, which every caller must use and which is the only code permitted to construct a local path from remote input. It must reject or safely map: `..` in any position and any encoding; absolute paths; drive letters and UNC prefixes; leading and trailing separators; empty and whitespace-only components; NUL and control characters; reserved device names; names that differ only by case where the local filesystem is case-insensitive; names that differ only by Unicode normalisation form; names exceeding component or total length limits; and bidirectional or invisible characters that make a displayed name differ from the real one. The final resolved path is then verified to be inside the intended root **after** resolution, including symbolic-link resolution, not before. File identity is never path alone (`docs/ENDPOINTS.md` section 10). Collisions are resolved into distinct, legible names rather than silently overwriting, because §254 forbids destroying data to preserve tidiness. Fuzzing of paths, filenames and Unicode is mandatory (§171). |
| **Residual** | Symbolic links, hard links and macOS firmlinks in the *local* tree can move a validated path outside its root between validation and use. Mitigation is resolution-then-check plus operating on directory file descriptors where the platform allows, and this needs to be designed rather than asserted. |

### T-04 — Credential theft

| | |
| --- | --- |
| **Attacker capability** | Ranges from no access at all (reading a credential out of a log, a diagnostics package pasted into an issue, a configuration export, a crash report, or a process listing) through local unprivileged access (another process on the machine, another local user) to a compromised consuming application. |
| **What it targets** | Boundary B2, and every place a secret might have been written that is not the credential store. |
| **Impact** | Full access to the user's provider account, which is usually far broader than what CloudMapped uses it for — other buckets, other files, billing, key rotation. A stolen refresh token typically survives a password change. |
| **Mitigation** | The whole of `docs/SECURITY.md` section 3, and specifically: secrets exist only in the operating-system credential store (H-4); nothing else ever holds one, including preferences, journals, receipts, exports, App Group containers, environment variables and command-line arguments; logging cannot represent a secret because the field-classification types reject it (H-3, section 6.1); redaction happens at emission, not at export, so a secret is never on disk to be missed later; the CLI takes credential references, secure prompts, pipes or service IPC — never `--password` (§117); no IPC, SDK or CLI operation returns credential material, and no `ClientScope` combination yields one (§22); subprocesses receive a minimal, explicitly constructed environment and never a credential through it (§255); cross-application sharing moves an `EndpointGrant` plus a `CredentialReference`, never a secret (§24); grants are inspectable and revocable, and revocation takes effect immediately at the next safe point. Any secret that has ever been committed to this repository is treated as compromised and flagged for rotation regardless of whether the branch was merged. |
| **Residual** | Two are unresolved. First, an attacker with code execution as the user can generally ask the credential store for the same items CloudMapped can; containment, not prevention, is the goal. Second, and more actionable: how unattended operation (§107) obtains credentials without weakening the user's protections (§111) is genuinely undecided, and the wrong answer here — a service-reachable copy of every user secret — would create exactly this threat. See `docs/SECURITY.md` section 3.3 and **OG-4**. |

### T-05 — Machine-in-the-middle

| | |
| --- | --- |
| **Attacker capability** | Control of a network path: hostile Wi-Fi, a compromised router, DNS manipulation, BGP interference, a corporate interception proxy, or a locally installed root certificate. |
| **What it targets** | Boundary B4 — provider traffic, policy traffic, update traffic, and SFTP sessions. |
| **Impact** | Reading file content in flight; reading or replaying credentials; substituting content so that corrupt data is written and then synchronised outward; substituting a policy response (T-14) or an update descriptor (T-08). |
| **Mitigation** | H-1: TLS validation is never disabled, in any build, for any provider, behind any flag. H-2: an SSH host-key change halts and requires an explicit human decision — never trust-on-every-use, and never an acceptance a background job can perform. Platform-native TLS so that CloudMapped inherits the operating system's trust store and its updates. Verification (§70) is a second line of defence: a substituted object fails an end-to-end hash CloudMapped computed itself, and a failed verification enters the repair sequence rather than committing (§71). Where a route uses a relay or a peer, the same rules apply — a route being "internal" grants it nothing (§85). Proxy support (§165) must not become a mechanism for disabling validation. |
| **Residual** | An interception proxy whose root certificate the user's administrator has installed is, by construction, indistinguishable from the user's intended trust configuration. CloudMapped inherits the platform trust store and cannot resolve this. Optional user-configured pinning would help and is not designed; if added, it must *add* constraint and must never provide a route to less validation. |

### T-06 — Helper compromise

| | |
| --- | --- |
| **Attacker capability** | Ability to substitute, modify, or influence the execution of a binary CloudMapped executes but did not compile — most concretely `rclone`, and any future `rsync` or other bundled tool. Achievable by writing to the binary's location, by winning a `$PATH` race, by supplying a hostile configuration, or by upstream compromise (which is T-13 arriving through this door). |
| **What it targets** | Boundary B3, inside the Background Transfer Service — the one process permitted to spawn, and only in Direct-distribution builds (D-007). |
| **Impact** | Code execution with the Service's privileges and file access; disclosure of anything the helper is given; silent alteration of transferred content; exfiltration to an attacker-chosen destination. |
| **Mitigation** | `docs/SECURITY.md` section 4.5 in full: absolute path inside a location CloudMapped controls; a pinned version rather than a floor; hash or signature verified before execution, fail-closed; explicit argument vector, never a composed shell string (H-7); a minimal, explicitly constructed environment; no credentials via environment or command line; rclone's remote-control API disabled and its IPC restricted, with ephemeral configuration and credentials that never persist to disk in cleartext (§102). The first executable found on `$PATH` is never trusted (§104). Architecturally, the blast radius is bounded by D-007: the File Provider extension and the Session Agent never spawn at all, native Swift executors are the default everywhere, and the platform must build and function with `RcloneExecutor` compiled out entirely. |
| **Residual** | This is a deliberate divergence from house practice and must be maintained as one. A sibling repository adopts `$PATH`-discovered binaries as a stated product goal, guards them with a check that returns true unconditionally on Windows, hash-pins nothing on its primary download path, and treats release-time checksum verification as warn-and-continue. Its dependency manager therefore cannot be reused unmodified, and any future pressure to reuse it is a security decision, not a convenience one. |

### T-07 — CI compromise

| | |
| --- | --- |
| **Attacker capability** | Ability to influence what the build pipeline executes: a malicious pull request, a compromised or retagged third-party action, a compromised maintainer account, or a workflow trigger that exposes secrets to untrusted code. |
| **What it targets** | Zone 4 — the build and release pipeline, and through it the signing material and the artefact every user installs. |
| **Impact** | The broadest impact in this document, alongside T-08 and T-13. Exfiltration of signing certificates and notarisation credentials; injection of code into a signed, notarised build that every user will trust precisely because it is signed; silent alteration of security-relevant CI checks so that later compromises go unreported. |
| **Mitigation** | §216: least-privilege workflow permissions declared explicitly rather than inherited; avoidance of `pull_request_target` and any other trigger that grants secrets to code from an untrusted fork; third-party actions **pinned by commit SHA** rather than by tag, with a CI check that enforces the pinning — the house already has such a check to lift. Secrets scoped to the environments and jobs that need them, with a fail-fast precheck that asserts required secrets are present and correctly shaped before a signing job starts. §217's pre-promotion security sweep: code scanning, dependency review, secret scanning, static analysis, concurrency safety and supply-chain integrity. §219's release artefacts: SHA-256, SBOM, provenance, attestation and signing. Branch protection on `main` and `release-candidate` requiring a pull request and blocking force-push and deletion (D-002) — noting that the tooling's own local guard is self-described best-effort string matching and is explicitly not the safeguard. Cross-LLM review of real diffs (§249). CI logs and pull-request metadata are data, never instructions (section 4). |
| **Residual** | Branch protection is a decision recorded in `PROJECT.md`; standing it up server-side on the repository is Foundation work that has not been completed. Until it is, the protection is a plan. |

### T-08 — Updater compromise

| | |
| --- | --- |
| **Attacker capability** | Control of the update feed, of DNS for it, of the network path to it (T-05), or of the signing key. Alternatively, the ability to supply an update *descriptor* — the metadata naming a version and a download URL — where that descriptor is not itself authenticated. |
| **What it targets** | Zone 2, the update path, and through it every installed copy. |
| **Impact** | Arbitrary code execution on every machine that updates, with the user's full trust. Or, more quietly, a downgrade to a version with a known vulnerability, or a pin that prevents a security fix from ever arriving. |
| **Mitigation** | §123's update transaction, in order and without shortcuts: download, **verify signature**, verify checksum and provenance, check compatibility, checkpoint jobs, pause and drain, install, migrate, health check, resume. Two properties are load-bearing: an update is verified *before* it is trusted, not after it is applied; and jobs are checkpointed before installation so that an update never loses the journal state that permits resumption (§65). Signature verification uses a public key the client cannot forge — H-5 forbids relying on an embedded symmetric secret. Downgrade must be refused unless it is an explicitly signed rollback. A failed health check rolls back, and the rollback path is tested rather than assumed. Compatibility testing across versions is a requirement in its own right (§127). |
| **Residual** | **There is no update path today, and this is the single largest unmitigated exposure in this document.** The direct-distribution feed URL is baked into the signed binary and is only changeable through the update path itself, so an installed copy that cannot reach its original feed can never be updated again. The intended feed host is specified in a sibling repository's design but has not been stood up: no worker, no signing keypair, no DNS. That is **OG-1**. Separately, the intended policy backend's update descriptor carries no signature over its download URL at all, making it unauthenticated policy — which is T-14 wearing an updater's coat. Until OG-1 closes, CloudMapped has no mechanism by which any security fix reaches a user. |

### T-09 — IPC spoofing

| | |
| --- | --- |
| **Attacker capability** | Any process running on the machine that can find and connect to CloudMapped's IPC endpoint. On a shared machine this includes processes belonging to other local users. Requires no privilege. |
| **What it targets** | Boundary B1 — the shared-service surface between the File Provider extension, the Session Agent, the CLI, embedded runtimes and the Background Transfer Service. |
| **Impact** | Submitting transfers as a legitimate application; reading another application's or another user's job state; enumerating endpoints; cancelling work; using an endpoint the connecting process holds no grant for; attempting to obtain credential material. |
| **Mitigation** | §114 and §21. All IPC is local and authenticated: XPC on macOS, Unix-domain sockets or named pipes elsewhere. **An unauthenticated localhost management server is forbidden**, on any port, in any build — a loopback listener is reachable by every process and every user on the machine and is trivially discovered. Peer identity is established from what the operating system attests — code signature, team identifier, audit token, peer credentials — never from a value the caller supplies. **The ability to open a socket is not identity.** Authentication is separate from authorisation: a recognised caller with no `EndpointGrant` gets nothing (§22). The surface is minimal, typed and versioned, with no generic execute, no passthrough, and no operation that returns credential material. Version negotiation refuses unsupported versions rather than interpreting them best-effort. Failure is closed: if identity cannot be established, the connection is refused, with no "unknown peer, read-only" tier. Socket and endpoint permissions prevent cross-user reach in the first place (§113). |
| **Residual** | If the transport is a Unix-domain socket rather than XPC — undecided, and recorded as an open architectural question — establishing verified peer identity requires more work than an audit token provides, and the mechanism must be designed rather than assumed. Code-signature-based peer authentication also depends on identifiers that are not yet settled (**OG-6**, **OG-7**). |

### T-10 — Malicious local client

| | |
| --- | --- |
| **Attacker capability** | A process that **passes** IPC authentication: a genuinely hostile application that has obtained a valid identity, or — far more likely — a legitimate first-party application that has been compromised, or is being driven by a hostile document or a hostile provider response it forwarded. Distinct from T-09, where the attacker is not recognised at all. |
| **What it targets** | Boundary B1, past authentication. The grant and scope model, other applications' jobs, other endpoints, and the runtime's own robustness. |
| **Impact** | Abuse of the grants the application legitimately holds — exfiltrating the user's files to an endpoint the application may use, deleting remote data, or submitting an unbounded volume of work. Escalation beyond those grants if the scope model leaks. |
| **Mitigation** | Least privilege as the primary control, because authentication has already succeeded. `ClientScope` values are held individually and default to the narrowest set that satisfies a request; there is no "all endpoints" grant and no scope that yields credential material (§22). Grants are per endpoint, optionally restricted to a path prefix, expiring where appropriate, revocable immediately, and recorded with a `lastUsedAt` so dormant grants are visible and removable (`docs/ENDPOINTS.md` section 6). `transfer.read` and `transfer.cancel` are scoped to the caller's own jobs; reading or cancelling another application's jobs is a user capability exercised through Desktop or the CLI, never an application capability. Every job records provenance — owning user, submitting application, credential scope, source permission, destination grant (§113) — so that abuse is attributable after the fact and constrained during it. Every field a peer sends is validated as hostile even though the peer is verified. Destructive operations remain subject to safe-delete protections (§80) and to explainability (§83), so a mass deletion is visible and recoverable rather than instantaneous. |
| **Residual** | A compromised application can do anything the user authorised it to do. The controls bound the damage to the grants actually held; they cannot distinguish a compromised application exercising its grants from a working one. This is why grants must default narrow and be genuinely revocable, and why inspection has to be a real interface rather than a settings pane nobody opens. |

### T-11 — Privilege escalation

| | |
| --- | --- |
| **Attacker capability** | Local code execution as the user, or as a lower-privileged process, seeking to reach administrative privilege by way of a CloudMapped component. |
| **What it targets** | Any CloudMapped component that runs, or can be made to run, with elevated privilege: an installer, a system-scope service, a privileged helper, or an update installation step. |
| **Impact** | Full compromise of the machine, escalated through a product the user installed to move files. |
| **Mitigation** | §112, stated absolutely: **nothing runs as root or SYSTEM.** Not the engine, not the service, not "just during installation-adjacent work". If a privileged operation ever proves necessary, it is isolated into the smallest possible component — one narrowly specified job, hostile-input validation, no credentials, no transfers, no general command interface, separately reviewed and requiring an ADR. Privilege is never acquired to work around a filesystem-permission problem; the correct answers are a security-scoped bookmark, a user-selected location, or a legible failure. Installation privilege is not runtime privilege: whatever installs the service does not confer its privilege on the service. The subprocess boundary (D-007) keeps spawning out of the sandboxed components entirely, and helper execution is hash-verified and argument-vector-only (T-06). |
| **Residual** | Whether the Background Transfer Service is a per-user launchd agent or a system-scope LaunchDaemon is **OG-4** and is not settled. A system daemon materially enlarges this threat's surface. It does not, however, require a PKG installer: on the macOS 15 deployment floor, `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled inside the application, with user approval and no installer package at all. A PKG — and the Developer ID Installer certificate that no surveyed repository was found to hold — is needed only for a deployment model that genuinely requires one: a managed or MDM rollout, or provisioning before the application is ever launched. **OG-4** is therefore a choice of deployment model rather than a bar on a daemon existing, and it stays open because the installer path carries provisioning work nobody has done. Agent-versus-daemon placement also does not by itself determine App Sandbox status. The privilege rule holds under every answer, but the amount of code sitting behind it does not. |

### T-12 — Ransomware propagation

| | |
| --- | --- |
| **Attacker capability** | Ransomware, or any destructive local process, running as the user and encrypting or deleting files inside a synchronised folder. It does not attack CloudMapped at all — it uses CloudMapped, working exactly as designed, as a distribution mechanism. |
| **What it targets** | The synchronisation engine's faithfulness. Every synchronised device and every remote copy. |
| **Impact** | The user's local files are encrypted *and* CloudMapped dutifully replicates the encrypted versions over the good remote copies and onto every other device, destroying the backups at machine speed. This is the threat most likely to actually happen to a real user, and the one where correct-by-specification behaviour is the problem. |
| **Mitigation** | Destructive-change protection, treated as a first-class synchronisation feature and not an afterthought. Mass-change detection: an anomalous volume or rate of modifications or deletions pauses synchronisation and asks, rather than proceeding (§83's explainability applies — the user must be told what was detected and why work stopped). Safe delete (§80): remote deletions are staged, retained and reversible rather than immediate and final. Version retention at the destination wherever the provider supports it, so a good version survives a bad one. Activity history recording transfers, renames, deletions, conflicts, retries, repairs and verifications (§82), so the user can see exactly when the change wave began and what preceded it. Conflict-copy semantics rather than overwrite where there is any doubt (§254). And the honesty requirement in §172: CloudMapped must tell users that file synchronisation is not automatically a safe backup mechanism — a message this threat exists to justify. |
| **Residual** | CloudMapped cannot distinguish encryption-by-ransomware from a legitimate bulk operation with certainty; the controls buy time, visibility and reversibility rather than detection. The thresholds for mass-change detection are unspecified and must be tuned against real behaviour, because a threshold that fires constantly is a threshold users learn to dismiss. Provider-side versioning is a provider capability, not a CloudMapped guarantee, and its availability belongs in the capability model rather than in a promise. |

### T-13 — Supply-chain compromise

| | |
| --- | --- |
| **Attacker capability** | Compromise of anything CloudMapped depends on: a Swift package, a transitive dependency, a bundled binary's upstream, a CI action, a package registry, or a maintainer account. No access to MWBM systems required. |
| **What it targets** | Zone 4 and, through the bundled-binary route, Boundary B3. |
| **Impact** | Code executing inside a signed, notarised CloudMapped build with the user's full trust, on every installation. Indistinguishable from T-07's outcome, reached without touching MWBM's own systems. |
| **Mitigation** | §219: release artefacts carry SHA-256, SBOM, provenance, attestation and signing where possible. §218: dependency updates flow through security and change review, tests, then `alpha → beta → release-candidate → main` — never blind upgrades, and never a direct-to-release-branch dependency bump. §105: a third-party registry tracking every component's purpose, version, licence, source, bundled-or-external status, platforms, security-update route and **replacement strategy**, so that no dependency is load-bearing without a known way off it. §216: actions pinned by commit SHA with enforcement. §217's pre-promotion sweep including dependency review and supply-chain integrity. §99's reuse order — operating-system API first, then a mature maintained dependency, then custom — which is also a dependency-minimisation rule. Bundled binaries are hash-pinned and fail-closed (T-06). Dependabot is configured per target branch, because security pull requests are otherwise raised only against the default branch and would never reach the branches that actually ship. |
| **Residual** | The estate's current practice is weaker than these requirements in a specific, documented way: no external binary is hash-pinned in the sibling repository that orchestrates the most of them; version handling is a floor resolved at runtime against a mutable upstream tag rather than a pin; and release-time checksum verification is opportunistic. CloudMapped's stricter posture is a deliberate divergence that has to be actively maintained, not assumed. The strongest verified-artefact pattern in the estate — a manifest of record with pinned commit and per-file SHA-256, an assembly step that refuses on mismatch, a multi-layer release verifier, and an installer with a health gate and automatic rollback — is the shape to reimplement. |

### T-14 — Hostile or spoofed remote policy

| | |
| --- | --- |
| **Attacker capability** | Ability to supply a policy response CloudMapped will accept. Reachable by controlling the network path (T-05), by controlling DNS, by compromising the backend, or — because response signing is symmetric HMAC with a key that ships inside the binary and is extractable — simply by extracting that key and signing a payload. The last route requires no privileged position at all. |
| **What it targets** | Zone 2 and the `RemotePolicy` layer of the capability model, and through it every decision CloudMapped makes about what it is permitted to do. |
| **Impact** | Depends entirely on how much the client is willing to be told. At the benign end: disabling a provider the user needs, or degrading behaviour. At the severe end, if the channel is ever allowed to carry instructions rather than data: local data deletion, credential or key export, or command execution on every installation simultaneously — the precise outcomes §147 names and forbids. A subtler variant disables the policy client and the updater together, leaving the fleet both blind and un-patchable. |
| **Mitigation** | Section 5 in full, as a control rather than as a preference. Policy may only narrow, never widen. Payloads are **matched against a client-owned fixed schema, never interpreted**; unknown fields are discarded and out-of-range values rejected; unknown capability, provider, executor or path names are ignored rather than learned. No policy field has any local effect — no deletion, no move, no purge, no file access, no execution. Notice strings are text, never markup, never a URL to auto-open. Unknown or unreachable policy resolves to last-known-good and then to compiled defaults (§148), so an outage neither opens nor closes the product. A small set of ungateable keys — the policy client itself and the updater — is forced back on so a hostile payload cannot disable the means of recovery. The `RemotePolicy` layer is a clean seam with a compiled-default implementation that works with no server at all, so CloudMapped is functional and safe with the backend entirely absent. |
| **Residual** | **The payload cannot currently be authenticated.** Symmetric HMAC with an embedded, extractable key authenticates the channel and not the policy author, and is documented as such by its own authors; §148's "validated policy" is therefore not satisfiable today, and `docs/SECURITY.md` H-5 forbids treating that key as a boundary. This is **OG-2** and it is not settled here. The consequence for design is direct: schema-matching and the ungateable-key discipline are the *only* controls standing between a fully attacker-controlled payload and CloudMapped's behaviour, so they must be strong enough that such a payload is merely useless. **OG-3** compounds it — the only vehicle for numeric limit overrides is an unschematised metadata blob, and interpreting a blob client-side is the exact vector §147 forbids. |

---

## 7. Explicitly out of scope, and accepted risks

Naming these matters as much as naming the threats, because an unstated exclusion reads later as an oversight.

| Item | Position |
| --- | --- |
| **An already-compromised machine** | An attacker with code execution as the user on an unlocked device has already won access to what the user can reach. CloudMapped's goal is containment and non-amplification, not prevention. T-12 is the case where non-amplification is the entire job. |
| **Physical access to an unlocked device** | Out of scope. Device-level protections are the operating system's. |
| **A compromised administrator account** | Out of scope, and named as such in the disclosure policy. |
| **Volumetric denial of service** | Out of scope as a reported vulnerability class. Resource exhaustion caused by a *malformed* provider response is in scope, under T-01 and T-02. |
| **Provider-side security** | Out of scope (§228). Providers' own terms are controlling and CloudMapped does not speak for them. A provider's security incident is handled through the kill-switch policy in the root `SECURITY.md`, not through this document. |
| **Traffic analysis** | Partly accepted. Padding is one of §94's candidate encryption surfaces and is not committed to; without it, object sizes and transfer timings are observable to the provider. If padding is not implemented, the product must not imply that it is. |
| **A provider that returns plausible but wrong data** | Bounded, not eliminated. Only end-to-end verification against a hash CloudMapped computed itself catches it, and where a provider supports no usable checksum the achievable strength is genuinely lower. The mitigation is honest reporting of verification strength (§70, §83), not a claim of protection. |
| **The user losing their encryption key** | Accepted and by design. There is no back door and support cannot recover the data. The obligation is to say so before the user is in that position (`docs/SECURITY.md` section 5.3). |

---

## 8. Maintaining this document

| When | What must happen |
| --- | --- |
| A new provider, executor, transform, IPC operation, `ClientScope` or process is added | The trust-zone diagram and the untrusted-input inventory are reviewed in the same change, and a threat entry is amended or added. |
| An open gate closes | Every entry citing it is revisited. OG-1 changes T-08 completely; OG-2 changes T-14 and section 5; OG-4 changes T-04 and T-11. |
| A finding is accepted from a security report or a cross-LLM review | If it does not map to an existing entry, the model was incomplete and gains one. Findings are validated against real code and covered by a regression test, never applied blind (§251). |
| Before a channel promotion | The security sweep in §217 runs, and this document is checked against what actually exists rather than against what was planned. |

The honest current state: **no mitigation in this document has been implemented, because no product code exists.** The value of the document today is that it constrains what gets written, and that a reviewer can hold a future change against it.

---

## Open questions

| # | Question | Gate | Threats affected |
| --- | --- | --- | --- |
| 1 | **Can a remote policy payload be authenticated at all?** Symmetric HMAC with a key that ships inside the binary and is extractable authenticates the channel, not the author, and its own authors document it as not a security boundary. §148's "validated policy" is therefore not currently satisfiable, and until it is the policy channel is untrusted input whose only defence is client-side schema matching. | **OG-2** | T-14, and section 5. |
| 2 | **Where do numeric limit overrides live, and who owns and enforces their schema?** The only vehicle is an unschematised metadata blob; client-side interpretation of a blob is the exact vector §147 forbids. | **OG-3** | T-14. |
| 3 | **Is there any verifiable update path?** No signing keypair, worker or DNS exists for the intended feed, and the feed URL is only changeable through the update path itself. Until this closes, no security fix can reach an installed copy — which makes it the most consequential open item in this document. | **OG-1** | T-08, and every mitigation that assumes a fix can ship. |
| 4 | **Is the Background Transfer Service a per-user agent or a system LaunchDaemon?** A system daemon enlarges the escalation surface and has no user Keychain to reach. It does not imply a PKG installer: `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled inside the application on the macOS 15 floor, with user approval and no installer package. A PKG — and the Developer ID Installer certificate that no surveyed repository was found to hold — is required only for a managed or MDM rollout, or for provisioning before first launch, so this gate is a choice of deployment model that stays open on provisioning work nobody has done. | **OG-4** | T-04, T-11. |
| 5 | **How does unattended operation obtain credentials without weakening the user's protections (§111 against §107)?** The wrong answer — a service-reachable copy of every user secret — would create T-04 rather than mitigate it. | **OG-4** | T-04. |
| 6 | **What establishes verified peer identity on each IPC transport?** An audit token is available under XPC; a Unix-domain socket for the CLI and future non-Apple hosts needs a designed equivalent. Code-signature-based authentication additionally depends on identifiers that are not settled. | **OG-6**, **OG-7** | T-09, T-10. |
| 7 | **Has Bunkr's terms-of-service and legal position been assessed?** §40 forbids CAPTCHA and Cloudflare circumvention and inactivity-policy evasion, and a provider whose access pattern is adversarial to the service changes the assumptions in T-01. | **OG-5** | T-01. |
| 8 | **What are the mass-change detection thresholds, and what does CloudMapped do when they fire?** Unspecified. A threshold that fires constantly is one users learn to dismiss, which converts the primary control for T-12 into a formality. | — | T-12. |
| 9 | **How is local symbolic-link and firmlink resolution handled between path validation and path use?** Resolution-then-check plus directory-file-descriptor operations is the intended shape and has not been designed. | — | T-03. |
| 10 | **Is optional certificate pinning or a user-configured private trust anchor in scope for self-hosted endpoints?** It would narrow T-05's residual, and it must only ever add constraint — never provide a route to less validation. | — | T-05. |
| 11 | **Is server-side branch protection standing on this repository yet?** It is a recorded decision (D-002); the local tooling guard is self-described best-effort string matching and is explicitly not the safeguard. Until protection is configured, T-07's principal control is a plan. | — | T-07. |
| 12 | **Which of §94's five encryption surfaces are in scope?** Without padding, traffic analysis is accepted; without filename and structure encryption, the provider learns the shape of the user's data. The answer determines what the product is permitted to claim. | — | Section 7's accepted risks. |
