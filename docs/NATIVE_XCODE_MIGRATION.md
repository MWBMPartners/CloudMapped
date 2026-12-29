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
A fresh local clone of commit 33fa61a passed the installed pipeline's unsigned
Release build with no generator or ignored-project input. CI was then adapted
to use only the tracked project and shared scheme; job names, triggers, package
checks and Team-ID injection are unchanged. GitHub CI itself has not been run.

After adoption on working/foundation, the registered cloudmapped-xcode profile
was updated to omit --include-generated CloudMapped.xcodeproj. The tracked
project is already included in its source snapshot. All other profile fields
and historical verification records were preserved, with the prior configuration
saved in central Staging. workstation.py plan and run were executed; the unsigned
Release run passed (20261022-221231-fb9c9c78). A separate Codex reviewer confirmed
the exact limited configuration change. Earlier candidate checks used the same
installed local_pipeline.py with explicit isolated source/output arguments.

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

## Final local checks

The clean native checkout's Debug build also passed (the configuration CI uses).
The deployment-floor guard, shell syntax, project plist lint and whitespace
checks passed. Gitleaks directory scan with the existing repository policy
reported no leaks. A separate Codex reviewer independently checked scheme and
project references, configuration inheritance, ignore behaviour, CI changes and
portable paths; no actionable findings. That reviewer reran the floor guard,
shell syntax, plist lint, whitespace and ignore checks, not the builds/tests.
Claude review is still pending by owner choice. Remote CI, Xcode Cloud scheme
discovery, signing, notarisation and release compatibility are not verified by
these unsigned checks. No installed tool or workflow is claimed verified merely
because it exists.

## Integrated into working/foundation — 22 October 2026

At the owner's request, working/foundation was fast-forwarded to f89fa14,
retaining both migration commits and their history. The existing uncommitted
hybrid-guidance additions in AGENTS.md and .claude/CLAUDE.md were saved and
restored as uncommitted additions. Their older instruction to preserve the
XcodeGen specification is superseded by D-013's approved native-project policy;
the other editor/package guidance remains. No push or cloud action occurred.
The isolated migration worktree and branch remain preserved; no cleanup was done.
Previously reported build/test results apply to the identical tracked project;
this integration did not rerun builds or package tests.
