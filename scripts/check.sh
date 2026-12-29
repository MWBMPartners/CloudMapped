#!/usr/bin/env bash
# =============================================================================
# CloudMapped — check.sh
# Copyright © 2026 MWBM Partners Ltd. All rights reserved.
# Proprietary and confidential.
#
# ELI5:
#   One command to check, test and build CloudMapped on your own Mac.
#
# DETAILED:
#   Apple builds run locally (rule A22), so this does what the hand-started
#   `swift` workflow does, unsigned. Modelled on iHymns' appApple/Scripts/check.sh.
#   It needs no saved package copy. Build output goes to the workstation's
#   central Cache folder when there is one, otherwise to .build/check.
#
# Usage: scripts/check.sh [lint|test|build|all]     (default: all)
# =============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# The Command Line Tools alone cannot run these tests or build the app.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

CENTRAL="$HOME/Projects/Coding & Development/Build Infrastructure/Cache"
if [ -z "${CHECK_OUTPUT_DIR:-}" ]; then
    if [ -d "$CENTRAL" ]; then OUT="$CENTRAL/CloudMapped-check"; else OUT="$ROOT/.build/check"; fi
else
    OUT="$CHECK_OUTPUT_DIR"
fi

lint() {
    bash scripts/check-deployment-floor.sh
    bash .github/scripts/check-action-pins.sh .github/workflows
}

tests() {
    swift test --scratch-path "$OUT/swift"
}

build() {
    xcodebuild -project CloudMapped.xcodeproj -scheme CloudMapped \
        -configuration Release -destination 'platform=macOS' \
        -derivedDataPath "$OUT/xcode" CODE_SIGNING_ALLOWED=NO build -quiet
}

case "${1:-all}" in
    lint)  lint ;;
    test)  tests ;;
    build) build ;;
    all)   lint; tests; build ;;
    *)     echo "usage: scripts/check.sh [lint|test|build|all]" >&2; exit 2 ;;
esac

echo "check.sh ${1:-all}: passed on $(git rev-parse --short HEAD)"
