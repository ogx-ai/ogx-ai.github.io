#!/bin/bash
set -euo pipefail

# sweep-archive-links.sh - Pin GitHub links in archived-version sites from 'main'
# to the tag each version was built from.
#
# Archived sites are baked static HTML committed to this repo. Their sources
# hardcoded github.com/ogx-ai/ogx/{blob,tree,edit,raw}/main/... (plus
# raw.githubusercontent.com, and the pre-rename llama-stack/llama-stack slug),
# so every archived site's GitHub links silently tracked main. build-archived-
# version.sh applies the same rewrite at build time (step 9); this script
# applies it retroactively to already-built versions.
#
# Usage: ./sweep-archive-links.sh [--min-version 1.0.0] [--dry-run]
#
#   --min-version X  only rewrite docs/vX.Y.Z directories with vX.Y.Z >= X
#   --dry-run        report what would change; do not write or count rewrites

ROOT="$(cd "$(dirname "$0")" && pwd)"
MIN_VERSION="1.0.0"
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case $1 in
    --min-version) MIN_VERSION="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

# Match any ref-bearing GitHub URL pointing at 'main', current or pre-rename slug
PATTERN='(ogx-ai/ogx|llama-stack/llama-stack)/(blob|tree|edit|raw)/main/|raw\.githubusercontent\.com/(ogx-ai/ogx|llama-stack/llama-stack)/main/'

count_main_links() {
  local dir="$1"
  grep -r -o -E -e "$PATTERN" \
    --include='*.html' --include='*.js' --include='*.json' "$dir" 2>/dev/null | wc -l || true
}

total_before=0
total_after=0
total_skipped=0

# Normalize version strings (strip a leading 'v') so sort -V compares numbers
min_num="${MIN_VERSION#v}"

for dir in "$ROOT"/docs/v*/; do
  [ -d "$dir" ] || continue
  tag="$(basename "$dir")"

  # Only touch versions >= MIN_VERSION (sort -V does version ordering). Below-min
  # versions are left untouched, but their exposure is reported for the record.
  if [ "$(printf '%s\n%s\n' "$min_num" "${tag#v}" | sort -V | head -n1)" != "$min_num" ]; then
    skipped="$(count_main_links "$dir")"
    echo "skip  $tag (below $MIN_VERSION; $skipped main-pinned link(s) left as-is)"
    total_skipped=$((total_skipped + skipped))
    continue
  fi

  before="$(count_main_links "$dir")"
  if [ "$before" -eq 0 ]; then
    echo "done  $tag (0 main-pinned links, nothing to do)"
    continue
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    echo "would $dir: $before main-pinned links -> $tag"
    total_before=$((total_before + before))
    continue
  fi

  find "$dir" -type f \( -name '*.html' -o -name '*.js' -o -name '*.json' \) -exec sed -i \
    -e "s#ogx-ai/ogx/blob/main/#ogx-ai/ogx/blob/${tag}/#g" \
    -e "s#ogx-ai/ogx/tree/main/#ogx-ai/ogx/tree/${tag}/#g" \
    -e "s#ogx-ai/ogx/edit/main/#ogx-ai/ogx/edit/${tag}/#g" \
    -e "s#ogx-ai/ogx/raw/main/#ogx-ai/ogx/raw/${tag}/#g" \
    -e "s#llama-stack/llama-stack/blob/main/#llama-stack/llama-stack/blob/${tag}/#g" \
    -e "s#llama-stack/llama-stack/tree/main/#llama-stack/llama-stack/tree/${tag}/#g" \
    -e "s#llama-stack/llama-stack/edit/main/#llama-stack/llama-stack/edit/${tag}/#g" \
    -e "s#llama-stack/llama-stack/raw/main/#llama-stack/llama-stack/raw/${tag}/#g" \
    -e "s#raw\.githubusercontent\.com/ogx-ai/ogx/main/#raw.githubusercontent.com/ogx-ai/ogx/${tag}/#g" \
    -e "s#raw\.githubusercontent\.com/llama-stack/llama-stack/main/#raw.githubusercontent.com/llama-stack/llama-stack/${tag}/#g" \
    {} +

  after="$(count_main_links "$dir")"
  echo "rewrote $tag: $before -> $after"
  total_before=$((total_before + before))
  total_after=$((total_after + after))
done

echo
if [ "$DRY_RUN" -eq 1 ]; then
  echo "dry run complete: $total_before main-pinned link(s) would be rewritten; $total_skipped left as-is below $MIN_VERSION"
else
  echo "complete: $total_before -> $total_after main-pinned link(s) remaining; $total_skipped left as-is below $MIN_VERSION"
  [ "$total_after" -eq 0 ] || { echo "ERROR: main-pinned links remain"; exit 1; }
fi
