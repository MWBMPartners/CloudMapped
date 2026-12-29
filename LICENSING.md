# CloudMapped Licensing

This document governs the licence position of the CloudMapped repository in three parts: the terms under which CloudMapped's own source code and documentation are held, the register of third-party components CloudMapped depends on and the obligations they carry, and the position on the CloudMapped name and associated marks. It states the position as decided; where a licence question is genuinely unsettled it names the open gate rather than resolving it. No CloudMapped product code exists yet, so the third-party register in section 2 is a defined but empty schema, not a list of adopted software.

**Placement note.** §183 lists `LICENSE.md` at the repository root and §188 lists `docs/LICENSING.md` in the documentation set. This project keeps both `LICENSE.md` and `LICENSING.md` at the root: `LICENSE.md` is the short formal notice a reader or a tool expects to find there, and `LICENSING.md` is this fuller position. That follows the shape used elsewhere in the estate, where a single `LICENSING.md` folds the proprietary position, the third-party table and the trademark position into one document. The reasoning is the same as for `SECURITY.md`: the root is the most discoverable location.

---

## 1. CloudMapped's own licence position

### 1.1 The position

**CloudMapped is proprietary software.**

> Copyright © 2026 CloudMapped / MWBM Partners Ltd. All rights reserved.
> Proprietary and confidential.

No licence is granted, expressly or by implication, to any person to use, copy, modify, merge, publish, distribute, sub-licence, sell, reverse-engineer or create derivative works from this software, its source code, its documentation or any part of it. Access to this repository does not confer any licence, and no rights arise from the fact of that access.

This is decision **D-001**. It was taken over the alternative of a permissive licence because §140–§144 plan paid tiers, granular entitlements and Business seats; a permissive licence on the product would contradict the commercial model the brief asks the architecture to support.

### 1.2 Scope

| Applies to | Position |
| --- | --- |
| All CloudMapped source code, in every language, in this repository. | Proprietary, all rights reserved. |
| All CloudMapped documentation in this repository, including this file. | Proprietary and confidential. |
| Build configuration, scripts, CI workflows and project metadata. | Proprietary, all rights reserved. |
| Third-party components CloudMapped depends on. | Governed by their own licences. See section 2. |
| The CloudMapped Runtime and Integration SDK as distributed artefacts. | **Not settled — see 1.3.** |

Every source and configuration file carries the house copyright header. Markdown prose documents such as this one do not, by convention.

### 1.3 The Runtime and Integration SDK licence is deferred — OG-8

The licence under which the **CloudMapped Runtime** and the **CloudMapped Integration SDK** are distributed to consumers is **deliberately not decided**. It is deferred from D-001 as **open gate OG-8**, and §258 places it among the commercial decisions that must not be guessed.

This document does not resolve it. What is at stake, so that whoever decides has the question in front of them:

| Option | What it would mean |
| --- | --- |
| Proprietary throughout, internal consumers only | The SDK is an internal module. Its contract boundary can be softer, because every consumer is inside MWBM Partners Ltd and can be updated in lockstep. |
| Proprietary product, permissively licensed SDK | The SDK becomes a separately distributed artefact with a hard, versioned, publicly documented contract, and its dependency licences become a distribution question rather than an internal one. |
| Proprietary with a per-consumer commercial licence | Third parties may integrate under negotiated terms. Needs a licence agreement, entitlement enforcement in the integration protocol, and a support commitment. |

The architectural consequence is recorded in `docs/ARCHITECTURE.md`: the gate determines whether the Integration SDK is an internal module or a separately distributed artefact, and therefore how hard its contract boundary must be. Until it is settled, the SDK must be built as though the contract will be public — that is the choice that stays reversible.

Related and equally undecided: §258 leaves the **exact public product name for the reusable Runtime and SDK** open, and instructs that working names be used internally rather than a permanent marketing name being invented. See section 3.

### 1.4 This is not the end-user entitlement system

Two different things are both called "licensing" and must not be confused.

| | Software licence | User entitlement |
| --- | --- | --- |
| **What it is** | The legal terms on which CloudMapped's code and documentation are held. | Whether a given user or application has paid for, or otherwise holds, a given CloudMapped capability. |
| **Where it is defined** | This document and `LICENSE.md`. | The licensing subsystem (§140–§144), surfacing as the `UserEntitlement` layer of the capability model in `docs/ARCHITECTURE.md`. |
| **Current state** | Settled — D-001. | Unbuilt, and the commercial policy behind it is **OG-9**. |

Three constraints on the entitlement system are already fixed and are recorded here because they are licence-adjacent:

- **Licensing must never cause user-data loss or prevent reasonable recovery of user-owned content** (§2). This is non-negotiable and outranks any commercial consideration.
- **Entitlement state must survive an outage.** Signed or validated entitlement snapshots are cached offline, and a temporary licensing outage must not make already-authorised storage inaccessible (§144).
- **Entitlement is not policy.** `UserEntitlement` answers *does this user possess the right*; `RemotePolicy` answers *is this operationally available right now* (§146). They produce different user-facing messages and must never be collapsed into one boolean.

Prices, plan names and the billing provider are **OG-9** and must not appear anywhere in this repository. §140 says plainly: do not hard-code prices. RevenueCat is a candidate to be abstracted behind a billing and entitlement adapter (§143), not an adopted dependency — see section 2.

---

## 2. Third-party components

### 2.1 What this section is

This is the human-readable licence view of CloudMapped's dependencies. It is maintained alongside two companion files required by §105:

| File | Carries |
| --- | --- |
| `LICENSING.md` (this section) | The licence position and the dependency table below. |
| `THIRD_PARTY_NOTICES.md` | The full attribution notices and licence texts that redistribution obligations require. |
| `docs/DEPENDENCIES.md` | The engineering view: the same components with their security-update and replacement-strategy fields (§105). |

The three are updated in the same change. A dependency that appears in one and not the others is a defect. None of them carries an entry today, and `docs/DEPENDENCIES.md` has not been written — there is no dependency for it to describe.

### 2.2 The register — currently empty

**No third-party component has been adopted. CloudMapped has no dependencies.**

There is no product code, no package manifest and no build, so there is nothing to declare. The table below defines the schema so that the first adoption has somewhere to go.

| Column | Meaning |
| --- | --- |
| **Component** | The component's own name, as its authors write it. |
| **Purpose** | Why CloudMapped depends on it, in one line. If this cannot be written in one line, the dependency has not been justified. |
| **Version** | The exact pinned version. A floor or a range is not a version. |
| **Licence** | The SPDX identifier of the licence the pinned version is distributed under, confirmed by reading the component's own licence file at that version. |
| **Source** | Where it comes from — the canonical upstream, and the acquisition mechanism actually used. |
| **Bundled/External** | `Bundled` if CloudMapped ships it; `External` if CloudMapped requires it to be present but does not ship it. This determines which redistribution obligations apply. |
| **Platforms** | Which platforms and which distribution channels include it. A component present only in Direct-distribution builds is not present everywhere. |

| Component | Purpose | Version | Licence | Source | Bundled/External | Platforms |
| --- | --- | --- | --- | --- | --- | --- |
| *(none adopted)* | — | — | — | — | — | — |

The register is populated as dependencies are adopted, per §105. Each entry lands in the same change as the dependency itself, never afterwards.

### 2.3 Candidates — considered, not adopted

The following are named in the brief as options. **Neither has been adopted, evaluated to a conclusion, or taken as a dependency.** They are listed so that this document is not silent about software a reader might expect to find here, and so that nobody mistakes their absence from section 2.2 for an oversight.

| Candidate | Brief | Intended role if adopted | Status |
| --- | --- | --- | --- |
| **rclone** | §100, §102 | An optional `RcloneExecutor` for transfer work. Under **D-007** it would be permitted only inside the Background Transfer Service, only in Direct-distribution builds, and never in the sandboxed File Provider extension or the User Session Agent. | **Candidate only.** Not adopted. Licence not confirmed here; it is confirmed by reading the pinned version's own licence file at adoption. |
| **Sparkle** | §119–§123 | A secure updater for direct macOS distribution. | **Candidate only.** Not adopted. §122 says explicitly not to make the architectural specification permanently dependent on it until verified. The appcast feed URL is additionally blocked by **OG-1**. |

Two conditions apply before either could move into section 2.2:

- **rclone is optional by construction.** Native Swift executors are the default everywhere and the platform must build and function with `RcloneExecutor` compiled out entirely. If it were bundled, §102 and §104 require a known version, a known bundled location, a verified hash or signature, no public remote-control API, restricted IPC, and ephemeral credentials and configuration that never persist to disk in cleartext. The first executable found on `$PATH` is never trusted — a deliberate divergence from house practice elsewhere in the estate, recorded as such in `PROJECT.md`.
- **Sparkle cannot be adopted while OG-1 is open.** The appcast feed URL is baked into the signed binary; an installed copy that cannot reach its original feed can never be updated again. Adopting the framework before the feed infrastructure exists would create an obligation the project cannot yet meet.

Also named and explicitly *not* cleared: **rsync** (§103) must not be bundled without a current legal and security review, and no such review has been carried out. **RevenueCat** (§143) is a potential billing integration to be kept behind an adapter, and is subject to **OG-9**.

### 2.4 Rules for adopting a dependency

| Rule | Detail |
| --- | --- |
| Licence is confirmed before adoption, not after | Read the component's own licence file at the exact pinned version. Do not rely on a package index's metadata, this document, or memory. |
| Copyleft is a distribution question, not a convenience question | CloudMapped is proprietary. A strong-copyleft or network-copyleft dependency arriving transitively into a shipped binary is a blocking issue, not a note. Transitive licences count. |
| Every adoption updates three files in one change | This table, `THIRD_PARTY_NOTICES.md` and `docs/DEPENDENCIES.md`. |
| Bundled binaries are pinned and verified | Known version, known bundled location, verified hash or signature (§102, §104). A version floor is not a pin. |
| Attribution obligations are met in the product, not only in the repository | Where a licence requires notice to end users, `THIRD_PARTY_NOTICES.md` must be reachable from the shipped application, not merely present in source control. |

---

## 3. The CloudMapped name and marks

### 3.1 Position

**CloudMapped**, the CloudMapped logo and associated marks, and **MWBM Partners Ltd** and its product names, are the property of MWBM Partners Ltd. The proprietary licence in section 1 grants no rights in them, and no rights in them arise by implication from any future licence granted over code. A licence to use software is not a licence to use the name of the software.

No claim of trademark registration is made in this document. Registration status is a matter for MWBM Partners Ltd and is not recorded here; nothing in this file should be read as asserting a registered mark.

### 3.2 Product naming

| Name | Status |
| --- | --- |
| **CloudMapped** | The product name (§3). Settled. |
| **CloudMapped Desktop** | The first-party macOS end-user product (§4). Settled as an internal name. |
| **CloudMapped Technology Platform**, **CloudMapped Runtime**, **CloudMapped Core**, **CloudMapped Integration SDK** | Internal architectural names, used consistently by `docs/ARCHITECTURE.md` and binding on all documentation. |
| The public name of the reusable Runtime and SDK | **Undecided.** §258 instructs that working names be used internally and that a permanent marketing name not be invented unnecessarily. Partly downstream of **OG-8**. |

The tagline *"Cloud storage as a native drive"* is positioning language offered by §3, not a settled mark.

### 3.3 Third-party marks

Provider names, platform names and framework names — including but not limited to Apple, macOS, Bunkr, Amazon S3, Dropbox, Google Drive, Microsoft OneDrive and any other provider CloudMapped connects to — are the property of their respective owners. CloudMapped uses them nominatively, to identify the service a user is connecting to. Such use asserts no affiliation, sponsorship or endorsement, and no provider named in this repository has been approached for one.

This has a design consequence, not only a legal one: §34 requires provider API provenance to be documented honestly, and §3 forbids provider-specific hacks. A provider's mark identifies its service in the interface; it does not imply that the provider has approved, tested or supports CloudMapped's use of its API.

---

## Open questions

| # | Question | Gate |
| --- | --- | --- |
| 1 | Under what licence are the CloudMapped Runtime and Integration SDK distributed? Section 1.3 sets out the options and does not choose. It determines whether the SDK is an internal module or a separately distributed artefact, how hard its contract boundary must be, and whether dependency licences become a distribution question. | **OG-8** |
| 2 | What are the pricing tiers, plan names and billing provider? Until this is settled, nothing in this repository may state or imply a price, and the entitlement subsystem's shape (§140–§144) cannot be finalised. | **OG-9** |
| 3 | Does the Bunkr provider have a terms-of-service position that permits the integration §40–§41 describes? This is a legal question ahead of an engineering one, and it is not answered here. | **OG-5** |
| 4 | What is the public name of the reusable Runtime and SDK? §258 says not to invent one unnecessarily; a distribution decision under OG-8 may force the question. | — |
| 5 | Does CloudMapped require a contributor licence agreement or an assignment of rights for first-party work? Nothing in the brief addresses it, and the answer only matters if anyone outside MWBM Partners Ltd ever contributes. | — |
| 6 | Where does the shipped application surface `THIRD_PARTY_NOTICES.md` to end users, and does that surface exist in the desktop product's design? The obligation is real the moment the first bundled dependency is adopted; the placement has not been designed. | — |
