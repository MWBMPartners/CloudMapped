# Durable facts

Things that were expensive to learn and are **not** obvious from reading the
code. Each was verified, not assumed. Delete an entry when it stops being true —
a stale memory is worse than none.

## Platform and build

- **SwiftPM has no app-extension target type.** That part is forced: the §44
  File Provider extension needs an Xcode project. **XcodeGen is the *chosen* way
  to produce one** (D-005) — the alternative, a hand-maintained `.xcodeproj`,
  was rejected because `.pbxproj` conflicts are unmergeable. Directory layout
  does *not* determine target type, so §229's flat layout is perfectly buildable
  under an Xcode project. An earlier version of this entry got both wrong.
- **"App Sandbox is incompatible with `Foundation.Process`" is FALSE — and so
  was the reasoning that first replaced it.** It took *two* independent reviews
  to reach the accurate position:
  (a) `com.apple.security.inherit` transfers the parent's **static**
  entitlements only. A security-scoped bookmark or user-selected grant does
  **not** reach the child automatically — it must be handed over explicitly, so
  the file-access handoff is real engineering.
  (b) **Library validation governs what a process loads *into itself*, not what
  it launches.** Third-party provenance alone compels no entitlement exception;
  any exception is justified per-helper against what that helper loads.
  (c) A File Provider **app extension** has a short, system-managed lifecycle,
  a poor host for supervising a long-running subprocess.
  D-007 never changed — only the reason for it. The first wrong version had
  already reached three documents before review caught it.
- **No `NSFileProviderReplicatedExtension` was found in any surveyed
  repository** — no extension target, no entitlement, no domain code, nothing to
  reuse. (Scoped claim: a source-tree search at specific revisions cannot
  establish that nobody in the organisation ever shipped one; that history is
  unknown.) Every other Apple-native concern has three or four precedents. This
  is still the highest-risk item in the brief.
- **A LaunchDaemon does NOT require a PKG.** `SMAppService.daemon(plistName:)`
  registers one bundled inside the app, on the macOS 15 floor, with user
  approval and no installer. Corrected by review R-002. A PKG and a Developer ID
  **Installer** certificate are needed only for managed/MDM rollout or
  provisioning before first launch — and neither the certificate nor
  `APPLE_INSTALLER_*` secrets exist in the organisation, which is why
  MeedyaConverter removed its `.pkg` path. **OG-4 is therefore a choice of
  deployment model, not a blocker on daemons existing.**
- **Do not use `fastlane match`.** Standing owner directive. Certificates are
  imported directly from organisation secrets.
- Bundle IDs in the estate are inconsistent, and two differ **only by letter
  case**. App Groups and keychain groups are case-sensitive at codesign time.
  CloudMapped uses `ltd.mwbmpartners.cloudmapped`.

## Toolchain

- **`xcode-select` points at CommandLineTools, but Xcode 26.6 IS installed** at
  `/Applications/Xcode.app`. With CLT active, `swift build` works but **neither
  `XCTest` nor `Testing` resolves**, so no test can compile — a confusing
  failure that looks like a package problem and is not.
  **Fix without sudo:** prefix commands with
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
  Permanently: `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`.
  Verified: under `DEVELOPER_DIR` the package builds and 3 tests pass.
- **XcodeGen is NOT installed** (`brew install xcodegen`). `project.yml` can be
  written and reviewed, but the `.xcodeproj` cannot be generated or built here
  until it is. Anything written for the app or extension targets is therefore
  **unverified** until then, and should say so.
- Swift 6.3.3; the machine runs macOS 26.6, well above the macOS 15 floor
  (D-006) — so a macOS 15 target builds, but nothing here proves it *runs* on 15.

- **A cloud session (claude.ai/code) is not the Mac.** It runs on Linux with no
  Swift toolchain and no `codex` command (checked 2026-09-23: `which swift codex`
  finds neither). It can edit, commit, push and read CI, but it **cannot build,
  run the tests or run a Codex review**. Code work done there is unverified
  until CI or the Mac runs it — say so. Its `~` is also throwaway, so device-wide
  settings must be installed on the Mac (`scripts/device-rules/install.sh`).

## The estate

- **MeedyaSuite-core has zero storage or cloud code.** Its `providers` module is
  *metadata* providers (`search`/`lookup`); the trait cannot express a storage
  provider. Its `bindings/swift/` is a placeholder README, so it reaches no
  Swift app. This is why D-003 puts the SDK here instead.
- **MeedyaConverter already ships ~7,356 lines of working cloud transfer code** —
  hand-written AWS SigV4, real S3 multipart, Dropbox/Drive/OneDrive resumable,
  SFTP via `scp`. But **verification does not exist**: every `UploadResult` is
  built `verified: false` at all five sites and there is no checksum code at all.
  Its "OAuth" is a hand-pasted access token. There is no WebDAV, Bunkr or rclone.
- **MeedyaManager's cloud sync does not work** and its own README, roadmap, FAQ
  and privacy policy say so. Never describe it as working. That team reopened
  forty issues on 2026-09-03 that were closed as complete but were scaffolding.
- **MWBM-intAppsAPI supports 2 of the 10 capabilities §145 needs.** The rest live
  on an unmerged 64-commit branch with no PR, which also **moves the production
  hostname** — so baking in `api.mwbmpartners.ltd` bakes in a dying host. Its
  HMAC signing key ships inside the binary and is extractable; its own authors
  call it "not a security boundary".
- **Nothing in the estate hash-pins an external binary.** MeedyaDL's
  `asset_hashes` tables are commented-out all-zero placeholders and its primary
  download path passes no hash. §104 compliance is new work, not a pattern to copy.

## Tooling

- **The dev-team plugin cuts its own `<mode>/<date>` branch** and has no config
  key for branch naming. Pass `branch=working/<name>` on *every* invocation or
  §195 is violated. Its default base branch resolves via `origin/HEAD` to
  `main`; `.dev-team/config.yml` pins it to `alpha`.
- Its hooks parse that config with **line-anchored greps, not a YAML parser** —
  so bare `guard: on` is correct and is not read as a boolean.
- Its Bash guard is **best-effort string matching** by its own documentation.
  Server-side branch protection is the real control.
- **Codex is available**: `/opt/homebrew/bin/codex`, authenticated,
  model `gpt-6-astra`. `codex review --base <branch>` refuses a custom prompt —
  use `codex exec` when the review needs steering.
- **Never use `gitleaks/gitleaks-action@v2`** — on an unlicensed organisation
  repository it exits 0 *without scanning* and reports success. Use the MIT CLI.
- The house action-pin script **allows `@v4` tags**; SHA-only is an unfinished
  follow-up there. CloudMapped starts SHA-only since it has no legacy refs.

## Git

- `git check-ignore` is the only honest way to test a `.gitignore`. An
  unanchored `logs/` or `diagnostics/` matches those directory names at **any**
  depth — it silently ignored `Sources/diagnostics/`, and on this
  case-insensitive filesystem `Sources/Diagnostics/` too.
- A negation cannot re-include a file whose **parent directory** is excluded.
