# 4. The Integration SDK lives in CloudMapped, not in MeedyaSuite-core

- **Status:** Accepted
- **Date:** 2026-09-04
- **Decision ID:** D-003
- **Brief:** §4, §5, §6, §7, §8, §9, §10, §16, §17, §26, §27, §207, §208, §209, §229, §240

## Context

Two sections of the brief answer the same question differently, and the answer
decides which repository owns the boundary between CloudMapped and the Meedya
product family.

§16 names `MWBMPartners/MeedyaSuite-core` as "an appropriate place for a **thin
CloudMapped integration connector**", offers the working crate name
`meedya-cloudmapped`, and lists its responsibilities: an idiomatic Rust API,
service/runtime discovery, the integration protocol, job submission, job status,
transfer receipts, endpoint selection, and Meedya-specific workflow adapters.

§207 states the permitted dependency direction as a rule — CloudMapped Technology
← Integration Contract ← MeedyaSuite-core Connector ← Meedya Applications — and
names the forbidden inversion explicitly: CloudMapped depending on
MeedyaSuite-core for core storage functionality.

### §16 is a serious proposal and its premise is true

The verified survey confirms §16's opening clause. MeedyaSuite-core genuinely
*is* shared infrastructure across the Meedya family: a healthy, well-governed
Rust workspace of nine crates at v0.2.0, MSRV 1.82, with enforcing CI, and two
real consumers — MeedyaDL and MeedyaManager — each pinning it by git revision
with `features = ["full"]`. It is the one repository in the family that already
has the shape of shared infrastructure, so it is exactly where a reasonable
author would put a shared connector.

§16's **exclusion** half is also correct, self-consistent, and retained in full
by this decision: core must contain no independent implementation of S3, FTP,
SFTP, WebDAV, Bunkr, CloudMapped routing, rate limiting or verification. Nothing
below disputes any of that. What fails is the *responsibility* list, and it fails
against facts the brief could not have known.

### What the survey found

Everything below describes `MWBMPartners/MeedyaSuite-core` as its source tree
stood on 2026-09-04 on branch `feature/work-in-progress`, which is the branch
the survey read. The branch matters, because that branch's own docs report
different test counts from `main`: any claim here about what core provides
*today* is a claim about that revision, and should be re-observed before it is
leaned on again.

- **Every responsibility on §16's list is an I/O side effect against a live
  service.** That collides with that workspace's own written Principle 2 —
  *"results only, not side effects — crates return data; consumers handle I/O"* —
  and with Principle 4, *"no app-specific logic"*. A crate named for a sibling
  product is precisely the shape Principle 4 forbids.
- **No crate there is named after a sibling product.** All nine follow
  `meedya-<capability-domain>`. `meedya-cloudmapped` would be the first exception
  to a convention the workspace holds consistently.
- **There is no abstraction to slot into.** `crates/meedya-providers` defines
  `MetadataProvider` with `search` and `lookup`, and `ProviderCapabilities`
  covering music search, cover art, lyrics and similar. There is nothing
  resembling put, get, list, delete or stat. The word "providers" invites exactly
  this misreading, and the trait cannot express a storage provider.
- **No storage code was found.** A case-insensitive search of that source tree
  for `cloud|s3|webdav|sftp|rclone|upload|multipart|bucket|transfer|storage`
  returns only unrelated hits: a token-bucket rate limiter, HDR PQ *transfer*
  curves, and keyring credential *storage*. That is a finding about the tree as
  checked out, not about the workspace's whole history.
- **Blast radius, under the obvious implementation.** Workspace membership alone
  would not cause this: a crate reaches a consumer only once it is wired into the
  `meedya-core` facade and into that facade's `full` feature, which is how the
  workspace's crates reach consumers today and therefore how anyone would
  naturally add another. Wired that way, and with both real consumers taking
  `features = ["full"]`, a connector crate would enter MeedyaDL's and
  MeedyaManager's dependency graphs whether either uses it or not. Avoiding that
  means deliberately holding the crate out of the facade — a standing exception
  to the workspace's own pattern that someone has to keep remembering. Either
  way, every CloudMapped contract change would require manual git-revision bumps
  in two repositories.
- **It reaches no Swift application in what was surveyed.** `bindings/swift/` is
  a six-line placeholder README, and MeedyaConverter's `Package.swift` gates the
  dependency behind `SUITE_CORE=1` pointing at a product that does not exist. The
  first first-party integration target (§209) is a Swift application, and on the
  revisions observed a crate in core cannot reach it.
- **No release process was found** on that branch: no crates.io publishing, no
  semver tags — only branch snapshots.

### Why §207 wins

§16 offers a judgement about suitability ("an appropriate place"). §207 states a
structural rule about direction. Where a judgement of suitability meets a
structural rule, and the judgement's factual premises are contradicted by
observation, the rule wins — and §207 does not merely permit CloudMapped's
placement, it mandates it.

Three further sections point the same way:

- **§8 and §9** require one logical API that resolves to a shared service or a
  bundled runtime with the caller's business logic unable to tell which. A crate
  in core could implement only the Mode B half; the Mode A bundled runtime is
  CloudMapped's own native code. Splitting §8's resolution point across two
  repositories in two languages would force every consumer to re-implement §9's
  fallback for itself, which is the fragile shared-dependency architecture §9
  exists to prevent.
- **§26** asks for reusable *native* endpoint-management UI so a host need not
  reimplement every provider's settings, while keeping host UX native. A Rust
  crate cannot supply that to a Swift host.
- **§17** warns against prematurely locking the architecture to one language ABI.
  Making the versioned wire contract the primary artefact keeps all four of §17's
  candidate surfaces open; making a Rust crate the connector chooses one ABI
  before anything has been built.

§229 already allocates `IntegrationSDK/` inside CloudMapped's own tree, so the
brief itself reserved the space this decision uses.

## Decision

**CloudMapped owns the Integration SDK, and it lives in this repository.** Under
D-005's realisation of §229's layout it sits at
`Sources/CloudMappedIntegrationSDK/`, with three parts:

- `Protocol/` — the versioned wire contract. `IntegrationProtocolVersion` is
  negotiated from an overlapping supported range (§13, §14), and this contract,
  not any one language binding, is the artefact other repositories depend on.
- `Client/` — §8's resolution, §14's protocol negotiation, §15's
  `RuntimeCapability` query and §9's fallback to the bundled runtime, presenting
  one logical API whose resolution mode the caller cannot observe.
- `Connectors/Meedya/` — the Meedya-facing workflow adapters §16 lists, sitting
  on the CloudMapped side of the boundary where they can be versioned with the
  contract they call.

The rules that follow bind reviews:

1. **Dependency direction is enforced mechanically.** No file under Core or
   Runtime may import, name, special-case or branch on anything from the Meedya
   product family. A grep of both layers for Meedya-family identifiers must
   return nothing, and that check belongs in CI (§207).
2. **§16's exclusion list is retained verbatim**, and CloudMapped adds nothing to
   MeedyaSuite-core that would violate it.
3. **If MeedyaSuite-core is ever touched for CloudMapped's benefit**, it is
   limited to pure data types, added under that repository's documented new-crate
   procedure, with an issue opened there first (§208 step 3).
4. **Host applications still never learn which executor ran** (§27). That seam is
   unchanged by this decision; it simply now lives in the same repository as the
   executors it hides.

**A thin `meedya-cloudmapped` connector may still be written later**, and §16's
placement is deferred rather than rejected on principle. It becomes viable when
MeedyaSuite-core has Swift bindings that actually reach a Swift application and a
release process with semver tags. Even then it would depend on CloudMapped's
published contract — never the reverse.

**This is a deliberate departure from the brief's literal text**, and the most
significant one in the project. §16 asks for the connector in MeedyaSuite-core;
CloudMapped is not doing that. The brief remains authoritative about intent —
shared infrastructure, no duplicated provider plumbing (§257), no Meedya
dependency in CloudMapped's generic technology — and this decision serves all
three. It departs only from §16's placement, because the placement rests on
premises about MeedyaSuite-core that the survey contradicted.

## Consequences

**What this buys.**

- §207's direction is satisfied structurally rather than by discipline, and is
  checkable in CI.
- §8's resolution and §9's fallback have exactly one implementation, in the
  repository that owns both sides of the choice.
- MeedyaSuite-core's own principles, naming convention and dependency graphs are
  left intact, and its two existing consumers gain no unused dependency.
- The contract is the artefact, so §17 stays open and §206's warning about
  language lock-in is respected.

**What this costs — and these are real.**

- **CloudMapped must now publish a consumable artefact for Rust consumers
  itself.** MeedyaDL and MeedyaManager are Rust applications; a Swift package
  reaches neither. §16 had implicitly delegated that distribution problem to a
  workspace those two already consume. CloudMapped inherits it, with no Rust
  build, no crates.io presence and no cross-language release process today, and
  no house precedent to copy. This is the single largest cost of the decision and
  it is not optional — without it, D-003 keeps the architecture clean and reaches
  no Rust consumer at all.
- **§240's roadmap item is reframed.** §240 says "create/plan MeedyaSuite-core
  connector" once the Runtime API stabilises. Stage 8 keeps its number and its
  position, but its first task becomes: publish the contract and a consumable
  client from CloudMapped, use MeedyaConverter as §209's controlled proving
  ground, and only then judge whether a thin core-side crate earns its place.
- **Coordination with two repositories is not reduced.** §208's nine steps apply
  in full — cross-repo integration issue, agreed runtime and protocol
  requirements, integration through the shared contract, no source copying,
  tests, documentation, coordinated releases. D-003 changes only *which*
  repository carries a breaking change: CloudMapped, which can see the contract,
  rather than a workspace whose CI cannot compile against CloudMapped at all.
- **A Swift-first SDK risks becoming Swift-shaped.** Because the first
  implementation is native Swift, the wire contract must be designed and reviewed
  as a wire contract from the outset and exercised by at least one non-Swift
  client, or the claim that it is language-neutral quietly decays into an
  aspiration. That is a standing discipline cost on every protocol change.
- **§16 keeps its record and cannot be corrected.** The brief is immutable
  (§185), so anyone reading §16 finds a design that is not being built and must
  reach this ADR to learn why. `docs/ARCHITECTURE.md` §2.4 and the D-003 row in
  `PROJECT.md` mitigate that, but the friction is permanent.
- **The evidence has a shelf life, and a scope.** The survey characterised
  MeedyaSuite-core as it stood on 2026-09-04 on `feature/work-in-progress`, and
  supports statements about the repositories it read at the revisions it read
  them — not about the workspace's history or about what exists elsewhere. If
  that workspace grows Swift bindings and a release process, the strongest
  objections here dissolve and this decision should be revisited — which is
  precisely the revisit condition
  recorded against D-003 and, under D-008, would be handled by superseding this
  ADR rather than editing it.

## Open questions

- **OG-8 — the Runtime and Integration SDK licence.** Deferred from D-001 as a
  commercial decision (§258). It decides whether the SDK is an internal module or
  a separately distributed artefact, and therefore how hard the contract boundary
  must be and which distribution channels are permissible at all. This ADR places
  the SDK; it does not licence it, and nothing here closes that gate.
- **Which surface §17 exposes to non-Swift consumers** — a Swift package, a C
  ABI, a stable service protocol, or a CLI JSON protocol. §17 lists four and
  chooses none; §206 warns against locking in early. It is partly downstream of
  OG-8 and is not settled here. It is the first thing stage 8 must answer,
  because the Rust-consumer cost above cannot be paid until it is.
- **Whether a core-side `meedya-cloudmapped` crate is ever written.** Deferred,
  not refused. It requires Swift bindings and a release process in that
  workspace, and an issue opened there first under its own new-crate procedure
  (§208).
- **OG-6 — the App Group identifier shared with MeedyaConverter.** It does not
  affect where the SDK lives, but it blocks the shared-state half of §209's
  reference integration (§23–§25), because the identifier is case-sensitive at
  codesign time and must be agreed with that repository before either side signs.
