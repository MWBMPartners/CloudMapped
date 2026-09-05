#!/usr/bin/env bash
# =============================================================================
# CloudMapped — check-deployment-floor.sh
# Copyright © 2026 MWBM Partners Ltd. All rights reserved.
# Proprietary and confidential.
#
# ELI5:
#   The minimum macOS version is written down in three places. This checks they
#   all say the same thing.
#
# DETAILED:
#   Decision D-006 sets a macOS 15 floor. It has to be declared independently in
#   Package.swift (`platforms:`) and in the Xcode build settings, because
#   standalone SwiftPM reads NEITHER project.yml NOR PlatformCapability — a
#   correction from cross-review R-002, which caught ADR-0007 claiming the floor
#   came from project.yml alone.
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

# --- project.yml: deploymentTarget.macOS ----------------------------------
spec=$(grep -A2 '^[[:space:]]*deploymentTarget:' "$ROOT/project.yml" 2>/dev/null | grep -oE 'macOS:[[:space:]]*"?[0-9]+' | grep -oE '[0-9]+$' | head -1 || true)
if [ -z "$spec" ]; then
  echo "::error::project.yml declares no deploymentTarget.macOS."; fail=1
else
  note "project.yml" "macOS $spec"
  [ "$spec" = "$EXPECTED" ] || { echo "::error::project.yml says macOS $spec, expected $EXPECTED"; fail=1; }
fi

if [ "$fail" -ne 0 ]; then
  echo ""
  echo "The macOS deployment floor is inconsistent. D-006 sets it to $EXPECTED, and"
  echo "ADR-0007 requires Package.swift and the Xcode configuration to agree."
  echo "Changing the floor is a decision, not a build tweak: supersede ADR-0007"
  echo "rather than editing one manifest."
  exit 1
fi

echo "OK — the macOS $EXPECTED floor is consistent across all three declarations."
