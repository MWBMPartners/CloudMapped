# CloudMapped Third-Party Notices

This document is the third-party register and attribution notice file required by §105. It explains what the register is for, sets out the redistribution obligations it exists to discharge, defines the schema every entry must follow, and holds those entries. It is currently **empty**: CloudMapped has no product code, no package manifest and no build, and no third-party component has been adopted. The schema below is defined in advance so that the first adoption has a correct place to land, and so that nobody has to invent a format under time pressure while shipping.

---

## 1. What this file is

§105 requires a third-party registry maintained across two files. This project maintains three, because the licence view, the notices and the engineering view answer different questions and have different audiences.

| File | Question it answers | Audience |
| --- | --- | --- |
| `LICENSING.md` section 2 | *What do we depend on, and under what licence?* A one-line-per-component table. | Anyone assessing the project's licence position. |
| **`THIRD_PARTY_NOTICES.md`** (this file) | *What attribution and licence text must we reproduce, and where?* The full notice for each component. | End users, and anyone auditing whether obligations have been met. |
| `docs/DEPENDENCIES.md` (§105) | *How is each component kept current, and what would replace it?* Security-update posture and replacement strategy. | Engineers maintaining the dependency. |

The three are updated in the same change as the dependency itself. A component present in one and absent from another is a defect, and a component adopted without all three updated has not been adopted correctly. None of the three carries an entry today, and `docs/DEPENDENCIES.md` has not been written — there is nothing yet for it to describe.

**This file does not carry CloudMapped's own copyright notice.** CloudMapped is proprietary; its position is in [`LICENSE.md`](LICENSE.md) and [`LICENSING.md`](LICENSING.md). This file is exclusively about software CloudMapped did not write.

---

## 2. The obligations this register discharges

Most licences that permit CloudMapped to bundle a component attach conditions. The register exists so that those conditions are met deliberately rather than discovered after distribution.

| Obligation | What it typically requires | Consequence for CloudMapped |
| --- | --- | --- |
| **Attribution** | Reproduce the copyright notice of the component's authors. | Every entry carries the copyright lines exactly as the component states them. They are copied, never paraphrased or reformatted. |
| **Licence text** | Reproduce the full licence text, not merely its name. | Every entry embeds the full text or points to a file in this repository that contains it verbatim. An SPDX identifier alone does not discharge the obligation. |
| **Notice reachable by the end user** | The notice must be available to whoever receives the binary, not only to whoever has the source. | The shipped application must surface this document. Its presence in source control is not compliance. |
| **Statement of modification** | Where a component has been patched, say so. | Every entry records whether CloudMapped modified the component, and if so, what changed and where the patch lives. |
| **Source availability** | Some licences require the corresponding source to be offered. | An entry whose licence carries this obligation must record how the offer is satisfied. This is a shipping blocker if unresolved. |
| **Licence compatibility** | Some licences are incompatible with proprietary distribution. | Assessed *before* adoption, per `LICENSING.md` section 2.4. Transitive dependencies count; a strong-copyleft or network-copyleft licence arriving indirectly into a shipped binary is a blocking issue. |

**Bundled and external are not the same.** A component CloudMapped ships inside its application bundle triggers redistribution obligations. A component CloudMapped merely requires to be present on the user's machine generally does not, but still belongs in the register — it is a dependency, and the reason it is not bundled is itself a fact worth recording.

---

## 3. Entry schema

Every entry uses this structure. Fields are mandatory unless marked optional; "unknown" is never an acceptable value for a mandatory field, because not knowing means the component has not been assessed and therefore must not be adopted.

```text
### <Component name, exactly as its authors write it>

| Field                | Value |
| Component            | Name as published by its authors                          |
| Purpose              | Why CloudMapped depends on it, in one line                |
| Version              | Exact pinned version — a floor or a range is not a version|
| Licence              | SPDX identifier, read from the pinned version's own file  |
| Copyright            | Copyright lines, copied verbatim from the component       |
| Source               | Canonical upstream URL, and the acquisition mechanism     |
| Integrity            | SHA-256 of the artefact actually used, where bundled      |
| Bundled/External     | Bundled | External                                        |
| Platforms            | Platforms and distribution channels that include it       |
| Modified             | No | Yes — with what changed and where the patch lives    |
| Obligations          | Which obligations from section 2 this licence triggers    |
| Surfaced at          | Where the end user can read this notice in the product    |
| Adopted              | ISO date, and the ADR or issue that approved the adoption |

#### Licence text

<the full, verbatim licence text, or a path to a file in this repository
 containing it verbatim>
```

Field notes that matter more than they look:

| Field | Note |
| --- | --- |
| **Version** | §104 requires a known version. A minimum version resolved at runtime against a mutable upstream tag is a floor, not a pin, and does not satisfy this field. |
| **Licence** | Confirmed by reading the component's own licence file *at the pinned version*. Not from a package index, not from this document, not from memory. A component may change licence between versions. |
| **Copyright** | Verbatim. Reformatting a copyright line to match house style defeats the purpose of reproducing it. |
| **Integrity** | §102 and §104 require a verified hash or signature for anything bundled. A recorded hash that nothing checks at build time is decoration; the check belongs in the build. |
| **Platforms** | A component present only in Direct-distribution builds is not present in every build, and its notice obligations may differ per channel. Record the channel, not just the operating system. |
| **Surfaced at** | If this cannot be filled in, the attribution obligation is not yet met, whatever this file says. |

---

## 4. The register

**Empty. No third-party component has been adopted.**

CloudMapped is at the Foundation stage: specification and governance only, with no product code, no dependency manifest and no build. There is nothing to declare, and nothing is listed here that CloudMapped has not taken a dependency on.

Software named as a *candidate* in the brief — including rclone (§100, §102), Sparkle (§119–§123), rsync (§103) and RevenueCat (§143) — is **not** listed here and must not be added here on the strength of being considered. `LICENSING.md` section 2.3 records their candidate status and what would have to be true before any of them could move into this register. Listing a candidate here would misrepresent it as adopted, which is precisely the failure mode this file exists to prevent.

---

## 5. Adding an entry

| Step | Requirement |
| --- | --- |
| 1 | Confirm the licence by reading the component's own licence file at the exact version to be pinned. |
| 2 | Assess compatibility with proprietary distribution, **including transitive dependencies**, per `LICENSING.md` section 2.4. If this is not clear-cut, it is a decision for the project owner, not for whoever is adding the dependency. |
| 3 | Record the decision. §189 and **D-008** require an ADR at `docs/adr/NNNN-slug.md` for a significant decision; adopting a bundled third-party component in a proprietary product is one. |
| 4 | Add the full entry here, using the schema in section 3, with the licence text verbatim. |
| 5 | Add the one-line row to `LICENSING.md` section 2.2. |
| 6 | Add the security-update and replacement-strategy fields to `docs/DEPENDENCIES.md` (§105). |
| 7 | Wire the integrity check into the build, so the recorded hash is verified rather than merely written down. |
| 8 | Make the notice reachable from the shipped application, and fill in **Surfaced at**. |
| 9 | Land all of it in the same change as the dependency. A notice added later is a notice that was missing when it mattered. |

Removing a component is the same sequence in reverse, with one addition: the entry is deleted only once the component is gone from every shipping channel, not when it is removed from the source tree. A build already in a user's hands still contains it.

---

## Open questions

| # | Question | Gate |
| --- | --- | --- |
| 1 | Where does the shipped CloudMapped Desktop application surface this document to end users — an About panel, a Licences window, a bundled resource, or all three? The obligation becomes real with the first bundled dependency, and the placement has not been designed. | — |
| 2 | Do the CloudMapped Runtime and Integration SDK, distributed to consumers, need their own notices file distinct from the desktop product's? A consumer application embedding the Runtime inherits the Runtime's dependencies and their obligations. The answer depends on how the SDK is distributed. | **OG-8** |
| 3 | Is the notice obligation discharged per distribution channel? A Direct-distribution build may include components an App Store build cannot, so the two would carry different notices. Whether CloudMapped ever ships more than one channel is not settled. | — |
| 4 | Who reviews a proposed dependency's licence, and is engineering judgement sufficient or is legal review required before a copyleft-adjacent component is adopted? No reviewer has been named. | — |
| 5 | Are third-party components used only in CI or development tooling — never shipped — in scope for this register? §105 does not distinguish, and the redistribution obligations that motivate this file do not apply to them. | — |

---

## apple/swift-nio-ssh

Version 0.15.0. Copyright the SwiftNIO SSH project authors.
Licensed under the Apache License, Version 2.0.

Brings with it, all under the same licence: `apple/swift-nio`,
`apple/swift-nio-crypto` dependencies (`apple/swift-crypto`), and
`apple/swift-atomics`.

The full licence text is at <https://www.apache.org/licenses/LICENSE-2.0>, and a
copy accompanies the package in its own repository.

CloudMapped uses this package **unmodified**, as an external dependency resolved
by Swift Package Manager and pinned to an exact version. The SFTP layer above it
is CloudMapped's own work and is not part of this package.
