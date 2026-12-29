#!/usr/bin/env bash
# =============================================================================
# CloudMapped — scripts/device-rules/install.sh
# Copyright © 2026 MWBM Partners Ltd. All rights reserved.
# Proprietary and confidential.
#
# ELI5:
#   Adds the owner's "hand over if an AI tool runs out" and "plain English"
#   rules to the settings every AI tool on THIS computer reads, for every
#   project — not just this one.
#
# DETAILED:
#   The owner asked for these rules at device level as well as in this repo.
#   A cloud session cannot reach the owner's own computer, so the text lives
#   here and this script is run once on the Mac.
#
#   It writes to ~/.claude/CLAUDE.md (Claude Code) and ~/.codex/AGENTS.md
#   (Codex). The rule text sits between BEGIN/END markers, so running the
#   script again REPLACES the block instead of adding a second copy. Nothing
#   outside the markers is touched, and a backup of each file is kept beside it.
# =============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BLOCK="$HERE/llm-fallback.md"
BEGIN='<!-- BEGIN mwbm-llm-fallback -->'
END='<!-- END mwbm-llm-fallback -->'

[ -f "$BLOCK" ] || { echo "install: missing $BLOCK" >&2; exit 2; }

install_into() {
  local target="$1"
  mkdir -p "$(dirname "$target")"
  touch "$target"
  cp "$target" "$target.bak"
  # Drop any earlier copy of the block (and blank lines trailing the file, so
  # re-runs do not pile them up), then append the current one.
  awk -v b="$BEGIN" -v e="$END" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    skip    { next }
    /^$/    { blanks++; next }
            { while (blanks > 0) { print ""; blanks-- } print }
  ' "$target.bak" > "$target"
  { [ -s "$target" ] && echo; cat "$BLOCK"; } >> "$target"
  echo "install: updated $target (backup at $target.bak)"
}

install_into "$HOME/.claude/CLAUDE.md"
install_into "$HOME/.codex/AGENTS.md"
