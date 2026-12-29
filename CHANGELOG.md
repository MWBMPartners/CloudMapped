# CloudMapped — Changelog

This document is the human-readable record of what changed in CloudMapped and why. It governs one thing only: how changes are written down. Every notable change lands here as a long-form entry that a reader can understand without opening the commit, and every release section is compiled from verified code, Issues, Milestone state and the actual changes (§220) — never from commit messages alone, because commit messages are a claim and not evidence. No CloudMapped product code exists yet and no release has been cut, so the only section below is `[Unreleased]`, and it records governance and documentation work.

The format is based on [Keep a Changelog 1.1.0](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

### One command for local checks, and the security contact — 29 December 2026

`scripts/check.sh` checks, tests and builds on a Mac without any saved package
copy. `SECURITY.md` now sends reports to the repository owner, because GitHub's
private reporting is not offered on a private repository (#78, D-014).

### Dependency updates and where builds run — 29 December 2026

Dependabot now watches the Swift package as well as the GitHub Actions, on all
four channel branches, and groups security updates into one pull request per
ecosystem. None of this takes effect until the file reaches `main`. The Swift
build and test workflow no longer starts on a push or pull request: Apple builds
run on the owner's Mac, and the workflow can still be started by hand. CodeQL
and dependency review were not added, because a private repository needs a paid
GitHub feature for both.

### Native project migration — 22 October 2026

The desktop app now opens from a tracked native Xcode project and shared
CloudMapped scheme. Package modules and xcconfig remain separate; app sources,
bundle identity and signing settings are unchanged. The former specification
is archived under docs/build-history. CI builds tracked source after successful
clean-checkout unsigned Release and Debug checks. All 577 platform tests passed.
Separate Codex review found no actionable issues; Claude review and signed or
remote-cloud checks remain pending. See docs/NATIVE_XCODE_MIGRATION.md.


> No version has been released. CloudMapped is in the Foundation stage (§233) and
> deliberately has no product code: §232 requires the documentation baseline to be
> established before deep implementation, and §259 puts provider work last. The
> entries below describe governance and documentation changes that are committed on
> `working/foundation`. Work that is still in flight is **not** listed here — it is
> tracked in `PROJECT.md ## Current status` until it lands.

### Added

- **`docs(plan)`: preserve the original project brief verbatim before any implementation (§184).** The brief that commissioned CloudMapped is now held byte-exact at `.claude/PROJECT_PLAN_ORIGINAL.md` and `.openai/PROJECT_PLAN_ORIGINAL.md` — 263 numbered sections, 5,023 lines, 75,693 bytes, sha256 `8086e32f…70f7`, with the checksum recorded separately at `.claude/PROJECT_PLAN_ORIGINAL.sha256` so that drift is detectable rather than arguable. §185 makes this file immutable history: it is evidence of the instructions actually supplied and is never edited to match later decisions, and a superseding brief would be preserved alongside it rather than overwrite it (§187). `.openai/` was chosen for the Codex-side copy over `.codex/` because it is the more actively maintained convention across the surveyed repositories. Both agents therefore read the same bytes, which is what makes the §249 cross-review meaningful. Commit `0217407`.

- **`docs(project)`: establish `PROJECT.md` as the living plan, carrying eight owner decisions and nine open gates (§186).** §185 forbids editing the brief to track later decisions, so the evolving specification needs a separate home; this is it, written in the canonical dev-team `PROJECT.md` shape (schema 1.0) so the plugin's skills can read and update it. It records decisions **D-001** to **D-008** — proprietary licence with the Runtime/SDK licence deliberately deferred as a commercial decision; branch protection on `main` and `release-candidate` only; the Meedya connector living in CloudMapped's own `IntegrationSDK/` per §207 rather than inside MeedyaSuite-core per §16; a protocol-first endpoint model with an OAuth account layer above it; XcodeGen rather than pure SwiftPM; a macOS 15 deployment floor with newer design language behind availability gates; a sandboxed File Provider extension with rclone confined to the background service in Direct builds; and `docs/adr/NNNN-slug.md` as a new estate convention. It also records **OG-1** to **OG-9**, the open decision gates that must not be guessed, and three deliberate divergences from house convention so they read as choices rather than drift. The Constraints section is grounded in a nine-agent read-only survey of the sibling estate rather than in the brief's assumptions, several of which the survey contradicted. Commit `9955123`.

- **`chore(dev-team)`: commit `.dev-team/config.yml` and pin the run base branch to `alpha`.** The dev-team plugin is enabled at project scope, and with no configuration file present every one of its defaults was in force — including `git.default-branch: auto`, which resolves through `origin/HEAD`. In this repository `origin/HEAD` points at `main`, so an unconfigured run would have branched from and targeted `main` directly, bypassing the entire promotion chain §194 makes strict (`alpha → beta → release-candidate → main`) and the `working/* → alpha` flow §196 specifies. The file pins `default-branch: alpha` and forces `features.guard: on` rather than leaving it at `auto`, which only engaged the push guard while a run was active and left `main` unguarded in ordinary sessions. It also sets `models: balanced` for §248's routing split, `gates: hybrid` for the §201/§202 autonomy boundary, and `issues: auto` for the §197 reconciliation loop, and records the no-stack/single-PR posture explicitly so it cannot drift. Every value carries an inline citation to the brief section that justifies it. Two residual gaps are documented in the file rather than silently accepted: issue sync covers GitHub **Issues only**, so Projects, Milestones and the Wiki remain manual steps in the §197 loop; and the plugin's Bash guard is self-described best-effort string matching, so server-side branch protection on `main` remains the real safeguard and still has to be stood up. Commit `ebdbb69`.

- **`chore(claude)`: enable the Codex plugin for this repository so the §249 cross-review is available to every session.** `codex@openai-codex` is enabled alongside `dev-team@dev-team` in `.claude/settings.json`, matching the arrangement already in use elsewhere in the estate. §249 requires review of *actual code* rather than summaries, which means the reviewer needs the diff; making the plugin part of committed repository configuration rather than an ad-hoc per-session setup is what stops the review from quietly becoming optional. Dispositions are recorded in `.openai/REVIEW_LOG.md`. Commit `45119a9`.

### Fixed

- **`fix(foundation)`: apply the validated findings from the first Codex cross-review (§249, §251).** Codex raised 14 findings against the foundation commits. Following §251, each was checked against the actual repository before anything was changed: 12 were confirmed and fixed, and 2 areas were confirmed clean. Full dispositions, including the reasoning for each, are recorded as **R-001** in `.openai/REVIEW_LOG.md`. The most consequential fix was to a factual claim, not to code: `PROJECT.md` asserted that "App Sandbox is incompatible with `Foundation.Process`", which is false as stated — a bundled helper signed with `com.apple.security.inherit` runs under the parent's sandbox. Decision **D-007** still stands — rclone stays confined to the background transfer service — but arriving at the reasoning it actually rests on took **two** cross-model reviews rather than one: the replacement reasoning recorded in this round was itself partly wrong and was corrected by a later independent review. The constraints that genuinely bite are that `com.apple.security.inherit` transfers the parent's *static* entitlements only — dynamic access such as a security-scoped bookmark or a user-selected file grant does not come with it and must be handed to the child explicitly, as a file descriptor or a bookmark the child resolves, which is real design work rather than a free consequence of inheriting — and that a File Provider extension is an *app extension*, whose short, system-managed lifecycle is a poor host for supervising a long-running transfer subprocess. What does **not** bite is library validation: it governs the libraries and frameworks loaded *into* a process and says nothing about whether a process may *launch* a separate executable, so a third-party binary's provenance alone requires no `cs.disable-library-validation`, no unsigned-executable-memory allowance and no DYLD exception. Any such entitlement must be justified per helper against what that helper loads into itself, and a sibling application's relaxed entitlements evidence its own configuration and needs — not a general necessity, and not a categorical bar on App Store bundling. Three further corrections landed in the same change: GitHub does not require `SECURITY.md` at the repository root (it reads root, `docs/` or `.github/`), so root is a project convention and not a platform requirement; Sparkle's feed URL is not literally irreversible, though it is only changeable *through the update path itself*, which is why **OG-1** still stands; §6 mentions WebDAV conditionally rather than asserting it ships; and the brief has 263 numbered sections, not 264. Commit `45119a9`.

### Security

- **`chore(gitignore)`: ignore build products, secrets, signing material, runtime databases, diagnostics and partial transfer state precisely (§204).** The stock Xcode/CocoaPods template omitted several categories §204 requires be ignored, most consequentially `DerivedData/`, signing material and API tokens — the highest-consequence accidental commits for a direct-distribution, Developer ID-signed macOS product (§128). The rewritten file adds build products and caches; secrets, certificates, provisioning profiles, App Store Connect keys and local xcconfig overrides; runtime SQLite databases with their WAL and SHM sidecars (§154); logs, diagnostics and crash reports (§161–§163); and partial transfer state (§65, §168). Negative patterns deliberately keep test fixtures under `testdata/` and a committed `.env.example` visible, because §204 is equally clear that useful source must not be broadly ignored. Commit `c041540`.

- **`fix(gitignore)`: correct four ignore defects found by cross-review, each reproduced with `git check-ignore` before being changed (§204, §251).** Unanchored `logs/` and `diagnostics/` patterns matched those directory names at *any* depth, so a future `Sources/Diagnostics/Reporter.swift` would have been silently ignored — and on this case-insensitive filesystem the lowercase spelling was ignored too. Both are now root-anchored to runtime output only. This is exactly the failure §204 warns about. The generated `.xcodeproj` was never actually ignored: the stock template line was only a comment, despite **D-005** asserting the generated project is gitignored. Signing keychains, non-`AuthKey` `.p8` private keys, `.netrc` and six classes of SQLite journal and WAL sidecar were unignored — journals and write-ahead logs contain row data, so they matter as much as the database file itself. And `ExportOptions.plist` was ignored everywhere, which would have hidden reusable non-secret Xcode export settings that CI needs; the rule is narrowed to the `.local` variant. Commit `45119a9`.

---

## How this file is written

| Rule | Detail |
| --- | --- |
| Unreleased first | `## [Unreleased]` is always the first section. Entries accumulate there and are folded into a dated section when a version is cut. |
| Released section heading | `## [X.Y.Z] — YYYY-MM-DD (channel)`, with an **em-dash**, never a hyphen. |
| Version strings | Semantic Versioning with the pre-release forms §213 gives: `1.4.0-alpha.37`, `1.4.0-beta.12`, `1.4.0-rc.3`, `1.4.0`. |
| Channel | The promotion tier the version was cut on: `alpha`, `beta`, `release-candidate`, `stable` (§120, §194, §215). See the open questions below — §120 and §194 name the fourth tier twice and the exact literal is not settled. |
| Change groups | Keep a Changelog's own set: `### Added`, `### Changed`, `### Deprecated`, `### Removed`, `### Fixed`, `### Security`. |
| Entry shape | A **paragraph**, prefixed with the conventional-commit type and scope of the change, explaining what changed *and why it was worth doing*, and carrying its issue number. Terse one-liners are not the house convention. |
| Sources of truth | Per §220, a release section is assembled from verified code, Issues and the Milestone. A change that cannot be evidenced does not get an entry. |
| Data safety | Any change touching transfer, verification, sync reconciliation or credential handling states its data-safety consequence explicitly (§254, §255), including "none". |

The foundation entries in `[Unreleased]` are the one departure from the issue-number rule: they carry brief section references and commit SHAs instead, because the repository's Issue tracker was still empty when that work was committed. Whether they are backfilled once the tracker is populated is an open question.

---

## Open questions

| # | Question | Gate | Effect while unsettled |
| --- | --- | --- | --- |
| 1 | **Which version does the `[X.Y.Z]` heading track?** CloudMapped has four independent version axes — Product, Runtime, Integration Protocol and Provider Specification (§13–§15) — and they must not be coupled. A single changelog heading can only carry one of them. | — | The first release cut needs this answered. Until then no version string can honestly be written. |
| 2 | **One changelog, or one per distributed artefact?** If the Runtime and Integration SDK are distributed separately, they arguably need their own release history and their own compatibility notes. That depends on whether the SDK is an internal module or a shipped artefact. | **OG-8** | Whether this file is the whole record or the product half of it. |
| 3 | **What literal string goes in the `(channel)` suffix?** §120 names the fourth tier `Stable`; §194 names the fourth branch `main`; §215 names the fourth environment `production`. `PROJECT.md` reads §120 and §194 as the same tier named twice. The heading above uses `stable`; that is a provisional choice, not a decision. | — | Cosmetic until the first release, then permanent. |
| 4 | **Are the foundation entries backfilled with issue numbers?** The house convention carries issue numbers in every entry, but the Issue tracker was empty when this work was committed, so these entries cite brief sections and commit SHAs instead. §197 requires Issue state to match reality. | — | Whether the Unreleased section is rewritten once §233's Foundation milestone and its Issues exist. |
| 5 | **What is the relationship between this file, GitHub Releases, and the Wiki?** §220 requires release notes generated from verified code, Issues, Milestone and changes; §182 puts Releases and the Wiki in project state; §190 asks for a Wiki. The survey found tagging and Wiki use are not settled practice across the estate. | — | Whether release notes are derived from this file, or assembled independently and reconciled against it. |
| 6 | **Do pre-1.0 breaking changes bump the minor version, and when does 1.0.0 get cut?** SemVer permits anything below 1.0.0; §13's four-axis model makes the answer different per axis, and the Integration Protocol's compatibility is negotiated by range (§14) rather than implied by its number. | — | The versioning policy a `## Changed` entry must warn against. Not settled here. |
