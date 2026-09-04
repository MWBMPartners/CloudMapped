# Cross-LLM Review Log

§249 makes independent cross-model review mandatory: Claude implements, Codex
reviews the **real code** rather than a summary. §251 forbids applying reviewer
output blind — every finding is validated against the actual repository first,
then fixed, tested and re-reviewed where it matters.

This file records each review, every finding, and its disposition. A finding
that was **rejected** is recorded with the reason, so a later reader can see the
judgement rather than guess at silence.

**How to run one:**

```bash
cd "<repo>"
codex review --base alpha                 # default review of the branch diff
codex exec "<tailored instructions>"      # when specific instructions are needed
```

`codex review` refuses a custom prompt alongside `--base`; use `codex exec` when
the review needs steering.

---

## R-001 — Foundation governance commits

| | |
|---|---|
| **Date** | 2026-09-04 |
| **Reviewer** | Codex CLI 0.153.2, model `gpt-6-astra`, read-only sandbox |
| **Scope** | `working/foundation` vs `alpha` — `.dev-team/config.yml`, `.gitignore`, `PROJECT.md` |
| **Command** | `codex exec` with tailored instructions (config-correctness focus) |
| **Findings** | 14 raised, 12 accepted, 2 confirmed clean |

### Accepted and fixed

| # | Finding | Validation | Disposition |
|---|---|---|---|
| 3 | `ExportOptions.plist` ignored anywhere, hiding reusable non-secret CI export settings | `git check-ignore` confirmed `Config/ExportOptions.plist` ignored | Narrowed to `ExportOptions.local.plist` |
| 4 | Unanchored `logs/` and `diagnostics/` hide source at any depth | Confirmed: `Sources/diagnostics/Reporter.swift` **and** `Sources/Diagnostics/Reporter.swift` (case-insensitive FS) were both ignored | Root-anchored to `/logs/` and `/diagnostics/` |
| 5 | Signing keychains and non-`AuthKey_` `.p8` private keys unignored | Confirmed `signing/ci.keychain`, `signing/ci.keychain-db`, `Keys/SomeKey.p8` all tracked | Added `*.keychain`, `*.keychain-db`; broadened `AuthKey_*.p8` → `*.p8` |
| 6 | `.netrc` credentials unignored | Confirmed | Added `.netrc` |
| 7 | Six SQLite/DB sidecar classes unignored; journals and WALs contain row data | Confirmed all six | Added `*.sqlite-journal`, `*.sqlite3-{wal,shm,journal}`, `*.db-{wal,shm}` |
| 9 | Generated `.xcodeproj` not actually ignored despite D-005 claiming it is — line 26 was only a stock-template comment | Confirmed `CloudMapped.xcodeproj/project.pbxproj` tracked | Added active `*.xcodeproj/` rule |
| 10 | **"App Sandbox is incompatible with `Foundation.Process`" is false** | Correct: a bundled helper signed `com.apple.security.inherit` runs under the parent sandbox | **Reasoning rewritten; decision D-007 unchanged.** The real constraints are that an inherited-sandbox child gets no broader file access than its parent, that library validation blocks third-party binaries outside relaxed Direct entitlements, and that a File Provider **app extension** has a short system-managed lifecycle unsuited to supervising a long-running subprocess |
| 11 | GitHub does not *require* root for `SECURITY.md` (root, `docs/` and `.github/` all work) | Correct | Restated as a project convention chosen for discoverability |
| 12 | Sparkle `SUFeedURL` described as irreversible; Sparkle supports runtime feed override | Correct as stated | Reworded: changeable only *through the update path itself*, so the original URL must stay reachable indefinitely or installed copies strand. OG-1 stands |
| 13 | §6's WebDAV mention is a conditional example, not a claim of shipped functionality | Correct — §6 reads "*if* MeedyaConverter advertises" | Reframed: WebDAV, Bunkr and rclone are new work; S3 and SFTP are §28 replacement |
| 14 | Section count wrong | `grep -cE '^# [0-9]+\. '` → **263**; the 264th `# ` heading is the document title | Corrected to 263 |
| 8 | `LICENSING.md` / `THIRD_PARTY_NOTICES.md` referenced but absent at review time | Correct at the moment of review | Both authored in the same foundation stage; verify before the stage is closed |

### Confirmed clean

| # | Area | Result |
|---|---|---|
| 1 | `.dev-team/config.yml` against the plugin's line-anchored grep parser | No defects. Keys unique, `guard: on` matches exactly once, no comment or commented example matches the off-switch greps |
| 2 | `.gitignore` `!**/testdata/**/*` negations | Effective, not dead. Correctly noted they cannot override an excluded **parent** directory — `Tests/testdata/secrets/private.key` stays ignored via `secrets/`, which is the intended behaviour |

### Notes

Finding 10 was caught in flight: the false premise had already been written into
the documentation-authoring instructions, so the generated architecture, File
Provider and service documents must be swept for it before the stage closes.
That sweep is tracked as part of this stage's verification.

---

## Pending reviews

Queued for Codex under §249. §252's "record the pending review" fallback applies
only when Codex is genuinely unavailable — it is not a standing excuse to skip.

| ID | Scope | Raised |
|---|---|---|
| R-002 | The §188/§232 documentation set and ADRs, once authored | 2026-09-05 |
| R-003 | CI and security workflows, once authored | pending |
