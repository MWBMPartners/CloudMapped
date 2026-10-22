# Native Xcode migration — 22 October 2026

The owner approved native project migration and isolated branches. Base:
3a0ff168da9a575c9d795cc0361141e1a79447c7 (working/foundation).
The existing checkout has unrelated AGENTS.md and .claude/CLAUDE.md edits;
those remain untouched and are not included here.

CloudMapped.xcodeproj/project.pbxproj is byte-identical to the existing locally
built project. Added a shared CloudMapped app scheme and tracked workspace
contents. No source, package dependency, xcconfig, bundle ID, signing setting,
entitlement or capability was changed. There is one macOS app target, no native
test bundle, no extension and no App Group at this revision. Do not invent them.
The package still owns Core, Runtime and TestSupport. OG-4 and OG-6 stay open.

XcodeGen 2.42.0 was downloaded to task scratch files, not installed. Generation
comparison found only Xcode project format metadata (54 versus Xcode-saved 77),
Products-group metadata and output-location-relative navigator paths. Target
IDs, sources, dependencies and build configurations matched. A first comparison
failed because the output parent did not exist; creating it allowed generation.
The historical spec is archived, with no active generator entry point.

The installed runtime's original unsigned Release baseline passed, as did the
native candidate Release build. The platform test run passed: 411 Runtime,
49 TestSupport and 117 Core XCTest tests, 577 total, zero failures. Existing
compiler warnings remain; this migration does not change product code to hide them.
Clean tracked-checkout parity and CI adaptation are the next steps.

The registered workstation profile still points to the old checkout and uses
--include-generated CloudMapped.xcodeproj. After adoption, that option must be
removed because the tracked project is already copied. No shared runtime
configuration was changed in this migration. Candidate builds use the installed
local_pipeline.py with explicit isolated source/output arguments.

No signing/notarisation rerun, upload, cloud build, workflow save, automatic
trigger change or remote discovery has been performed. The current repository
contains unsigned CI wiring; the separate workstation signing/release tooling
and existing artefacts remain untouched. A past successful release does not
prove this migration's signing or notarisation. Shared scheme discovery needs
an owner-approved push followed by remote inspection.

Independent Claude review was blocked by automatic approval review because it
would send proprietary files to Claude. The owner chose to keep files within
Codex and leave Claude review pending. Do not call this fully verified under
the repository's cross-provider review rule.
