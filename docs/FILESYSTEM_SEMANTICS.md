# CloudMapped Filesystem Semantics

This document governs how CloudMapped handles the ways real filesystems and real providers disagree with each other: Unicode normalisation, case, reserved names, invalid characters, path limits, whitespace, duplicates, access-control lists, permissions, extended attributes, Finder tags, resource forks, timestamps, symlinks and sparse files (§74); the symlink policy and the boundary rule that no synchronisation may accidentally escape (§75); and the atomic save patterns that real applications use, which the File Provider surface must accept without destroying the user's document (§46). No CloudMapped code exists yet; everything below is normative specification written in the future voice, and nothing in it describes something that has been built.

It is written against `docs/ARCHITECTURE.md` and uses that document's type vocabulary without redefining it. The identity model it depends on is fixed by `docs/ENDPOINTS.md` §10; the per-provider `filenameLimitations` structure it reads is fixed by `docs/PROVIDER_SPECIFICATION.md` §6.

---

## 1. Seven principles

Every rule in this document is an application of one of these. Where a case arises that is not listed, these decide it.

| # | Principle | Consequence |
| --- | --- | --- |
| 1 | **Identity is never the path** (§73). | A name that changed, was normalised, was case-folded or was mapped is a metadata event on one identity — never a delete and a create. This principle alone prevents most of the data-loss shapes below. |
| 2 | **Never silently mangle a name.** | Any transformation of a name is recorded, reversible where possible, and visible to the user. A user who cannot find their file because CloudMapped renamed it has lost it. |
| 3 | **Refuse at preflight, never at commit** (§64). | Everything knowable about a name, a size or a shape is checked before bytes move. Discovering at 98% that the destination will not accept the filename is a defect. |
| 4 | **Round-trip fidelity where possible, honest loss reporting where not.** | Some attributes cannot cross some boundaries. CloudMapped states what will be lost, before the transfer, in the plan (§81) — it does not discover it afterwards or omit it. |
| 5 | **Filename mapping is an explicit transform** (§98). | Mapping is a named stage in the pipeline with recorded inputs and outputs, not an implicit normalisation scattered through provider code. |
| 6 | **Remote names are untrusted data** (§160). | A name arriving from a provider is validated before it can become a path, a shell argument, a URL component or a filesystem operation. It may contain anything. |
| 7 | **Never sacrifice user data to preserve the illusion of seamless sync** (§254). | Where a case is ambiguous, CloudMapped stops and asks, or keeps both (§78), rather than guessing and overwriting. |

### 1.1 Where these decisions are made

| Component | Responsibility |
| --- | --- |
| `ProviderManifest` / `ProviderPolicy` | Declares the provider's `filenameLimitations`: length in bytes and in characters, forbidden characters, reserved names, case sensitivity, Unicode normalisation behaviour, and whether trailing dots and spaces survive (`docs/PROVIDER_SPECIFICATION.md` §6). |
| Provider conformance suite (§151) | **Discovers** the above by testing a real account, rather than trusting documentation. A provider's stated behaviour and its actual behaviour differ often enough that the suite, not the vendor's documentation, is the source of truth. |
| Preflight (§64) | Applies the limitations to this item set and refuses, warns or maps before any byte moves. |
| Filename-mapping transform (§98) | Performs the mapping, records it, and reverses it on the return journey. |
| Dry-run (§81) | Shows the user every mapping, every loss and every collision before they commit. |

---

## 2. The §74 matrix

The full list, as an index. Each row is expanded in sections 3 to 7.

| # | Concern | What CloudMapped must do | What can go wrong |
| --- | --- | --- | --- |
| 1 | Unicode normalisation | Preserve the source bytes; compare normalisation-insensitively; record the form each side stores; map only where the destination forces it. | Two names that look identical become two objects, or one silently overwrites the other. |
| 2 | Case sensitivity | Record each endpoint's case behaviour; detect case-collisions at preflight; keep both (§78). | A case-sensitive source collapses two files into one on a case-insensitive destination. Data loss. |
| 3 | Reserved names | Know the destination's reserved set; map with a recorded, reversible scheme. | A file named `CON` or `aux.txt` is silently unwritable, or is written and then unopenable. |
| 4 | Invalid characters | Validate against the destination's character set; map, never strip. | Stripping produces collisions; passing through produces protocol injection or an unreadable remote store. |
| 5 | Path limits | Budget the full destination path, in the destination's unit; check the deepest item, not the first. | A deep tree fails part-way through, leaving a half-synchronised folder. |
| 6 | Whitespace | Preserve exactly; detect leading and trailing whitespace and trailing dots, which some destinations silently remove. | A silently trimmed name is a different name, so the next scan sees a delete and a create. |
| 7 | Duplicates | Treat duplicate names as an identity question before calling them a conflict; never merge on name. | Two distinct files become one. Data loss. |
| 8 | ACLs | Carry as opaque, platform-tagged metadata where a destination supports it; never synthesise across platforms. | A lossy ACL translation silently widens access — a security failure, not a fidelity failure. |
| 9 | Permissions | Preserve the executable bit and mode where meaningful; never map UIDs and GIDs across machines. | Scripts and app bundles arrive non-executable; or ownership is applied that does not exist on the target. |
| 10 | Extended attributes | Enumerate, classify and carry those with meaning; drop those that are machine-local, and say so. | Quarantine and provenance attributes are stripped (a security regression) or blindly propagated (nonsense on another machine). |
| 11 | Finder tags | Treat as one specific, well-known extended attribute with user-visible meaning; preserve within Apple destinations; report loss elsewhere. | Tags vanish on a round trip and the user's whole organisation scheme is gone with no error shown. |
| 12 | Resource forks | Detect, carry where the destination can hold them, and decide explicitly about sidecar files. | A legacy document arrives with its data fork only and will not open; or the destination is littered with `._` files. |
| 13 | Timestamps | Record source times at full precision; write what the destination accepts; never rely on time alone for change detection. | Clock skew and coarse granularity cause endless re-transfers, or worse, a missed change. |
| 14 | Symlinks | Apply the §75 policy explicitly; enforce the boundary rule on the resolved path. | A followed link escapes the synchronisation boundary and uploads the user's home directory, or loops forever. |
| 15 | Sparse files | Detect the hole map; report apparent and allocated size separately; warn before inflating. | A 1 TB sparse disk image is transferred and stored as 1 TB of real bytes. |

---

## 3. Names and paths (§74, items 1–7)

### 3.1 Unicode normalisation

The same user-visible name has more than one valid byte encoding. `é` is one code point in NFC and two in NFD, and both are correct.

**What CloudMapped must do:**

- **Preserve the source's bytes** as the item's recorded name. The normalisation form is part of what is stored about the item, not an incidental property of whatever read it last.
- **Compare normalisation-insensitively** when deciding whether two names refer to the same item. Comparison and storage are separate operations and must not share a code path.
- **Record each endpoint's behaviour** in `filenameLimitations`, discovered by the conformance suite. The relevant facts are: does it preserve what it is given, does it actively normalise on write, and does it compare insensitively?
- **Map only where the destination forces it**, and record the mapping as a transform (§98) so that the return journey restores the original.

**What can go wrong:**

- A destination that stores keys as opaque byte strings — most object storage does — treats NFC and NFD spellings of one name as two independent objects. The user sees two identical filenames in a listing and cannot tell them apart.
- A destination that normalises on write returns a different name from the one that was sent. A path-keyed model then sees an unexpected extra file and a missing expected one, and a mirror synchronisation deletes the "extra". This is a data-loss shape, and principle 1 is what prevents it.
- Historic asymmetry makes this worse in practice: HFS+ actively normalised names to a variant of NFD, so archives, backups and older volumes still carry decomposed names that a modern volume would have preserved as given. The precise behaviour of the current platform's filesystems must be established by testing, not assumed from documentation — including whether normalisation-insensitive comparison applies on case-sensitive volumes.

### 3.2 Case sensitivity and case-insensitive collisions

Four behaviours exist and CloudMapped will meet all four: case-sensitive; case-insensitive and case-preserving; case-insensitive and case-folding; and inconsistently case-sensitive within one namespace.

**What CloudMapped must do:**

- **Record each endpoint's case behaviour** as a discovered fact.
- **Detect collisions at preflight**, before any byte moves, by folding the item set with the *destination's* rules and looking for two source items that fold together.
- **Keep both** (§78's safe default). One of the pair is renamed with a recorded, reversible suffix and the user is told. Neither is dropped and neither overwrites the other.
- **Never fold on the source side.** Two files that are genuinely distinct on a case-sensitive source remain two items in CloudMapped's model even when the destination cannot hold them both under their original names.

**What can go wrong:** this is the most direct data-loss route in the whole list. `Report.txt` and `report.txt` on a case-sensitive Linux server, copied to a case-insensitive destination, become one file with whichever content arrived last. Nothing errors. §78 names case conflicts explicitly for this reason.

### 3.3 Reserved names

Names that are structurally valid but that a platform refuses or reinterprets.

| Family | Reserved forms |
| --- | --- |
| Windows | `CON`, `PRN`, `AUX`, `NUL`, `COM1`–`COM9`, `LPT1`–`LPT9` — and, critically, those names **with any extension**: `CON.txt` is reserved too. |
| POSIX | `.` and `..`. |
| macOS conventions | Not reserved by the kernel, but semantically special and usually unwanted at a destination: `.DS_Store`, `Icon` with a trailing carriage return, `._` AppleDouble sidecars. §77 already names `.DS_Store` as a default exclusion pattern. |
| Provider-specific | Whatever the provider refuses. Discovered by conformance testing, declared in `filenameLimitations`. |

**What CloudMapped must do:** know the destination's reserved set; detect a collision at preflight; map with a recorded, reversible scheme; and never simply refuse the whole job over one name when mapping one item would do.

**What can go wrong:** a Windows destination silently refuses the write, or accepts it and produces a file the operating system cannot subsequently open. Because the reservation extends across extensions, a naive check for the exact name `CON` misses `CON.txt` and the failure surfaces only at write time, violating principle 3.

### 3.4 Invalid characters

**What CloudMapped must do:**

- Validate every name against the destination's declared character set before transfer.
- **Map, never strip.** Stripping is not reversible and manufactures collisions: `a:b` and `ab` both becoming `ab` is exactly the case-collision failure again, arriving by a different door.
- Treat control characters (`0x00`–`0x1F`), the NUL byte and the path separator as categorically invalid everywhere, regardless of what a provider claims to accept.
- Apply principle 6 without exception. A name arriving from a provider is untrusted input at every point where it could become a path component, a shell argument, a URL segment, an HTTP header value or a log line.

**What can go wrong:**

- The Windows set — `< > : " / \ | ? *` — is far more restrictive than POSIX, which forbids only `/` and NUL. A name legal at the source is unwritable at the destination.
- **The colon and slash transposition on macOS is a genuine trap.** POSIX APIs use `/` as the separator and permit `:` in a name; the classic Mac layer used `:` as the separator and permits `/` in a displayed name. The result is that a file the user created in Finder with a `/` in its name is stored on disk with a `:`, and a file written by a POSIX tool with a `:` is displayed in Finder with a `/`. A transfer engine that reads the on-disk name and a user who reads the Finder name are looking at different strings for the same file. Both must be recorded and the mapping must be explicit.
- Untrusted remote names are an injection vector, not merely a fidelity problem. A filename containing a newline corrupts line-oriented machine output (§116); one containing a path traversal sequence escapes a destination directory; one containing shell metacharacters reaches a subprocess.

### 3.5 Path limits

**What CloudMapped must do:**

- **Budget the whole destination path**, not the item name: destination root, plus every intermediate container, plus the leaf, plus any suffix a collision-avoidance rename would add, plus any expansion the encoding causes.
- **Measure in the destination's unit.** Some limits are bytes, some are characters, some are UTF-16 code units. A name well within a 255-character limit can exceed a 255-*byte* limit as soon as it leaves ASCII, and non-Latin scripts hit this constantly.
- **Check the deepest item in the set at preflight**, not the first. A limit breach discovered at item 40,000 of 50,000 leaves a half-synchronised tree, which principle 3 forbids.
- Carry the relevant limits — component length, total path length, maximum depth — as declared `filenameLimitations`.

**What can go wrong:** the limits differ by an order of magnitude and by kind. POSIX systems typically cap a component at 255 bytes and a whole path in the low thousands; Windows historically caps a path at 260 characters unless long-path support is explicitly enabled, and much software still does not enable it; object stores cap the whole key (S3, for example, at 1,024 bytes of UTF-8) with no component notion at all. A tree that synchronises cleanly in one direction can be un-representable in the other.

### 3.6 Whitespace

**What CloudMapped must do:**

- Preserve whitespace exactly, including leading and trailing spaces, and treat a name that differs only in whitespace as a different name.
- Detect the specific forms destinations silently alter — **leading spaces, trailing spaces and trailing dots**, all of which Windows removes without error — and map them explicitly rather than letting the destination do it invisibly.
- Treat tabs, newlines and carriage returns in names as valid-but-hazardous: legal on POSIX, and a hazard for every line-oriented output path CloudMapped has (§116, §161).
- Distinguish visually-identical whitespace: a non-breaking space is not a space, and two names that look the same in a listing may be genuinely different items.

**What can go wrong:** a silently trimmed trailing space means the name written is not the name sent. The next enumeration finds an unexpected item and a missing one, and under a mirror policy the "unexpected" file is deleted. This is principle 2's failure mode in miniature, and it is invisible until data is gone.

### 3.7 Duplicates

Duplicates arrive by four routes, and they are not the same problem:

| Route | Nature |
| --- | --- |
| Case collision | Two source items fold to one destination name (section 3.2). |
| Normalisation collision | Two spellings of one user-visible name (section 3.1). |
| Mapping collision | Two names map to one after invalid-character or reserved-name mapping (sections 3.3, 3.4). |
| Genuine provider duplicates | Some providers permit two **distinct items with the same name** in one container. The name was never the identity there, and CloudMapped's local filesystem view cannot represent both. |

**What CloudMapped must do:** treat every duplicate as an *identity question first* (§73, `docs/ENDPOINTS.md` §10). Are these one item seen twice, or two items? Only when that is answered can it be called a conflict (§78). Where two distinct items must coexist in one namespace that cannot hold both names, the safe default is **keep both** with a recorded rename, and the mapping is reversible.

**What can go wrong:** merging on name. Two distinct files become one, silently, and the loss is discovered later or never.

---

## 4. Permissions, attributes and forks (§74, items 8–12)

### 4.1 Access-control lists

**What CloudMapped must do:**

- Carry ACLs as **opaque, platform-tagged metadata** to destinations that can hold arbitrary metadata, so that a same-platform round trip is lossless.
- **Never synthesise an ACL across platforms.** macOS ACLs, Windows DACLs and POSIX ACLs have different entry types, different inheritance rules and different evaluation orders. There is no faithful translation, and an approximate one is worse than none.
- Report the loss in the plan where the destination cannot hold them (§81, principle 4).
- Where a destination has its own sharing and permission model, keep it entirely separate from filesystem ACLs. They are different systems that happen to use overlapping words.

**What can go wrong:** this is the one item in §74's list where the failure is a **security** failure rather than a fidelity failure. A lossy translation that drops a deny entry, or that maps an unrecognised principal to something broader, widens access to a file the user believed was restricted. Nothing errors, and nothing looks wrong.

### 4.2 Permissions

**What CloudMapped must do:**

- **Preserve the executable bit.** It is the single most consequential mode bit, and losing it breaks scripts, binaries and the contents of macOS application bundles.
- Preserve POSIX mode bits where the destination can hold them, and record them as metadata where it cannot.
- **Never map numeric UIDs and GIDs across machines.** User `501` on one machine is not user `501` on another. Ownership is re-established from the receiving machine's own context, not copied.
- Distinguish the source's mode from the mode the destination will produce. A restrictive umask on the receiving side is not a synchronisation error and must not be reported as a difference on the next scan.

**What can go wrong:** the classic outcome is a folder of shell scripts that arrives unexecutable, or an application bundle that will not launch because the binary inside it lost its bit. Where mode is included in change detection without accounting for umask, the result is an endless re-synchronisation loop of files whose content never changed.

### 4.3 Extended attributes

**What CloudMapped must do:**

- **Enumerate and classify**, rather than treating extended attributes as one undifferentiated blob:

| Class | Examples | Treatment |
| --- | --- | --- |
| User-meaningful | Finder tags, where-from metadata, custom application attributes. | Preserve. Their loss is a visible loss to the user. |
| Security-relevant | Quarantine and provenance attributes. | Handled deliberately — see below. Never silently dropped, never blindly propagated. |
| Machine-local | Spotlight and indexing state, cache markers. | Dropped by default, and the drop is stated rather than hidden. |
| Structural | The resource-fork attribute. | Section 4.5. |

- **Handle security-relevant attributes deliberately.** Stripping a quarantine attribute in transit is a security regression: CloudMapped would be laundering a downloaded file into a trusted one. Blindly propagating one to a machine where it is meaningless is noise. The correct behaviour is that the *receiving* platform's security machinery applies its own marking to content arriving from a remote source, and CloudMapped does not suppress it.
- Respect size constraints. Attributes have per-attribute and per-file size limits that differ by filesystem and are far smaller on some than others; an attribute that does not fit is a reported loss, not a truncation.

**What can go wrong:** most transports drop extended attributes entirely and without comment. A user who has organised thousands of files with tags and where-from metadata discovers on a round trip that all of it is gone, with no error at any point. Truncating a too-large attribute rather than reporting it produces a corrupt attribute, which is worse than an absent one.

### 4.4 Finder tags

Tags are a specific, well-known extended attribute holding a serialised list of strings, with colour derived from the tag name plus the legacy Finder-information colour bits. They are worth naming separately in §74 because they are the extended attribute users most often depend on without realising it is an extended attribute.

**What CloudMapped must do:** preserve tags across Apple-native destinations; recognise that the colour and the label are two representations that must stay consistent; report loss explicitly where the destination cannot hold them; and never invent a substitute representation — a folder named after a tag, or a tag encoded into a filename — because the user did not ask for a different organisation scheme.

**What can go wrong:** silent, total loss of a user's organisational structure on a round trip through a destination that does not carry extended attributes.

### 4.5 Resource forks

Legacy, but alive. A resource fork is exposed on modern macOS as a specific extended attribute and as a named fork of the file's path.

**What CloudMapped must do:**

- Detect the presence of a resource fork and treat the file as having two content streams. Everything downstream — size accounting, checksums, chunking, verification (§70) — must be explicit about which stream it covers. Verifying only the data fork and reporting the file as verified is a false claim (§254).
- Carry the fork where the destination can hold it.
- **Make the sidecar decision explicitly.** The traditional way to preserve a fork on a foreign filesystem is an AppleDouble `._name` companion file. Whether CloudMapped ever writes one is a design decision with real costs on both sides, and it is not settled here (see Open questions).
- Where sidecars are *encountered* rather than written — because another tool produced them — recognise them as fork carriers rather than as ordinary user files, and never present them as content the user created.

**What can go wrong:** a legacy document arrives with its data fork alone and will not open, while its size and checksum both "verified" successfully. Alternatively, a shared destination fills with `._` files that every other user of that destination sees as clutter, and that some tools then re-upload as independent files.

---

## 5. Timestamps (§74, item 13)

**What CloudMapped must do:**

| Requirement | Detail |
| --- | --- |
| Record source times at full precision. | Modification time, creation or birth time where the platform exposes it, and the metadata-change time where it is meaningful. Access time is recorded but never used for change detection — reading a file is not a change. |
| Write what the destination accepts, and record what it actually stored. | Many destinations accept an explicit modification time; some — most object stores — accept none, and expose only their own server-side last-modified value. Where the original cannot be set, it is carried as destination metadata so the round trip can restore it. |
| Never lose precision silently. | Store nanoseconds where the source has them; know that the destination may hold seconds, or two-second granularity on older or network filesystems. A comparison must use the *coarser* of the two resolutions, or every file differs forever. |
| Never rely on time alone for change detection. | §72 puts timestamps **fourth** in the layered comparison, after stable identifiers and versions, metadata versions and size. This document reinforces that order rather than restating the algorithm. |
| Treat clock skew as expected. | Two machines, or a machine and a server, will disagree. A future-dated modification time is a normal observation, not an error, and must not cause a file to be considered permanently newer. |
| Keep time zones out of the model. | Stored times are absolute instants. Time zones and daylight-saving transitions affect *display* and *schedules* (§58), never stored timestamps or comparison. |

**What can go wrong:** timestamp-driven synchronisation loops are the classic failure — a file whose content never changes is re-transferred on every pass because two systems store its time differently. The more dangerous failure is the opposite: a coarse-granularity destination rounds two genuinely different modification times to the same value, a comparison that trusted time concludes "unchanged", and a real edit is never propagated.

---

## 6. Symlinks, boundaries and sparse files

### 6.1 Symlink policy (§75)

§75 gives three policies. All three are legitimate, and which one applies is a per-job, explicit setting.

| Policy | Behaviour | When it is available | Risks |
| --- | --- | --- | --- |
| **Ignore** | The link is skipped entirely and reported as skipped. | Always. **This is the required default.** | The destination is missing something the user could see at the source. Mitigated by reporting, not by guessing. |
| **Copy link where possible** | The link itself is transferred as a link, target string intact, target not resolved. | Only where the destination can represent a symbolic link. | The target may be meaningless at the destination — an absolute path to a directory that does not exist there. A copied link is a dangling link far more often than not. |
| **Follow** | The link is resolved and its target's content is transferred as though it were an ordinary file at the link's location. | Only with explicit opt-in. | The dangerous one. Escape, duplication, loops and unbounded expansion all live here. |

**The hard rule, from §75:**

> **A synchronisation must never accidentally escape its intended boundary.**

The mechanics that enforce it, all of which are required regardless of policy:

| Rule | Detail |
| --- | --- |
| Containment is checked on the **fully resolved** path. | The check is not on the link's target string. It is on the canonical path after every component has been resolved, because an intermediate directory component may itself be a link. |
| Containment is checked **at the moment of use**, not only at plan time. | A link can be replaced between the check and the open. Where the platform offers it, the file is opened by a handle that cannot be redirected, and the containment check is performed on that handle. This is a time-of-check-to-time-of-use race, and it is exploitable. |
| Absolute targets and traversal sequences are never trusted. | A target beginning with `/`, or containing `..`, is resolved and then containment-checked like any other. It is neither rejected on sight nor accepted on sight. |
| Loops are detected and bounded. | A cycle of links, and a chain of links longer than a fixed depth, both terminate with a reported error rather than an unbounded walk. |
| Device boundaries are respected. | Following a link onto another volume, a network mount or a removable device is a distinct event and is reported, because it silently changes the size, the speed and often the residency of the job. |
| Escape is a stop, not a skip. | An attempted escape halts the job and reports it. It is never quietly skipped, because a link pointing outside the boundary in a synchronisation set may be an attack, and an attack that produces no signal is one that will be repeated. |

**Related structures that are not symlinks** and must not be treated as though they were:

| Structure | Why it differs |
| --- | --- |
| Hard links | Several names for one inode, with no direction and no "target". Copying naively duplicates content once per name; a set of hard-linked files can inflate enormously. Preserving the relationship requires the destination to support it, and most do not. Detected by link count and inode identity. |
| macOS firmlinks | System-level bidirectional links joining volumes in one namespace. They are not user data, must not be followed as though they were, and can make a path appear inside a boundary that is physically elsewhere. |
| Finder aliases | **Ordinary files** containing bookmark data, not links at the filesystem layer. They transfer correctly as files, and their targets will usually not resolve on another machine — which is the correct outcome, not a defect to fix. |
| Windows junctions, reparse points and `.lnk` shortcuts | Three further distinct mechanisms with different semantics again. Relevant to the Windows roadmap (§48) and named here so that "symlink" is not assumed to be one universal concept. |

### 6.2 Sparse files (§74, item 15)

A sparse file's apparent size and its allocated size differ, sometimes by orders of magnitude. Disk images, virtual-machine disks, database files and preallocated media files are routinely sparse.

**What CloudMapped must do:**

- **Detect sparseness** by comparing allocated blocks against apparent length, and obtain the hole map where the platform exposes one.
- **Report both sizes separately and everywhere** — in preflight, in the dry-run plan (§81), in progress and in the receipt. A single "size" figure for a sparse file is misleading whichever of the two it reports.
- **Check the apparent size against the destination's `maximumFileSize`** at preflight, because that is the size the destination will see if the holes cannot be preserved.
- **Preserve sparseness where both ends support it**, and where they do not, warn *before* transferring rather than after.
- Never expand a hole into transferred bytes without saying so. A user asking to move a 12 GB-allocated, 1 TB-apparent disk image must be told that the operation is a 1 TB operation before it starts.
- Carry §172's warning where it applies: file synchronisation is not automatically a safe backup mechanism for live databases, virtual-machine disks, active mail stores or transactional workloads. Sparse files are disproportionately these things, so the two rules meet here in practice.

**What can go wrong:** the naive outcome is that a sparse file is read sequentially, its holes materialise as zero bytes, and a transfer the user expected to take minutes takes a day and fills the destination. The subtler outcome is that the copy is byte-identical and verifies perfectly while occupying eighty times the storage — a successful transfer that is nonetheless a failure.

---

## 7. Atomic saves (§46)

### 7.1 The pattern real applications use

Applications do not write over your document. They write a new file and swap it in, so that a crash mid-save leaves either the old version or the new one and never a half-written one. §46 names the pattern directly: **temp file → rename → replacement.**

Concretely, in the applications §46 requires CloudMapped to be tested against:

| Application | Behaviour to expect |
| --- | --- |
| TextEdit | Document-based, coordinated save. Writes to a temporary location and replaces, and expects the operating system's document machinery to be honoured. |
| Preview | Saves and exports through the same document machinery; annotation and re-save produce a full replacement rather than an in-place edit. |
| Finder | Copy, move, rename and duplicate — each a different sequence of filesystem operations, and duplication additionally produces `.DS_Store` traffic in every directory it touches. |
| Microsoft Office | The most demanding case. Creates its own temporary files alongside the document, creates owner lock files, and performs a multi-step swap. Its temp and lock files must not be uploaded as user documents. |
| Image editors | Vary widely, from atomic replace to genuine in-place rewriting of large files. Both must work. |

§77's default exclusion patterns — `*.tmp`, `*.part`, `.DS_Store` — are part of the answer but not the whole of it, because an application's temporary file is often named unpredictably.

### 7.2 What CloudMapped must do

| Requirement | Detail |
| --- | --- |
| **A replace is an update to one identity, not a delete and a create.** | This is principle 1 doing the load-bearing work. The File Provider surface must recognise that the file now at the document's path is the *same logical item* with new content, and produce a new `ContentVersion` for it. |
| **Honour the platform's coordination and version mechanisms** (§47). | Native file coordination and presenter APIs are how an application announces that it is mid-save. CloudMapped participates in that protocol rather than observing the filesystem from outside and guessing. |
| **Implement the stability model, not a delay** (§47). | `ACTIVE → QUIESCING → STABLE → UPLOADABLE`. §47 forbids the "wait two seconds and assume stability" approach in terms. A fixed delay is both too long for a small file and far too short for a large one. |
| **Do not upload transient artefacts as user content.** | Temporary files, lock files and partial writes are recognised and suppressed, both by pattern (§77) and by the stability model, so that a document's remote history is not littered with intermediate states. |
| **Support in-place rewriting too.** | Not every application uses atomic replace. A large file being written in place must reach `STABLE` before it is uploaded, and must not be uploaded repeatedly as it grows. |
| **Handle the replace-during-transfer case.** | If a document is replaced while an upload of its previous content is in flight, the in-flight operation is superseded — cancelled or completed and then superseded — and the newer content wins. It must never be possible for the older bytes to commit last (§65's journalled states carry this). |
| **Keep verification honest across the swap** (§70). | The bytes verified must be the bytes of the version committed. A verification computed against a source file that was replaced mid-flight proves nothing, and §71's repair sequence begins by confirming the source is unchanged for exactly this reason. |
| **Accept the file's full shape.** | If the saved document carries extended attributes, tags or a resource fork, the atomic replace carries them too, and sections 4.3 to 4.5 apply to the replacement as they would to any write. |

### 7.3 Why this is the acceptance test

If CloudMapped treats an atomic save as a delete followed by a create, then in a mirror or two-way configuration the remote copy of the user's document is **deleted** every time they press save, and re-created as a new item with no version history, no share links and no stable identifier. Under a provider with server-side versioning, the version history is destroyed. Under a provider without a trash, the previous version is unrecoverable.

That is why §46 is written as an acceptance criterion against named, real applications rather than as a design note. A File Provider implementation that passes synthetic tests and fails TextEdit has failed, and §254's non-negotiable is the reason.

---

## 8. Reporting loss honestly

Principle 4 needs a concrete surface, and §81's dry-run is it. Before a transfer runs, the plan must state, per item or per class of item:

| Category | Content |
| --- | --- |
| Name changes | Every mapping the transform will apply, with the original and the mapped name, and the reason (reserved, invalid character, length, collision). |
| Collisions | Every case, normalisation or mapping collision, and how it will be resolved. |
| Attribute loss | Which of ACLs, permissions, extended attributes, tags, forks and timestamps the destination cannot hold. |
| Structural loss | Symlinks skipped or resolved; hard-link relationships that cannot be preserved; sparseness that will be materialised. |
| Size surprises | Apparent versus allocated size for sparse files; the real byte count for hard-linked sets. |
| Verification scope | Which content streams the stated verification strength actually covers. |

Where CloudMapped cannot determine an answer, it says **unknown**, and unknown never displays as "fine". This mirrors the three-valued capability declaration in `docs/PROVIDER_SPECIFICATION.md` §5.3: an untested behaviour is unknown, and unknown never resolves to supported.

---

## Open questions

| # | Question | Gate | What it blocks |
| --- | --- | --- | --- |
| 1 | Does CloudMapped write AppleDouble `._` sidecar files to preserve resource forks and extended attributes on destinations that cannot hold them natively? Writing them preserves fidelity and litters shared destinations that other tools and other users see; not writing them means silent, reported loss of forks and attributes. There is no house precedent either way. | — | Section 4.5's sidecar decision, and part of section 4.3. |
| 2 | What are the real filename limitations of the first provider? Length in bytes and characters, forbidden characters, reserved names, case behaviour, normalisation behaviour and whether trailing dots and spaces survive are all unknown, because the provider is unassessed. | **OG-5** | Populating `filenameLimitations` for Bunkr, and every preflight check in sections 3.1 to 3.6 for that provider. |
| 3 | Where do per-provider filename and path limits sit in the limit-precedence model, and can a remote override correct one without shipping a build? The only available vehicle is an unschematised metadata blob. | **OG-3** | Tier 3 of `filenameLimitations` resolution. Tiers 1, 2 and 4 are unaffected. |
| 4 | Can the replicated File Provider surface carry extended attributes, Finder tags and resource forks with full fidelity, and at what cost in materialisation? §44 has **no precedent anywhere in the estate** and is the highest-risk item in the brief, so this must be answered by a prototype rather than by reading documentation. | — | The fidelity claims in sections 4.3 to 4.5 for the desktop product specifically. The transfer-engine behaviour is unaffected. |
| 5 | Is creation or birth time preserved as a first-class attribute? Some platforms expose it readily, some only through newer interfaces, and most destinations have no field for it. Carrying it as destination metadata is possible but adds a write to every transfer. | — | The creation-time row in section 5. |
| 6 | Is the **Follow** symlink policy offered in version 1 at all? It carries every boundary-escape, loop and expansion risk in section 6.1, and Ignore plus Copy-link cover most legitimate uses. Deferring it costs a capability; shipping it costs a security surface that must be tested hard (§170, §171). | — | The third row of section 6.1's policy table. The boundary rules apply regardless. |
| 7 | How are case, normalisation and mapping collisions presented to the user, and can a resolution be remembered per endpoint rather than re-asked on every scan? §78's "keep both" default settles the *behaviour*; it does not settle the interaction. | — | The user-facing half of sections 3.2, 3.3 and 3.7. |
| 8 | Which extended attributes are on the machine-local drop list, and who maintains it? The classification in section 4.3 requires a maintained catalogue, and a wrong entry either leaks machine state to a shared destination or discards something a user relied on. | — | The classification table in section 4.3. |
| 9 | Does the platform's current filesystem compare normalisation-insensitively on case-**sensitive** volumes as well as case-insensitive ones? Behaviour has changed across releases and the documented position and the observed position have differed before. This must be established by test on the supported floor (macOS 15, D-006). | — | The comparison rule in section 3.1. The storage rule — preserve source bytes — holds either way. |
