# CloudMapped Persistence and Database Model

This document governs how CloudMapped stores what it knows: the store engine and the properties required of it; transaction, durability, schema-version and migration rules; the entity set and the relationships between entities; what must happen when a store is damaged; and the versioning, validation and export rules for configuration documents. Its organising rule is §156's — metadata corruption must never lead to a destructive guess — and every other rule here exists to make that rule mechanically true rather than merely stated. No CloudMapped product code exists yet; everything below is normative specification written in the future voice. Type names are taken from [`ARCHITECTURE.md`](ARCHITECTURE.md) section 8 and are not redefined here.

---

## 1. The rule everything else serves

> **Metadata corruption must never result in destructive guesses. The supported responses are snapshots, recovery, rebuild and provider reconciliation (§156).**

The reason this rule can be held at all is an asymmetry that has to be understood before any schema is drawn:

**Almost everything CloudMapped stores is a belief about a reality it does not own.** The local filesystem is authoritative about local files. The provider is authoritative about remote items. CloudMapped's tables record what it last observed and what it inferred. A belief that turns out to be wrong is a correctness problem; it is not, by itself, a data-loss problem — unless CloudMapped acts destructively on it.

**One thing in the store is not a belief and cannot be rebuilt from anywhere.** The durable transfer journal ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 3) records what CloudMapped *intended* and what it *did*. Nothing else in the world holds that record. A provider can tell CloudMapped what exists now; it cannot tell CloudMapped that an upload was in `finalising` when the power failed, which multipart session belonged to which job, or which staging object CloudMapped owns and may safely abort.

Three consequences follow, and they shape the whole document:

1. **The store is classified by whether it can be rebuilt** (section 3.2). Rebuildable tables may be discarded and reconstructed. Irreplaceable tables may only be restored from a verified snapshot, and their loss degrades CloudMapped into a state where it must ask rather than assume.
2. **A missing row is never evidence of a deletion.** Not in the local catalogue, not in a provider listing, not after a recovery pass. This one sentence prevents the worst failure this product can have, and it appears again in sections 4.5, 4.6 and 5.3 because it is violated in a different way each time.
3. **Uncertainty resolves to stopping and asking**, never to a tidy-up. §254 is not negotiable against convenience, and a database that has lost its place is precisely the moment where convenience is most tempting.

The Runtime owns persistence; Core owns the state machines and the comparison algorithms over the data ([`ARCHITECTURE.md`](ARCHITECTURE.md) section 2.2). No Core type may hold a database handle, and no schema decision may leak into Core's model.

---

## 2. Store engine (§154)

### 2.1 SQLite is the working default, and what would displace it

§154 states that SQLite is a reasonable default and requires migrations, transactions, WAL where appropriate, corruption handling and schema versions. This document adopts SQLite as the working default and records why it fits, rather than treating "the brief said so" as the argument:

| Requirement | Why SQLite satisfies it |
| --- | --- |
| Multi-process access from the Agent, the Background Transfer Service and a sandboxed File Provider extension (§106, §108). | A file-backed store with documented cross-process locking, reachable by every process that can see the containing directory. A server-based engine would need a listening socket, which §114 forbids in unauthenticated form and which would add a process to the model. |
| Durability across UI crash, service restart, worker restart, reboot and network loss (§65). | Crash-consistent commits with an explicitly selectable durability level (section 2.4). |
| 100,000 metadata records and beyond (§225). | Indexed queries over that row count are unremarkable; the scale risk is query shape, not engine capability. |
| Corruption detection (§156). | Built-in integrity checking, and a documented distinct error condition for a damaged file, so damage is *detected* rather than silently mis-read. |
| Snapshots (§156). | An online backup mechanism that produces a consistent copy of a live database without stopping writers. |
| Embeddability in Mode A (§7, §10). | The Runtime is embedded in host applications that must not acquire a service dependency. |

**What would displace it.** SQLite stops being the right answer if the store must be reachable from more than one machine, if a single writer becomes a throughput ceiling under real concurrency, or if the access layer chosen on top of it (section 2.7) proves unable to run safely across an application and an app extension simultaneously. None of those has been measured, because nothing has been built. Displacement would be an ADR under D-008, not a quiet substitution.

**No estate precedent was found to lift.** The verified survey was read-only, over specific repositories at specific revisions, and found no foundation in any of them for the durable handoff §19 describes: the most mature Apple codebase performs uploads as an in-process task with no job store, no identifier handoff and no agent. What exists beyond the surveyed repositories is unknown; there is nothing there to reuse. Every part of this is new work, so the design cannot be validated against a sibling implementation and must be validated by the test programme in [`TESTING.md`](TESTING.md) instead.

### 2.2 Journal mode, and what "WAL where appropriate" means

Write-ahead logging is the right default for CloudMapped's process model — one writer, several concurrent readers, a File Provider extension that reads far more often than it writes — but "where appropriate" is doing real work in §154's sentence, and the constraints must be written down before a pragma is chosen.

| Constraint | Consequence for CloudMapped |
| --- | --- |
| WAL requires an auxiliary shared-memory file alongside the database, and every participating process must be able to create and map it **in the same directory**. | The store cannot live in a location one process can read but not write, and it cannot be reached by copying the database file alone. This is the mechanical reason the store's location is constrained by **OG-6** (section 3.5). |
| WAL is documented as unreliable on some network filesystems. | The store must never be placed on a network volume, a removable volume, or — critically — inside a folder that CloudMapped or any other synchronisation product is synchronising. Section 3.5 makes this a hard exclusion. |
| The write-ahead log grows until it is checkpointed, and a long-lived reader can prevent checkpointing. | Checkpoint policy is explicit and monitored, not left to the default. A File Provider enumeration that holds a read transaction open for the duration of a large listing is exactly the shape that causes unbounded log growth, so long reads must be chunked. |
| Read-only processes still need write access to the auxiliary files. | A component that is conceptually a reader is not, in filesystem terms, a reader. Any entitlement or container design that grants one process read-only access to the store will fail at runtime rather than at build time. |

Where a store is genuinely single-process and small — a discardable cache written only by the Runtime that owns it — WAL buys nothing and the simpler rollback journal is acceptable. The decision is per store, recorded in the schema, and justified.

### 2.3 Transactions

| Rule | Reason |
| --- | --- |
| **One user-meaningful change is one transaction.** A job submission that writes a job row, its operations and its provenance either lands entirely or not at all. | A partially written job is exactly the semantically-inconsistent damage class in section 4.2, self-inflicted. |
| **No transaction is ever held across network input or output.** Not across a provider call, not across an IPC round trip, not across a user prompt. | A write transaction held across a provider timeout blocks every other writer for the timeout's duration and holds the write-ahead log open. This is the single most common way a working store becomes an apparently hung application. |
| **No transaction is held across a filesystem operation on user data.** Staging writes, quarantine moves and local reads happen outside the transaction; only their recorded outcomes are inside it. | The same reasoning, plus: a slow or unresponsive volume must not be able to lock the catalogue. |
| **Referential integrity is enforced by the engine, not by convention.** Foreign keys are enabled on every connection — in SQLite this is a per-connection setting and is off by default, so it is a connection-setup obligation and a test assertion, not a schema property. | Orphaned rows are the commonest form of the damage in section 4.2, and they are cheap to prevent and expensive to diagnose. |
| **Every writer sets a busy timeout, and lock contention is a normal condition rather than an error.** | "Database is locked" is one of §170's required fault-injection cases. A build that treats it as corruption will quarantine a healthy store. |
| **Writers are idempotent under replay.** Re-running a recovery pass, or re-applying a journal entry whose commit outcome is unknown, must converge to the same state. | Recovery re-runs. If recovery is not idempotent, a crash during recovery compounds rather than resolves. |

### 2.4 Durability is derived, not chosen for taste

[`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 3.3 rule 1 requires write-ahead intent: the journal records what is about to be attempted *before* the attempt, so that after any crash at most one operation per job has an unknown outcome and that operation is identifiable by name. That requirement dictates the durability setting rather than the other way round.

- In write-ahead logging mode, the relaxed synchronisation setting can lose the most recent committed transactions on power loss or operating-system crash without corrupting the file. For a discardable cache that is an entirely acceptable trade.
- For the journal it is not, because the transaction that may be lost is precisely the intent record for the operation that was in flight. Losing it converts "one identifiable ambiguous operation" into "an operation CloudMapped has no record of attempting", which is the state §66 exists to prevent.

**Therefore:** the journal store commits intent records with full synchronisation. If a future measurement shows that cost to be unacceptable, the alternative is not a weaker setting — it is a recovery design that assumes the last intent record may be absent and reconciles the destination unconditionally on every recovery pass. Either answer is defensible; silently taking the faster setting while keeping the recovery design that assumes the stronger one is not.

### 2.5 Corruption handling at the engine level

| Obligation | Detail |
| --- | --- |
| **Detect, do not stumble.** | Integrity is checked on a schedule and always after an unclean shutdown, a restore, a migration and any engine-reported damage. A quick structural check is appropriate for routine startup; the full check is appropriate for the slower, deliberate paths. |
| **Stop writing on suspicion.** | The first engine-reported damage puts the store into a no-write state immediately. Continuing to write to a damaged file destroys evidence and can extend the damage. |
| **Preserve the damaged file.** | The damaged database is copied aside intact, with its auxiliary files, before any repair, restore or rebuild is attempted. It is never repaired in place first and copied afterwards. Diagnosis of what went wrong is impossible without it, and a rebuild that turns out to be wrong is only reversible if the original survives. |
| **Never use a salvage tool as an automatic path.** | Recovering rows from a damaged file is a diagnostic activity performed with the user's knowledge, not a startup behaviour. Salvaged rows have unknown provenance and must never be treated as authoritative belief. |
| **Damage is a first-class user-visible state**, with an explanation (§83) and a described consequence. | "CloudMapped is rebuilding its catalogue; synchronisation that can delete is paused until it completes" is honest. A silent rebuild is not, because the user cannot tell a rebuild from normal operation and may act on incomplete information. |
| **Damage is journalled as an event**, including what was preserved, what was restored and what was rebuilt. | §82 activity history and §162 diagnostics both need it, and a recurring corruption pattern is only visible in aggregate. |

### 2.6 Schema versions

Every store carries its own schema version. The version is a property of the store, not of the product.

[`ARCHITECTURE.md`](ARCHITECTURE.md) section 3.4 names four independent version axes — product, runtime, integration protocol and provider specification — and requires that they are not coupled. **This document adds two more, on the same terms:**

| Axis | Meaning | Coupled to |
| --- | --- | --- |
| **Store schema version** | The shape of a persistent store's tables and indexes. One per store. | Nothing. A runtime release may ship with no schema change at all. |
| **Configuration document schema version** | The shape of a serialised configuration document, per family (section 5). | Nothing, and specifically not to the store schema — a job document's format and the jobs table's shape change for different reasons. |

Rules:

- A build declares, per store, the **range** of schema versions it can open. Ranges make a shared store across an application, an agent, a service and an extension possible during a staged upgrade; a single pinned number does not.
- **A build never opens a store whose schema version exceeds its supported range.** It refuses, explains, and does not migrate downward. Downward migration means deleting data written by a newer build in order to make the file readable by an older one, which is a destructive guess by another name.
- The version is stored where it can be read without understanding the rest of the schema, so that a build too old to read the store can still say precisely *how much* too old it is.

### 2.7 Migrations

| Rule | Reason |
| --- | --- |
| **Forward-only, numbered, contiguous, and recorded in a table** — number, description, applied-at timestamp, and the build identifier that applied it. | The version pragma alone gives the current number and no history. When a store is damaged three months later, the history is what identifies the migration that introduced the defect. |
| **A verified snapshot is taken before every migration, and retained** for a defined window afterwards. Verified means integrity-checked *after* copying — an unverified copy of an already-damaged file is not a snapshot. | A migration is the one routine operation that rewrites the whole store. It is also the operation `git revert` cannot undo. |
| **Each migration is a single transaction** wherever the engine permits schema changes to be transactional. A failed migration leaves the store at its previous version, openable. | A half-migrated store is unopenable by both the old and the new build. |
| **Fresh-create equals migrate-from-one.** A store created fresh at version N must be schema-identical to a version-1 store migrated forward to N. This is an automated test, run on every change. | Divergence between the two paths is invisible until a user who upgraded and a user who installed fresh behave differently, which is the hardest class of bug to reproduce. |
| **Data migrations are tested against realistic and adversarial fixtures**, including the scale cases in §225 and rows containing the Unicode, filename and numeric-boundary content §171 requires. | A migration that works on ten rows and fails on a filename containing a combining sequence will be discovered in production. |
| **Migrations are reversible in effect or explicitly declared irreversible.** An irreversible migration requires the snapshot to be retained for a stated period and the user to be told. | Honest irreversibility is acceptable; undeclared irreversibility is not. |
| **Extensions and helpers must not migrate.** Exactly one component is permitted to run migrations — the process that owns the store — and every other participant waits, or refuses to open, until the version is in its supported range. | A File Provider extension launched by the system during an upgrade must not race the Agent into a schema change. This is a real macOS sequencing hazard, not a theoretical one. |

The project's binding process constraints apply on top of these. The dev-team Migration Plan Gate recorded in the grounding survey requires plan approval before code moves, characterisation tests green first, one coherent revertible slice per commit, and a disposable database target by default; a live datastore requires explicit confirmation plus a verified backup, on the stated grounds that *"git revert undoes code, it does not undo data."*

**Open point, not settled here:** which access layer sits on top of SQLite — the C interface directly, a Swift wrapper library, or an Apple object-graph framework — is not chosen by this document. It is a real decision with consequences for cross-process behaviour and for §105's third-party registry and §218's dependency policy, and it belongs in an ADR with the multi-process and app-extension constraints in section 2.2 as its acceptance criteria.

---

## 3. Entities (§155)

### 3.1 The entity set

§155 lists seventeen candidate entities. Each is described below with what it holds and what it is for. Table names are given in the form later schema work should use; where §155's wording and [`ARCHITECTURE.md`](ARCHITECTURE.md)'s type vocabulary differ, the vocabulary wins and the mapping is stated.

| §155 entity | Table | Holds | Notes |
| --- | --- | --- | --- |
| users | `users` | The local identity a device's data is scoped to: a stable identifier, display name, and the CloudMapped account reference where one exists (§139). | Not an authentication record and not a credential. Its purpose is multi-user isolation (§113): one operating-system user's jobs, endpoints and grants must never be visible to another's. |
| devices | `devices` | Device identity (§92): stable device identifier, display name, platform, the runtime version last seen, and enrolment state for future device-to-device sync (§91). | Populated for the local device from day one even though device sync is a later stage, because job provenance (§113) and receipts (§20) need to name the device that acted. |
| client applications | `client_applications` | §21 identity: client identifier, display name, publisher, version, negotiated `IntegrationProtocolVersion`, first seen, last seen. | The authenticated identity of a consuming process. The ability to open a socket is not identity (§21), so this table records what was *verified*, alongside how it was verified. |
| endpoint grants | `endpoint_grants` | An `EndpointGrant`: which `ClientApplication` may use which `Endpoint`, which `ClientScope` values it holds, who granted it, when, and its expiry. | **Revoked grants are retained, not deleted** — an audit trail of what was permitted when a transfer ran is worth more than a tidy table. |
| provider connections | `account_connections` | An `AccountConnection`: provider identifier, account identity as the provider reports it, display label, connection state, the `CredentialReference` handle, and when it was last successfully used. | §155's "provider connections" is [`ENDPOINTS.md`](ENDPOINTS.md)'s `AccountConnection`. **Never any secret material** — only the handle (§24, §255). |
| endpoints | `endpoints` | An `Endpoint` (§30): type, coordinates, container, base path, the connection it resolves through, ownership (shared or application-private, §23), and enabled state. | The addressable source or destination. Application-private and shared endpoints are distinguished here, not by convention elsewhere. |
| remote items | `remote_items` | The identity tuple from [`ENDPOINTS.md`](ENDPOINTS.md) section 10.2: CloudMapped item identifier, provider, connection, remote identifier, logical item, parent, and checksum state. | **The path is not a column that anything joins on.** It is derived from the parent chain and used for display and addressing only (§73). |
| sync anchors | `sync_anchors` | Per endpoint and per sync relationship: the provider's delta cursor or change token, the File Provider sync anchor, when each was obtained, and the last point at which the anchor was *proved* to correspond to observed state. | An anchor advanced past a change that was never observed is silent data loss. Advancement is journalled with the evidence that authorised it. |
| content versions | `content_versions` | `ContentVersion` records: the identity of an item's bytes at a point in time, its size, the validators observed with it, and how each validator was learned. | Versioned independently of metadata because the File Provider requires the two to be separable (§44) and because conflating them re-uploads gigabytes when a tag changes ([`SYNC_MODEL.md`](SYNC_MODEL.md) section 4, rung 2). |
| metadata versions | `metadata_versions` | `MetadataVersion` records: the identity of an item's metadata at a point in time, and the attributes it covers. | Same independence rule, from the other side. |
| transfers | `transfer_jobs`, `transfer_operations`, `job_leases`, `transfer_receipts` | The durable journal ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 3): jobs in one of §65's fourteen states, the operations within them with attempt numbers and outcomes, the single-writer lease, and the `TransferReceipt` written at commit. | §155's single "transfers" entity is four tables because they have four different retention, privacy and durability profiles — and because rule 5 of `TRANSFER_MODEL.md` section 3.3 requires the receipt to be separate from the journal. |
| sync jobs | `sync_jobs` | A sync relationship: source and destination endpoints, sync type (§76), selective-sync rule set (§77), schedule (§58), profile references, enabled state, and last successful pass. | A sync job *produces* transfer jobs; it is not itself one. Conflating them makes a paused sync indistinguishable from a paused file. |
| conflicts | `conflicts` | Detected conflicts (§78): the two identities involved, the class, when detected, what was done, and where any conflict copy was placed. | Retained after resolution. A user who finds an unexpected duplicate file six weeks later needs to be able to find out why it exists. |
| profiles | `profiles` | Transfer profiles (§56), bandwidth profiles (§57), schedules (§58), security profiles (§175) and accessibility profiles (§136), each as a versioned configuration document (section 5). | Stored as documents rather than exploded into columns, because they are user-editable, exportable (§158) and versioned on their own axis. |
| policy | `policy_snapshots` | The last-known-good `RemotePolicy` snapshot (§148): the payload as received, its validation evidence, when it was fetched, and which compiled defaults it narrowed. | Sticky and without expiry, on the reasoning [`ARCHITECTURE.md`](ARCHITECTURE.md) section 5.2 records: an expiring cache turns a deliberate kill switch into a timer. **Stored as received, never as interpreted** (§147). Whether it can be validated at all is **OG-2**. |
| entitlement cache | `entitlement_snapshots` | Validated offline entitlement snapshots (§144): what was granted, to whom, when it was validated, and the evidence. | A temporary licensing outage must not make already-authorised storage inaccessible (§144). This table is what makes that true. Distinct from policy (§146) and never merged with it. |
| history | `activity_history` | §82 activity: transfers, sync passes, conflicts, deletions and their mechanism ([`SYNC_MODEL.md`](SYNC_MODEL.md) section 8), policy and entitlement changes, and recovery events. | Append-only, denormalised deliberately so that it survives the deletion of the rows it describes, and redacted at write time (§161) rather than at read time. |

The two workable estate patterns worth reusing here, both from the verified survey: a sibling's sticky on-disk policy cache written atomically with a checksum companion file and no expiry, which is the right shape for `policy_snapshots` and `entitlement_snapshots`; and a sibling's integrity module implementing hash-before, mutate, hash-after with an atomic rename, which is the right shape for every configuration document write in section 5.

### 3.2 Durability class — the classification recovery depends on

This is the most load-bearing table in the document. Section 4 does nothing except apply it.

| Class | Tables | If lost | Recovery route |
| --- | --- | --- | --- |
| **A — Irreplaceable** | `transfer_jobs`, `transfer_operations`, `transfer_receipts`, `job_leases`, `conflicts` | CloudMapped no longer knows what it was doing or what it did. Outstanding provider-side effects — multipart sessions, staging objects — become unattributable and cannot be safely aborted, because CloudMapped can no longer prove which are its own. | Snapshot restore only. Cannot be rebuilt from any external source. Loss forces degraded mode (section 4.7). |
| **B — Configuration** | `users`, `devices`, `client_applications`, `endpoints`, `account_connections`, `endpoint_grants`, `sync_jobs`, `profiles` | The user's setup is gone. No user data is lost, but re-authorisation and reconfiguration are required, and grants must be re-granted rather than inferred. | Snapshot restore; failing that, user re-entry, assisted by any non-secret export (§158). **Never inferred from provider state** — a connection CloudMapped can see is not a connection the user authorised. |
| **C — Rebuildable belief** | `remote_items`, `content_versions`, `metadata_versions`, `sync_anchors` | CloudMapped's picture of remote reality is gone. Change detection degrades from rungs 1 and 2 of the comparison ladder to expensive rungs 3 to 6 ([`SYNC_MODEL.md`](SYNC_MODEL.md) section 4). | Rebuild by relisting providers, then provider reconciliation (sections 4.5 and 4.6). **A rebuilt row records that it is rebuilt**, and a rebuilt anchor starts from a full enumeration, never from a preserved cursor. |
| **D — Discardable** | `policy_snapshots`, `entitlement_snapshots`, cached provider manifests, the local checksum cache | Nothing is lost that matters. | Discard and refetch or recompute. **With one asymmetry:** discarding an entitlement snapshot while offline can make authorised storage inaccessible, which §144 forbids — so these are discarded only when they cannot be read, and a discard is journalled and surfaced. |
| **E — Append-only record** | `activity_history` | Historical visibility is reduced. | Not rebuilt. Gaps are shown as gaps. A history that silently reconstructs itself is worse than one with an honest hole in it. |

**Class A is the reason snapshots are mandatory rather than a nicety**, and the reason section 4.7's degraded mode exists at all. Every other class has a route back.

### 3.3 Relationships

```text
  users ─────┬──< devices
             │
             ├──< account_connections ───< endpoints ──┬──< remote_items ──┬──< content_versions
             │         (provider,                      │        (tree, via │
             │          CredentialReference)           │     parent_item_id)└──< metadata_versions
             │                                         │
             │                                         ├──< sync_anchors
             │                                         │
             │                                         └──< endpoint_grants >── client_applications
             │
             └──< sync_jobs ──┬──< transfer_jobs ──┬──< transfer_operations
                   (source +  │   (§65 states)     ├──── job_leases     (one live lease per job)
                    dest ──▶  │                    └──── transfer_receipts (1:1, only on committed)
                    endpoints)│
                              └──< conflicts

  profiles ─────────▶ referenced by sync_jobs and transfer_jobs (not owned by them)
  policy_snapshots, entitlement_snapshots ── scoped to user/device, referenced by nothing
  activity_history ── append-only, denormalised, references nothing by foreign key
```

The relationships that carry real design weight:

| Relationship | Why it matters |
| --- | --- |
| `remote_items` → `endpoints` → `account_connections` | This chain is what makes the same remote identifier under two accounts two different items. Collapsing it — a singleton account model, or a provider column on the item — destroys multi-account support (§42) and is unrecoverable once data exists. |
| `remote_items` self-reference via parent | The hierarchy is by identity, not by path. A rename is one metadata event on one identity, not a delete and a create ([`ENDPOINTS.md`](ENDPOINTS.md) section 10.3). |
| `content_versions` and `metadata_versions` as siblings, both under `remote_items` | Independent versioning is a File Provider requirement (§44) and a cost requirement (§72). Two tables, not two columns on one. |
| `sync_jobs` → `transfer_jobs`, one to many | A sync pass creates transfer jobs; the transfer journal is the same journal for both, so recovery has one implementation rather than two. |
| `transfer_jobs` → `transfer_receipts`, one to one, only on `committed` | A receipt exists if and only if the job committed. This is checkable and is a §156 consistency assertion (section 4.2). |
| `job_leases`, one live lease per job | Rule 4 of [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 3.3 — a job is executed by exactly one process. Two live leases is corruption, not contention. |
| `endpoint_grants` as a join with attributes, retaining revoked rows | Grants are auditable and revocable, and a receipt written six months ago must remain explainable. |
| `activity_history` with no foreign keys | It must survive the deletion of everything it describes. Foreign keys would either block those deletions or cascade the history away. |

### 3.4 What is deliberately absent

| Not stored | Where it lives instead | Rule |
| --- | --- | --- |
| Passwords, tokens, keys, secrets of any kind. | The operating-system credential store. The database holds a `CredentialReference` handle only. | §160, §255, [`ENDPOINTS.md`](ENDPOINTS.md) section 7. Non-negotiable. |
| Encryption key material, wrapped or unwrapped. | The key hierarchy of §95, out of scope for this document. | A database backup must never be a key backup. |
| Signed or presigned URLs beyond their operational lifetime. | Held in memory for the operation, journalled by reference and expiry only. | **A presigned URL is a credential.** Journalling one in full turns the journal — and any export or diagnostic package built from it — into a secret store. |
| File content. | The filesystem, staging area or quarantine, referenced by path and identity. | Content in the catalogue would make snapshots unbounded and would put user data in a diagnostic package. |
| Behavioural analytics. | Nowhere. Not collected by default (§164). | Diagnostics are user-initiated and redacted (§162, §163). |
| Interpreted remote policy. | `policy_snapshots` holds the payload as received; interpretation happens at evaluation time against a fixed schema. | §147 — the moment a stored, pre-interpreted policy drives behaviour, the schema boundary that keeps policy from being a command channel has moved into the database. |

### 3.5 Where the stores live

| Constraint | Status |
| --- | --- |
| The Agent, the Background Transfer Service and the sandboxed File Provider extension must all reach one consistent view, with write access to the auxiliary files (section 2.2). On macOS that means a shared container. | **Blocked by OG-6.** The App Group identifier shared with MeedyaConverter is case-sensitive at codesign time, the estate already carries two bundle identifiers differing only by case, and it must be agreed with that repository before either side signs. This document does not choose one. |
| An embedded Runtime inside a third-party-hosted process (Mode A) may have no access to that container at all. | Mode A must therefore be able to run against a store private to the host application, and the design must not assume a single global store. What such a runtime can and cannot see across the boundary is a design task, downstream of **OG-6**. |
| The store must never live on a network volume, a removable volume, or inside any folder being synchronised by CloudMapped or any other product. | Hard exclusion, from section 2.2 and from §172: a live database is not safely synchronisable, and CloudMapped synchronising its own store would be the first instance of that failure. CloudMapped's own store paths are excluded from every sync set by construction, not by a default the user can accidentally undo. |
| Staging and quarantine must not live anywhere the operating system may clear between boots. | Required by [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 3.4 for reboot recovery to be possible at all. |
| Runtime databases are excluded from version control. | Already in force: the repository's `.gitignore` was hardened per §204 to cover build products, secrets, signing material, runtime databases, diagnostics and partial transfer state. |

---

## 4. Recovery (§156)

### 4.1 The hard rule, as review criteria

§156 is four words of requirement and four words of remedy. Expanded into things a reviewer can check:

| Rule | What violating it looks like |
| --- | --- |
| **A missing row is never a deletion.** | A rebuild that finds no local record for a remote item and deletes the remote item. A rebuild that finds no remote item for a local record and deletes the local file. Both are destructive guesses; both are plausible-looking code. |
| **A short listing is never a deletion.** | Provider pagination truncated by an error, or eventual consistency omitting a just-written item, interpreted as absence. This is the failure `EventuallyConsistentProvider` exists to catch ([`PROVIDER_CONFORMANCE.md`](PROVIDER_CONFORMANCE.md) section 4.2). |
| **Nothing destructive runs while the store is untrusted.** | Any sync type that can delete continues during a rebuild. `MIRROR` running against a half-rebuilt catalogue is the worst case this product has. |
| **The damaged store is preserved before anything else happens.** | Repair-in-place, then a copy. |
| **Rebuilt state is labelled as rebuilt.** | A rebuilt row indistinguishable from an observed one, so that later logic trusts it as evidence. |
| **Recovery produces "unknown", never "deleted".** | The absence of information recorded as the presence of a negative fact. |
| **The user is told, in terms of consequence.** | A silent rebuild. A progress bar with no statement of what is suspended and why (§83). |

### 4.2 Damage classes

Not all damage is the same, and the response differs.

| Class | How it is detected | Response |
| --- | --- | --- |
| **1. Torn trailing write after a crash** | The engine discards an incomplete final transaction on open; the journal's own rule 3 requires a torn trailing record to be discardable without invalidating earlier records. | **Normal, expected, not corruption.** Proceed to ordinary crash recovery ([`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 9). Distinguishing this from real damage matters, because treating it as corruption would make every unclean shutdown trigger a rebuild. |
| **2. Structural corruption** | Engine-reported damage, or a failed integrity check. | Sections 4.3 to 4.6 in order: preserve, restore, rebuild, reconcile. |
| **3. Semantic inconsistency in a structurally sound store** | Consistency assertions run on startup and after recovery: a job in `transferring` with no operations; a `committed` job with no receipt; two live leases on one job; an orphaned item whose endpoint no longer exists; a content version referencing a missing item; an anchor newer than any observation that justified it. | Quarantine the inconsistent rows rather than deleting them, mark the affected jobs for reconciliation, and treat the affected class-C rows as if they had been lost. Never "fix" an inconsistency by choosing whichever side looks more plausible. |
| **4. Divergence from provider reality** | Reconciliation (section 4.6) finds the store and the provider disagree. | **Not corruption at all.** The store was right when it was written and the world changed, or another client acted. It is resolved by the sync model's conflict rules ([`SYNC_MODEL.md`](SYNC_MODEL.md) section 6), not by the recovery path. Confusing the two produces conflict handling that deletes. |
| **5. Version out of range** | The store's schema version is above the build's supported range. | Refuse to open, explain precisely, do not migrate downward (section 2.6). This is not damage and must not enter the recovery path. |

### 4.3 Snapshots

| Property | Requirement |
| --- | --- |
| **Mechanism** | The engine's own consistent online backup, producing a copy of a live store without stopping writers. Never a file copy of a live database, which can capture a torn state and is not a snapshot at all. |
| **Verification** | Every snapshot is integrity-checked *after* creation, and only then recorded as a snapshot. An unverified copy of a store that was already damaged is worse than no snapshot, because it will be trusted. |
| **When** | Before every migration (mandatory, section 2.7); before every rebuild; on a schedule; and before any operation the design classifies as structurally risky. |
| **Retention** | Several generations, so that damage that went undetected for a while is still recoverable from a snapshot predating it. A single most-recent snapshot is defeated by exactly the failure mode it should cover. |
| **Content** | Snapshots contain no secret material, because the store does not (section 3.4). A snapshot is therefore safe to retain locally without being a credential store — but it does contain endpoint coordinates, item names and structure, which are private, so it is protected with the same file protections as the store. |
| **What a snapshot is not** | A user backup, and not a substitute for one. Snapshots protect CloudMapped's metadata; they protect no user file. Any interface presenting them must say so, because §172's warning applies to CloudMapped's own store as much as to anyone else's. |

### 4.4 Recovery

Recovery is the ordered ladder. Each rung is attempted only when the one above is unavailable, and each rung is journalled with what it did.

```text
  1  DETECT      integrity check fails, or the engine reports damage
        ↓
  2  STOP        no further writes; all destructive operations suspended
        ↓
  3  PRESERVE    copy the damaged store and its auxiliary files aside, intact
        ↓
  4  RESTORE     open the most recent verified snapshot
        ↓        (class A and B are recovered here or not at all)
  5  REBUILD     reconstruct class C from provider and local enumeration
        ↓
  6  RECONCILE   compare rebuilt belief against provider reality
        ↓
  7  RESUME      leave degraded mode only when 4–6 completed without unresolved unknowns
```

- **Rung 4 is where class A either survives or does not.** If no verified snapshot restores, the journal is gone, and section 4.7 applies for as long as any outstanding provider-side effect remains unattributable.
- **Rung 5 never runs against a store that rung 4 partially restored** without first re-running the consistency assertions from damage class 3. A partially restored store is a semantically inconsistent store.
- **Rung 7 is a decision, not a timeout.** Unresolved unknowns keep destructive operations suspended indefinitely, and that is the correct behaviour. Waiting for a user's answer is not a failure state.

### 4.5 Rebuild

Rebuild reconstructs class C — items, content versions, metadata versions and anchors — by enumerating what actually exists.

| Rule | Detail |
| --- | --- |
| **Rebuild is enumeration, not inference.** | Every rebuilt row corresponds to something observed in a provider listing or a local scan during this rebuild. Nothing is carried over from a damaged store, and nothing is deduced from a receipt. |
| **Anchors start from zero.** | A rebuilt `sync_anchors` row begins with a full enumeration. A preserved delta cursor applied to a rebuilt catalogue would silently skip every change between the last observation and the damage, which is precisely the invisible data loss the anchor rules exist to prevent. |
| **Rebuilt rows are marked.** | Provenance is recorded: rebuilt, when, and from which enumeration. Downstream logic that requires observed evidence — verification, conflict detection, destructive-change assessment — must be able to tell the difference. |
| **Rebuild reconstructs identity where it can and records absence where it cannot.** | A provider with stable remote identifiers rebuilds cleanly. A provider without them cannot have its prior CloudMapped item identities re-derived, and the rebuild records that the identity is new rather than inventing continuity with a previous one. |
| **Rebuild is resumable and idempotent.** | A rebuild interrupted at 60,000 of 100,000 items resumes; re-running it converges. §225's scale cases and §169's crash cases both apply to the rebuild path itself, not only to transfers. |
| **Rebuild deletes nothing, anywhere.** | Not remote items, not local files, not quarantine, not staging. The only rows it removes are class-C rows it is replacing wholesale, and only after the replacement set is complete. |

The closest reusable shape in the estate is a sibling's retry planner and manifest model — write a manifest of intended state, scan the destination, compute the delta, and re-request only what is missing. That is the correct rebuild posture: state intent, observe reality, compute the difference, and act only on the difference.

### 4.6 Provider reconciliation

Reconciliation is the comparison between rebuilt belief and provider reality, and it produces classifications, not actions.

| Finding | Classification | Permitted action |
| --- | --- | --- |
| Present locally and remotely, versions agree. | Consistent. | Adopt. |
| Present locally and remotely, versions disagree. | Divergent. | Defer to the conflict rules ([`SYNC_MODEL.md`](SYNC_MODEL.md) section 6). **Never resolve by recency during recovery** — a rebuilt timestamp is not evidence of ordering. |
| Present remotely, absent locally. | New to CloudMapped's knowledge. | Adopt as a newly observed item. Note that this is indistinguishable from an item CloudMapped previously knew and lost, which is exactly why it must not trigger a download-and-delete-elsewhere decision. |
| Present locally, absent remotely. | **Unknown, never deleted.** | Record as unresolved. Suspend any operation that would propagate the absence. Surface it. It may mean the item was deleted elsewhere, that the listing was incomplete, that the provider is eventually consistent, or that authorisation narrowed. Four causes, one of which is benign, and no way to tell them apart from a listing. |
| An outstanding provider-side artefact — an open multipart session, a staging object — that CloudMapped can attribute to a journalled job. | Owned. | Abort or adopt per [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) section 9. |
| An outstanding provider-side artefact CloudMapped cannot attribute, because the journal was lost. | **Not CloudMapped's to touch.** | Report. Never abort by name pattern; another tool's artefact may match. This is a concrete cost of losing class A and a reason snapshots matter. |

Reconciliation runs against the provider's authoritative listing, honours rate limits through the central limiter (§39), and is itself subject to eventual-consistency hazards — so a single short listing is never sufficient evidence for the "absent remotely" classification, and the design must state how many independent observations, over what interval, constitute evidence. That threshold is not chosen here.

### 4.7 Degraded mode

Degraded mode is what CloudMapped does when it cannot vouch for its own store.

| Aspect | Behaviour |
| --- | --- |
| **Entered when** | Class A is lost and not restorable; or reconciliation has unresolved unknowns; or the store is in the no-write state of section 2.5. |
| **Permitted** | Reading. Listing. Downloading. Transfers that create new items and delete nothing. Diagnostics. Export (§158). |
| **Suspended** | Every sync type that can delete; delayed deletes pending in the journal; quarantine expiry; automatic conflict resolution; anchor advancement; any "delete local after verified transfer" behaviour. |
| **Visible** | A persistent, explained state (§83) naming what is suspended and what would clear it. Not a transient notification. |
| **Left when** | The recovery ladder completes without unresolved unknowns — a decision, never a timer. |
| **Recorded** | Entry, every suspended operation, and exit are all in `activity_history`, so that a user asking "why did nothing sync last Tuesday" gets an answer. |

---

## 5. Configuration schemas (§157)

### 5.1 The six families

§157 names six things that must be versioned and validated. They are genuinely different, and treating them as one format would couple release cycles that must stay independent.

| Family | What it covers | Versioned by | Where it lives |
| --- | --- | --- | --- |
| **Provider config** | The persisted, user- or operator-settable configuration attached to a configured provider: whatever the `ProviderManifest` declares configurable — region, service endpoint, addressing style, preferred part size. | Its own document schema version. | The store, and exportable (§158). |
| **Profiles** | Transfer (§56), bandwidth (§57), schedule (§58), security (§175) and accessibility (§136) profiles. | Its own, per profile kind. | `profiles`, and exportable. |
| **Jobs** | Serialised transfer and sync job definitions. §177 requires these to be serialisable, versioned, exportable and portable, and this family is how that requirement is met. | Its own. | The store, and exportable. |
| **Endpoint config** | `Endpoint` coordinates and the non-secret half of an `AccountConnection`. | Its own. | The store, and exportable with credential *requirements* rather than credentials. |
| **Integration messages** | The wire messages of the integration protocol between a consumer and a runtime. | **`IntegrationProtocolVersion`** — negotiated from an overlapping supported range (§14), not a stored document version. | In flight only. Never persisted as a message. |
| **Export format** | The envelope of a §158 export: what it contains, what it deliberately omits, which build produced it. | Its own. | The exported file. |

Three of these are distinct from things they are easily confused with, and the distinction is load-bearing: provider config is not the `ProviderManifest` (code-supplied, §32) and not `ProviderPolicy` (resolved limits, §37–§39); a job document is not a `TransferJob` row (the document is the definition, the row is the execution record); and integration messages are negotiated rather than stored, so they are the one family where an incompatible version produces a failed negotiation rather than a refused document.

### 5.2 Versioning rules

| Rule | Detail |
| --- | --- |
| **Every document carries its version explicitly**, in a position readable without parsing the rest. | A document whose version can only be determined by successfully parsing it cannot fail safely, because the failure and the version detection are the same operation. |
| **Two components: compatible and additive.** | An additive change adds optional fields and may not change the meaning of an existing one. A compatible-breaking change alters or removes meaning. |
| **Unknown fields within a known compatible version are preserved on round-trip, not dropped.** | An older build that reads, edits and rewrites a document written by a newer one must not silently delete the newer build's settings. This is the single commonest way configuration is lost, and preservation is the fix. |
| **An unknown compatible version is refused** (section 5.4). | Not coerced to the nearest known one, not parsed opportunistically. |
| **Version numbers are never inferred from the presence or absence of fields.** | Field-sniffing produces a parser that appears to work until two versions happen to share a field set. |
| **Document versions are independent of every other version axis** (section 2.6). | A runtime release with no format change bumps nothing. |

### 5.3 Validation

Validation is three stages, and stops at the first failure with a message that names the field and the reason (§83).

| Stage | Checks | Example failure |
| --- | --- | --- |
| **1. Structural** | Version present and supported; document well-formed; required fields present; types correct; values within declared ranges; no unexpected structural nesting. | A part-size field carrying a string. |
| **2. Semantic** | Internal consistency: referenced profiles exist, a schedule's window is coherent, a selective-sync rule set parses under the specified dialect, a bandwidth ceiling is not below a floor. | A job whose source and destination endpoints are the same endpoint. |
| **3. Capability and policy** | The document's requirements against `EffectiveCapability` ([`CAPABILITY_MODEL.md`](CAPABILITY_MODEL.md)) and `ProviderPolicy` limits, plus §176's pre-execution checks — source, destination, credentials, policy, entitlement, quota, route, service permission and encryption keys. | A job requesting server-side copy on a provider that does not declare it. |

Stage 3 is deliberately separate because its answer changes over time while the document does not. A job that validates today may fail stage 3 tomorrow because a provider was disabled by policy or an entitlement expired — and that must present as an operational state (`waitingForPolicy`), not as an invalid document. Conflating them makes a policy change look like file corruption.

**Untrusted input is validated identically wherever it comes from.** A document read from disk, imported from an export, or received over the integration protocol gets the same validation. Remote filenames inside a document are never trusted (§160), and validation of a document is not authorisation to act on it.

### 5.4 Unknown incompatible versions fail safely

§157's closing requirement, expanded into rules:

1. **Refuse the whole document. Never partially apply it.** A half-applied configuration is a configuration nobody wrote and nobody can reproduce.
2. **Never rewrite a document this build does not fully understand** — not to normalise it, not to repair it, not as a side effect of touching an unrelated setting. Unknown version means read-only, and the original bytes are preserved byte-for-byte so that the build which wrote them can still read them.
3. **Never downgrade.** Rewriting a newer document in an older format deletes whatever the older format cannot express. That is a destructive guess, and §156's rule does not stop at the database file.
4. **Say what was found, what is supported, and what to do.** "Configuration invalid" is not an acceptable message. "This job was written by CloudMapped format version 4; this build supports up to version 3; update CloudMapped, or the job can be viewed but not run" is.
5. **Fail-safe is not fail-open.** The direction of the safe failure depends on what the document governs:

| Document governs | Unreadable resolves to | Reason |
| --- | --- | --- |
| Availability — feature flags, provider enablement | Last-known-good, then compiled defaults ([`ARCHITECTURE.md`](ARCHITECTURE.md) section 5.2) | An MWBM infrastructure outage must not break safe existing operations (§148). |
| Entitlement | Last validated snapshot (§144) | A licensing outage must not make already-authorised storage inaccessible. |
| **Security or safety constraints** — security profiles (§175), destructive-change thresholds (§79), safe-delete preference (§80), encryption requirements (§93) | **The compiled-safe default, never the permissive one, and never last-known-good if last-known-good was more permissive** | The failure mode of getting this backwards is a corrupted security profile silently disabling destructive-change protection. |
| A job or sync definition | Not runnable | An unreadable job must never run in a partially understood form. |

6. **A refused document is surfaced, not swallowed.** It appears in the interface and in diagnostics, with its version and its location. A configuration that vanishes because it could not be read is indistinguishable to the user from one CloudMapped deleted.

---

## 6. Configuration export (§158)

### 6.1 What is exportable, and what an export is for

§158 requires non-secret export of jobs, profiles, provider settings and preferences. Its purposes are migration to a new machine, backup of a setup, sharing a configuration with support (§162), and satisfying §177's portability requirement for job definitions.

| Exported | Included | Excluded and why |
| --- | --- | --- |
| **Jobs** | Definition, source and destination endpoint *references*, profile references, schedule, selective-sync rules, verification level, route preference. | Execution state, journal rows, receipts. An export is a definition, not a history. |
| **Profiles** | Transfer, bandwidth, schedule, security and accessibility profiles in full. | Nothing, unless a profile field is itself sensitive, in which case it is excluded by the allowlist (section 6.2). |
| **Provider settings** | Configurable manifest-declared settings. | Anything the manifest marks secret, and any field not on the allowlist. |
| **Preferences** | Application preferences. | Device identifiers beyond what the user is shown, and anything that identifies the user to a third party (§164). |
| **Endpoint config** | Type, coordinates, container, path, and a **credential requirement descriptor** — which provider, which account identity, which credential type is needed. | The `CredentialReference` handle value, which is meaningless on another machine and ambiguous on the same one; and every secret it points at. |

### 6.2 Redaction is by allowlist, and the allowlist fails closed

| Rule | Reason |
| --- | --- |
| **Export serialises from an explicit exportable projection.** Every field is classified exportable or not, and an unclassified field is **not exported** and fails the build's own structural test. | A denylist of sensitive field names is wrong the first time someone adds a field and forgets. Failing closed means the worst outcome of forgetting is an incomplete export, not a leaked secret. |
| **No secret material, in any encoding.** No passwords, tokens, keys, key identifiers that are themselves sensitive, or credential handles. | §255, §160. |
| **No signed or presigned URLs.** | A presigned URL *is* a credential, and it is the leak most likely to be classified as "just a URL" by whoever writes the exporter. It is called out separately for that reason. |
| **Endpoint coordinates are disclosed to the user before the file is written.** | An internal hostname or a private service endpoint is not a secret in the credential sense but is private information (§164, §174), and the user may be about to attach the file to a support ticket. |
| **The export states what it deliberately omits**, in the file, in a form a human can read. | An importer, and a user, must be able to tell the difference between "this setting was not exported" and "this setting was off". |
| **Deterministic ordering and stable formatting.** | Exports that diff cleanly are auditable; exports that reorder on every write are not. |
| **Redaction is tested, not reviewed.** A test exports a fully populated fixture whose secret values are known sentinels and asserts that no sentinel appears anywhere in the output — including in any nested structure, error message or comment. | This is the assertion that catches the leak a reader would not. See [`TESTING.md`](TESTING.md). |

### 6.3 Import

Import is not the inverse of export, because the things export omits have to come from somewhere.

1. **Validate** through all three stages of section 5.3, and refuse an unsupported export format version per section 5.4.
2. **Resolve credential requirements interactively.** Each descriptor becomes a prompt to authenticate or to select an existing `AccountConnection`. No credential is ever created by an import file.
3. **Re-grant, never infer.** Imported jobs referencing endpoints get new `EndpointGrant` rows created by the user's action on this machine. A grant is an authorisation, and an authorisation cannot be transported in a file (§22–§24).
4. **Dry-run before anything executes** (§81), using the real planner, so that the user sees what the imported configuration would do on *this* machine before it does it.
5. **Never overwrite silently.** An import colliding with existing configuration presents the collision; the safe default is to keep both, mirroring §78's conflict default.

### 6.4 Credentials require a separate secure migration design — which does not exist

§158's last sentence is a deferral, and this document honours it as one rather than quietly designing something.

**No secure credential migration design exists, and none is proposed here.** What such a design would have to address is recorded so that the gap is visible rather than forgotten:

- The key hierarchy §95 sketches — master key, wrapped keys, vault or account key, file key, recovery key, rotation, and future organisation recovery — none of which is designed.
- Authenticated encryption with reviewed algorithms and mature libraries, and no custom cryptography (§96).
- Whether credentials are device-bound or portable. The estate contains three incompatible documented patterns: a split model with device-only Keychain accessibility, a keychain-access-group model, and one that deliberately uses iCloud Keychain as a cross-device transport. These give opposite answers to "should this restore on a new Mac", and [`ENDPOINTS.md`](ENDPOINTS.md) open question 5 carries the same unresolved point.
- The §25 import case, which must read another application's split store without disturbing that application's own in-flight plaintext-to-Keychain migration — a live constraint recorded by the verified survey.
- The threat model (§159): an exported credential bundle is a high-value target, and its compromise is worse than the inconvenience it removes.

Until that design exists, credential-bearing export is not implemented, and the non-secret export in this section is not extended to approximate it. An export that "helpfully" includes a credential in a slightly obscured form is the failure this deferral exists to prevent.

---

## 7. What this document obliges the test programme to prove

Persistence claims are not provable by inspection. [`TESTING.md`](TESTING.md) carries the programme; the specific obligations arising here are:

| Claim | How it must be proved |
| --- | --- |
| Migrations are correct. | Fresh-create equals migrate-from-one, on every change; migration under §225 scale fixtures; migration interrupted mid-way leaves an openable store at the previous version. |
| The journal survives §65's five failure modes. | §169 crash testing at each journal state, asserting the §168 disposition, not asserting that nothing crashed. |
| Corruption never becomes deletion. | Deliberately damaged stores as fixtures — truncated, bit-flipped, semantically inconsistent — asserting that the recovery ladder runs, that destructive operations are suspended, and that no local or remote item is removed. |
| Rebuild and reconciliation are safe. | Rebuild against `EventuallyConsistentProvider`, asserting that a short listing never produces a deletion; rebuild interrupted and resumed; rebuild at 100,000 metadata records. |
| Database lock is handled. | §170's database-lock injection, asserting no data loss, no spurious corruption verdict, and no deadlock between the Agent, the Service and the extension. |
| Configuration fails safely. | Documents at unknown compatible versions, refused and preserved byte-for-byte; an older build reading a newer document and rewriting an unrelated field without dropping unknown fields; security documents resolving to compiled-safe rather than permissive. |
| Export leaks nothing. | The sentinel test in section 6.2, plus a structural test that an unclassified field fails the build. |

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | Where do the stores physically live, so that the Agent, the Background Transfer Service and the sandboxed File Provider extension share one view **with write access to the write-ahead auxiliary files**? On macOS this is an App Group container whose identifier is case-sensitive at codesign time and not yet agreed with MeedyaConverter. | **OG-6** | Section 3.5 entirely, and therefore whether write-ahead logging is usable at all in the multi-process configuration. The schema and the rules are correct wherever the store lands; the store cannot be created. |
| 2 | Does an embedded Runtime in Mode A share the CloudMapped store, keep a private one, or hold a partial view? A host application outside the App Group cannot reach the shared container. | — | Partly downstream of OG-6. It decides whether `sync_anchors` and `remote_items` are per-runtime or global, which is a schema-shaping question that cannot be deferred past first implementation. |
| 3 | Is a stored `RemotePolicy` snapshot validatable at all, and does §148's "validated" mean symmetric HMAC or an asymmetric signature over a versioned envelope? The intended backend's signing authenticates the channel rather than the policy author, and the richer capabilities exist only on an unmerged branch that also moves the production hostname. | **OG-2** | What the validation-evidence column of `policy_snapshots` can honestly contain. The table's shape and its sticky, no-expiry behaviour are unaffected. |
| 4 | Where do remotely overridden numeric limits live, and who owns their schema? The only available vehicle is an unschematised metadata blob CloudMapped alone would interpret, which is the vector §147 forbids. | **OG-3** | Whether a tier-3 override is ever persisted, and if so under which configuration schema family in section 5.1. |
| 5 | Does reboot recovery begin at boot or at interactive login? That depends on whether the Background Transfer Service is a per-user launchd agent or a system LaunchDaemon. A LaunchDaemon does not imply a PKG: on the macOS 15 floor, `SMAppService.daemon(plistName:)` registers a daemon bundled inside the application, with user approval and no installer package. A PKG — and the Developer ID Installer certificate that no surveyed repository was found to hold — is needed only for managed or MDM rollout, or for provisioning before the application is first launched, so **OG-4** is a choice of deployment model rather than a blocker on daemons existing, and it stays open on the provisioning work the installer path would cost. | **OG-4** | The latency of section 4.4's ladder, and therefore how long degraded mode may persist after a reboot before the user is entitled to an explanation. |
| 6 | Which access layer sits on top of SQLite — the C interface directly, a Swift wrapper library, or an Apple object-graph framework? The multi-process and app-extension constraints in section 2.2 are the acceptance criteria, and the choice pulls in §105's third-party registry and §218's dependency policy. | — | Nothing in the model; a great deal in the implementation. Belongs in an ADR (D-008), not in a code review. |
| 7 | One store file or several, split by durability class (section 3.2)? Splitting gives independent corruption blast radius, independent rebuild and independent retention. It costs atomic transactions **across** classes — and a job submission that writes to both the configuration and the journal class would then have no single atomic commit. | — | The physical file layout only. The classification in section 3.2 stands either way, and recovery is written against the classification rather than against the file count. |
| 8 | How many independent observations, over what interval, constitute evidence that a remote item is genuinely absent rather than temporarily invisible? Section 4.6 requires more than one and does not put a number on it. | — | The "present locally, absent remotely" row of reconciliation. Deliberately unset: a number invented in a design document becomes a constant nobody revisits, and the right value depends on per-provider consistency behaviour that has not been measured. |
| 9 | What are the retention windows — journal operation rows, receipts, activity history, snapshots, quarantine, conflict records? [`TRANSFER_MODEL.md`](TRANSFER_MODEL.md) open question 10 asks the same of the journal. | — | Nothing structural. But retention interacts with §164 privacy and with §225 scale, and unbounded growth is a shipped-product failure rather than a design one. |
| 10 | Is a rebuilt catalogue permitted to satisfy the File Provider's requirement for stable item identifiers across a rebuild, or does a rebuild present as a new domain to the system? No File Provider precedent was found in any surveyed repository, so there is nothing internal to reuse for §44 and it remains the highest-risk item in the brief; history beyond the surveyed repositories is unknown. | — | Section 4.5's identity rules where a File Provider domain exists. The answer is a File Provider design question and belongs in `docs/FILE_PROVIDER.md`, which does not yet exist. |
| 11 | What is the secure credential migration design (§158)? No open gate covers it; it is simply undesigned, and section 6.4 lists what it would have to address. | — | Any credential-bearing export or machine-to-machine credential transfer. Non-secret export is unaffected and must not be extended to approximate it. |
