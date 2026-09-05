#!/usr/bin/env bash
# =============================================================================
# CloudMapped — publish-wiki.sh
# Copyright © 2026 MWBM Partners Ltd. All rights reserved.
# Proprietary and confidential.
#
# ELI5:
#   Copies the wiki/ folder in this repository up to the GitHub wiki.
#
# DETAILED:
#   §182 makes the wiki part of project state and §190 covers its use. Keeping
#   the source in-repo means the wiki is reviewed like everything else rather
#   than being an unreviewed second source of truth that drifts.
#
#   GitHub has no API to create a wiki's FIRST page, so the wiki must be
#   initialised once through the web UI. After that this script is sufficient.
# =============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WIKI_SRC="$REPO_ROOT/wiki"
WIKI_REMOTE="https://github.com/MWBMPartners/CloudMapped.wiki.git"

[ -d "$WIKI_SRC" ] || { echo "publish-wiki: no wiki/ directory at $WIKI_SRC" >&2; exit 2; }

if ! git ls-remote "$WIKI_REMOTE" >/dev/null 2>&1; then
  cat >&2 <<'MSG'
publish-wiki: the GitHub wiki has not been initialised yet.

GitHub provides no API to create a wiki's first page. Create any page once at
  https://github.com/MWBMPartners/CloudMapped/wiki
then re-run this script. Everything after that is automatic.
MSG
  exit 1
fi

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

git clone --quiet "$WIKI_REMOTE" "$STAGING/wiki"
# Mirror wiki/ into the clone, but never touch the wiki repo's own .git.
rsync -a --delete --exclude '.git' "$WIKI_SRC"/ "$STAGING/wiki"/
# README.md explains the in-repo source; it is not a wiki page.
rm -f "$STAGING/wiki/README.md"

cd "$STAGING/wiki"
if git diff --quiet && git diff --cached --quiet && [ -z "$(git status --porcelain)" ]; then
  echo "publish-wiki: wiki already matches wiki/ — nothing to publish."
  exit 0
fi

git add -A
git commit -q -m "Publish wiki from repository wiki/ at $(git -C "$REPO_ROOT" rev-parse --short HEAD)"
git push -q origin HEAD
echo "publish-wiki: published $(ls -1 "$WIKI_SRC" | grep -v '^README.md$' | wc -l | tr -d ' ') pages."
