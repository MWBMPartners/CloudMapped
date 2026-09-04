# CloudMapped CLI

This document governs the CloudMapped command-line interface: what it is within the architecture, the command surface §115 asks for and the arguments and behaviour of each command, the two output modes and one event stream §116 requires, the stable exit-code table that machine consumers depend on, how non-interactive operation is detected and enforced, the secret-handling rules §117 makes a first-class design constraint rather than an afterthought, and what the CLI must avoid doing today so that §118's headless server and NAS deployments remain reachable. No CloudMapped code exists yet. Everything below is normative specification in the future voice, written against the vocabulary and component boundaries fixed by [`ARCHITECTURE.md`](ARCHITECTURE.md) and [`SERVICE_ARCHITECTURE.md`](SERVICE_ARCHITECTURE.md).

---

## 1. What the CLI is

The CLI is a **Mode C consumer** ([`ARCHITECTURE.md`](ARCHITECTURE.md) section 3.1): the CloudMapped Runtime driven with no desktop user interface, for automation, scripts, continuous integration, other MWBM software and future server deployments. Three properties follow, and they shape everything else in this document.

| Property | Consequence |
| --- | --- |
| **It is a consumer, not a component.** | The CLI is a `ClientApplication` with an identity and a `ClientScope` set (§21, §22) exactly like MeedyaConverter or CloudMapped Desktop. It has no privileged path into the engine, no back door past scope evaluation, and no ability to read credential material that a scope does not grant it. |
| **It resolves its runtime like every other consumer.** | It uses a compatible Background Transfer Service where one is present, protocol-compatible, capability-sufficient and healthy, and falls back to a bundled runtime otherwise ([`ARCHITECTURE.md`](ARCHITECTURE.md) section 3.2). The resolution is invisible to the command's semantics and visible in its reporting, because the difference matters to an operator: a job submitted to the Service survives the CLI process exiting, and a job run in a bundled runtime does not. |
| **It has full functional parity for non-UI operations.** | Anything that does not inherently require a human can be done from the CLI. Anything that inherently requires a human is refused cleanly with a machine-readable statement of what is needed, never simulated. |

The CLI is not a second implementation of anything. It builds a `TransferIntent`, submits it, and renders journal state. It contains no provider plumbing, no route selection and no retry policy of its own (§257).

---

## 2. Invocation model

### 2.1 Shape

```text
cloudmapped [global options] <noun> [<verb>] [arguments] [command options]
```

Nouns and verbs are the vocabulary of [`ARCHITECTURE.md`](ARCHITECTURE.md) section 8. There is no abbreviation scheme and no fuzzy matching: a mistyped command is a usage error, not a guess, because a guess in an automation context is a data-safety hazard.

### 2.2 Global options

| Option | Behaviour |
| --- | --- |
| `--output <human\|json\|ndjson>` | Selects the output mode of section 4. Default `human`. Never inferred from whether stdout is a terminal (section 4.1). |
| `--json` | Exactly equivalent to `--output json`. Provided because it is the form every operator tries first. |
| `--non-interactive` | Never prompt, never wait for a human, never open a browser. Implied when stdin is not a terminal. See section 6. |
| `--quiet` | Suppress progress and informational output on stderr. Results on stdout are unaffected. |
| `--verbose` | Raise diagnostic detail on stderr. **Never lowers redaction** (§163, and section 7.4). |
| `--no-colour` | Disable colour. Implied when stdout is not a terminal, or when the environment indicates no colour is wanted. |
| `--runtime <auto\|service\|embedded>` | Constrain runtime resolution. `auto` is the default and is the §8 behaviour. `service` fails rather than falling back, for operators who need the durability guarantee. `embedded` refuses to use a shared Service. |
| `--timeout <duration>` | Bound how long the invocation waits. Expiry is exit code 25; it never cancels submitted work. |
| `--config <path>` | Use a specific configuration file rather than the default location. |
| `--as <client-id>` | Reserved for a future first-party caller acting through the CLI. Not honoured in version 1; present so that the flag is not later given a different meaning. |
| `--version`, `--help` | Version and usage. `--version` in JSON mode emits the four version axes of §13–§15: product, runtime, `IntegrationProtocolVersion` and the `ProviderSpecificationVersion` supported. |

### 2.3 Two rules about scope arguments

Several commands act on a scope. The scopes are the same everywhere in CloudMapped — global, provider, account, job — matching bandwidth scopes (§57) and the pause and resume surfaces of the menu bar ([`SERVICE_ARCHITECTURE.md`](SERVICE_ARCHITECTURE.md) section 10). They are expressed identically in every command that takes them:

```text
--global | --provider <id> | --account <id> | --job <id>
```

Exactly one is required where a scope applies. A command that silently defaults to `--global` would be a way to pause an entire installation by typing too little.

---

## 3. The command surface (§115)

§115 lists eleven commands. Those eleven are the version 1 surface; this document specifies them and specifies nothing beyond them, because inventing a wider surface here would create a compatibility obligation nobody has agreed to.

### 3.1 `cloudmapped status`

Reports the health and posture of the installation.

| | |
| --- | --- |
| **Arguments** | None. |
| **Options** | `--watch` to re-render as state changes (human mode) or to emit state events (ndjson mode). |
| **Reports** | Which runtime resolved and why; the Background Transfer Service's presence, version, `IntegrationProtocolVersion` range and health; the negotiated protocol version; counts of jobs by journal state; active bandwidth and concurrency budgets with the term of the intersection currently binding; whether any pause is in force and at which scope; entitlement state including whether it is offline last-known (§144); `RemotePolicy` freshness including when it was last successfully refreshed and whether the values in use are last-known-good or compiled defaults (§148). |
| **Behaviour** | Read-only. Succeeds with exit 0 even when the Service is absent — absence is a fact to report, not a failure. Exits non-zero only if it cannot determine the state at all. |

### 3.2 `cloudmapped endpoints`

Lists and inspects configured endpoints (§30).

| | |
| --- | --- |
| **Verbs** | `list` (default), `show <endpoint-id>`, `test <endpoint-id>`. |
| **Options** | `--provider <id>` and `--account <id>` to filter; `--include-private` to include app-private endpoints the caller is entitled to see (§23). |
| **Reports** | Endpoint identifier, display name, type, provider, `AccountConnection`, the `EndpointGrant` under which the caller may use it, and the `EffectiveCapability` answers relevant to it. |
| **Never reports** | Credential material of any kind. A `CredentialReference` is shown as a handle and a store location; the referent is never printed, in any output mode, at any verbosity (§24, §117). |
| **`test`** | Performs a read-only reachability and authentication check. It writes nothing, creates nothing and deletes nothing at the provider. This is the same prohibition §150 places on automated compatibility probes: a probe may never mutate real user data. |

### 3.3 `cloudmapped providers`

Lists provider implementations and what they declare.

| | |
| --- | --- |
| **Verbs** | `list` (default), `show <provider-id>`. |
| **Reports** | From the `ProviderManifest` (§32): stable identifier, display name, type, authentication model, implementation version, `ProviderSpecificationVersion`, API provenance (§34), support state (§33) and health (§149). From `ProviderPolicy`: the resolved limits with **the provenance of each value** ([`CAPABILITY_MODEL.md`](CAPABILITY_MODEL.md) section 5.2). From the capability model: declared `ProviderCapability` alongside the computed `EffectiveCapability`, so that a denial can be attributed to the layer that caused it. |
| **Why both capability columns** | An operator debugging "why can I not do this" needs to see that the provider supports it and something else refused it — and needs to see *which* something else, because an entitlement denial and a policy denial are different states with different remedies (§146, §83). |

### 3.4 `cloudmapped jobs`

Lists and inspects `TransferJob` records.

| | |
| --- | --- |
| **Verbs** | `list` (default), `show <job-id>`, `receipt <job-id>`. |
| **Options** | `--state <state>` filtering by the journal states of §65, repeatable; `--since <timestamp>`; `--limit <n>`; `--client <client-id>`; `--endpoint <endpoint-id>`. |
| **`list`** | One row per job: identifier, state, submitting `ClientApplication`, source and destination in short form, bytes moved against bytes expected, and — for any job not progressing — the reason, expressed as the term of the intersection or the preflight check that is holding it (§83). "Queued" alone is not an acceptable answer. |
| **`show`** | The full journal view of one job: every state transition with its timestamp, the process identity that recorded it, the `TransferExecutor` in use, the attempt number and the reason. This is §82's activity history at job granularity. |
| **`receipt`** | The `TransferReceipt` for a committed job (§20), in full. In JSON mode it is the receipt document itself, suitable for a consuming application to store. |
| **Isolation** | A caller sees only jobs it is entitled to see. Job listings are partitioned by owning user (§113), and a caller without the relevant scope sees nothing rather than a redacted row. |

### 3.5 `cloudmapped transfer submit`

Submits a `TransferIntent` and returns a job identifier.

| | |
| --- | --- |
| **Arguments** | A source and a destination, each an endpoint reference with a path, or a local path. |
| **Core options** | `--verify <automatic\|basic\|standard\|strong\|maximum>` selecting the `VerificationLevel` (§70); `--on-duplicate <skip\|overwrite\|keep-both\|fail>` resolving the duplicate policy before the run rather than at the moment of collision; `--priority <interactive\|normal\|background\|maintenance>` defaulting to `normal`; `--route <preference>` expressing a route preference (§86) as a preference and never as a command naming an executor (§27); `--encrypt <key-reference>` selecting a destination-encryption transform by reference (§93, §95). |
| **Control options** | `--dry-run` runs the **real planner** (§81) and emits the `PreflightReport` and `RoutePlan` without moving a byte; `--wait` blocks until the job reaches a terminal state and takes that state's exit code; `--follow` streams events (section 5) and then behaves as `--wait`. |
| **Default behaviour** | Without `--wait` or `--follow`, the command submits, prints the job identifier, and exits 0 — provided the job was durably accepted. Exit 0 here means **accepted and journalled**, never "completed". |
| **The honesty rule** | If the resolved runtime is a bundled runtime rather than a Service, the job cannot outlive the CLI process. In that case the command must say so, and without `--wait` or `--follow` it must refuse rather than submit a job it is about to abandon. This is §19's UX requirement applied to a command line: an interface must never imply background continuation it cannot deliver. |
| **Validation** | Full preflight (§64, §176) runs before acceptance. A blocking failure is exit 16 and the report is emitted in the selected output mode. |
| **Portability** | An intent may be written to, and read from, a versioned serialisable job definition (§177, §157). An unknown incompatible schema version fails safely — exit 3 — and is never partially interpreted. |

### 3.6 `cloudmapped transfer status <job-id>`

| | |
| --- | --- |
| **Behaviour** | Reports one job's current journal state, progress, current `TransferOperation`, attempt count, and — where it is not progressing — the reason (§83). |
| **Options** | `--follow` streams events until the job reaches a terminal state; `--wait` blocks silently and exits with the terminal state's code. |
| **Exit code** | Without `--wait`, exit 0 means *the status was retrieved*, whatever the status is. With `--wait`, the exit code carries the job's outcome (section 4.4's precedence rule). These are different questions and the flag is what distinguishes them. |

### 3.7 `cloudmapped transfer cancel <job-id>`

| | |
| --- | --- |
| **Behaviour** | Requests cancellation. Requires the `transfer.cancel` scope (§22). |
| **What cancellation means** | The job moves toward `cancelled`, but **it may not enter that state until every outstanding provider-side effect has been reconciled or quarantined** ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 3.2). Cancelling is not an escape from responsibility, and the command must not report success before reconciliation is under way. |
| **Options** | `--wait` blocks until the job actually reaches `cancelled`. Without it, the command reports that cancellation was accepted. |
| **Reporting** | Where reconciliation produced a quarantined artefact (§168), that is reported and the exit code is 31, not 0. An operator must not have to go looking for it. |

### 3.8 `cloudmapped sync run`

Runs a configured synchronisation.

| | |
| --- | --- |
| **Arguments** | The identifier of a configured synchronisation. The CLI does not define synchronisations inline; a synchronisation is a versioned, serialisable definition (§177) and defining one from a command line invites exactly the kind of typo that deletes data. |
| **Options** | `--dry-run` using the real planner (§81), reporting uploads, downloads, deletes, conflicts, bytes, temporary space, verification and encryption; `--wait` and `--follow` as above. |
| **Destructive-change protection** | §79's protection is enforced in the engine and is **not** overridable by a general "assume yes" flag. Where a run would breach it, the run is held and the command exits 17 with the specific breach described. A caller that genuinely intends a large deletion supplies an explicit option naming what it is authorising — never a blanket affirmative (section 6.2). |
| **Version 1 caveat** | Synchronisation is stage 4 of the plan and is not present-day capability. The command is specified so that its shape is fixed before it is built, not because it exists. |

### 3.9 `cloudmapped pause` and `cloudmapped resume`

| | |
| --- | --- |
| **Scope** | Exactly one of `--global`, `--provider <id>`, `--account <id>`, `--job <id>` (section 2.3). |
| **`pause`** | Moves affected jobs to `paused`: network resources released, resumable state retained ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 3.2). It does not interrupt a job mid-`finalising` or mid-`committing`; those complete or reach a safe point first, because preempting there manufactures precisely the ambiguity the reconciliation model exists to avoid. |
| **`resume`** | Returns paused jobs to `validating`, which re-runs preflight. It does not resume blind: quota, tokens, policy, source stability and free space have all had time to decay. |
| **Options** | `--reason <text>` recorded in the journal and shown in the explainability output, so that a pause found later by another operator explains itself. `--wait` blocks until every affected job has reached the requested state. |
| **Idempotency** | Pausing what is already paused is exit 0 and reports that nothing changed. |
| **Interaction with schedules** | A user pause and a schedule pause (§58) are distinct. Resuming a user pause does not override a schedule window, and the command says so rather than appearing to have had no effect. |

### 3.10 `cloudmapped verify`

Verifies that what CloudMapped believes was transferred is actually present and intact.

| | |
| --- | --- |
| **Targets** | `--job <id>` re-verifies one committed job against its receipt; `--endpoint <id> [--path <path>]` verifies a destination subtree against journal and receipt records. |
| **Options** | `--level <basic\|standard\|strong\|maximum>` selecting how much evidence is required (§70). The cost of each level differs sharply — `maximum` implies a read-back and therefore full egress, which §173 makes a cost consideration — so the level is never silently escalated. |
| **Behaviour** | Gathers evidence and reports it **with its strength**. A size match and a provider-computed strong digest are not the same evidence, and the output distinguishes them. Where evidence cannot be obtained, the result is *unknown*, never *verified* ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 7.2). |
| **On failure** | Exit 23, and the repair sequence of §71 is described rather than silently begun. `--repair` may be supplied to enter it: confirm the source is unchanged, identify the affected segment, attempt partial repair, otherwise a safe full retry, then verify, within a bounded budget. |
| **Priority** | Verification runs at `maintenance` priority by default so a sweep does not starve live transfers, and is separately budgeted so it is not itself starved — maintenance that never runs is a safety regression. |

---

## 4. Human and machine modes (§116)

### 4.1 Three modes, chosen explicitly

| Mode | Selected by | For | Stability |
| --- | --- | --- | --- |
| **Human** | Default. | A person at a terminal. Aligned tables, colour, a redrawing progress line. | **Not a stable interface.** Wording, columns and layout may change in any release. Nothing may parse it. |
| **JSON** | `--output json`, `--json`. | A script or program consuming one result. A single JSON document on stdout when the command completes. | **Stable**, under the contract in section 4.3. |
| **NDJSON event stream** | `--output ndjson`, or `--follow` in any mode. | A supervisor watching work as it happens. One JSON object per line, flushed per line, on stdout. | **Stable**, same contract. |

> **The output mode is never inferred from whether stdout is a terminal.** A pipeline must receive the same *content* whether or not a terminal is attached; only *presentation* — colour, cursor movement, progress redrawing — adapts. Tools that silently switch format when redirected produce scripts that work when tested by hand and fail in continuous integration, which is the worst possible place to find out.

Stream discipline: **results on stdout, everything else on stderr.** Progress, warnings, prompts and diagnostics are stderr, so that `cloudmapped jobs --json > jobs.json` yields a file containing exactly one JSON document.

### 4.2 The JSON envelope

Every JSON result is an object with a fixed outer shape, so a consumer can dispatch before it understands the payload:

```json
{
  "schemaVersion": "1.0",
  "command": "transfer.submit",
  "ok": true,
  "exitCode": 0,
  "result": { "jobId": "…", "state": "queued", "runtime": "service" },
  "warnings": [],
  "errors": []
}
```

An error result carries `ok: false`, the same `exitCode` the process will exit with, and a populated `errors` array in which every entry has a stable machine `code`, a human `message`, and — where the error came from the capability model — the `layer` that denied it (`provider`, `platform`, `entitlement`, `policy`) so that §146's distinction survives into automation.

### 4.3 The stability contract

| Rule | |
| --- | --- |
| **Additive only within a major `schemaVersion`.** | New fields may appear at any time. Consumers must ignore fields they do not recognise. |
| **A field never changes meaning or type.** | Renaming or repurposing a field requires a major `schemaVersion` increment. |
| **Enumerations are open.** | New values may be added — new journal states will not be, since §65's fourteen are fixed, but new error codes and event types will be. A consumer must handle an unrecognised value without crashing. |
| **The `exitCode` in the envelope always equals the process exit code.** | A consumer reading JSON never has to also check `$?` to learn the outcome, and the two can never disagree. |
| **Human output carries no contract.** | It is never the input to anything. |

### 4.4 Stable exit codes (§116)

The table below is normative. Codes are **assigned once and never reassigned**; a retired code is retired, not recycled. New codes are added in the reserved space of their band.

| Code | Band | Meaning |
| --- | --- | --- |
| `0` | Success | The command did what it was asked. For `transfer submit` without `--wait`, this means *durably accepted*, not *completed*. |
| `1` | Fault | Unclassified failure. Anything reaching this code is a defect in classification, not a normal outcome. |
| `2` | Fault | Usage error — unknown command, unknown option, missing or malformed argument. |
| `3` | Fault | Configuration error — unreadable or malformed configuration, or an unsupported configuration or job schema version (§157). |
| `4` | Fault | No usable runtime — no compatible Service and no bundled runtime available. |
| `5` | Fault | Protocol incompatible — no overlapping `IntegrationProtocolVersion` with the installed Service, and no fallback permitted by the options given (§14, §126). |
| `6` | Fault | Human interaction required but the invocation is non-interactive (section 6). |
| `7`–`9` | Fault | Reserved. |
| `10` | Refusal | Authentication failed — the `AccountConnection` or `CredentialReference` could not be resolved, or the provider rejected it. |
| `11` | Refusal | Authorisation denied — the CLI's `ClientApplication` lacks the required `ClientScope` (§22). |
| `12` | Refusal | Entitlement denied — the licence does not grant this (§140–§144). |
| `13` | Refusal | Policy denied — `RemotePolicy` does not currently permit this (§145–§148). |
| `14` | Refusal | Capability unsupported — no provider, platform or route can perform this operation at all (§35, §36). |
| `15` | Refusal | Not found — endpoint, provider, account, job or path. |
| `16` | Refusal | Preflight failed — a blocking check in §64 did not pass. |
| `17` | Refusal | Destructive-change protection blocked the operation (§79). |
| `18`–`19` | Refusal | Reserved. |
| `20` | Operational | Network unavailable or unreachable. |
| `21` | Operational | Provider unavailable, degraded or rate-limited (§149). |
| `22` | Operational | Insufficient local space (§167). |
| `23` | Operational | Verification failed (§70, §71). |
| `24` | Operational | The job reached `terminalFailure`. |
| `25` | Operational | Timed out waiting — `--timeout` or `--wait` expired. **Submitted work is unaffected**; only the waiting stopped. |
| `26`–`29` | Operational | Reserved. |
| `30` | Attention | Completed with per-item failures — the run finished, some items did not. Distinct from `24`, because a partial success is a different operational response from a total one. |
| `31` | Attention | Attention required — a quarantine was produced (§168), or reconciliation left something a human must decide. |
| `32`–`39` | Attention | Reserved. |
| `40` | Terminal | Cancelled, by the user or by a client. |
| `41`–`63` | — | Reserved. |
| `64`–`255` | — | **Not used by CloudMapped.** Shells and process supervisors claim `126`, `127` and `128+N`, and `64`–`78` carry a conventional meaning from another convention that CloudMapped does not adopt. Leaving them unused means an exit code above `63` unambiguously came from something other than CloudMapped's own logic. |

Three rules govern the table:

1. **Codes are bands, not detail.** The band tells a script what kind of response is appropriate — retry later, fix the invocation, escalate to a human. The specific diagnosis is in the JSON `errors` array. A script must never infer detail from a code that a code cannot carry.
2. **Precedence is by pipeline order.** Where more than one code could apply, the earliest terminal condition in the transfer pipeline wins, which makes the result deterministic and reproducible. A job that would be both policy-denied and short of disk space exits `13`, because policy was evaluated first.
3. **`12` and `13` are never conflated.** An entitlement denial and a policy denial have different remedies — buy something, or wait for an operator — and §146's discipline is worthless if it collapses at the process boundary.

---

## 5. The progress and event stream (§116)

`--follow`, and `--output ndjson`, emit one JSON object per line as work proceeds.

| Event | Emitted when | Carries |
| --- | --- | --- |
| `job.accepted` | A job is durably journalled. | Job identifier, resolved runtime, priority class. |
| `job.state` | A journal state transition (§65). | Previous state, new state, reason, attempt number, `TransferExecutor` in use. |
| `preflight.result` | Preflight completes. | The `PreflightReport`, including checks recorded as *unknown* as unknown. |
| `plan.ready` | The `RoutePlanner` produces a `RoutePlan`. | Chosen route, why it was chosen over the alternatives (§83). |
| `operation.progress` | Periodically, while bytes move. | Bytes moved, bytes expected where known, current rate, current `TransferOperation`. Rate-limited; a consumer that misses one loses nothing. |
| `verification.result` | Verification completes. | Level requested, evidence obtained, evidence strength, outcome. |
| `job.receipt` | A job reaches `committed`. | The `TransferReceipt` (§20). |
| `warning` / `error` | As they occur. | Stable code, message, and the denying layer where applicable. |

Four requirements:

- **State events are authoritative; progress events are advisory.** A consumer that drops every `operation.progress` event must still reach a correct conclusion. This is what allows progress to be rate-limited under load without a correctness risk.
- **Every event carries a monotonic sequence number and a timestamp**, so that a consumer can detect a gap.
- **A terminal event is always emitted** before the process exits, including on failure and cancellation. A stream that simply stops is indistinguishable from a crash, and an automation harness cannot tell those apart.
- **Events are redacted at the source** by the same allowlist as every other output (section 7.4). There is no verbose mode in which an event carries a secret.

---

## 6. Non-interactive operation (§116)

### 6.1 Detection and enforcement

Non-interactive mode is active when `--non-interactive` is given, when the environment sets `CLOUDMAPPED_NON_INTERACTIVE`, or when stdin is not a terminal. In it:

- **Nothing prompts.** No password prompt, no confirmation, no conflict resolution, no "press any key".
- **No browser opens.** An OAuth authorisation that requires a consent screen cannot be completed, and the command says exactly that rather than opening a window nobody will see.
- **Nothing waits for a human indefinitely.** A job that would enter an interaction-required state is reported, not silently parked.
- **Anything needing a human is exit 6**, with a machine-readable description of what is required — which credential, which decision, which consent — so that an orchestrator can route it to a person.

The corollary matters as much: **an interactive prompt is never the only way to do something.** Every prompt has a non-interactive equivalent, or the operation is honestly documented as requiring a session ([`SERVICE_ARCHITECTURE.md`](SERVICE_ARCHITECTURE.md) section 2.3).

### 6.2 There is no blanket affirmative

CloudMapped does not provide a general "yes to everything" flag.

Destructive operations each require their own explicit option naming what is being authorised, and destructive-change protection (§79) is enforced in the engine rather than in the CLI, so it cannot be argued away from the command line at all. The reasoning is §254: never sacrifice user data to preserve convenience. A single flag that suppresses every safety question is exactly the mechanism by which that gets sacrificed, usually in a script written months earlier by someone who has left.

---

## 7. Secret safety is a design constraint, not a warning (§117)

### 7.1 The prohibition

§117 is explicit that this must never be the preferred mechanism:

```text
--password mysecret
```

**CloudMapped does not accept a literal secret as a command-line argument at all.** Not deprecated, not accepted-with-a-warning: not accepted. There is no legacy compatibility case, because the CLI is new — and a mechanism that exists is a mechanism that ends up in a script.

The reasons are mechanical rather than theoretical. An argument vector is readable by other processes on most systems, lands in shell history, is captured by process accounting, appears in continuous-integration logs where it is often echoed by the runner before execution, and is present in crash dumps and core files.

### 7.2 The preferred mechanisms, in order

§117 names five. This is the order of preference, best first:

| # | Mechanism | How it works | Why it is preferred |
| --- | --- | --- | --- |
| 1 | **Credential reference** | The command names a `CredentialReference`; the Runtime resolves it in the process that will use it. | The secret never enters the CLI process. This is the default path for every configured endpoint. |
| 2 | **Authenticated service IPC** | The Service holds the credential and performs the operation; the CLI submits an intent and receives a job identifier. | The secret never crosses a process boundary at all. |
| 3 | **OS credential store, written directly** | A dedicated command writes a secret into the platform store via a secure prompt or a pipe, and thereafter only the reference is used. | Storage is the platform's problem, protected by the user's login, with the user and service scope distinction of §111 preserved. |
| 4 | **Secure prompt** | Read from the controlling terminal with echo disabled — from the terminal device, not from stdin, so that a piped stdin cannot be mistaken for a typed answer. | Nothing is written anywhere. Unavailable in non-interactive mode, which is then exit 6. |
| 5 | **Pipe or file descriptor** | `--password-stdin` reads exactly one secret from stdin; `--password-fd <n>` reads from an inherited descriptor; a file path may be accepted with permission and ownership checks and a refusal if the file is group- or world-readable. | The automation path. Explicit, auditable, and not visible in any process listing. |

**Environment variables are tolerated, not preferred.** They are inherited by every child process, are visible to some tooling, and are routinely captured by crash reporters and diagnostic collectors. Where one is supported for a continuous-integration path, it must be explicitly named under the `CLOUDMAPPED_` prefix, read exactly once, and **removed from the environment constructed for any child process** — which is the same constructed-environment rule that binds any bundled executor ([`SERVICE_ARCHITECTURE.md`](SERVICE_ARCHITECTURE.md) section 8.2), and it exists because a sibling codebase in this estate spawns children at seventy-three sites without clearing the environment at any of them.

### 7.3 Proxy credentials get no exception

A proxy password is a password. It is a `CredentialReference` like any other, and it is **never** carried in a proxy URL inside an environment variable — the one place the industry habitually puts it, and the one place that leaks it to every child process and every log line that dumps the environment.

### 7.4 Output rules

| Rule | |
| --- | --- |
| **Redaction is by allowlist.** | Fields are shown because they are known to be safe, not hidden because they are known to be dangerous. A blocklist fails silently the first time a new field is added. |
| **`--verbose` never lowers redaction.** | §163 requires temporary verbose diagnostics to still redact credentials. The same holds for the CLI at every level. |
| **Signed URLs are stripped.** | An error quoting a URL removes query parameters, which are where pre-signed credentials live. A truncated URL in an error message is a small cost; a signed URL in a build log is a live credential. |
| **`CredentialReference` handles are printed; referents never are.** | In every mode, at every verbosity, in every event. |
| **Configuration export is non-secret by construction (§158).** | Jobs, profiles, provider settings and preferences export; credentials do not. Credential migration is a separate design with its own security review, not a flag on an export command. |
| **Diagnostics bundles are redacted (§162)** | And are partitioned by owning user, never aggregated across users on a shared machine (§113). |
| **argv is never logged verbatim.** | Even though it should contain no secrets, logging it would create the precedent that it may. |

---

## 8. The headless server and NAS future (§118)

§118 anticipates a CloudMapped Service running on a Linux server, a Windows Server or a NAS-class system, managed by some combination of a CLI, a secure web user interface, CloudMapped Desktop and a business control plane. **None of this exists and none of it is being built.** It is recorded here as a set of things the CLI must not foreclose, because foreclosing them is easy and reversing it later is not.

| Must not assume | Consequence for the design now |
| --- | --- |
| A desktop session exists. | Every command works with no window server. Nothing depends on a notification being seen or a window being presentable. |
| A browser can be opened. | OAuth flows requiring consent are refused cleanly with exit 6 and a description of what is needed, and a device- or transfer-code style flow is left possible rather than designed out. |
| A per-user credential store is unlocked. | The user and service credential scopes of §111 are distinct from the start, and a headless installation is expected to use a deliberately configured service credential ([`SERVICE_ARCHITECTURE.md`](SERVICE_ARCHITECTURE.md) section 2.2). |
| Apple frameworks are present. | Core carries no platform assumption (§206); anything the CLI needs from the operating system sits behind a seam the Runtime owns. |
| A rich terminal. | Human output degrades to plain text; JSON and NDJSON do not depend on terminal capability at all. |
| Storage semantics match macOS. | Filesystem semantics, case sensitivity and path limits are §74 concerns handled by preflight, not by the CLI. |

Two hard constraints carry forward into any future management surface:

- **No unauthenticated localhost management server** (§114). §118's "secure web user interface" is a future item requiring its own authentication design; it is not a licence to open a port now, in any build, behind any flag.
- **The bootstrap problem is real and unsolved.** Configuring the first credential on a machine with no graphical session, no unlocked user keychain and possibly no Service running before login is the §107 problem seen from the operator's side. It interacts directly with **OG-4**, and it is not solved here.

§180's organisation model and §181's managed-deployment routes — MDM, Intune, silent install, enterprise scripting, Linux packaging — must likewise remain reachable. Practically that means the CLI's configuration is a file with a versioned schema (§157) that can be placed by a deployment tool, and that no operation requires a first-run interactive step that a deployment tool cannot perform.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | Can a CLI on a headless machine reach a Service that runs before any login, and can that Service resolve credentials without an interactive session? This is §107's requirement seen from the operator's side, and it depends on whether the Background Transfer Service is a per-user launch agent, a PKG-installed system daemon, or a daemon registered from the application bundle. | **OG-4** | Section 8's bootstrap paragraph, and whether `--runtime service` is even satisfiable on an unattended machine. The command surface is unaffected either way. |
| 2 | When the CLI falls back to a bundled runtime, which container does it read shared journal, staging and credential state from, so that it sees the same world the Agent, the Service and the File Provider extension see? On macOS this is an App Group identifier, case-sensitive at codesign time and not yet agreed. | **OG-6** | The consistency of `status`, `jobs` and `verify` output between a Service-resolved and an embedded-resolved invocation. |
| 3 | Which operations are entitlement-gated, and what does an entitlement check look like on a headless machine with no interactive licence activation? Pricing, plan names and the billing provider are undecided. | **OG-9** | Every circumstance in which exit code `12` can be raised, and whether a server deployment can be licensed at all. |
| 4 | Can `RemotePolicy` be sourced at version 1, and does §148's "validated" mean symmetric HMAC or an asymmetric signature over a versioned envelope? The intended backend supports two of §145's ten capabilities on its released branch, and that branch's signing authenticates the channel rather than the policy author. | **OG-2** | Whether exit code `13` is ever raised in version 1, and what `status` can honestly report about policy freshness. |
| 5 | Do remotely supplied numeric limits reach the CLI, and if so under what schema? The only vehicle available is an unschematised metadata blob CloudMapped alone would interpret, which is the vector §147 forbids. | **OG-3** | The limit-provenance column of `providers show`, which is specified as showing where each value came from and cannot show a source that has no schema. |
| 6 | Does the CLI reach the Service over XPC alone, or additionally over a Unix-domain socket for parity with future non-Apple hosts? | — | Nothing in the command surface or the exit codes. Carried forward from [`ARCHITECTURE.md`](ARCHITECTURE.md) open question 10. |
| 7 | How is the CLI binary installed and placed on the user's path on macOS, given that a sandboxed application cannot write to a system directory? A helper, an explicit user action, a separate distribution, or a documented path inside the bundle are all possible and none has been chosen. | — | Distribution only. Also interacts with **OG-8**, since it decides whether the CLI is part of the Desktop product or a separately licensed artefact. |
| 8 | Is the JSON schema published as a machine-readable artefact, and where does it live so that consumers can validate against a specific `schemaVersion`? | — | The enforceability of section 4.3's stability contract. The contract is stated; the mechanism that proves it is kept is not. |
| 9 | Which `ClientScope` set does the CLI request by default, and can an operator narrow it for a constrained automation identity? A CLI that always requests every scope makes §22's least-privilege model decorative for the most script-exposed consumer in the product. | — | Which commands are available to a given invocation, and what exit code `11` protects. Named as design work, not settled here. |
| 10 | Is `sync run` in scope for version 1 at all? Synchronisation is stage 4 of the plan and no synchronisation engine exists. | — | Section 3.8 only. It is specified so its shape is fixed before it is built; its presence in a first release has not been decided. |
