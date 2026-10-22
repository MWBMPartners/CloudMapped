#!/usr/bin/env bash
# =============================================================================
# CloudMapped — check-deployment-floor.sh
# Copyright © 2026 MWBM Partners Ltd. All rights reserved.
# Proprietary and confidential.
#
# ELI5:
#   The minimum macOS version is written down in the package and native configuration. This checks they
#   all say the same thing.
#
# DETAILED:
#   Decision D-006 sets a macOS 15 floor. It has to be declared independently in
#   Package.swift (`platforms:`) and in the Xcode build settings, because
#   standalone SwiftPM does not read Xcode configuration — a
#   correction from cross-review R-002, which caught ADR-0007 claiming the floor
#   came from the application project alone.
#
#   Two manifests that must agree, with nothing enforcing it, drift. This
#   enforces it.
# =============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXPECTED="15"
fail=0

note() { printf '  %-28s %s\n' "$1" "$2"; }

# --- Package.swift: .macOS(.vNN) ------------------------------------------
pkg=$(grep -oE '\.macOS\(\.v[0-9]+\)' "$ROOT/Package.swift" | grep -oE '[0-9]+' | head -1 || true)
if [ -z "$pkg" ]; then
  echo "::error::Package.swift declares no macOS platform version."; fail=1
else
  note "Package.swift" "macOS $pkg"
  [ "$pkg" = "$EXPECTED" ] || { echo "::error::Package.swift says macOS $pkg, expected $EXPECTED"; fail=1; }
fi

# --- Config/Shared.xcconfig: MACOSX_DEPLOYMENT_TARGET ---------------------
cfg=$(grep -oE '^[[:space:]]*MACOSX_DEPLOYMENT_TARGET[[:space:]]*=[[:space:]]*[0-9]+' "$ROOT/Config/Shared.xcconfig" 2>/dev/null | grep -oE '[0-9]+$' || true)
if [ -z "$cfg" ]; then
  echo "::error::Config/Shared.xcconfig sets no MACOSX_DEPLOYMENT_TARGET."; fail=1
else
  note "Shared.xcconfig" "macOS $cfg"
  [ "$cfg" = "$EXPECTED" ] || { echo "::error::Shared.xcconfig says macOS $cfg, expected $EXPECTED"; fail=1; }
fi

# --- Native project: no inline override may disagree with Shared.xcconfig ---
# The project inherits the floor from xcconfig. Check any future inline override
# too, because a target setting takes precedence over its configuration file.
project="$ROOT/CloudMapped.xcodeproj/project.pbxproj"
[ -f "$project" ] || { echo "::error::Native Xcode project missing."; exit 1; }
while IFS= read -r override; do
  [ -z "$override" ] && continue
  [ "$override" = "$EXPECTED" ] || { echo "::error::Native project overrides the macOS floor."; fail=1; }
done < <(grep -E 'MACOSX_DEPLOYMENT_TARGET[[:space:]]*=' "$project" | sed -E 's/.*=[[:space:]]*"?([0-9]+).*/\1/' || true)

if [ "$fail" -ne 0 ]; then
  echo ""
  echo "The macOS deployment floor is inconsistent. D-006 sets it to $EXPECTED, and"
  echo "ADR-0007 requires Package.swift and the Xcode configuration to agree."
  echo "Changing the floor is a decision, not a build tweak: supersede ADR-0007"
  echo "rather than editing one manifest."
  exit 1
fi

echo "OK — the macOS $EXPECTED floor is consistent across the package and native project configuration."
