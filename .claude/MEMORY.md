# Durable facts

Things that were expensive to learn and are **not** obvious from reading the
code. Each was verified, not assumed. Delete an entry when it stops being true —
a stale memory is worse than none.

## Platform and build

- **SwiftPM cannot build app-extension targets.** This is why CloudMapped uses
  XcodeGen (D-005) while MeedyaConverter and MeedyaManager use pure SwiftPM.
  It is forced, not preferred, and §229's flat layout is unbuildable as written.
- **"App Sandbox is incompatible with `Foundation.Process`" is FALSE.** A
  sandboxed app may run a helper it ships, and one signed with
  `com.apple.security.inherit` runs under the parent's sandbox. The real
  constraints: an inherited sandbox grants no new file access; library
  validation blocks third-party binaries unless relaxed; a File Provider
  *extension* has a short system-managed lifecycle unsuited to supervising a
  subprocess. D-007 still stands — on those grounds, not the false one. This
  error had already reached three documents before review caught it.
- **No `NSFileProviderReplicatedExtension` exists anywhere in the MWBM estate.**
  Zero precedent, zero scaffolding, nobody has shipped one. Every other
  Apple-native concern has three or four precedents. This is the highest-risk
  item in the brief.
- **No Developer ID *Installer* certificate exists org-wide**, and there are no
  `APPLE_INSTALLER_*` secrets. MeedyaConverter deliberately removed its `.pkg`
  path for this reason. A LaunchDaemon needs a PKG, so this gates OG-4.
- **Do not use `fastlane match`.** Standing owner directive. Certificates are
  imported directly from organisation secrets.
- Bundle IDs in the estate are inconsistent, and two differ **only by letter
  case**. App Groups and keychain groups are case-sensitive at codesign time.
  CloudMapped uses `ltd.mwbmpartners.cloudmapped`.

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
