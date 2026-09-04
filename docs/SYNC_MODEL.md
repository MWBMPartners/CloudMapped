# CloudMapped Sync Model

This document governs synchronisation: the five sync types and the deletion semantics of each, selective sync and what happens when a rule changes, the layered comparison that decides whether two items differ without hashing everything, the source-stability model that stops CloudMapped uploading a file that is still being written, conflict handling with Keep Both as the safe default, destructive-change protection, the safe-delete preference ladder, the dry-run plan preview, and the classes of data for which file-level synchronisation is not a backup at all. It sits above the durable engine specified in [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) and uses the type vocabulary fixed by [`ARCHITECTURE.md`](ARCHITECTURE.md) without redefining it. No CloudMapped code exists yet; everything below is normative specification in the future voice and none of it describes something that has been built.

---

## 1. The rule the whole model serves

> **When a seamless appearance and the user's data are in conflict, preserve the data (§254). Prefer a duplicate, a conflict copy, a pause or a warning over any action that destroys or overwrites.**

A sync engine's failure mode is not usually a crash — it is a confident, fast, correct-looking propagation of a deletion or an overwrite that the user did not intend. Every mechanism in this document exists to make that specific failure hard: comparison that refuses to guess, deletion that must be positively established, protection that pauses on suspicion, deletes that go somewhere recoverable, and a plan the user can read before anything moves.

Two consequences run throughout:

- **Deletion is never inferred from absence.** An item missing from a listing may mean deleted — or a truncated listing, a permission change, an unmounted volume, an offline provider, a rule change, a rename, or a provider outage. Deletion propagates only when it is positively established against prior sync state *and* passes section 7.
- **A sync decision is only as good as the identity model beneath it.** File identity is never path alone (§73): an item is a CloudMapped item identifier plus provider, account, remote identifier, logical item, parent, `ContentVersion`, `MetadataVersion` and checksum state. A model that identifies by path turns every rename into a delete-plus-create, which is both wasteful and, under section 7, indistinguishable from an attack.

---

## 2. Sync types and their deletion semantics (§76)

§76 requires five types and states plainly that deletion semantics must be explicit. They are the axis on which these types actually differ, so they are the first column that matters.

| Type | Direction and cadence | What propagates | **Deletion semantics** | Destination-only items |
| --- | --- | --- | --- | --- |
| **COPY** | Source → destination, one-off. | Additive only: new and changed items. | **Deletions never propagate.** Removing an item at source does nothing at the destination, now or ever. | Untouched. Never removed. |
| **ONE-WAY SYNC** | Source → destination, repeated or continuous. Source is authoritative. | Creations, modifications, renames and moves. | **Deletions propagate, but only for items with prior sync state proving CloudMapped previously observed them present at source.** An item that was never synced is not deleted because it is absent. Deletion propagation is a named, visible setting, not an implication of the word "sync". | Untouched if outside the sync set. Destination-side edits are a conflict (section 6), never propagated back. |
| **TWO-WAY SYNC** | Both directions. Both sides authoritative. | Creations, modifications, renames, moves and deletions, in both directions. | **A deletion on either side propagates to the other — but only when it can be distinguished from "never seen" and from "not currently visible".** That distinction requires prior sync state for that specific item on that specific side. Without it, the item is treated as new, not as deleted. | Not applicable; both sides are in the set. |
| **MIRROR** | Source → destination, repeated. | Everything, to make the destination an exact replica of the source over the whole selected scope. | **The most destructive semantics in the product: destination items that do not exist at source are removed, whether or not CloudMapped put them there.** Requires explicit confirmation, a mandatory dry-run before the first execution (section 9), and destructive-change protection (section 7) that cannot be reduced to nothing without a recorded acknowledgement. | Removed. That is the definition of the type. |
| **BACKUP-STYLE COPY** | Source → destination, repeated, with retention. | Creations and modifications, versioned according to the retention policy. | **Source deletions never remove destination data.** A deleted source item is marked as no longer present at source and retained per policy. Restoring a point in time is the goal. | Retained. |

### 2.1 Rules that apply to every type

- **The type is chosen once, visibly, and changing it is a re-plan.** Switching a job from ONE-WAY SYNC to MIRROR changes what deletion means for every item already in scope. That transition runs a mandatory dry-run and requires confirmation; it is never a silent settings toggle.
- **A vanished scope is a stop, not an instruction.** If the source root is empty, unreadable, unmounted or unauthenticated when it previously held content, propagation halts unconditionally. This is not a threshold in section 7; it is a hard stop, because the alternative is MIRROR deleting an entire destination because a volume did not mount.
- **BACKUP-STYLE COPY's name is not a backup claim.** Retention is not consistency. See section 10.
- **Every type records its decisions.** §82 requires activity history for transfers, renames, deletes, conflicts, retries, repairs and verifications, with the client application, route, provider and endpoint. A sync that cannot say afterwards *what it did and why* cannot be audited when a user says a file is missing.

---

## 3. Selective sync (§77)

Selective sync is an include/exclude rule set evaluated over the candidate item set. §77's examples — `.git`, `node_modules`, `.DS_Store`, `*.tmp`, `*.part` — indicate the shape: development detritus, platform metadata and partially written files.

| Rule | Requirement |
| --- | --- |
| **Exclusion precedes everything** | Rules are evaluated before comparison, before transfer and, critically, **before any deletion decision**. An excluded item is not a candidate for anything. |
| **Leaving the set is not being destroyed** | When a rule newly excludes an item already present at the destination, that item is **not deleted**. It leaves the sync set; it is not removed. This holds even under MIRROR, and it is stated here because the opposite behaviour is a plausible and catastrophic reading of "make the destination match". |
| **Entering the set is not blind upload** | A newly included item enters as a new candidate and goes through the full comparison ladder (section 4). It may already be present and identical. |
| **Pattern semantics are specified, not folklore** | Anchoring, directory versus file matching, case sensitivity, and Unicode normalisation are defined once and behave identically in dry-run and in the real run. Two rule engines that disagree is a data-loss bug with a plausible-looking cause. |
| **Defaults are a visible catalogue** | Shipped default exclusions are listed, explained and editable. Nothing is excluded by a rule the user cannot see. |
| **Skips are reported** | Dry-run and activity history state which rule skipped which item. "Nothing happened" is not an acceptable answer to "why was my file not synced?" (§83). |

Partial-file patterns such as `*.part`, `*.crdownload` and `*.download` overlap with source stability (section 5) and are the cheap first line of defence, not the mechanism. A sibling codebase's file watcher already ignores `.crdownload` and `.download` partials, which is the right instinct; it is not sufficient, because a file being written by an application that does not use a partial-file naming convention looks perfectly ordinary.

---

## 4. Layered content comparison (§72)

Comparison answers one question — *do these two items differ?* — and §72 requires it to be answered by the cheapest sufficient means. Hashing every file on every pass is both slow and, on metered or expensive links (§59) and on providers that charge for reads, costly.

The ladder is climbed in order. **Climbing stops at the first rung that is decisive.** A rung is only escalated past when it is genuinely inconclusive.

| Rung | Evidence | Decisive for | Cost | Notes |
| --- | --- | --- | --- | --- |
| 1 | **Stable identity and version** — CloudMapped item identifier, provider remote identifier, `ContentVersion`. | Equality and inequality, when both sides carry prior sync state. | Free; already held. | The rung that makes routine passes cheap. If it is unavailable, the identity model (§73) is not doing its job. |
| 2 | **`MetadataVersion`** | A metadata-only change, which must **not** trigger a content transfer. | Free. | Content and metadata are versioned independently (§44). Conflating them re-uploads gigabytes because a tag changed. |
| 3 | **Size** | **Inequality only.** Two different sizes prove difference. Equal sizes prove nothing. | Free. | The most common source of false confidence in naive sync engines. |
| 4 | **Timestamps** | Ordering, as a hint. **Never equality.** | Free. | Clock skew, filesystem timestamp granularity, providers that stamp on write, and timezone handling all make timestamps unreliable as proof. They order candidates; they do not settle them. |
| 5 | **Provider checksum** | Equality and inequality, where the `ProviderManifest` declares the algorithm and what it covers. | One metadata request. | Subject to the same caveat as verification: a checksum the provider merely echoed back from the client verifies nothing. The manifest must state which it is. |
| 6 | **Local checksum** | Equality and inequality. | A full read of the local file. | Computed only when rungs 1–5 could not settle it, and **cached against (file identifier, size, modification time)** so it is computed once per content generation rather than once per pass. |
| 7 | **Chunk map** | Which *parts* differ. | A full read plus signature computation on both sides. | Reached only for `BLOCK_DELTA` candidates: large items, expensive links, and providers that support block addressing. It answers a different question from rungs 1–6 — not *whether* but *where*. |

Two supporting rules:

- **Rungs 1 and 2 are only cheap if sync state is durable.** The comparison ladder and the durable journal are the same investment: prior state is what makes a routine pass a metadata operation instead of a full scan.
- **An inconclusive ladder is reported, not resolved by assumption.** If nothing settles the question — no stable identity, no provider checksum, and a local read is unavailable because the file is `ACTIVE` — the item is deferred, not transferred and not skipped.

---

## 5. Source stability (§47)

§47 requires a state model and explicitly rejects the naive implementation. Both halves are binding.

```text
ACTIVE  ──▶  QUIESCING  ──▶  STABLE  ──▶  UPLOADABLE
   ▲             │             │
   └─────────────┴─────────────┘
     any observed write returns the item to ACTIVE
```

| State | Meaning | Evidence used to enter it |
| --- | --- | --- |
| **ACTIVE** | The file is being written and must not be read for transfer. | Native file coordination reporting another process's write intent; an observable exclusive lock or open write handle; size or `ContentVersion` still moving; a sibling partial file (`.part`, `.crdownload`, `.download`, a lock file, an office application's temporary sibling); an application package whose members are changing. |
| **QUIESCING** | No writes observed recently, but stability is not yet corroborated. | The absence of observed writes across an observation window — **as one input among several, never as the decision on its own.** |
| **STABLE** | Content identity has stopped moving. | The same `ContentVersion` observed across independent observations, a coordinated read that succeeded without contention, and no writer signalling intent. |
| **UPLOADABLE** | STABLE, plus a consistent view the transfer can read for its entire duration. | A coordinated read that holds for the read's duration, a filesystem clone or snapshot where the platform offers one cheaply, or a staged copy where it does not. |

Only `UPLOADABLE` may enter the `transferring` journal state.

**The explicitly forbidden implementation.** §47 names it: waiting a fixed period and assuming stability. A timer measures elapsed time, not writer behaviour. It is wrong in both directions — too short for a large export still being flushed, and needlessly slow for a file that was complete immediately. Where a timer appears at all it is a *floor on observation*, never the evidence.

**If the source changes during transfer**, the job does not quietly continue. The content generation changed, so any bytes already sent describe a version that no longer exists. This is step 1 of the §71 repair sequence and it resolves to a re-plan against the current source, never to repairing towards a stale one.

**Per-file stability is not set-wide consistency.** This model guarantees that *one file* is not torn. It guarantees nothing about a group of files that must be mutually consistent — which is exactly why section 10 exists.

---

## 6. Conflicts (§78)

### 6.1 The safe default

> **Keep Both.**

Last-writer-wins is not offered as a default at any point. It may be selected explicitly, per job, with a warning that states what it will discard — because §254 requires preferring a duplicate or a conflict copy over destruction, and a default that silently discards one side of a simultaneous edit is the clearest possible violation of it.

### 6.2 The classes §78 names

| Class | Situation | Handling |
| --- | --- | --- |
| **Simultaneous edits** | Both sides changed since the last common state. | Keep Both. Both versions are retained, complete and verified; neither is overwritten. |
| **Deletion / modify** | One side deleted; the other modified. | The modification is never lost. The modified item is retained and the deletion is recorded and surfaced. Retaining beats propagating in every ambiguous case. |
| **Rename collision** | Two items claim the same name at the destination. | Keep Both, with a deterministic, reversible disambiguating name. |
| **Case conflicts** | Two names distinct on a case-sensitive source collapse to one on a case-insensitive destination, or the reverse. | **Cannot be resolved by silent renaming.** It is surfaced as a conflict with both source names shown, because any automatic answer either loses a file or invents a name the user did not choose. This class also arises between providers, not only between filesystems. |
| **Duplicate retry** | The same logical item appears twice because a retry's outcome was ambiguous. | **This is not a user conflict and must never be presented as one.** It is an idempotency failure and is resolved by [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 4. Surfacing it as a conflict trains users to dismiss real conflicts. |

### 6.3 Rules for conflict copies

- **Naming is deterministic and reversible**, so the same conflict on two devices produces the same name rather than a cascade of conflicts about conflict copies.
- **Provenance travels with the copy**: which side it came from, which device, at what time, at which `ContentVersion`. A conflict copy nobody can attribute is a mystery file, and mystery files get deleted.
- **Both copies are complete and verified** to the job's `VerificationLevel` before either is presented. A conflict copy is not an excuse for a lower bar.
- **A conflict copy enters the sync set exactly once, marked**, and does not itself generate a further conflict. Loops here are the classic failure of naive two-way sync.
- **Conflicts are resolvable later, without pressure.** An unresolved conflict is a visible, stable state, not a modal that blocks the queue.

---

## 7. Destructive change protection (§79)

### 7.1 What is detected

Protection runs against the **plan**, before any effect. It is not damage detection; it is damage prevention.

| Signal | What it may legitimately be | What it may also be |
| --- | --- | --- |
| **Mass deletion** | A deliberate clear-out, a project archived, a rule change. | A wrong root selected, a volume mounted empty, an account switched, a script gone wrong, ransomware. |
| **Mass rename** | A bulk organising pass, a naming-convention change. | A path-based identity model mistaking a moved folder for delete-plus-create; ransomware appending an extension. |
| **Suspicious extension changes** | A batch conversion or transcode. | Ransomware, or a tool rewriting files it should not have touched. |
| **Mass rewrite** | A reformat, a re-encode, a bulk metadata edit. | Encryption in place; a corrupting tool. |
| **Abnormal entropy change** | Legitimate compression or encryption of a set. | Encryption in place by something hostile. |

### 7.2 The response ladder

1. **Observe and classify** the change set from the plan, before propagation.
2. **Pause propagation** of the suspicious change class. The whole job need not stop — a mass-deletion signal pauses deletions while allowing verified uploads to continue where that is safe and clearly reported.
3. **Ask, with a plan preview.** The user sees the §81 plan (section 9), the signal that tripped, the threshold it crossed, and the affected items — not a generic warning.
4. **Proceed only through safe delete** (section 8), fully journalled, with the mechanism named.

### 7.3 Rules

- **Thresholds are policy, not constants in the engine.** They are relative *and* absolute — a proportion of the set and a floor count — because ten deletions out of ten is not the same event as ten out of ten thousand. The default values are **deliberately not set in this document**; inventing numbers here would fix them permanently as an unexamined default.
- **Protection cannot be reduced to nothing for MIRROR without an explicit, recorded acknowledgement.** MIRROR is the type that removes destination data by design, so it is the type that most needs a floor.
- **Entropy detection is a heuristic and must be described as one.** It can be fooled by an attacker who understands it and it will false-positive on legitimate bulk compression or encryption. It is a reason to pause and ask a human. It is never, on its own, a reason to delete or quarantine a user's data.
- **The answer must be explainable (§83).** Which signal, which threshold, which items, and what CloudMapped will do if the user proceeds.
- **A tripped signal is journalled** whether the user proceeds or not, so that a later investigation can see that the engine noticed.

---

## 8. Safe delete (§80)

Deletion is the only sync operation that cannot be undone by re-running the sync. §80 requires preferring a recoverable mechanism wherever one exists.

| Preference | Mechanism | Recovery it offers | Availability | Cost the user must be told |
| --- | --- | --- | --- | --- |
| 1 | **Local trash / recycle bin** | Full, user-initiated, familiar. | Local endpoints, where the platform provides it and the item is on a volume that supports it. | Continues to occupy local space. |
| 2 | **Provider trash or provider version history** | Full, for the provider's retention window. | Only where the `ProviderManifest` declares it. | **Commonly still counts against quota.** A "deleted" file that still consumes the plan is a support ticket unless it was stated up front. |
| 3 | **CloudMapped quarantine** | Full, from a CloudMapped-owned area with a manifest describing what each item was. | Always available where space permits. | Occupies space until the quarantine retention expires. |
| 4 | **Delayed delete** | Full, within a defined window. | Always available. | The delete has not happened yet; space is not reclaimed until it does. |
| 5 | **Immediate hard delete** | **None.** | Last resort. | Irreversible. Must be stated in those words. |

Rules:

- **The mechanism that will apply is decided and shown before the run**, in the dry-run plan, per endpoint. Discovering after the fact that a provider has no trash is not acceptable.
- **The mechanism that did apply is recorded** in the journal, the activity history (§82) and the `TransferReceipt`.
- **Delayed delete is journalled, not timed in memory.** A pending delete must survive service restart and reboot, and must be cancellable for its whole window. An in-memory timer is not a retention policy.
- **Where no recoverable mechanism exists at all**, the plan says so explicitly and the operation requires confirmation proportionate to its scale.
- **Quarantine is not a dustbin.** Retention is defined, the user can see what is in it and why, and expiry is itself a delete that follows this ladder's logic.

Whether the first provider offers any of levels 1, 2 or 4 is unknown: Bunkr's deletion, retention and version semantics have never been surveyed anywhere in the estate (**OG-5**), so the ladder is specified but not resolvable for it.

---

## 9. Dry-run and plan preview (§81)

§81's requirement is one sentence and it is the important one: **use the real planner.**

- **Dry-run is a mode on the production path, not a parallel implementation.** The same selective-sync evaluation, the same comparison ladder, the same `RoutePlanner`, the same preflight (§64), the same destructive-change checks — with effects suppressed at the `TransferExecutor` boundary and nowhere earlier. A separate simulation would drift, and the first anyone would learn of the drift is when a real run did something the preview did not show.
- **A plan is a snapshot, not a promise.** It records the `ContentVersion` and `MetadataVersion` values it was computed against. The real run detects divergence and re-plans; it never executes a stale plan.

### 9.1 What the preview must show

| §81 requires | This document adds |
| --- | --- |
| Uploads | Items skipped by a selective-sync rule, and **which rule** |
| Downloads | The deletion mechanism that would apply per endpoint (section 8) |
| Deletes | Any destructive-change signal that would trip, and its threshold (section 7) |
| Conflicts | The `RoutePlan` and the `TransferExecutor` selected (§29, §85) |
| Bytes | The `VerificationLevel` that will actually be achieved, where it differs from the one requested |
| Temporary space | **What the plan could not determine** — an explicit unknowns section |
| Verification | |
| Encryption | |
| Provider status | |

The unknowns section is not padding. A plan that silently omits what it could not compute — a quota the provider does not expose, a checksum the provider will not supply, a source that is still `ACTIVE` — presents an incomplete picture as a complete one.

### 9.2 When dry-run is mandatory

- Before the first execution of any **MIRROR** job.
- Before any run in which destructive-change protection has tripped (section 7).
- Before a sync type change that alters deletion semantics (section 2.1).

---

## 10. File sync is not automatically a backup (§172)

§172 requires a warning, and this section states both the warning and the reason, because a warning nobody understands gets dismissed.

**File-level synchronisation is not a safe backup mechanism for live databases, virtual-machine disk images, active mail stores or transactional workloads.**

| Why | Detail |
| --- | --- |
| **Torn state** | A copy taken while a writer holds partially applied state may be structurally valid and logically corrupt. It will restore. It will not be correct. |
| **Multi-file consistency** | These workloads span several files that must be mutually consistent at a single instant — a data file with its write-ahead log and its indexes, a mail store with its own index. Section 5 gives per-file stability. It cannot give set-wide consistency at a point in time, and no amount of per-file care produces it. |
| **Never quiescent** | A busy database, a running virtual machine or a memory-mapped store may never present a stable `ContentVersion` at all. It will sit in `ACTIVE` indefinitely, or worse, appear briefly stable between writes. |
| **Size and sparseness** | Sparse disk images and large append-only stores make every change look like a whole-file rewrite unless `BLOCK_DELTA` is available, which turns a routine sync into a repeated multi-gigabyte transfer. |

What CloudMapped must do:

- **Recognise the shapes and warn.** Known extensions and package structures — SQLite databases with their `-wal` and `-shm` companions, virtual disk images, mail store packages, and equivalents — are detected and the user is warned when they enter a sync set.
- **Warn, not silently exclude and not silently include.** Excluding them without saying so loses data the user believed was protected. Including them without saying so promises a safety that does not exist. §254's list is the guide: warn, pause, duplicate — do not decide silently.
- **Name the safe pattern.** The supported approach is to sync an application-produced dump, export or snapshot taken by the software that owns the data, not the live files. CloudMapped can carry that artefact safely; it cannot manufacture consistency the source never had.
- **Never describe such a configuration as backed up.** This is the same honesty rule that governs verification in [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md): CloudMapped reports what it can prove and nothing more. It also applies to the BACKUP-STYLE COPY type name — retention is not consistency, and calling a type "backup-style" does not make a torn copy of a live database restorable.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | What are Bunkr's deletion, retention, trash and version semantics? Nothing in the estate has ever surveyed it, and its scope and terms-of-service position are unassessed. | **OG-5** | Section 8's preference ladder cannot be resolved for the first provider — possibly only levels 3, 4 and 5 are reachable. `MockProvider` must therefore model every rung independently (§231). |
| 2 | Can destructive-change thresholds, the notice text shown when a signal trips, and the safe-delete preference be driven by remote policy at all? The intended backend supports two of §145's ten capabilities on its released branch and its response signing authenticates the channel rather than the policy author. | **OG-2** | Whether sections 7 and 8 are operator-tunable in version 1, or compiled defaults only. The mechanisms are unaffected either way. |
| 3 | Where would numeric thresholds live if they are remotely overridden — proportions, floor counts, quarantine and delayed-delete retention windows? The only vehicle is an unschematised metadata blob CloudMapped alone would interpret, which is the vector §147 forbids. | **OG-3** | The tunable half of section 7.3. |
| 4 | Where does the sync state database live, so that the Agent, the Background Transfer Service and the sandboxed File Provider extension share one view of prior state? On macOS this is an App Group container whose identifier is case-sensitive at codesign time and not yet agreed. | **OG-6** | Rungs 1 and 2 of the comparison ladder depend entirely on durable prior state being readable by every process that observes a change. |
| 5 | What are the default destructive-change thresholds? | — | Deliberately unset. Numbers written into a design document become permanent unexamined defaults; these belong in policy, with values justified against observed real-world change sets. |
| 6 | What is the conflict-copy naming scheme? | — | Section 6.3 requires it to be deterministic and reversible and does not choose the form. It interacts with filesystem semantics (§74) and with case conflicts, so it needs designing rather than picking. |
| 7 | What glob dialect do selective-sync patterns use — anchoring, directory versus file matching, case sensitivity, Unicode normalisation? | — | Section 3 requires the semantics be specified and identical in dry-run and real runs; it does not specify them. This must be settled before any rule engine is written, not after. |
| 8 | Is MIRROR offered at version 1, and to whom? It is the only type that removes destination data CloudMapped did not create. | — | Whether section 2's most dangerous row ships in the first release, or waits until destructive-change protection has been proven under fault injection (§170). |
| 9 | How is sync state reconciled for providers without stable remote identifiers, where another client renames or moves an item out from under CloudMapped? | — | Rung 1 of the comparison ladder degrades to rungs 3–6 for such providers, which is correct but expensive; whether that is acceptable per provider is a `ProviderManifest` question that has not been answered. |
| 10 | Does two-way sync require a File Provider domain, or can it run over a plain folder with a filesystem watcher? Both are plausible and the change-detection source differs sharply between them. | — | Not the semantics in section 2, which hold either way — but the latency, the fidelity of rename detection and the cost of a routine pass all differ. §44 has no precedent in any surveyed repository — nothing was found to reuse — and is the highest-risk item in the brief. |
