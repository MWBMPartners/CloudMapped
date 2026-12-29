#!/usr/bin/env bash
# =============================================================================
# CloudMapped — check-action-pins.sh
# Copyright © 2026 MWBM Partners Ltd. All rights reserved.
# Proprietary and confidential.
#
# ELI5:
#   A GitHub Action written as `uses: someone/thing@v4` can be silently
#   changed by its author at any time — `v4` is just a label they can move.
#   This script fails the build unless every action is pinned to a full
#   40-character commit SHA, which cannot be moved.
#
# DETAILED:
#   Implements §216 (Actions security) and §219 (supply chain). Rejects
#   branch refs, floating major tags, exact version tags, missing refs and
#   mutable docker tags. Accepts only a 40-hex commit SHA, a digest-pinned
#   docker image, or an in-repo local action.
#
#   Stricter than MeedyaConverter's equivalent, which still permits `@v4`
#   because it has existing references it cannot flip in one safe commit.
#   CloudMapped has none, so it starts strict.
#
#   KNOWN LIMITATION, stated because a false sense of safety is worse than a
#   known gap: this validates the FORM of a pin, not its PROVENANCE. A
#   forty-character hex string that does not correspond to any real commit
#   passes this check and fails later at workflow runtime; one that corresponds
#   to a real but unintended commit passes and RUNS. During authoring a SHA was
#   in fact fabricated here and caught only by querying the GitHub API by hand.
#
#   When adding or bumping a pin, resolve it from the release tag rather than
#   from memory:
#     gh api repos/<owner>/<repo>/git/ref/tags/<tag> --jq .object.sha
#     # if that returns an annotated tag object, dereference it:
#     gh api repos/<owner>/<repo>/git/tags/<sha> --jq .object.sha
# =============================================================================
set -euo pipefail

DIR="${1:-.github/workflows}"
[ -d "$DIR" ] || { echo "check-action-pins: no such directory: $DIR" >&2; exit 2; }

# GitHub honours BOTH .yml and .yaml in .github/workflows, so scan both — a
# .yaml-suffixed workflow would otherwise slip straight past this gate.
files=$(find "$DIR" \( -name '*.yml' -o -name '*.yaml' \) -type f 2>/dev/null || true)
[ -n "$files" ] && echo "Scanning: $(echo "$files" | tr '\n' ' ')" || { echo "No workflow files found."; exit 0; }

violations=0
while IFS= read -r file; do
  # Strip comments before matching so a `uses:` inside a banner is not flagged.
  lineno=0
  while IFS= read -r line; do
    lineno=$((lineno + 1))
    case "$line" in \#*|*[!\ ]*\#\ *) ;; esac
    trimmed="${line#"${line%%[![:space:]]*}"}"
    case "$trimmed" in \#*) continue ;; esac
    case "$trimmed" in *uses:*) ;; *) continue ;; esac

    ref=$(printf '%s' "$trimmed" | sed -n 's/.*uses:[[:space:]]*//p' | sed 's/[[:space:]]*#.*//')
    [ -n "$ref" ] || continue

    case "$ref" in
      ./*)                    continue ;;                     # local action
      docker://*@sha256:*)    continue ;;                     # digest-pinned image
      docker://*)
        echo "::error file=$file,line=$lineno::Docker image must be digest-pinned (docker://img@sha256:...), found: $ref"
        violations=$((violations + 1)); continue ;;
    esac

    after="${ref##*@}"
    if [ "$after" = "$ref" ]; then
      echo "::error file=$file,line=$lineno::Unpinned action (no ref): $ref"
      violations=$((violations + 1)); continue
    fi

    if printf '%s' "$after" | grep -qE '^[0-9a-f]{40}$'; then
      continue
    fi

    echo "::error file=$file,line=$lineno::Action must be pinned to a full 40-character commit SHA, found '@${after}': $ref"
    violations=$((violations + 1))
  done < "$file"
done <<< "$files"

if [ "$violations" -gt 0 ]; then
  echo ""
  echo "$violations unpinned action reference(s). A moveable tag is a supply-chain"
  echo "vector against a project that handles user credentials and user data (§219)."
  echo "Pin with:  uses: owner/repo@<40-hex-sha>  # vX.Y.Z"
  exit 1
fi
echo "OK — every action is pinned to a full commit SHA."
