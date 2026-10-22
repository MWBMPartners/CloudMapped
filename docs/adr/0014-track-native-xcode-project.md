# 14. Track the native Xcode project

- **Status:** Accepted by the owner, 2026-10-22
- **Decision ID:** D-013
- **Supersedes:** D-005 / ADR-0006's project-generation policy only

CloudMapped.xcodeproj is now source. Review and commit its project file, shared
CloudMapped scheme and workspace contents. Edit targets and capabilities in
Xcode. Do not regenerate it. The former specification is preserved at
`docs/build-history/cloudmapped-xcodegen.yml` as migration history, not a second
source of truth. XcodeGen is not required for a checkout or build.

Keep Package.swift, its dependencies, modular boundaries and Config/*.xcconfig.
The sole current native target is the foundation desktop application. No File
Provider extension, App Group or entitlement file exists at this revision; this
migration must not invent them or close OG-6 or OG-4. Signing settings remain
unchanged and can still be supplied at build time. Existing release tooling,
credentials and backup configuration are outside this change.

The owner specifically requested an isolated migration branch, overriding the
older one-working-branch convention for this migration. The existing
working/foundation checkout and its uncommitted guidance remain untouched.

A shared scheme makes remote discovery possible after an owner-approved push.
Do not save, start or enable Xcode Cloud workflows, automatic triggers,
distribution, paid compute or releases as part of this migration. The local
Xcode Cloud draft and personal Xcode state are deliberately not copied.

Native project merges now need review of target membership, resources, build
settings and package references. Keep portable agent policy independent of an
editor preference or a particular workstation's Xcode version. Standalone Swift
packages remain packages; generated-project exceptions need a recorded reason.
