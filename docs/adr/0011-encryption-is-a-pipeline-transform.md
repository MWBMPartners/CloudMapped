# 11. Client-side encryption is a pipeline transform, not a provider variant

- **Status:** Accepted
- **Date:** 2026-09-04
- **Brief:** §29, §93, §94, §95, §96, §97, §98, §258

## Context

§93 states the rule in four words — *encryption is a transform* — and then
forbids the alternative outright: do not create separate encrypted provider
implementations. §29 gives it a position, `OPTIONAL TRANSFORMS`, between the
execution backend and the destination endpoint. §98 gives it company:
encryption, compression, chunking, hashing, filename mapping and a future
deduplication, with the standing instruction that only justified transforms are
implemented.

The rule is short because the failure it prevents is obvious once stated and
almost irresistible in practice. It is worth spelling out why the alternative
fails, because it is the shape a codebase drifts into by accident rather than by
decision.

**The alternative multiplies, and every copy drifts.** An `EncryptedS3Provider`,
an `EncryptedSFTPProvider`, an `EncryptedWebDAVProvider` and so on is not one
decision but N × M of them: every provider crossed with every transform. The
verified survey makes the N concrete rather than hypothetical — MeedyaConverter
already ships five working transports (S3 with a hand-written SigV4 signer and
real multipart, Dropbox, Google Drive, OneDrive, and SFTP via `/usr/bin/scp`),
roughly 7,356 lines of them, and §31 adds Bunkr, WebDAV and FTP/FTPS to
CloudMapped's roadmap. §98's M is six. Nobody sets out to write forty-eight
provider classes; they write two, then a third that is *almost* the same, and
the divergence starts there.

That divergence is not a theoretical risk in this estate. The same survey found
that MeedyaConverter constructs every `UploadResult` with `verified: false` at
all five sites in `CloudUploadExecutor.swift`, and that the Cloud module contains
no checksum code at all. Five copies of one upload behaviour, all agreeing —
which is the good case. Encrypted variants would be five copies of one *security*
behaviour, and the bad case there is a nonce reuse or a skipped authentication
check that exists in one variant only, on the provider nobody exercises.

**A transform composes with every provider automatically and is tested once.**
It also composes with providers that do not exist yet, which is the property
that actually matters for a platform whose first provider is deliberately a
`MockProvider` (§231).

**The capability model already refuses the provider-variant reading.**
`docs/ARCHITECTURE.md` §5 keeps four questions apart and intersects them.
Encryption's availability is not a property of a provider's API: it is a
`UserEntitlement` (§141 lists `feature.encryption`), a `RemotePolicy` answer and
a `PlatformCapability` answer. §15 already advertises it to consumers as the
`RuntimeCapability` `feature.encryptedDestination` — a *runtime* capability, not
a provider one. Encrypted provider variants would smuggle an entitlement
question into `ProviderCapability` and break the intersection in §36.

**§97 is the hard engineering constraint**, and it deserves more weight than its
one sentence suggests. Encryption must leave resumability, delta transfer and
partial repair practical. Those are not optional refinements here: §67 makes
upload methods capability-driven across `RESUMABLE_FULL`, `MULTIPART`, `DELTA`
and `BLOCK_DELTA`; §68 requires range and resume on downloads; §71's repair
sequence is built around *identify the affected segment, attempt partial repair*;
§65 requires jobs to survive reboot mid-transfer. A naive whole-file
authenticated stream destroys all of it — no byte range can be decrypted or
verified independently, so a single corrupt segment forces a full retransfer and
a resumed upload cannot restart anywhere but the beginning. The format therefore
has to authenticate per chunk while still binding the chunks to each other, so
that reordering, substitution of one valid chunk for another, and silent
truncation remain detectable.

**§96 and §99 constrain the how.** Current reviewed algorithms, authenticated
encryption, platform-native crypto where suitable, mature libraries, and no
custom cryptography — under §99's reuse order of OS-native API first, mature
maintained dependency second, bespoke last.

**Nothing in the estate answers any of this.** The grounding survey records no
client-side encryption implementation in any sibling repository and did not
assess §93–§98 specifically. There is no house precedent to lift and none to
contradict; this project does not know whether one exists.

**And the format itself is an open decision.** §258 lists *encryption format*
among the gates and requires formal design and security review. That is a
security review the project cannot self-authorise, and this ADR does not attempt
it.

## Decision

**Client-side encryption is implemented once, as a content transform in the
transfer pipeline. It is never a variant of a provider.**

1. **Placement.** The transform occupies §29's `OPTIONAL TRANSFORMS` stage and
   lives in `Sources/CloudMappedRuntime/Transforms/`, the directory
   `docs/ARCHITECTURE.md` §7.2 already adds for exactly this reason. Core defines
   the transform contract and the chain; the Runtime supplies the cryptography.

2. **One implementation per provider, forever.** No `ProviderManifest` declares
   an encrypted variant, and no type is named `Encrypted<Provider>`. Review
   rejects such a type on sight, and the check belongs alongside the existing
   CI grep that enforces the dependency direction in §2.3 of the architecture.

3. **A name.** The seam is called `ContentTransform`, and an ordered sequence of
   them a transform chain. This is an addition beyond §230's vocabulary and the
   four names `docs/ARCHITECTURE.md` §8 adds, recorded here so that later code
   and documents use one word for it.

4. **The chain is declared, planned and inspectable.** A `TransferIntent`
   declares the outcome — *store this encrypted at endpoint X* — and never names
   an algorithm or an executor (§27, §177). The `RoutePlanner` resolves the chain
   into the `RoutePlan`, where the plaintext-to-ciphertext boundary is explicit
   and visible in dry-run before any bytes move (§81, §83).

5. **Availability comes from `EffectiveCapability`, not from a provider.**
   `feature.encryption` (§141) as entitlement, `RemotePolicy` and
   `PlatformCapability` intersect as usual, and consumers query the result as
   `feature.encryptedDestination` (§15).

6. **The format is chunk-oriented and authenticates per chunk.** This is fixed
   now because §97, §67 and §71 leave no alternative: a whole-file authenticated
   stream is ruled out. Chunks must additionally be bound together — to each
   other, to their position, and to the object's identity — so that reordering,
   substitution and truncation fail authentication rather than decrypting
   cleanly. This constrains the format; it does not specify it.

7. **Key material is referenced, never copied.** Keys are reached through a
   `CredentialReference` (§24) held in an operating-system credential store. §22
   already forbids a client application from retrieving credentials, and §147
   already forbids remote policy from exporting keys; encryption keys inherit
   both rules unchanged as the first-class security assets §1 calls them.

8. **Only justified transforms are implemented (§98).** Encryption, chunking and
   hashing are justified by §93, §67 and §70 respectively. Compression, filename
   mapping and deduplication get the seam and nothing else until each is
   justified on its own terms.

**What this ADR deliberately does not decide.** Algorithms, key sizes, nonce
derivation, chunk size, header layout, the wire format, and how much of §94's
list — content, filenames, directories, metadata, padding — is covered. It also
does not design §95's key hierarchy of master key, wrapped keys, vault or
account key, file key, recovery key and rotation; it only records that the
hierarchy is required work. **§258's encryption-format gate is open and stays
open.** No implementation begins before the formal design and security review
that gate demands. This ADR fixes architectural placement so that the review has
a fixed shape to review into, and nothing more.

**Where this departs from the brief's literal text.**

- **§97 says "where possible"; this ADR reads it as a hard requirement.** The
  softener is understandable as a hedge against an unknown format, but the format
  is chosen once and then written into user data permanently. A format that
  cannot support segment-level repair cannot be corrected after the first
  encrypted object exists, and §71's repair sequence and §254's non-negotiable
  both assume repair is possible. Best-effort is not available here.
- **§29's diagram places transforms after the execution backend; that ordering is
  logical, not temporal.** Read strictly it would mean the executor completes and
  the bytes are then transformed, which describes no real upload. In practice the
  transform sits inside the byte path the `TransferExecutor` moves. The stage
  ordering states that the executor is chosen before the transform is applied,
  and that is the part that binds.
- **Consequently, some routes cannot host the transform at all.** Where no bytes
  traverse the local machine — provider-native server-side copy or provider
  remote ingest, the top two preferences in §85 — there is no local byte stream to
  transform. Copying data that is *already* encrypted over those routes is fine
  and is covered below; encrypting *during* such a route is not expressible, and
  the planner must treat "encrypt on the way" as forcing a lower route
  preference. The brief does not say this; it follows from §85 and §93 together.

## Consequences

- **Verification (§70) must now be defined twice, and the receipt must say
  which.** A digest over ciphertext proves the object at the provider is the
  object CloudMapped sent. A digest over plaintext proves the user gets their
  file back. They answer different questions and neither substitutes for the
  other — ciphertext integrity holds perfectly while a key-derivation bug renders
  the plaintext unrecoverable. **`TransferReceipt` (§20) therefore records the
  domain of every checksum it carries**; a receipt with an undomained checksum is
  ambiguous evidence and is worse than no receipt, because it will be trusted.
  The cost is two digest passes over the same stream on the encrypting path, and
  a verification ladder — automatic, basic, standard, strong, maximum — that now
  has a second axis to express.
- **Provider-side checksums stop verifying user content, and that is a real
  loss.** Most of §70's evidence list — a meaningful ETag, a provider checksum, a
  remote hash — describes ciphertext once the transform is on. `feature.remoteChecksum`
  (§15) still answers truthfully; it just answers a narrower question. Proving
  plaintext integrity at *strong* or *maximum* strength then costs a read-back and
  a local decryption: bandwidth, time and temporary space the unencrypted path
  never spends. §72's layered comparison loses its provider-checksum rung for
  encrypted endpoints too, pushing content comparison down onto local checksums
  and the chunk map, which is the expensive end of a ladder explicitly designed to
  avoid unnecessary hashing.
- **Server-side copy (§85) survives, because ciphertext is opaque.** An encrypted
  object copied S3 → S3 by the provider stays exactly as valid as it was, so
  §84's endpoint-to-endpoint routes and §85's preferred route order are not lost
  for encrypted data. The caveat is that this holds **only within a key
  boundary**: a copy between endpoints under different keys is a re-encryption,
  which is not a server-side copy at all and cannot be performed by a provider
  that cannot read the data. **Encryption is therefore an input to the
  `RoutePlanner`, not merely a stage downstream of it**, and the planner must know
  which endpoints share a key before it can rank routes honestly.
- **Losing the keys means losing the data, so §95's recovery design is not
  optional.** This is the single largest cost of the decision and it is
  irreversible per object. It obliges a recovery-key ceremony that a large share
  of users will skip, support burden from users who skipped it, and a support
  position that is genuinely unhelpful — CloudMapped cannot recover data whose
  key is gone, and must say so plainly rather than implying otherwise. §64's
  preflight already lists *encryption key* among the checks; that check has to be
  real, and must fail closed, before the first encrypted byte is written.
- **Rotation is a data-migration problem in disguise.** §95 lists rotation as
  something to plan for, and rotating without rewriting every object depends
  entirely on the wrapped-key design being right the first time. §179's
  *Unencrypted → Encrypted Endpoint* migration wizard is downstream of the same
  design.
- **Ciphertext is bigger than plaintext, and sizes stop matching.** Per-chunk
  authentication means per-chunk overhead plus binding metadata. Size as
  verification evidence (§70) must account for the expansion rather than compare
  raw numbers; quota, maximum-file-size and chunk-size preflight (§64, §37–§39)
  must reason about ciphertext size, not the size the user sees in Finder; and the
  number CloudMapped shows a user for *bytes to transfer* diverges from the file
  size, which is a user-facing explanation nobody has written yet (§83).
- **Compression and deduplication get worse or impossible, and the ordering is a
  security decision.** Ciphertext does not compress and does not deduplicate.
  Compressing before encrypting restores both and leaks length information about
  the plaintext. §98 lists all three transforms in one pipeline without ordering
  them; the ordering belongs to §258's deferred format review, not to a
  performance discussion.
- **Test surface grows even though implementation count does not.** The
  conformance suite (§151) runs every provider with the chain on and off, which
  doubles that matrix. §169 already lists encryption alongside upload and
  provider-side copy as a crash-testing target, §170 adds checksum mismatch, and
  §171 requires fuzzing of encrypted metadata. Tested-once is a claim about
  implementations, not about test runs.
- **The seam is being built years before its contents.** §242 places client-side
  encryption in the Advanced Security stage — stage 10 of eleven — while the
  transform boundary has to exist in Core from Foundation onward so that no
  provider is written in a shape that assumes plaintext. The seam will therefore
  be specified and reviewed against a format that does not yet exist, and may turn
  out to be the wrong shape. The only mitigation is to keep it narrow: a byte
  stream in, a byte stream out, chunk boundaries and key resolution declared, and
  no cryptographic vocabulary above the Runtime.
- **In exchange:** one implementation of each provider and one of the transform;
  encryption that composes with providers not yet written, including Bunkr,
  WebDAV and FTP/FTPS; a single place for a security review to look; and §3's
  *not a set of provider-specific hacks* preserved at the point where violating it
  would be most expensive to undo.

## Open questions

- **The encryption format itself (§258).** Algorithms, key sizes, chunk size,
  nonce derivation, header layout and the on-the-wire framing all require formal
  design and independent security review before any implementation. **This gate
  is open and is not closed here.** It blocks the transform's implementation
  entirely; it does not block the seam.
- **§95's key hierarchy.** Master key, wrapped keys, vault or account key, file
  key, recovery key, rotation and future organisation recovery are named as
  required and designed nowhere. Part of the same review.
- **How much of §94 ships.** Content is clearly in scope. Filenames and
  directories interact with provider path semantics, with File Provider
  enumeration (§44) and with search; metadata and padding interact with §171's
  fuzzing surface. Which layers are covered in the first shipping version is not
  known and is not decided here.
- **Platform-native crypto or a mature library.** §96 permits platform-native
  crypto *where suitable* and §99 puts OS-native first. Whether the platform's
  own primitives cover a chunked, chunk-bound authenticated format without
  bespoke construction is a question for the format review, and this ADR names no
  library.
- **OG-9 — pricing, plan names and billing provider.** §141 lists
  `feature.encryption` as a granular entitlement, so whether client-side
  encryption is a paid capability, and at which tier, follows from a commercial
  decision that is undecided. It does not block the architecture; it blocks
  configuring the entitlement. Not closed here.
- **OG-2 — remote policy sequencing.** `RemotePolicy` is one of the four inputs
  that decide whether encryption is available, and the policy backend's
  capabilities are the subject of that gate. The seam is specified; its
  implementation is not. Not closed here.
- **Organisation-wide recovery and encryption policies** (§95, §180) sit in the
  future control plane, which §9 of the architecture explicitly declines to
  architect as present-day capability. The format must not preclude them. It is
  not designed for them either.
