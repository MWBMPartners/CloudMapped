# CloudMapped Engineering Security Model

This document governs how CloudMapped is built to be safe: the hard rules that no change may break, how credentials are held and resolved, how privilege is confined across processes, how encryption is expressed as a transform rather than as a family of encrypted providers, how logging and diagnostics are redacted, what privacy CloudMapped owes the user by default, and what a security profile may and may not do. It is the **engineering** half of CloudMapped's security documentation; the **disclosure policy** — how to report a vulnerability, what is in scope, supported versions, emergency updates and the provider kill switch — lives in [`SECURITY.md`](../SECURITY.md) at the repository root, and the enumerated adversaries live in [`docs/THREAT_MODEL.md`](THREAT_MODEL.md). No CloudMapped product code exists yet. Everything below is normative specification written in the future voice, and nothing in it describes a control that has been built, tested or shipped.

---

## 1. Scope, audience and how to read this

| | |
| --- | --- |
| **Audience** | Anyone writing, reviewing or auditing CloudMapped code, including AI agents working in this repository. |
| **Status** | Specification. CloudMapped is in Foundation stage (§233). Where a control depends on something that does not exist, this document says so rather than describing an intention as a fact. |
| **Authority** | `PROJECT.md` is authoritative over the brief where they differ. `docs/ARCHITECTURE.md` is authoritative over this document for layer boundaries, process boundaries and the type vocabulary; this document does not redefine any of them. |
| **Companion documents** | Root [`SECURITY.md`](../SECURITY.md) — disclosure policy. [`docs/THREAT_MODEL.md`](THREAT_MODEL.md) — adversaries and mitigations (§159). [`docs/ENDPOINTS.md`](ENDPOINTS.md) — grants, scopes and the rule that credential material never moves. [`docs/TRANSFER_MODEL.md`](TRANSFER_MODEL.md) — journal, verification and repair. |

CloudMapped moves **user file content** and holds **provider credentials** on the user's behalf. Both of the standing non-negotiables that override convenience apply directly here: never sacrifice user data to preserve the illusion of seamless synchronisation (§254), and never let reusable first-party integration become an excuse for unsafe credential handling (§255). Every rule below exists to make one of those two sentences mechanically true.

---

## 2. The hard rules (§160)

These are absolute. There is no "temporarily", no "only in debug", no "only for this one provider", and no build configuration in which any of them is relaxed. A change that breaks one of them is rejected on that basis alone, without a cost-benefit discussion.

| # | Rule | What it forbids in practice | What must exist instead |
| --- | --- | --- | --- |
| **H-1** | **Never disable TLS validation.** | No flag, preference, environment variable, debug build, test hook or provider-specific escape hatch that turns off certificate-chain or hostname validation on a transport carrying user content or credentials. A path added for one awkward provider becomes the path every transfer takes. | Platform-native TLS with default validation. A provider that cannot be reached under valid TLS is a provider CloudMapped does not support until it can be; that is a `ProviderManifest` support-state question (§33), not a transport question. Explicit user-configured pinning or a private trust anchor for a self-hosted endpoint may be considered later, but it *adds* constraint — it never removes validation. |
| **H-2** | **Never silently accept an SSH host-key change.** | No trust-on-every-use, no automatic re-pinning, no "accept and remember" that the user did not affirmatively perform, and no host-key acceptance that a background or unattended job can perform on the user's behalf. | Trust on first use is recorded against the `Endpoint`. A subsequent mismatch halts the operation, is surfaced with both fingerprints, and requires an explicit human decision. CloudMapped cannot distinguish a rebuilt server from a machine-in-the-middle and must not pretend it can. Unattended jobs on an endpoint with a changed key fail with a legible reason (§83) rather than proceeding. |
| **H-3** | **Never log credentials.** | No secret in any log line, at any level, in any build, including error paths, retry paths and crash handlers. No `Authorization` header, no signed URL query string, no token, no password, no private key, no passphrase, no recovery code, and no value from which any of these can be reconstructed. | Redaction at the **point of emission**, not at the point of export (section 6). Logs carry the `CredentialReference` identifier, which is safe precisely because it is meaningless outside the credential store. |
| **H-4** | **Never store plaintext secrets.** | No secret in a preferences file, a configuration blob, an exported job definition, an App Group container, a database column, a temporary file, a crash report, a diagnostics package or an environment variable. Configuration export is non-secret by construction (§158). | Secrets live in the operating-system credential store. Everywhere else they are represented by a `CredentialReference` — an opaque handle passed in place of the secret, which is never copied (§24, §117). |
| **H-5** | **Never embed production server secrets.** | No API key, signing key, shared secret or symmetric HMAC key in a shipped binary that is treated as a security boundary. A key inside a distributed binary is extractable, therefore it authenticates the *channel* and not the *author*. | Where authenticity of a server-supplied artefact matters — an update descriptor, a policy payload — it must be established by a signature the client can verify with a **public** key and that the client cannot forge. Any design that leans on an embedded symmetric key for authenticity is wrong by construction, and is a live problem for CloudMapped's intended policy backend (see section 3.6 of the threat model and **OG-2**). |
| **H-6** | **Never trust remote filenames.** | No remote-supplied name, path, identifier or metadata field may reach the local filesystem, a shell, a URL, a database query, a log format string or a user interface without validation. A hostile or merely broken provider can return `../`, absolute paths, reserved device names, control characters, right-to-left overrides, mismatched Unicode normalisation, names that collide on a case-insensitive filesystem, or names longer than the platform permits. | A single, centrally owned mapping and validation step in Core between `RemoteItem` identity and any local path, applied without exception. Provider responses are untrusted input in the same sense that network input is (threat model T-01, T-02, T-03). |
| **H-7** | **Never execute arbitrary shell strings casually.** | No composed command string, no shell interpolation of any remote-, policy- or user-supplied value, and no reliance on the first executable found on `$PATH` (§104). | Where a subprocess is permitted at all — the Background Transfer Service in Direct-distribution builds, and nowhere else; the CLI asks the Service rather than spawning anything itself (D-007, corrected 2026-09-05) — it is invoked with an argument vector, an absolute path to a bundled binary of known version and verified hash, and a minimal, explicitly constructed environment. |

### 2.1 Two rules that follow from the seven

- **Data safety beats appearance (§254).** When the choice is between a seamless result and preserving user data, preserve the data. Nothing downstream of a transfer — no "delete local after transfer", no synchronisation-state advance, no receipt — may act on an unverified result.
- **Credential safety has no convenience exemption (§255).** Reusable first-party integration is never a reason for plaintext credential files, credentials in command-line arguments, environment-secret sprawl, credential duplication, or unrestricted cross-application access.

### 2.2 Where these rules are enforced

A rule that lives only in prose is a rule that erodes. Each hard rule needs a mechanical check, and standing those checks up is Foundation work that has not yet been done:

| Rule | Intended enforcement |
| --- | --- |
| H-1, H-2 | A CI grep for transport-configuration escapes, plus provider conformance cases (§151) that assert a failed handshake and a changed host key both produce a terminal, legible failure rather than a completed transfer. |
| H-3, H-4 | A field-classification requirement in Core's logging types so that an unclassified value cannot be logged at all (section 6.1), plus a test suite that drives every error path and asserts no known secret appears in output. |
| H-5 | A build-time scan of the shipped binary for known secret shapes, and a review rule that any server-authenticity design is an ADR-level decision (D-008). |
| H-6 | Fuzzing of paths, filenames, Unicode and provider JSON (§171), and a conformance case per provider for each malformed-name class. |
| H-7 | A CI grep for shell-composing APIs in Core and Runtime, and the binary-trust assertions in section 4.5. |

---

## 3. Credential handling

### 3.1 The vocabulary is fixed elsewhere

`CredentialReference`, `EndpointGrant`, `AccountConnection`, `ClientApplication` and `ClientScope` are defined in `docs/ARCHITECTURE.md` section 8 and elaborated in `docs/ENDPOINTS.md` sections 6 and 7. This document does not redefine them. It states the security properties they must have.

> **The single rule:** raw credentials are never copied between applications, processes or files. What moves is endpoint identity, scoped access and a secure credential reference (§24). A grantee can *cause* a credential to be used; it can never *see* it.

### 3.2 Where secrets live

| Class | Held where | Never held where |
| --- | --- | --- |
| Provider passwords, API keys, secret access keys, OAuth refresh and access tokens, SFTP passphrases and private keys, encryption key material. | The operating-system credential store. On macOS that is the Keychain. | Preferences, configuration files, exported jobs, the transfer journal, receipts, logs, diagnostics packages, App Group containers, environment variables, command-line arguments, subprocess configuration files, crash reports. |
| Non-secret connection settings — host, port, region, bucket, account display name, endpoint URL, username where the provider treats it as non-secret. | Ordinary application storage, and included in non-secret configuration export (§158). | — |
| `CredentialReference` handles. | Anywhere: records, jobs, receipts, logs, diagnostics. They are safe because they are meaningless outside the credential store that can resolve them. | — |

Resolution happens **inside the runtime, at the moment of use, in the process performing the transfer**. There is no operation on any surface — IPC, SDK, CLI or otherwise — that returns credential material to a caller. Adding one would defeat the entire scope model (§22, §114).

Three credential-storage patterns are documented in the estate and CloudMapped must choose deliberately rather than by accident: a split model of Keychain secrets plus redacted non-secret metadata with device-only accessibility; a Keychain access group shared across a product family; and iCloud Keychain synchronisation used as a cross-device transport. The third is a materially different exposure decision from the first two and must not be adopted implicitly. The choice is not made here (section 9).

### 3.3 User credentials and service credentials are distinct (§111)

§111 draws a line CloudMapped must hold:

| | User credential | Service credential |
| --- | --- | --- |
| **Whose it is** | The logged-in user's. Held under that user's protections and reachable only in that user's security context. | The CloudMapped Background Transfer Service's own, used to authenticate the service to something — never a user's provider secret wearing a different hat. |
| **What it may authorise** | Operations the user has authorised, in the user's session, against the user's endpoints. | The service's own identity in IPC and in any future first-party infrastructure interaction. |
| **What it may never do** | — | Stand in for a user credential so that a background process can reach a user's provider account without the user's protections having been satisfied. |

> **Background execution never justifies bypassing the user's Keychain or equivalent protections (§111).** Convenience of unattended operation is not a security argument. If a credential requires the user's session to be unlocked, then an unattended job that needs it waits, or fails legibly (§83) — it does not get a weaker copy stored somewhere reachable.

This creates a genuine, unresolved tension with §107, which requires transfer and synchronisation to be capable of running with no user interactively logged in. The tension is real and this document does not resolve it by fiat. The options, none of which is chosen here, are: restrict unattended operation to endpoints whose credentials the user has explicitly and per-endpoint consented to hold in a service-scoped store; queue unattended work and release it at next unlock, telling the user plainly that this is what will happen; or hold a distinct service-scoped credential per endpoint that the user grants separately and can inspect and revoke like any other grant. The answer interacts with **OG-4** (whether the service is a per-user agent or a system LaunchDaemon), because a system-scope daemon has no user Keychain to reach at all. It is recorded in section 9.

### 3.4 The CLI and secrets (§117)

§117 is explicit about the anti-pattern:

```text
cloudmapped transfer --password mysecret     ✗  never the preferred mechanism
```

Command-line arguments leak. They appear in the process table to every other user on the machine, in shell history, in job schedulers, in CI logs, in crash dumps, in `ps` output captured by monitoring agents, and in the argument vector inherited by child processes.

| Preferred mechanism (§117) | What CloudMapped must provide |
| --- | --- |
| **Credential references** | The CLI names a `CredentialReference` or an endpoint; the runtime resolves it. This is the default and the documented path in every example. |
| **Secure prompts** | An interactive prompt that reads from the terminal without echo, and that is never satisfied by a scripted argument. |
| **Pipes** | Reading a secret from standard input or a file descriptor supplied by the caller, so the value never appears in an argument vector. |
| **Authenticated service IPC** | The CLI submits an intent to the service and the service resolves credentials in its own context (section 4.4). |
| **OS credential stores** | A one-time `cloudmapped credential add` style operation that writes to the platform store and returns a reference, with the secret read by prompt or pipe. |

Supporting requirements: the CLI never echoes a secret; never writes one to a job file, a history file or a state directory; never accepts one in an environment variable as a documented mechanism (§255's "environment-secret sprawl"); and machine-readable output modes (§116) carry references, never values. If an argument-shaped path is ever tolerated for a constrained automation case, it is documented as discouraged, warned about at runtime, and it is not the mechanism the documentation teaches — but this document does not authorise one, and the default position is that it does not exist.

### 3.5 Cross-application credential sharing (§24, §255)

The full model is in `docs/ENDPOINTS.md`. The security-relevant invariants restated:

- Sharing an endpoint means an `EndpointGrant` plus a `CredentialReference` — never writing a secret into a second application's store, container, configuration or IPC message.
- No combination of `ClientScope` values ever yields credential material. There is deliberately no credential-reading scope; adding one would be a specification change requiring an ADR and a security review.
- Import of another application's connection (§25) is explicit, per-connection, disclosed, non-destructive and reversible. It never silently migrates credentials, and it never adopts a weaker storage form to preserve compatibility with the source application.
- A grant is revocable and revocation takes effect immediately, with in-flight work stopped at the next safe point rather than mid-write (§254).

### 3.6 OAuth

D-004 places an OAuth account layer above a protocol-first endpoint model. The security obligations that follow: authorisation uses the platform's system browser or an authorisation session API rather than an embedded web view; the authorisation code flow with PKCE is used rather than any flow that puts a long-lived secret in the client; refresh tokens are `CredentialReference` material like any other secret; and token refresh happens inside the runtime, never in a consuming application.

The estate's one shipping precedent is not a precedent to follow: the survey records that the sibling application's "OAuth" opens a provider URL in a browser and has the user hand-paste an access token into a text field, with no redirect handler and no code-for-token exchange. A real broker is an improvement, not a lateral move, and CloudMapped must not inherit that shape.

---

## 4. Privilege, process boundaries and local IPC

### 4.1 Least privilege (§112)

> **The engine does not run as root or SYSTEM. Not part of it, not "just the service", not during installation-adjacent work, not to make a path problem go away.**

| Rule | Consequence |
| --- | --- |
| No CloudMapped component runs with administrative privilege as its normal operating state. | The File Provider extension, the User Session Agent, the Background Transfer Service, the CLI and any embedded runtime all run as the user. |
| If a privileged operation proves genuinely necessary, it is **isolated into the smallest possible component** rather than raising the privilege of anything that already exists. | A privileged helper, if one is ever justified, does exactly one narrowly specified thing, validates its input as hostile, holds no credentials, performs no transfers, has no general command interface, and is separately reviewed. Its existence requires an ADR. |
| Privilege is never acquired to work around a filesystem-permission problem. | A path CloudMapped cannot reach as the user is a path CloudMapped does not write. The correct answers are a security-scoped bookmark, a user-selected location, or a legible failure. |
| Installation privilege is not runtime privilege. | Whatever installs the service may require an authorisation prompt once; the service that results does not inherit that privilege. |

Whether the Background Transfer Service is a per-user launchd agent or a system-scope LaunchDaemon is **open gate OG-4**, and it is not settled here. The distinction matters to this section because a system-scope daemon runs outside any user session and therefore has no user Keychain to reach (section 3.3). It does **not** turn on installer packaging: on the macOS 15 deployment floor (D-006), `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled inside the application, with user approval and no installer package at all. A PKG — and with it a Developer ID Installer certificate, which no surveyed repository was found to hold — is needed only for deployment models that genuinely require one: a managed or MDM rollout, or provisioning the service before the application is ever launched. **OG-4 is therefore a choice of deployment model, not a question of whether a daemon may exist**, and it stays open because the installer path carries real provisioning work that nobody has done. Nor does agent-versus-daemon placement by itself determine App Sandbox status. The privilege rule above holds under either answer; the credential-reachability consequences differ sharply.

### 4.2 Multi-user isolation (§113)

A machine may have several user accounts, and a single user session may host several consuming applications. Neither may see the other's work.

Every `TransferJob` records its provenance (§113):

| Field | Why it is a security field and not bookkeeping |
| --- | --- |
| **Owning user** | Determines whose credentials may be resolved for the job and whose files it may touch. A job is never executed under a different user's context than the one that owns it. |
| **Submitting application** | The authenticated `ClientApplication` identity (§21), not a self-declared string. Determines which grants apply. |
| **Credential scope** | Which `CredentialReference` the job is entitled to resolve, and in whose context. |
| **Source permission** | The evidence that the submitter was entitled to read the source — a security-scoped bookmark, a grant, or a user-selected path — recorded at submission, not inferred at execution. |
| **Destination grant** | The `EndpointGrant` under which the destination is being written, including any path restriction. |

Rules that follow: a user's jobs, receipts, journal entries, logs and credentials are not readable by another user of the same machine; a shared service serving multiple sessions partitions state by owning user and never merges it; `transfer.read` and `transfer.cancel` are scoped to the caller's own jobs, so reading or cancelling another application's jobs is a user capability exercised through CloudMapped Desktop or the CLI, never an application capability; and any state directory the service uses is owned and permissioned so that another local user cannot read or modify it. Inventing a globally writable state directory is forbidden (§12).

### 4.3 Authenticated local IPC (§114)

> **All CloudMapped inter-process communication is local and authenticated. An unauthenticated localhost management server is forbidden.**

| Requirement | Detail |
| --- | --- |
| **Local transport only** | XPC on macOS; Unix-domain sockets or Windows named pipes where XPC does not exist (§114). No TCP listener on loopback for management, on any port, in any build. A loopback listener is reachable by every process and every user on the machine and is trivially discovered. |
| **Authentication is by platform-verified identity** | Peer identity is established from what the operating system can attest — code signature, team identifier, audit token, peer credentials — not from a value the caller sends. **The ability to open a socket is not identity (§21).** |
| **Authorisation is separate from authentication** | Knowing *which* application is calling does not say what it may do. A `ClientApplication` holds named `ClientScope` values and an `EndpointGrant` per endpoint (§22). A recognised caller with no grant gets nothing. |
| **The surface is minimal and typed** | Every message is a defined, versioned, validated type. There is no generic "execute", no passthrough, no arbitrary path parameter that is not validated, and no operation that returns credential material. |
| **Input from the peer is untrusted** | A signed, recognised peer can still be compromised or driven by a hostile document. Every field is validated as if it came from the network. |
| **Version negotiation is explicit** | `IntegrationProtocolVersion` is negotiated from an overlapping supported range (§14). An unsupported version is refused, not best-effort interpreted. |
| **Failure is closed** | If peer identity cannot be established, the connection is refused. There is no "unknown peer, allow read-only" tier. |
| **The service is not a credential oracle** | Restated because it is the property most likely to be eroded by a plausible-sounding feature request (§22, §24). |

Whether the shared-service surface is XPC alone or additionally a Unix-domain socket for the CLI and future non-Apple hosts (§118) is an open architectural question recorded in `docs/ARCHITECTURE.md`. The authentication requirement holds identically under either transport; only the mechanism for establishing peer identity differs.

### 4.4 The subprocess boundary (D-007)

`docs/ARCHITECTURE.md` section 6.3 settles where subprocesses may run and this document does not reopen it. The security-relevant summary: the File Provider extension and the User Session Agent never spawn a subprocess; `RcloneExecutor` is permitted only in the Background Transfer Service in Direct-distribution builds; native Swift executors are the default everywhere and the platform must be fully functional with rclone compiled out.

### 4.5 Binary trust for any external executable (§102, §104)

Where CloudMapped executes a binary it did not compile into itself, all of the following apply:

| Requirement | Detail |
| --- | --- |
| **Known location** | An absolute path inside CloudMapped's own bundle or a location CloudMapped controls. Never a relative path, never a working-directory-dependent path, never the result of a `which`-style search. |
| **Known version** | A pinned version, not a floor. A minimum version resolved at runtime against a mutable upstream tag is not a pin. |
| **Verified hash or signature** | Checked before execution, fail-closed. Refusing to run is the correct outcome of a mismatch; warning and continuing is not. |
| **Explicit argument vector** | Never a composed shell string (H-7). Values interpolated into arguments are validated first. |
| **Minimal environment** | The child's environment is constructed explicitly, not inherited. No credential is ever passed to a child through the environment (§255). |
| **No public remote-control interface** | If rclone is bundled, its remote-control API is off; its IPC is restricted; its configuration and credentials are ephemeral and never persist to disk in cleartext (§102). |
| **Security monitoring** | The bundled component is tracked in the third-party registry (§105) with its version, licence, source and replacement strategy, and is subject to the dependency-update policy (§218). |

This is a **deliberate divergence** from the house pattern. A sibling repository adopts `$PATH`-discovered binaries as a stated product goal, guards them with a check that is unconditionally true on Windows, and hash-pins nothing — its primary download path passes no expected hash at all, and its release-time checksum verification is explicitly warn-and-continue. CloudMapped moves user data, so the strict posture stands, and that repository's dependency manager cannot be reused unmodified. The estate's strongest verified-artefact pattern is elsewhere: a manifest of record carrying pinned upstream commit and per-file SHA-256, an assembly step that refuses to proceed on mismatch, a multi-layer release verifier, and an installer with a health gate and automatic rollback. That is the shape to reimplement.

---

## 5. Encryption

### 5.1 Encryption is a transform, not a provider (§93)

```text
Source  →  Encryption Transform  →  Provider  →  Destination
```

> **There are no encrypted provider implementations. There is one S3 provider, one SFTP provider, one WebDAV provider, and an encryption transform that may sit in front of any of them.**

This is the single most important structural decision in this section, and it is easy to lose. A `ProviderEncrypted` variant of each provider would double the provider surface, double the conformance matrix, guarantee that the two variants drift, and put cryptographic code inside transport code where it is hardest to review. Concretely:

- Encryption lives in `Sources/CloudMappedRuntime/Transforms/`, in the transform pipeline (§98) alongside compression, chunking, hashing, filename mapping and any future deduplication. It does not live in `Sources/Providers/`.
- A provider implementation contains **no** cryptographic code beyond what its transport protocol itself requires — TLS, request signing, host-key handling.
- Whether a destination is encrypted is a property of the `Endpoint` and its transform configuration, expressed to consumers as the `RuntimeCapability` `feature.encryptedDestination` (§15). It is never a different provider identifier.
- The transform composes with the rest of the pipeline in a defined order, and the order is part of the specification rather than an implementation detail, because it determines what a hash covers and what a resume can restart from (section 5.5).
- Only justified transforms are implemented (§98). Encryption is justified only when there is a destination it is actually wanted for and a key-management answer to go with it.

### 5.2 What may be encrypted (§94)

§94 lists five candidate surfaces. They are separate decisions with different costs, and CloudMapped must be explicit about which are in scope rather than saying "encrypted" and leaving the user to guess:

| Surface | What encrypting it protects against | What it costs |
| --- | --- | --- |
| **Content** | The provider, and anyone who obtains the stored object, reading the file's bytes. | The provider can no longer compute a useful checksum over plaintext, and server-side copy and provider-side transforms become unavailable or meaningless (section 5.5). |
| **Filenames** | The provider learning what the user's files are called — frequently as revealing as the content. | Names must be mapped deterministically and reversibly, listing becomes a mapping exercise, name-length limits interact badly with expansion, and a lost mapping key loses the ability to make sense of a remote tree. Interacts directly with the filename-mapping transform (§98) and with H-6. |
| **Directory structure** | The provider learning the shape of the user's data. | Path-based operations, prefix listing, delta and partial synchronisation all become harder or impossible depending on how far the flattening goes. |
| **Metadata** | The provider learning sizes, timestamps and other attributes. | Provider-side sorting, filtering and change detection degrade; CloudMapped must carry its own metadata index and keep it consistent. |
| **Padding** | Traffic and size analysis inferring content from exact object sizes. | Storage and transfer overhead, and a padding scheme is itself a design with failure modes. |

Whether any of these beyond content is in scope for version 1 is **not decided in this document**. What is decided is that the user must be told precisely which of the five a given configuration protects. "Encrypted" as an unqualified label on an interface that encrypts content but leaves filenames and structure in the clear is misleading, and §83's explainability requirement applies.

### 5.3 Key management (§95)

§95 names seven concerns. They form a hierarchy, and the hierarchy must be designed before any encryption code is written, because retrofitting key hierarchy onto shipped ciphertext is a migration nobody wants to run.

| Concern | Requirement |
| --- | --- |
| **Master key** | The root of the hierarchy for a user or vault. Held in the operating-system credential store, never in application storage, never exported except through an explicit, disclosed recovery flow. |
| **Wrapped keys** | Subordinate keys are stored wrapped by a key above them, so that rotating an upper key does not require re-encrypting the data below it. Wrapped key material may be stored alongside data; unwrapped key material never is. |
| **Vault / account key** | Scoped to one encrypted destination or vault. Compromise of one destination's key must not compromise another's. |
| **File key** | Per-file, so that each object's ciphertext is independently keyed and a per-file key disclosure does not cascade. |
| **Recovery key** | Because losing the key loses the data, and CloudMapped will not hold a copy the user did not ask it to hold. A recovery mechanism must be explicit, generated with the user present, displayed once, and honestly described — including the consequence of losing it. There is no back door, and support cannot recover data for a user who has lost their key. |
| **Rotation** | Rotating a key must be possible without re-uploading every object, which is precisely what the wrapping hierarchy buys. Rotation must be resumable and interruption-safe, and a half-completed rotation must leave every object readable by some held key. |
| **Future organisation recovery** | §95 anticipates an organisational recovery capability. The organisation and managed-deployment control plane is roadmap (§180, §181) and is explicitly **not** being architected as present-day capability. The requirement here is only that the key hierarchy must not make organisational recovery structurally impossible later — which is an argument for wrapping rather than for building anything now. |

Two further rules: key material is never written to the transfer journal, a receipt, an exported job, a log, or a diagnostics package; and a key is never transmitted over IPC, including to a first-party consumer, because the consumer never performs the transform — the runtime does.

### 5.4 No custom cryptography (§96)

> **CloudMapped writes no cryptographic primitives. Not a cipher, not a mode, not a key-derivation function, not a MAC, not a random number generator, not a padding scheme.**

| Requirement (§96) | What it means here |
| --- | --- |
| **Current reviewed algorithms** | Algorithm choices are made from current public review, recorded in an ADR (D-008), and revisited rather than frozen. Legacy algorithms are not retained for compatibility with a design CloudMapped has not shipped. |
| **Authenticated encryption** | AEAD, always. Encrypt-then-MAC assembled by hand is a custom construction and is out. Ciphertext that cannot be authenticated is ciphertext an attacker can modify, and a synchronisation engine that faithfully replicates attacker-modified ciphertext to every device is a data-integrity failure, not just a confidentiality one. |
| **Platform-native crypto where suitable** | On Apple platforms, the platform cryptography framework and the platform random source. This also keeps CloudMapped inside the platform's own review and update cycle. |
| **Mature libraries** | Where a platform primitive is unavailable, a mature, maintained, widely reviewed library, tracked in the third-party registry (§105) with a replacement strategy. |
| **Nothing bespoke** | Component-reuse order (§99) applies and the answer is never "custom implementation" for a cryptographic primitive. Composing existing primitives into a file format is a design decision that requires an ADR and independent review (§249). |

### 5.5 Encryption must not destroy resumability or repair (§97)

§97 requires that resumability, delta transfer and partial repair remain practical where possible. This is not a nicety — `docs/TRANSFER_MODEL.md` builds the durable journal, multipart resume and the repair sequence on the ability to identify, re-fetch and re-verify a *segment* rather than a whole file. A naive design in which the whole file is a single ciphertext stream with one authentication tag at the end destroys all three at once: nothing can be verified until everything has arrived, and nothing can be repaired without re-transferring everything.

| Property | What the design must preserve | What breaks it |
| --- | --- | --- |
| **Resumability (§69)** | An interrupted upload resumes from a segment boundary the destination and the journal agree on. | Whole-file ciphertext with no independently addressable segments; a stream cipher whose state cannot be reconstructed at an offset. |
| **Partial repair (§71)** | A failed verification identifies the affected segment and repairs it alone before falling back to a full retry. | An authentication tag that covers the whole object, so a single corrupt byte invalidates everything and localises nothing. |
| **Delta transfer** | Changing part of a file changes a bounded part of the ciphertext. | Any construction in which a change at the start alters every subsequent byte. |
| **Verification (§70)** | CloudMapped can prove arrival to the requested strength using evidence it can obtain. | Assuming provider-side checksums remain meaningful. They do not: the provider holds ciphertext, so a provider checksum proves the *ciphertext* arrived intact, which is useful but is not a plaintext integrity proof. CloudMapped must record both, and must never present a ciphertext checksum as evidence about plaintext. |
| **Chunking interaction (§98)** | Chunk boundaries, encryption segment boundaries and multipart part boundaries are one coherent scheme, decided once. | Three independent chunking schemes chosen by three components, which is how offsets stop lining up under resume. |

The concrete requirement: **encryption is applied per segment, with each segment independently authenticated and independently addressable**, with the segmentation scheme, the ordering of transforms and the per-object key derivation recorded as a versioned format so that a future CloudMapped can read what this one wrote. Where a provider's constraints make some of that impractical, the *degradation is declared* — the capability model reports what verification strength is achievable (§70) and the user is told, rather than CloudMapped quietly reporting a weaker guarantee as a stronger one.

The specific format is not designed in this document. It requires an ADR, and it must not be written before the key hierarchy in section 5.3 is settled.

---

## 6. Logging, diagnostics and privacy

### 6.1 Structured logging with redaction (§161)

Logging is structured and categorised. §161's categories are adopted as the initial set:

| Category | Carries | Never carries |
| --- | --- | --- |
| `app` | Lifecycle, configuration changes, version and channel. | — |
| `fileprovider` | Domain lifecycle, materialisation, enumeration, eviction, working-set changes. | Full local paths at default level; document contents; anything from a remote name that has not passed H-6 validation. |
| `provider` | Requests as method, endpoint identifier, status class, retry decision, rate-limit state. | Authorisation headers, signed URLs, query strings containing signatures, request or response bodies, tokens. |
| `transfer` | Job and operation identifiers, state transitions, byte counts, executor, route. | Credentials; the plaintext of anything transferred. |
| `sync` | Reconciliation decisions, conflicts, deletions withheld, safety stops. | File contents. |
| `routing` | The `RoutePlan`, why a route was chosen, why alternatives were rejected (§83). | Credentials embedded in a route's endpoint description. |
| `database` | Journal state transitions, migrations, integrity checks, recovery. | Row contents that carry user data. |
| `auth` | Authentication attempts and outcomes, token lifecycle **events**, host-key decisions, grant use. | Any token, secret, key fingerprint that is itself secret, or password. This category is the highest-risk one and is written defensively. |
| `service` | Service lifecycle, peer connections and their verified identities, scope decisions. | Anything a peer sent that has not been validated. |
| `integration` | Protocol negotiation, `ClientApplication` identity, scope grants and denials. | Credential material, by construction (section 4.3). |
| `policy` | Policy fetch outcomes, which layer denied a capability and why (§83), last-known-good use. | Raw unvalidated policy payloads at default level. |
| `update` | Update transaction stages (§123), verification outcomes, health checks, rollbacks. | Signing key material. |

**Redaction happens at the point of emission, not at the point of export.** This is the load-bearing sentence of the whole section. A logging system that writes secrets and strips them when a diagnostics package is built has already written them to disk, where a crash reporter, a backup, a support request or an attacker can read them.

The mechanism must be **deny-by-default and type-driven**, not a regular expression applied to formatted strings:

- Values enter a log record as typed fields with a declared classification: non-secret, user-identifying, or secret.
- Secret-classified values are unrepresentable in a log record. The type system rejects them; there is no formatter that will accept one.
- User-identifying values — local paths, remote names, account identifiers, endpoint hosts — are reduced by default to a stable identifier or a hash, and appear in full only under time-limited verbose diagnostics (section 6.3).
- Anything unclassified cannot be logged. A new field is classified when it is added, by the person adding it, and that classification is what review examines.
- A regular-expression scrubber may exist as a **second** line of defence over exported bundles. It is never the first, and its existence is not a reason to relax the classification requirement.

Log retention is bounded by size and age, logs are stored under the owning user's protections (section 4.2), and log level is a user-visible setting rather than a hidden build flag.

### 6.2 Diagnostics packages (§162)

One-click diagnostics may include the items §162 lists: application and runtime version, build, commit SHA, channel, operating system, architecture, providers, helpers, service status and recent redacted errors.

Binding rules: the package is assembled locally; the user can see exactly what it contains before it leaves the machine; nothing is transmitted automatically; the package contains no credentials, no key material and no file content; and generating one is never a precondition for using the product. If a package would contain user-identifying material such as remote names, that is disclosed rather than discovered.

### 6.3 Time-limited verbose diagnostics (§163)

§163 permits provider-specific or job-specific verbose logging for support purposes, and requires that it **expire automatically** and that credentials remain redacted regardless.

| Requirement | Detail |
| --- | --- |
| **Scoped** | Enabled for a named provider, endpoint or job — never globally, and never "verbose for everything until further notice". |
| **Time-limited by construction** | The enablement record carries an expiry timestamp. Expiry is enforced by the runtime on every emission, so a process that never restarts still stops logging on time. |
| **Durable across restart** | The expiry survives quit, crash, service restart and reboot. An expiry that a crash clears is not an expiry — it is a mode the product can get stuck in. |
| **Visible** | The user can see that verbose diagnostics are on, for what, and when they end, from the interface and from the CLI. |
| **Credentials still redacted (§163)** | Verbose is a level, not an exemption. H-3 and the classification rules in section 6.1 apply unchanged at every level. There is no level at which a secret becomes loggable. |
| **Separately retained and purged** | Verbose material is written where it can be identified and deleted as a unit, and it is purged at expiry rather than merged into the ordinary log ring. |
| **Off is the default** | Including after an update, a migration or a crash-recovery path. |

### 6.4 Privacy (§164)

> **No behavioural analytics by default.** Not anonymous analytics, not "usage statistics to improve the product", not a first-run screen with a pre-ticked box. No analytics network call is made before the user has affirmatively opted in, and the product is fully functional for a user who never opts in.

| Requirement (§164) | What CloudMapped must do |
| --- | --- |
| **No behavioural analytics by default** | The default build performs no telemetry. If analytics are ever added, they are opt-in, disclosed in specific terms rather than as a category, and revocable — and revocation stops collection rather than merely hiding a setting. |
| **Crash reporting transparent and configurable** | The user can see whether crash reporting is on, turn it off, and see what a report contains. Crash reports are subject to the same redaction as logs, and a crash report that could contain a secret is a defect. |
| **Collect only necessary data** | Every field collected is justified by a specific need. "It might be useful later" is not a justification. |

Two honest notes about network observability, neither of which is a licence to collect anything:

- **A remote-policy fetch is an observable network event.** It reveals that an installation exists, its approximate version and its address, to whoever operates the endpoint. That is inherent to having a policy channel at all. It must be documented in the privacy statement, must carry the minimum identifying information the mechanism requires, and must not become a covert telemetry channel by accumulating context parameters. The intended backend's rate limiting is recorded as keying on client IP rather than on application, which is itself a design constraint worth knowing about.
- **Update checks are the same kind of event** and get the same treatment.

Configuration export is non-secret by design (§158): jobs, profiles, provider settings and preferences export without credentials, and credential migration is a separate, explicitly designed, secure flow — never a side effect of exporting a configuration file.

---

## 7. Security profiles (§175)

§175 names five profiles — `Standard`, `Verified`, `Encrypted`, `Business Secure`, `Custom` — and does not define them. This document does not invent the definitions, because they determine user-visible guarantees and that is an owner decision. What it does fix is the rules any definition must obey, so that whatever is chosen cannot become a security-theatre label.

| Rule | Reason |
| --- | --- |
| **A profile is a preset over controls that already exist independently.** | Verification strength (§70), whether the encryption transform is applied (§93), route preferences and whether a relay is permitted (§86), retention and deletion protections (§80), logging verbosity, and residency constraints (§174). A profile introduces no mechanism of its own. |
| **A profile may only narrow, never widen.** | No profile relaxes a hard rule in section 2, weakens TLS or host-key handling, permits a weaker credential store, or enables an executor a build does not otherwise permit. There is no profile in which H-1 to H-7 do not apply. |
| **A profile is inspectable.** | The user can see exactly which settings a profile sets, and CloudMapped can answer "why did this happen?" by naming the profile as the reason (§83). A profile that cannot be expanded into its constituent settings is a marketing label. |
| **A profile's name must match its guarantee.** | `Encrypted` must say which of §94's five surfaces it encrypts (section 5.2). `Verified` must say which verification strength it demands and what happens when a provider cannot support it. A name that overstates the guarantee is a defect. |
| **A profile never overrides `EffectiveCapability`.** | It is a user preference layer, not a fifth capability layer. If the intersection of `ProviderCapability`, `PlatformCapability`, `UserEntitlement` and `RemotePolicy` does not permit an operation, no profile makes it permitted. Where a profile *demands* something the effective set cannot deliver, the operation fails legibly rather than silently downgrading. |
| **`Custom` is bounded.** | Custom lets a user tighten or select among permitted values. It is not an escape hatch to a configuration the other profiles forbid on safety grounds. |
| **`Business Secure` implies infrastructure that does not exist.** | The organisation and managed-deployment control plane is roadmap (§180, §181) and is explicitly not being architected as present-day capability. A profile that implies centrally enforced policy must not ship before something can enforce it. |

---

## 8. How these controls are verified

Security properties that are not tested are aspirations. The following are the intended verification mechanisms; none of them exists yet, and standing them up is Foundation and Reliability Alpha work.

| Control area | Verification |
| --- | --- |
| Hard rules (section 2) | The mechanical checks in section 2.2, run in CI on every branch of the promotion chain, not only on the default branch. |
| Remote-name and metadata handling (H-6) | Fuzzing of paths, filenames, Unicode, provider JSON, URLs, metadata, encrypted metadata and numeric boundaries (§171), plus a `MockProvider` (§231) that can be told to return each hostile shape deliberately. |
| Failure behaviour | Fault injection (§170): DNS failure, 429, 500, 503, timeout, token expiry, quota, disk full, worker crash, database lock, checksum mismatch, source change mid-transfer, clock skew. A control that only works on the success path is not a control. |
| Provider behaviour | The conformance suite (§151), which gates a provider's support state. |
| Credential handling | An explicit credential-and-key review is item 4 of the definition of done (§255), performed by someone who did not build the change. |
| Supply chain and CI | Least-privilege workflow permissions, avoidance of `pull_request_target` secret exposure, and pinned third-party actions (§216); the pre-promotion security sweep covering code scanning, dependency review, secret scanning, static analysis, concurrency safety and supply-chain integrity (§217); release artefacts carrying SHA-256, SBOM, provenance, attestation and signing where possible (§219). |
| Independent review | Cross-LLM review is mandatory (§249) and reviewer findings are validated against real code rather than applied blind (§251). |

---

## Open questions

| # | Question | Gate | What it blocks |
| --- | --- | --- | --- |
| 1 | **How does unattended operation (§107) obtain credentials without bypassing the user's protections (§111)?** The three candidate answers — per-endpoint consent to a service-scoped store, deferral until session unlock, or distinct service-scoped credentials granted like any other grant — have materially different exposure. Interacts with whether the service is a per-user agent or a system daemon, since a system daemon has no user Keychain to reach at all. | **OG-4** | Any unattended transfer or schedule. Section 3.3. |
| 2 | **Which credential-storage pattern does CloudMapped adopt?** Device-only Keychain items, a shared Keychain access group across the product family, or iCloud Keychain synchronisation as a cross-device transport. All three exist in the estate and the third is a materially different exposure decision. The Keychain access group also depends on identifiers that are not settled. | **OG-6**, **OG-7** | Section 3.2, and any cross-application credential work. |
| 3 | **Can any server-supplied artefact be authenticated at all?** The intended policy backend's response signing is symmetric HMAC with a key that ships inside the binary and is extractable, documented by its own authors as not a security boundary. That authenticates the channel, not the author, so §148's "validated policy" is not currently satisfiable and H-5 forbids treating the embedded key as a boundary. | **OG-2** | The `RemotePolicy` layer, and the update descriptor's authenticity. Threat model T-08 and T-14. |
| 4 | **Where do numeric limit overrides live and who owns their schema?** The only available vehicle is an unschematised metadata blob, and client-side interpretation of a blob is the exact vector §147 forbids. | **OG-3** | Limit precedence, and the boundary between "policy narrows a value" and "policy instructs". |
| 5 | **Is there a verifiable update path at all?** No signing keypair, worker or DNS exists for the intended update feed, and the feed URL is only changeable through the update path itself. Until this closes there is no mechanism by which a security fix reaches an installed copy. | **OG-1** | Every statement in section 8 about shipping a fix. |
| 6 | **What is the Apple Developer Team ID?** Nothing can be signed or notarised without it, so no verifiable build exists to distribute. | **OG-7** | All signing, notarisation, App Group prefixes and Keychain access groups. |
| 7 | **Which of §94's five encryption surfaces are in scope for version 1** — content only, or filenames, directory structure, metadata and padding as well? Each has a distinct cost to listing, delta transfer and repair, and the answer determines what the word "encrypted" is permitted to mean on an interface. | — | Sections 5.2 and 7. |
| 8 | **What is the encrypted object format** — segmentation scheme, transform ordering, per-object key derivation, format versioning? Requires an ADR and must not be written before the key hierarchy is settled, because retrofitting a hierarchy onto shipped ciphertext is a migration nobody wants to run. | — | Section 5.5, and any encryption implementation. |
| 9 | **What is the recovery-key user experience, and what is CloudMapped's honest position when a user loses their key?** There is no back door and support cannot recover the data; the product must say so before the user is in that position, not after. | — | Section 5.3. |
| 10 | **What do the five security profiles actually mean?** §175 names them and defines none. The rules in section 7 constrain any answer but do not supply one, and `Business Secure` implies a control plane that is roadmap rather than present-day capability. | — | Section 7, and any user-facing profile selector. |
| 11 | **Does the shared-service surface use XPC alone, or additionally a Unix-domain socket for the CLI and future non-Apple hosts?** The authentication requirement holds either way; the mechanism for establishing verified peer identity differs, and a socket has no equivalent of an audit token without additional work. | — | Section 4.3's implementation, not its requirements. |
| 12 | **Is a privileged helper ever justified?** This document permits one only as an isolated, single-purpose, separately reviewed component requiring an ADR, and does not identify a case that needs it. If installation of the service turns out to require one, that is a design to write, not a decision to take in passing. | **OG-4** | Section 4.1. |
