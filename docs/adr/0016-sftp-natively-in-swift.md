# 16. SFTP is written natively in Swift, on Apple's swift-nio-ssh

- **Status:** **Accepted** — both owner decisions answered on 2026-09-05
- **Date:** 2026-09-05
- **Decision ID:** D-011 (the RSA position) and D-012 (the dependency)
- **Brief:** §28, §31, §39, §44, §75, §99, §104, §105, §117, §153, §160, §254
- **Closes:** ADR-0014's open question — "whether SFTP is implemented natively or, as MeedyaConverter does, by shelling out to `scp`"

## Context

ADR-0014 put S3 and SFTP first and left this question open. S3 is now finished.
This settles the other half, after a survey that read the estate, evaluated every
credible way to speak SFTP from Swift, checked what macOS itself allows, and had
each decisive claim independently attacked before it was relied on.

### The part that is not a choice

Finder integration is the File Provider extension. [ADR-0008](0008-subprocess-boundary-and-sandboxing.md)
gives that extension **"Never"** for spawning a subprocess, and
[`FILE_PROVIDER.md`](../FILE_PROVIDER.md) requires it to work with no Transfer
Service present at all.

So SFTP code that runs *inside* our own process has to exist whatever else is
decided. Shelling out to `scp` cannot serve the one place SFTP is most needed.

Once that code exists, a second subprocess-based backend buys nothing and costs
a second home for the same class of bug. That is ADR-0008's own argument about
rclone, and it applies harder here: the second home would hold a second copy of
the write-then-rename discipline that §254 depends on.

### What the estate actually offers

Almost nothing. There is exactly one real SFTP implementation across every
sibling repository — MeedyaConverter's — and the SSH-specific part of it is about
**109 lines** that run `/usr/bin/scp` to push one whole file.

It cannot list a folder, rename, download, seek or resume. Its execution path has
**no tests at all**. Its password mode has never worked: the password is saved to
the Keychain and then never given to `scp`, and `BatchMode=yes` is prepended so
`scp` cannot prompt for it either. Its `rsync` builder — the one thing that would
have given resume — is dead code the file itself marks as unwired.

§28 requires parity tests against the estate's existing behaviour. Against that,
parity is close to meaningless.

**One thing from the estate must NOT be copied.** Fifteen places across six
repositories use `StrictHostKeyChecking=no`, which the OpenSSH manual confirms
silently accepts a changed host key. §160 forbids exactly that. The product code
in MeedyaConverter uses `accept-new`, which does refuse a *changed* key — but it
silently trusts a first-seen one, sets no `UserKnownHostsFile`, and so quietly
edits the user's own `~/.ssh/known_hosts`.

### The libraries, and why only one survives

| | Verdict | The deciding fact |
| --- | --- | --- |
| **`apple/swift-nio-ssh`** | **Chosen, as the transport** | Apache-2.0. Apple fixed CVE-2026-43798 and cut a release the same day the fix landed. **It does not do SFTP** — the string appears nowhere in the repository — so the file-transfer layer is ours to write either way |
| **libssh2** | Rejected | No release since 2024-10-16, while ten CVEs accumulated against every downloadable version — two of them in `sftp_open()` and `sftp_symlink`, the exact code path a file-moving product lives in. Homebrew is hand-backporting patches that do not apply cleanly. Adopting it means becoming its distributor, permanently, for the layer that carries users' credentials |
| **Citadel (the package)** | Rejected as a dependency, accepted as a **source to seed from** | MIT, so lifting the code is legally clean with attribution. But its transport comes from a zero-star fork on a stranger's account, pushed once, 87–91 commits behind Apple, and therefore provably missing a July fix for a flaw a hostile server triggers against a client that connects |
| **mft, NMSSH, SwiftSH, Shout** | Rejected | All wrap libssh2, inheriting everything above. `mft`'s licence would additionally have forced a question that choosing something else avoids entirely |
| **A macOS system framework** | Does not exist | There is no public Apple API for SFTP or SSH client work. §99 prefers an operating-system API; there is none to prefer |

### The quiet reason that matters more than any CVE count

The two APIs have **opposite failure shapes**.

In libssh2, checking who you are actually talking to lives in a separate object
the session never consults. Searching its `session.c`, `kex.c`, `hostkey.c`,
`transport.c` and `userauth.c` for the known-hosts machinery returns nothing in
all five. Forget the check and the connection completes against any server
presenting any key, silently. None of libssh2's own SFTP examples check.

In `swift-nio-ssh`, the object that decides whether to trust a server is a
**required parameter**, and no accept-everything version ships outside its test
target. You cannot forget it, because it will not compile.

§160 says never silently accept a changed SSH host key. That single difference in
API shape outweighs any comparison of features.

## Decision

**Write SFTP as a native Swift provider** at `Sources/CloudMappedRuntime/Providers/SFTP/`,
built on `apple/swift-nio-ssh`, with the SFTP version-3 message layer **seeded
from Citadel's MIT-licensed code**, modified and owned by CloudMapped.

Declare exactly seven capabilities, the same seven S3 declares:
`upload`, `download`, `rename`, `delete`, `containers`, `nestedFolders`, `ranges`.
Withhold `quota` and `remoteChecksum`, for the reason already written into
`S3Provider`: a capability that holds against some servers and not others is a
trap.

**Ship no subprocess-based SFTP backend.** Use Apple's `/usr/bin/sftp` *inside
the test harness* as §28's parity oracle — it is a complete client, Apple-signed,
at a fixed path on a sealed read-only volume, and diffing against it is a real
comparison where the estate offers a near-useless one.

### Amended 2026-09-05: the message layer was written by hand after all

**This departs from the decision recorded above, so the reasoning is recorded
here rather than left in a commit message.**

Reading Citadel's SFTP layer through before lifting it changed the answer. The
message layer turns out to be small — a four-byte length, a one-byte kind,
big-endian numbers, length-prefixed runs of bytes — and the whole difficulty is
in what happens when the bytes are **wrong**.

That part is exactly what an inherited implementation with no tests would not
have got right, and it is the part CloudMapped has to own regardless. Citadel's
own open issue #68 is a ranged read that ignores the length asked for, sitting on
precisely the primitive `.ranges` depends on; inheriting that and then debugging
it is not obviously cheaper than writing four hundred lines with tests attached.

Two things also emerged in the writing that a lift would probably have carried
over unexamined:

- **Filenames are bytes, not text.** Version 3 says nothing about encoding.
  Converting a name the usual way replaces what it cannot read, and since the
  name is also the address, that asks for a file that does not exist — and two
  different unreadable names collapse into one. The same mistake, in a different
  costume, as the XML reader that trimmed spaces off S3 keys.
- **A listing that runs out part-way is not a shorter listing.** Returning what
  was read hides the rest, and a sync acting on that could decide files had been
  deleted.

What stands from the original reasoning: the probe that proved the API fits, and
the decision not to depend on the Citadel *package*. What changes is only where
the four hundred lines came from. The estimate of what CloudMapped ends up
owning — three to four thousand lines — is unaffected, because owning it was
always the point.

### Why seeding was the original plan

A probe was actually built: a package at Swift 6 language mode on the macOS 15
floor, depending on Apple's package, with Citadel's SFTP client layer dropped in.
Result: **thirty mechanical concurrency errors in two files, and zero
API-compatibility errors.** Citadel's SFTP layer touches two symbols from Apple's
package and both are public there.

The alternative is retyping twenty-seven packet formats by hand, which trades
somebody else's known bugs for our own unknown ones. Seeding buys **correctness
of protocol encoding, not calendar time** — the code still has to be tested and
owned either way.

It also converts one caution into a concrete first task. Citadel's open issue #68
— a ranged read that ignores the length asked for — sits on exactly the primitive
`.ranges` depends on. That is the first thing to test in lifted code, not the
last.

## What this costs, stated without softening

- **We are writing and owning a file-transfer protocol implementation.** Roughly
  three to four thousand lines once the host-key trust store, identity map, error
  classification and write discipline are counted. The specification is an
  Internet-Draft that **expired on 1 April 2002** and never became a standard.
  Interoperability is convention.
- **We inherit unreviewed, untested code.** Citadel ships no SFTP tests. A
  compile proves the shapes fit. It proves nothing about the wire.
- **No RSA, at all.** `swift-nio-ssh` supports Ed25519 and ECDSA only. A server
  presenting an RSA host key cannot be reached, and a user whose only private key
  is RSA cannot sign in. **This is OG-10 and it is the owner's to answer.**
- **No ssh-agent, no keyboard-interactive sign-in.** With the sandbox making
  `~/.ssh` our container's rather than the user's, there is no quiet pickup of an
  existing key. The user hands us a key file through an open panel.
- **A pre-1.0 dependency at the security-critical layer, and CloudMapped's first
  external dependency of any kind** — `Package.swift` currently declares zero.
  Apple's package has been at 0.x for seven years and has broken source
  compatibility once. **This is OG-11 and it is the owner's to answer.**
- **A concurrency bridge to write and test.** Apple's package predates
  async/await and its configuration type is explicitly not safe to share between
  tasks; every provider method is asynchronous.
- **Two gaps in the shared contract ship open.** An item can only be a file or a
  folder, so a symbolic link is either reported as a file — and then followed,
  which is precisely what `FILESYSTEM_SEMANTICS.md` §75 forbids — or left out,
  which is a listing that hides things. And there is nowhere to carry POSIX
  permissions, so an uploaded script arrives non-executable.
- **SFTP's best feature ships unusable.** Its write takes a byte offset, so
  resuming an upload is natural — and `upload` has no offset parameter. Not
  available until #59.
- **The conformance suite will fail on a real account.** It gives up after 64
  pages; at OpenSSH's hundred entries per read that is a 6,400-item ceiling, and
  a real home directory can exceed it.
- **Half a second per handshake**, measured, against 0.02s for the bare
  connection. A File Provider extension is stopped soon after each request, so
  where the connection lives has to be answered early.
- **Nothing has been run against a real SFTP server.** Not once, by anybody in
  this chain.

## Two things the owner decided (§202)

Both answered on 2026-09-05. An ADR never closes a gate on the project's own
authority; these were asked and answered.

**OG-10 — the RSA gap. Answered: accept it.** Choosing Apple's package means CloudMapped cannot reach
an SFTP server that presents an RSA host key, and cannot sign in for a user whose
only key is RSA. That narrows who the product can serve. It is a promise about
the product, not an engineering detail, and nothing in this research could size
the affected population. If the answer is "RSA-only servers must work", this
decision needs revisiting — and the alternatives that *do* support RSA are
precisely the ones rejected on security grounds.

**OG-11 — accepting a pre-1.0 dependency at the security-critical layer. Answered: approved.** The
licence is clean and no legal question arises. The *maintenance* commitment is
real: a package that has been at 0.x for seven years, with no public statement
about long-term support, carrying the encryption for a product that moves users'
files. §99's order permits a mature maintained dependency; whether "0.x for seven
years, actively maintained by Apple" satisfies "mature" is a judgement about
risk appetite, and rule 7 put that with the owner. The owner accepted it.

### What the two answers oblige

**From D-011 (accept the RSA gap):** the limitation must be said BEFORE anything
is entered, on the screen where an SFTP connection is added — not after a failed
attempt. When a server presents an RSA host key the message must say exactly
that and say what would fix it; "could not connect" sends somebody to check their
password. The same applies to a key file: if it is RSA, say so when it is chosen.

**From D-012 (approve the dependency):** pin an exact version and record it in
`DEPENDENCIES.md` and `THIRD_PARTY_NOTICES.md` (§105). Watch it — a pre-1.0
package going quiet is the specific risk accepted, and noticing a year late is
the failure mode. Keep the boundary thin, so that replacing it later moves as
little of CloudMapped as possible. And never disable the server-identity check:
its being a required parameter is the main reason this option won, so a
test double that accepts anything must never exist outside a test target.

## Amended 2026-09-05: the parity oracle turned out to be better than hoped

The plan was to use Apple's `/usr/bin/sftp` as §28's comparison. It turns out
macOS also ships `/usr/libexec/sftp-server` — the SERVER side — which speaks the
protocol over a plain pipe with no network, no account and no server to set up.

That is a far better oracle. The whole message layer is now driven against
Apple's own implementation on every test run: the opening handshake, writing and
reading a file at explicit positions, listing a folder, asking about a path with
and without following a shortcut, both kinds of rename, and several questions
outstanding at once answered by number.

Two things it established that were previously assumptions:

- The plain rename really does refuse to replace an existing file, and the
  replacing extension really is offered by this server. That decides a product
  behaviour, and it is now measured rather than read out of an expired draft.
- The flag that makes a create safe really is honoured. Without it a create
  silently replaces whatever was there.

**Recorded explicitly, because it was an inference before:** D-007 governs what
CloudMapped *ships*. It confines subprocesses to the background service and
forbids them in the Finder extension. It says nothing about a test harness, and
nothing in the shipped SFTP code launches anything.

**One finding worth carrying forward.** The test's first attempt built paths with
`URL.appendingPathComponent`, which puts a name through Foundation's own
normalisation — an accent written as a letter plus a combining mark comes out as
the single-character form. The name reaching the server was therefore not the
name asked for, and it looked exactly as though the server had mangled it. The
filesystem does no such thing; bytes written are bytes read back. The lesson is
the one `SFTPFilename` already encodes: a filename must not be handed to `URL`.

## What is being done anyway, because it does not depend on the answers

- A documentation contradiction found by this research and verified
  independently: `ARCHITECTURE.md`, `ROUTING.md` and `SECURITY.md` all granted
  the CLI permission to spawn a subprocess, while ADR-0008 and `PROJECT.md`'s
  D-007 row both say it may not. ADR-0008 records having been corrected on this
  exact point; the three documents were never updated to match. **Fixed.**
- Recording explicitly that D-007 governs what CloudMapped *ships*, and does not
  reach the test harness — which is what permits `/usr/bin/sftp` as a parity
  oracle. It was an inference; it is now written down.
- Issues opened for the two contract gaps, the conformance page ceiling, and the
  Keychain pattern's latent defect.

## Consequences

- ADR-0014's open question is answered in the direction it already leaned.
- SFTP fits the existing contract **better than S3 does** in the place that
  counts. `S3Provider`'s own header admits a single upload must be held in memory
  because the signature covers a fingerprint of the whole body; SFTP's write is
  naturally a pull loop, which is the shape `ByteChunks` was built for.
- Writing it ourselves is what makes §254 achievable. An SFTP write goes straight
  to the final filename, so an interruption leaves a truncated file that looks
  complete. Version-3 change detection is a size and a whole-second timestamp
  with no checksum at all. Writing to a temporary name and renaming — and
  refusing rather than accepting a window where the file does not exist when the
  server lacks the atomic rename extension — is only available to code we
  control.
- §153: the two contract gaps, if closed, are specification-version changes
  affecting every provider.
