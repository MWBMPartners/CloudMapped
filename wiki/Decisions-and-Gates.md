# Decisions and Gates

A snapshot for orientation. **`PROJECT.md` is authoritative**; if this page
disagrees with it, this page is stale.

## Decisions taken

Each links to the ADR that records the reasoning and the costs.

| ID | Decision |
| --- | --- |
| D-001 | **Proprietary licence.** © 2026 CloudMapped / MWBM Partners Ltd. The Runtime/SDK licence is deliberately deferred (OG-8). |
| D-002 | **Protect `main` and `release-candidate` only.** `alpha` and `beta` stay writable so the working flow is not throttled. |
| D-003 | **The Integration SDK lives in CloudMapped**, not inside MeedyaSuite-core. §207's dependency direction is authoritative over §16's placement. |
| D-004 | **Protocol-first endpoints with an OAuth account layer**, so both a bucket and a consumer drive fit one model. |
| D-005 | **XcodeGen.** SwiftPM has no app-extension target type, so an Xcode project is required; XcodeGen is the chosen way to produce one. |
| D-006 | **macOS 15 floor.** Liquid Glass adopted behind availability checks rather than by raising the floor. |
| D-007 | **Sandboxed File Provider extension that never spawns a subprocess.** rclone is confined to the background Transfer Service, in Direct builds only. |
| D-008 | **ADRs at `docs/adr/NNNN-slug.md`**, superseded never deleted. A new convention for the estate. |
| D-009 | **S3 and SFTP ship before Bunkr.** A §202 roadmap change, taken with explicit owner approval. |

## Open gates — never guessed

A gate is a decision only the owner can make. Work that runs into one does
everything not depending on the answer, then asks. No ADR may close a gate on
the project's own authority.

| Gate | What is undecided | Blocks |
| --- | --- | --- |
| **OG-1** | The Sparkle appcast feed URL | Updater work |
| **OG-2** | intAppsAPI sequencing, and whether symmetric HMAC can satisfy §148 | Remote policy |
| **OG-3** | The §38 tier-3 limit-override schema, or dropping the tier | Limit precedence |
| **OG-4** | Service deployment model — bundled registration vs signed installer | Only the installer path |
| **OG-5** | Bunkr scope and terms-of-service position | Bunkr only — **off the critical path since D-009** |
| **OG-6** | The App Group identifier shared with MeedyaConverter | Cross-app state, and where the journal physically lives |
| **OG-7** | The Apple Developer Team ID | Any signed or notarised build |
| **OG-8** | The Runtime / Integration SDK licence | SDK distribution |
| **OG-9** | Pricing, plan names and billing provider | Commercial implementation |

Each has a GitHub issue labelled `needs-owner-decision`.

## Two corrections worth knowing about

Independent cross-model review (§249) has twice found that a *decision was right
but its stated reason was wrong*. Both are recorded rather than tidied away,
because the wrong versions are the plausible beliefs a newcomer arrives with.

- **"App Sandbox is incompatible with `Foundation.Process`" is false.** A
  sandboxed application may run a helper it ships. So is the replacement claim
  that library validation blocks third-party *binaries* — library validation
  governs what a process loads **into itself**, not what it launches. D-007
  still stands, on narrower grounds.
- **A LaunchDaemon does not require a PKG.** `SMAppService.daemon(plistName:)`
  registers one bundled inside the application with no installer. This
  substantially narrowed OG-4.

Full dispositions are in `.openai/REVIEW_LOG.md`.
