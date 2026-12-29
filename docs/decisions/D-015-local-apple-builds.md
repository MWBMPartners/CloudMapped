# D-015 — Where Apple builds and tests run

- **Date:** 29 December 2026 (the owner's standing rule A22) · **Issue:** #77
- **Question:** should GitHub build and test the app on every push?
- **Answer:** no. Use `scripts/check.sh` on the owner's Mac. The `swift`
  workflow is kept and started by hand only.
- **Rules out:** automatic macOS runs on push or pull request.
- **Where:** `.github/workflows/swift.yml`, `scripts/check.sh`. Replaces nothing.
