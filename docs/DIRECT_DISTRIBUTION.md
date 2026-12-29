# CloudMapped Direct Distribution

This document governs how a CloudMapped build becomes something a user can safely install outside an application store: the signing chain from Developer ID through Hardened Runtime, notarisation, stapling and Gatekeeper validation; which entitlements each process is permitted to hold and what decision D-007 costs in entitlement terms; how nested code inside the bundle is signed; the package formats per platform and which of them are actually reachable today; how signing material reaches continuous integration; and what must be proven before any build is published. Type names and component boundaries are taken from [`ARCHITECTURE.md`](ARCHITECTURE.md) and are not redefined here. No CloudMapped product code exists yet, no shipped release to a user was found in any surveyed repository at the revisions surveyed, and the Apple Developer Team ID has not been supplied; everything below is normative specification written in the future voice, and nothing in it describes a build that has been produced, signed or notarised.

---

## 1. Scope

| In scope | Out of scope, and where it lives |
| --- | --- |
| macOS direct distribution: signing identity, Hardened Runtime, entitlements per target, notarisation, stapling, Gatekeeper validation, DMG packaging, the signing material and its handling in CI, and the pre-publication evidence checklist. | **Update delivery** — how an installed copy learns about and applies a new build: [`UPDATES.md`](UPDATES.md) (§119–§127). |
| The package-format position for Windows and Linux, stated as roadmap and not as capability. | **Third-party component admission and pinning**: [`DEPENDENCIES.md`](DEPENDENCIES.md) (§105, §218, §219). |
| The relationship between distribution channel and available functionality, because D-007 makes them dependent. | **The engineering security model** — credential handling, privilege confinement, logging redaction: [`SECURITY.md`](SECURITY.md). |
| | **Where subprocesses may run at all**: [`ARCHITECTURE.md`](ARCHITECTURE.md) section 6.3, which this document does not reopen. |

**"Direct" is a defined term in this project.** It names the distribution channel in which CloudMapped ships a Developer ID signed, notarised bundle to a user directly, rather than through an application store. It is not a synonym for "unsigned", "developer build" or "sideloaded". D-007 keys the availability of `RcloneExecutor` to it, so the word carries functional weight and must be used precisely.

App Store distribution is **not** a current target. D-007's recorded revisit condition is that it becomes a requirement, at which point the two-target split described in section 3.5 has to be designed properly rather than improvised.

---

## 2. The signing chain (§128)

§128 names five things: Developer ID, Hardened Runtime, notarisation, stapling and Gatekeeper validation. They are one chain, and each link exists to make the next meaningful.

| # | Link | What it is | What CloudMapped must do | How it is proven |
| --- | --- | --- | --- | --- |
| 1 | **Developer ID Application certificate** | The certificate Apple issues for distributing software outside the App Store. | Sign every Mach-O in the bundle with the organisation's Developer ID Application identity. The signing identity string must be asserted to contain `Developer ID Application` before the build starts — an identity that is present but wrong produces a build that fails much later and much more expensively. | `codesign --display --verbose=4` on the bundle names the expected authority chain. |
| 2 | **Hardened Runtime** | A set of runtime protections — library validation, restrictions on unsigned executable memory and dynamic-linker environment variables, and others — that a binary opts into at signing time. | Sign with `--options runtime`. Exceptions are entitlements, are granted per target, and each one is an explicit, justified weakening (section 3). | `codesign --display --verbose=4` shows the runtime flag; `codesign -d --entitlements :-` shows exactly which exceptions each binary carries. |
| 3 | **Secure timestamp** | A trusted timestamp on the signature, so the signature remains valid after the certificate expires. | Sign with `--timestamp`. Never `--timestamp=none`, and never a build produced with no network reachability to the timestamp service. | The timestamp appears in the `codesign --display` output. |
| 4 | **Notarisation** | Apple scans the signed artefact and issues a ticket saying it has seen it and found no known malicious content. | Submit the archived bundle and wait for the result. On failure, fetch and print the notarisation log — a rejected submission is useless without it, and this is the single most common cause of a stalled release. | The submission's status is `Accepted` and the log is captured in the build record either way. |
| 5 | **Stapling** | Attaching the notarisation ticket to the artefact itself. | Staple the application bundle, then staple the DMG, then validate both. | `xcrun stapler validate` succeeds on the application and on the DMG. |
| 6 | **Gatekeeper validation** | The assessment macOS performs on first launch. | Assert it in CI on a freshly produced artefact, not on the developer's machine where the artefact may already be trusted for unrelated reasons. | `spctl --assess --type exec --verbose` on the application, and `--type install` on the disk image, both accepted. |

**Why stapling is not optional.** Without a stapled ticket, the first launch requires the machine to reach Apple's notarisation service. A user opening CloudMapped on an aeroplane, behind a restrictive corporate proxy, or on a network where that service is unreachable, gets a refusal that looks like a broken download. Stapling makes first launch work offline. For a product whose entire purpose is moving data across networks that sometimes do not work, this is not a detail.

**The chain must be re-provable from CI output.** The project's definition of done requires evidence pasted from a real run rather than asserted, and a release is exactly the case where a claim is most tempting and least verifiable after the fact.

### 2.1 What the estate already proves

The verified survey found a complete, working Developer ID → Hardened Runtime → notarisation → stapling → DMG pipeline in the most mature Apple codebase in the organisation. It is a pipeline to lift, and the parts worth naming are:

| Artefact | What it does that is worth copying |
| --- | --- |
| `scripts/codesign.sh` | Recursive signing of nested Mach-O objects with `--options runtime --timestamp`, **deliberately not `--deep`**, and per-binary entitlements. Parameterised by two paths at the top, so it is portable between projects. |
| `scripts/notarize.sh` | Archives the bundle, submits and waits with a bounded timeout, staples, validates, and dumps the notarisation log on failure. |
| `scripts/create-dmg.sh` | Builds the disk image with `hdiutil`, adds an `/Applications` symlink, compresses with UDZO at maximum, and has **no Homebrew dependency** — so it runs identically on a clean CI runner and a developer's machine. A second independent implementation of the same shape exists elsewhere in the estate. |
| `.github/workflows/release.yml` | A fail-fast precheck on a cheap Linux runner that asserts all six `APPLE_*` secrets are present **and** that the signing identity contains `Developer ID Application`, before a single macOS runner minute is spent. Worth copying on its own merits. |

Lifting these is a §99 step-2 answer — a mature, maintained, in-house implementation — and it is recorded as such in [`DEPENDENCIES.md`](DEPENDENCIES.md).

**What the estate does not prove:** no shipped release to a user was found in any surveyed repository. No App Store submission was found in any of them, and the only tags found were pre-release Direct tags. The evidence is a read-only survey of specific repositories at specific revisions, so the organisation's history beyond those repositories is unknown; what the survey supports is that there is nothing here to reuse as release experience. Everything above is proven to *produce a valid artefact*; none of it is proven against the operational reality of a first public release. CloudMapped's first release must budget for that.

---

## 3. Entitlements, and what D-007 costs

### 3.1 The rule

§128 says **prefer sandbox where practical**. "Where practical" is not a product-wide answer — it resolves **component by component**, and D-007 is the resolution.

| Component | Sandboxed | Entitlement posture | Why |
| --- | --- | --- | --- |
| **CloudMapped Desktop** (the application) | Yes | App Sandbox; network client; user-selected file read/write; app-scoped bookmarks; App Group (**OG-6**); Keychain access group (**OG-6**, **OG-7**). No Hardened Runtime exceptions. | It is a document-and-settings surface with no reason to hold a relaxation. |
| **File Provider extension** | **Yes, mandatory.** The system will not host it otherwise. | The File Provider entitlement, App Sandbox, network client, and the shared App Group and Keychain access group. **No `cs.*` exception, ever.** | It is an app *extension* with a tighter sandbox and a short, system-managed lifecycle. D-007 forbids it from spawning a subprocess, and it loads nothing into itself beyond its own signed code and system frameworks, so no Hardened Runtime exception is justifiable for it. |
| **User Session Agent** | Yes | The same shape as the application, plus whatever background-session capability the launch mechanism requires. **No `cs.*` exception.** | Native Swift executors only; never spawns. |
| **Background Transfer Service** | Distribution-dependent | Native Swift always. **In Direct builds only, and only if the build actually bundles rclone**, it is the sole target permitted to carry a Hardened Runtime exception at all — and only one justified by what a named process actually loads into itself. Launching a separately signed executable requires no exception. | This is the one process D-007 permits to spawn, and only in Direct builds. |
| **CloudMapped CLI** | Not sandboxed | Subject to the same binary-trust rules (§104) as everything else. | Mode C is an operator tool; it is not hosted by the system on the system's terms. |
| **Embedded runtime in a host application** (Mode A) | Inherits the host's status | CloudMapped adds no entitlement requirement of its own beyond network access. Native Swift is the only universally available executor set. | The host owns its own entitlements and its own distribution channel; CloudMapped must not force either. |

### 3.2 The five consequences D-007 has for entitlements

This is the section that makes D-007 operational rather than philosophical.

1. **The File Provider extension gets the minimal sandboxed set and no Hardened Runtime exception, in any build, on any channel.** This is not a preference. It is what makes the extension safe to be the process the operating system launches on demand with the user's files in reach.

2. **If any `cs.*` exception is ever granted, only the Background Transfer Service may carry it** — `cs.disable-library-validation`, `cs.allow-unsigned-executable-memory` or `cs.allow-dyld-environment-variables`. None of the three is implied by shipping a third-party executable. **Library validation governs the libraries and frameworks loaded *into* a process; it does not govern whether a process may *launch* a separate executable.** A separately launched helper is its own process with its own signature, so rclone's third-party provenance alone justifies no entitlement exception whatever. Any exception must be justified **per helper**, against what that helper actually loads into itself, and the default expectation is that none is needed. The verified survey found a sibling application setting all three in its Direct build; that evidences *its* configuration and *its* needs, and does not establish a general necessity. CloudMapped's posture is therefore stricter than the sibling's: confine any exception to one target, and require a specific, named loading reason before granting one at all.

3. **Because relaxations are per-target and signing is per-binary, entitlements must be applied per binary.** A single entitlements file applied to the whole bundle would spread the Service's weakening across the application and the extension. This is the concrete reason the proven house script signs recursively, inside-out, with per-binary entitlements and **deliberately does not use `--deep`** (section 4).

4. **A build with `RcloneExecutor` compiled out must be signable with no relaxations at all, and CI must produce that variant.** ARCHITECTURE section 6.3 requires the platform to be fully functional with rclone compiled out. The entitlement set is the mechanical test of that claim: the no-rclone build must carry no `cs.*` key on any binary, and if a target asks for one, the request has to name the library it needs to load into itself and why — the presence of a bundled executable is not on its own an answer.

5. **Every relaxation is recorded with its justification and reviewed each release.** An entitlement granted once and never revisited outlives the reason it was granted. The review question is always the same: which binary needs this, and what breaks if it is removed?

### 3.3 The correction this document must not repeat

There is a memo in the estate recording that `Foundation.Process` is incompatible with App Sandbox, and it was the stated reason a sibling project split into two distribution targets. **That framing is wrong**, and an independent review caught it before it reached CloudMapped's design. A sandboxed application may execute a helper it ships inside its own bundle, and a helper signed with `com.apple.security.inherit` runs under the parent's sandbox, inheriting the parent's **static** entitlements.

A second independent review then found an error in the *replacement* reasoning: it had leaned on library validation blocking third-party binaries. It does not. **Library validation governs what a process loads into itself, not what it launches**, so a helper's third-party provenance alone compels no entitlement exception, and none of the surveyed evidence shows that bundling such a helper is categorically impossible in a store build. It took two reviews to reach the position recorded here, which is why the constraints below are stated narrowly and each one is tied to a mechanism.

The real constraints — an inherited sandbox transfers the parent's **static** entitlements but **not** the dynamic access it acquired at runtime, so security-scoped bookmarks and user-selected file grants reach the child only when handed over explicitly, by passing a file descriptor or a bookmark the child resolves, which is real engineering to be designed rather than a free consequence of inheriting; an app extension's sandbox and lifecycle make it a poor subprocess host; and store review adds further restriction — are set out in [`ARCHITECTURE.md`](ARCHITECTURE.md) section 6.3 and [`FILE_PROVIDER.md`](FILE_PROVIDER.md). They are narrower than the blunt claim and still decisive: D-007 confines `RcloneExecutor` to the Background Transfer Service in Direct builds, and that decision is unchanged. This document restates the entitlement consequences only, and does not reopen it.

### 3.4 App Groups and Keychain access groups are blocked, not merely undecided

Both are prefixed with the Apple Developer Team ID, and both are **case-sensitive at codesign time**. The Team ID has not been supplied (**OG-7**), and the App Group identifier that must be shared with a sibling application has not been agreed with that repository (**OG-6**). The verified survey found the estate already carries two bundle identifiers differing only by letter case, which is precisely how this goes wrong.

Neither blocks scaffolding. Both block any real signing, and **OG-6** must be settled with the other repository before either side signs, because a mismatch is only discovered at runtime when shared state silently fails to be shared.

### 3.5 If App Store distribution ever becomes a requirement

D-007's revisit condition. It would force a two-target split, because the store variant's entitlement posture and review constraints differ from the Direct build's. The reason is store review policy, **not** library validation, and nothing surveyed establishes that bundling a third-party executable is categorically impossible in a store build — that question would have to be settled against Apple's review rules at the time rather than assumed either way. The shape exists in the estate — a target-template pattern generating an App Store target and a Direct target from one definition — and would be the starting point. It is not designed here and must not be half-built in anticipation: a distribution split that exists in the project file but is never produced or tested is a liability, not an option.

---

## 4. Signing nested code

A CloudMapped bundle is not a single binary. It contains an application, a File Provider extension, an Agent, potentially a Service, and — in a Direct build that includes it — a bundled executable. The signing order and mechanism are therefore load-bearing.

| Rule | Reason |
| --- | --- |
| **Sign inside-out.** Bundled executables and helpers first, then frameworks, then extensions, then the containing application last. | Signing an outer bundle seals the hashes of everything inside it. Anything signed afterwards invalidates the outer signature. |
| **Never sign with `--deep`.** | `--deep` applies one identity and one entitlement set across all nested code, which is exactly the blanket weakening section 3.2 forbids. It is also documented by Apple as unsuitable for distribution signing. Verification may walk the bundle; signing must not. |
| **Apply entitlements per binary.** | Each target's entitlement file is passed with that target's signing invocation. There is no bundle-wide entitlement file. |
| **`--options runtime --timestamp` on every Mach-O.** | Hardened Runtime and the secure timestamp are per-signature properties, not bundle properties. |
| **Re-sign, never patch.** Any change to bundle contents after signing — including an updater "helpfully" replacing a component — invalidates the signature and the stapled ticket. | This is the mechanical reason behind §124's prohibition on a runtime rewriting components inside another application's signed bundle. See [`UPDATES.md`](UPDATES.md) section 6.1. |
| **Verify after signing, with `--strict`.** | `codesign --verify --deep --strict --verbose=2` walks the whole bundle and is the only cheap way to catch an ordering mistake before notarisation does, expensively. |

---

## 5. Package formats (§129)

### 5.1 macOS — DMG is the reachable format

| Format | Position |
| --- | --- |
| **DMG** | **The format CloudMapped ships.** Built with `hdiutil`, carrying an `/Applications` symlink, UDZO-compressed, with no dependency on any package manager being installed on the build machine. The disk image is itself signed and has the notarisation ticket stapled to it, so both the image and the application it contains validate offline. |
| **PKG** | §129 allows it "if justified". A system-scope LaunchDaemon (§106–§110) does **not** by itself supply that justification — see 5.2. A PKG is justified only by a deployment model that genuinely needs one: managed or MDM rollout, or provisioning before the application is ever launched. **It is not currently reachable — see 5.2.** |

### 5.2 PKG is blocked by OG-4

> **No Developer ID *Installer* certificate and no `APPLE_INSTALLER_*` secrets were found in any surveyed repository or in the organisation secrets the survey could read.**

A PKG must be signed with a Developer ID Installer certificate, which is a different certificate from the Developer ID Application certificate CloudMapped will use for the bundle. The verified survey found that a sibling project **removed** its PKG and product-signing path for exactly this reason. So PKG is not a choice CloudMapped is currently free to make.

This matters less than it first appears. §229's `Service/` component is the shape once assumed to need a PKG to install a LaunchDaemon, and §107 requires transfers and sync to be capable of running with no user interactively logged in. But **on the macOS 15 deployment floor set by D-006, `SMAppService.daemon(plistName:)` registers a LaunchDaemon bundled inside the application bundle, with the user approving it once, and no installer package at all.** A PKG and a Developer ID Installer certificate are needed only for deployment models that genuinely require one — managed or MDM rollout, or provisioning the daemon before the application has ever been launched.

**OG-4** is therefore narrower than it looked: it is a choice of **deployment model**, not a gate on whether a LaunchDaemon can exist at all. It remains open and is not settled here, because choosing the installer path incurs real provisioning work nobody has done, and because §107's unattended-operation wording has not been pinned down. The options are:

| Option | What it needs | What it costs |
| --- | --- | --- |
| **Register a LaunchDaemon bundled in the application** with `SMAppService.daemon(plistName:)`. No installer package and no Developer ID Installer certificate. | The daemon's property list inside the application bundle, and the user approving it once in System Settings. Available well below D-006's macOS 15 floor. | The user must launch the application once for the daemon to be registered, and can disable it in System Settings. It is root-scope code, so [`SECURITY.md`](SECURITY.md)'s privilege-confinement rules apply with full force. |
| **Provision the installer certificate** and the `APPLE_INSTALLER_*` organisation secrets, then ship a PKG for the Service. | An Apple Developer account action and new secret handling. Downstream of **OG-7**. | A second signing identity, a second package format, and a second set of pre-publication assertions to maintain — justified only by managed/MDM rollout or provisioning before first launch. |
| **Register the Service as a per-user agent** through the modern ServiceManagement API, needing no installer at all. | Confirmation that a per-user agent satisfies §107's unattended-operation requirement. | May not satisfy §107 if the requirement is genuinely "no user session at all". |
| **Ship a DMG that registers the agent on first run.** | The same confirmation as above. | The user must launch the application once before background operation begins — which must be stated honestly rather than assumed. |

One thing none of these options settles: **agent-versus-daemon placement does not by itself determine App Sandbox status.** That is a separate decision about the target's own entitlements and must be made explicitly, not read off the launch scope.

[`ARCHITECTURE.md`](ARCHITECTURE.md) section 6.4 requires the Service's installation mechanism to sit behind a boundary so that any of these can be adopted without redesigning the process model. This document adds only the distribution consequence: **a build that assumes a PKG cannot currently be produced.**

### 5.3 Windows and Linux

§129 lists MSIX, MSI and signed installers for Windows, and deb, rpm, AppImage and possibly Flatpak for Linux. §48–§50 place those clients on the roadmap. They are **not** present-day capability and this document does not specify them.

The one requirement that binds now: **packaging is a separate stage from producing the build output.** If packaging is entangled with the build, a second platform becomes an architectural change instead of an added step. This is the same discipline §206 applies to the code — platform specifics live where platform specifics belong.

---

## 6. Signing material and continuous integration

### 6.1 The standing owner directive: no `fastlane match`

> **CloudMapped does not use `fastlane match`. Certificates are imported directly from organisation secrets.**

This is a standing owner directive recorded in the estate — in a sibling repository's `Fastfile` and its Apple-native strategy document — that the brief itself is silent on. It is followed here. The practical shape is: the certificate and its passphrase live as organisation-level GitHub secrets; a workflow imports them into a temporary keychain created for that run; the keychain is deleted when the run ends, whether it succeeded or not.

### 6.2 The secrets

The verified survey confirmed these exist at organisation level, documented in a sibling repository's signing-secrets setup guide.

| Secret | Purpose | Used by |
| --- | --- | --- |
| `APPLE_CERTIFICATE` | The Developer ID Application certificate and private key, base64-encoded. | Keychain import. |
| `APPLE_CERTIFICATE_PASSWORD` | Its passphrase. | Keychain import. |
| `APPLE_SIGNING_IDENTITY` | The identity string `codesign` selects. | Signing, and the precheck assertion. |
| `APPLE_ID` | The Apple ID used for notarisation. | `notarytool`, Apple-ID credential path. |
| `APPLE_PASSWORD` | The app-specific password for that Apple ID. | `notarytool`, Apple-ID credential path. |
| `APPLE_TEAM_ID` | The Developer Team ID. | Notarisation, and the prefix for App Groups and Keychain access groups. **OG-7.** |
| `ASC_API_KEY`, `ASC_ISSUER_ID`, `ASC_KEY_ID` | App Store Connect API key credentials. | `notarytool`, API-key credential path — an alternative to the Apple-ID path above. |
| `APPLE_INSTALLER_*` | Developer ID Installer certificate and passphrase. | **Not found by the survey.** Required only for PKG, which is in turn required only by a managed or pre-launch deployment model — see 5.2, **OG-4**. |

Handling rules, which are not negotiable:

- **Never echo a secret**, never write one into a log, and never pass one where a command trace would capture it. If a secret is ever suspected of exposure, report its location and type — never its value — and treat it as compromised and requiring rotation.
- **Signing runs in a protected environment.** §215 requires GitHub environments per channel with production signing assets protected; only the workflows that must sign may reach the signing secrets.
- **Least workflow permissions** (§216), no `pull_request_target` with secret exposure, and third-party actions **pinned by commit SHA**. The estate enforces pinning with a check script and CloudMapped adopts the same enforcement.

### 6.3 The fail-fast precheck

Before any macOS runner starts, a cheap Linux job asserts:

1. All six `APPLE_*` secrets are non-empty.
2. `APPLE_SIGNING_IDENTITY` contains the string `Developer ID Application`.

This exists because the failure it catches — a present but wrong identity — otherwise surfaces at the signing step, after a full build has been paid for, and often with an error message that does not name the cause. It is lifted directly from the proven house workflow.

### 6.4 OG-7 blocks all of it

The Apple Developer Team ID has not been supplied. Without it there is no real signing, no notarisation, no App Group prefix and no Keychain access group. It does **not** block scaffolding, project generation, the library test suite, or writing any of the scripts described here. It blocks the moment any of them has to produce an artefact a user could install.

---

## 7. Branch, channel and artefact (§212, §213, §215)

| Branch (§194) | Channel (§120) | Artefact | Environment (§215) | Signed and notarised |
| --- | --- | --- | --- | --- |
| `working/*` | none | Development artefact only. Never published to a user. | none | Not required. |
| `alpha` | Alpha | DMG, `X.Y.Z-alpha.N` | `alpha` | Yes — an unsigned artefact is not a representative test of the thing users will run. |
| `beta` | Beta | DMG, `X.Y.Z-beta.N` | `beta` | Yes. |
| `release-candidate` | Release Candidate | DMG, `X.Y.Z-rc.N` | `release-candidate` | Yes. |
| `main` at a stable tag | Stable | DMG, `X.Y.Z` | `production` | Yes. Production signing assets are protected. |

Two notes:

- **Every channel's artefact goes through the full chain.** Signing only at Stable means the first time the signing path is exercised for a release is the release itself. §127's compatibility matrix and the pre-publication checklist in section 9 apply to every channel.
- **`Stable` and `main` name the same tier.** §120 and §194 describe it twice; the project reads it once. See [`UPDATES.md`](UPDATES.md) section 3.2.

Every build embeds §214's identification: version, build, Git SHA, channel, build date, platform, architecture, runtime version and integration protocol version. Diagnostics and the updater both depend on it being present and correct.

---

## 8. Release artefacts and supply-chain evidence (§219)

§219 asks that release artefacts carry, where possible, SHA-256, an SBOM, provenance, attestation and signing. The **policy** for these lives in [`DEPENDENCIES.md`](DEPENDENCIES.md) section 9, because it governs the whole dependency graph and not just the packaging step. What belongs here is the distribution half:

| Artefact | Requirement at publication |
| --- | --- |
| **SHA-256 of every published file**, including the DMG. | Published alongside the artefact, in a form a user can check, with the verification command documented. |
| **The signature and stapled ticket.** | Section 2. This is the primary authenticity control for a directly distributed application; the checksum is a corruption check, not an authenticity check, because whoever can replace the artefact can replace the checksum beside it. |
| **The build identification record** (§214). | Embedded in the bundle and reproduced in the release notes, so a support conversation can establish exactly which build a user is running. |
| **SBOM, provenance and attestation.** | Required by §219 "where possible". The generator and format are an open question — see [`DEPENDENCIES.md`](DEPENDENCIES.md). |

---

## 9. Pre-publication checklist

No build is published until every row produces the stated evidence, captured in the release record. Assertions run against a **freshly produced artefact on a clean runner**, never against a developer's local copy where the artefact may already be trusted for unrelated reasons.

| # | Assertion | Command shape | Passing evidence |
| --- | --- | --- | --- |
| 1 | Signing identity is a Developer ID Application identity. | precheck assertion on `APPLE_SIGNING_IDENTITY` | The identity string, with the certificate serial redacted. |
| 2 | Every Mach-O in the bundle is signed, with Hardened Runtime and a secure timestamp. | `codesign --verify --deep --strict --verbose=2` | Clean output, no `not signed`, no `nested code` complaint. |
| 3 | **The File Provider extension carries no Hardened Runtime exception.** | `codesign -d --entitlements :-` on the extension | The entitlement list, asserted to contain no `com.apple.security.cs.*` key. This assertion is the mechanical enforcement of D-007 and section 3.2 rule 1. |
| 4 | Relaxations, if any, appear on the Background Transfer Service and nowhere else. | the same, per binary | A per-binary entitlement dump for the whole bundle, diffed against an expected manifest committed to the repository. |
| 5 | The no-rclone build variant is signable with no relaxations. | the same, on that variant | Its entitlement dump, asserted free of `cs.*` keys entirely. |
| 6 | Notarisation accepted. | `xcrun notarytool submit --wait` | Status `Accepted`, submission identifier recorded. On failure, the fetched notarisation log — always, not only on demand. |
| 7 | The ticket is stapled to the application and to the DMG. | `xcrun stapler validate` on both | `The validate action worked` for both. |
| 8 | Gatekeeper accepts the application and the disk image. | `spctl --assess --type exec` and `--type install` | Both accepted, with the source shown as a Developer ID identity. |
| 9 | A quarantined copy launches. | Download the published artefact fresh, mount, copy, launch. | The application reaches a usable state. This is the only assertion that tests what a user actually does. |
| 10 | §127's update compatibility matrix passed for this build. | see [`UPDATES.md`](UPDATES.md) section 7 | The matrix run, including the failure-and-rollback axis. |

Row 9 deserves its own sentence: **no first public release was found in any surveyed repository, so there is no in-house experience of one to draw on.** History beyond the surveyed repositories is unknown; this is a statement about what CloudMapped can rely on, not about the organisation's whole past, and the risk it names is undiminished by the narrower wording. Every assertion above verifies that the artefact is correctly constructed. None of them verifies that the surrounding operational reality — the download path, the first-launch experience on a machine that has never seen this developer's signature, the support load — behaves as expected. That remains untested and must be planned for rather than assumed.

---

## Open questions

| # | Question | Gate | What it blocks here |
| --- | --- | --- | --- |
| 1 | **What is the Apple Developer Team ID?** | **OG-7** | Every real signing and notarisation operation, the App Group prefix, and the Keychain access group. Nothing in scaffolding. |
| 2 | **What is the App Group identifier shared with the sibling application?** It is case-sensitive at codesign time, must be agreed with the other repository before either side signs, and the estate already carries two bundle identifiers differing only by case. | **OG-6** | Entitlements for the application, the extension, the Agent and the Service — section 3.4. A mismatch is only discovered at runtime, as silent failure to share state. |
| 3 | **Which deployment model does the Background Transfer Service use — a LaunchDaemon bundled in the application and registered with `SMAppService.daemon(plistName:)`, a per-user agent, or a PKG-installed LaunchDaemon?** A LaunchDaemon does not require a PKG on the macOS 15 floor, so this is a choice of deployment model, not a blocker on the daemon existing. No Developer ID Installer certificate and no `APPLE_INSTALLER_*` secrets were found in any surveyed repository, and a sibling removed its PKG path for this reason, so the installer path carries unbudgeted provisioning work. The four options are set out in section 5.2 and none is chosen. | **OG-4** | Which mechanism §107's unattended-operation requirement is met by, and whether any managed-deployment path — and therefore a PKG — is needed at all. |
| 4 | **Is the Background Transfer Service distributed inside the application bundle, or as a separate artefact?** This is downstream of question 3 and determines whether there is one package or two to sign, notarise, staple and update. | **OG-4** | Section 7's artefact column, and [`UPDATES.md`](UPDATES.md) section 6.2. |
| 5 | **Which notarisation credential path is used** — the App Store Connect API key, or the Apple ID with an app-specific password? Both secret sets exist organisation-wide. They have different rotation stories and different blast radii if leaked. | — | Section 6.2. Either works; the choice should be deliberate and recorded, not incidental. |
| 6 | **Is a universal binary shipped, or per-architecture artefacts?** §43 and the estate's precedent point at Universal 2, but the decision has a real size cost and interacts with bundling a third-party executable that may not ship both slices. | — | The build matrix and the DMG contents. |
| 7 | **Which SBOM format and generator, and does one document cover both the Swift dependency graph and any bundled executable?** §219 says "where possible", which is not a specification. | — | Section 8, and [`DEPENDENCIES.md`](DEPENDENCIES.md) section 9. |
| 8 | **How is the retained previous bundle handled at install time**, given that an update must be able to roll back to it and name its path in an error? A rollback target inside a user-writable location is also a substitution opportunity. | — | Not distribution, strictly — but the packaging step determines what a rollback has to work with. [`UPDATES.md`](UPDATES.md) section 5. |
| 9 | **What is the minimum supported macOS version at each channel, and how is a user on an unsupported version told?** D-006 sets a macOS 15 deployment floor for the build; what a user below the floor sees when they download a DMG is a distribution question and is unanswered. | — | The download page and the first-launch experience, neither of which exists yet. |
