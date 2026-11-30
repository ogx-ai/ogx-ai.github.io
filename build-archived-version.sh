#!/bin/bash
set -euo pipefail

# build-archived-version.sh - Build a standalone static Docusaurus site for an archived version
#
# Usage: ./build-archived-version.sh <version-tag> [--ogx-dir <path>] [--ref <git-ref>]
#
# Examples:
#   ./build-archived-version.sh v0.5.0
#   ./build-archived-version.sh v0.6.0 --ogx-dir /tmp/ogx
#   # Rebuild the v2.0.0 docs from the living release branch (docs for a
#   # released version evolve without a new tag):
#   ./build-archived-version.sh v2.0.0 --ref release-2.0.x
#
# --ref checks out the given branch or tag instead of <version-tag>, which is
# still used for the output directory name and the site's version labels.
#
# Output: docs/<version-tag>/ containing the full static site

VERSION="${1:?Usage: $0 <version-tag> [--ogx-dir <path>] [--ref <git-ref>]}"
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"

# Parse optional arguments
OGX_DIR=""
REF=""
shift
while [[ $# -gt 0 ]]; do
  case $1 in
    --ogx-dir) OGX_DIR="$2"; shift 2 ;;
    --ref) REF="$2"; shift 2 ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

CHECKOUT_REF="${REF:-$VERSION}"

# Setup temp directory for the build
TEMP_DIR=$(mktemp -d)
BUILD_DIR="$TEMP_DIR/ogx/docs"
trap 'rm -rf "$TEMP_DIR"' EXIT

echo "=== Building archived version $VERSION (from $CHECKOUT_REF) ==="

# Step 1: Get ogx at the specified version (or --ref, so a released version's
# docs can be rebuilt from its living release branch)
if [ -n "$OGX_DIR" ] && [ -d "$OGX_DIR" ]; then
  echo "--- Cloning from local repo ---"
  git clone --local --no-checkout "$OGX_DIR" "$TEMP_DIR/ogx"
  cd "$TEMP_DIR/ogx"
  git checkout "$CHECKOUT_REF" 2>/dev/null || git checkout "tags/$CHECKOUT_REF"
else
  echo "--- Cloning from GitHub ---"
  git clone --depth 1 --branch "$CHECKOUT_REF" https://github.com/ogx-ai/ogx.git "$TEMP_DIR/ogx"
fi

cd "$BUILD_DIR"

# Step 2: Install dependencies
echo "--- Installing dependencies ---"
npm ci 2>&1 | tail -5

# Step 3: Generate API docs
echo "--- Generating API docs ---"

if [ -f "static/ogx-spec.yaml" ] || [ -f "static/llama-stack-spec.yaml" ]; then
  npm run gen-api-docs stable
fi

if [ -f "static/experimental-ogx-spec.yaml" ] || [ -f "static/experimental-llama-stack-spec.yaml" ]; then
  npm run gen-api-docs experimental
fi

if [ -f "static/deprecated-ogx-spec.yaml" ] || [ -f "static/deprecated-llama-stack-spec.yaml" ]; then
  npm run gen-api-docs deprecated
fi

# Step 4: Inline raw-loader imports
echo "--- Inlining raw-loader imports ---"
python3 "$REPO_DIR/inline-raw-loader.py" docs "$TEMP_DIR/ogx"

# Step 5: Patch config for standalone archived build
echo "--- Patching config for baseUrl: /$VERSION/ ---"
export VERSION REPO_DIR
node << 'CONFIGEOF'
const fs = require('fs');
const version = process.env.VERSION;

let config = fs.readFileSync('docusaurus.config.ts', 'utf8');

// Set baseUrl to /vX.Y.Z/
config = config.replace(
  /baseUrl:\s*["'][^"']*["']/,
  `baseUrl: '/${version}/'`
);

// Add announcement banner for archived version inside themeConfig
const bannerEntry = `
    announcementBar: {
      id: 'archived_version',
      content: 'This is documentation for <b>${version}</b>. For the latest version, visit <a href="https://ogx-ai.github.io/">the main site</a>.',
      backgroundColor: '#2b3137',
      textColor: '#ffffff',
      isCloseable: false,
    },`;

// Insert after "themeConfig: {"
config = config.replace(
  /themeConfig:\s*\{/,
  `themeConfig: {${bannerEntry}`
);

// Replace docsVersionDropdown with a custom dropdown showing this version
// Read versionsArchived.json if available for cross-linking
let archivedItems = '';
const archivedPath = `${process.env.REPO_DIR || '.'}/versionsArchived.json`;
try {
  const archived = JSON.parse(fs.readFileSync(archivedPath, 'utf8'));
  const items = Object.entries(archived)
    .filter(([tag]) => tag !== version)
    .map(([tag, url]) => `            { label: "${tag}", href: "${url}" }`);
  if (items.length > 0) {
    archivedItems = items.join(',\n') + ',\n';
  }
} catch (e) {
  console.log('No versionsArchived.json found, skipping cross-links');
}

config = config.replace(
  /\{\s*type:\s*'docsVersionDropdown'[\s\S]*?\n\s{8}\},\n/,
  '{\n' +
  '          type: "dropdown",\n' +
  `          label: "${version}",\n` +
  '          position: "right",\n' +
  '          items: [\n' +
  '            { label: "main (unreleased)", href: "https://ogx-ai.github.io/" },\n' +
  archivedItems +
  '            { label: "All versions", href: "https://ogx-ai.github.io/versions" },\n' +
  '          ],\n' +
  '        },\n'
);

fs.writeFileSync('docusaurus.config.ts', config);
console.log('Config patched');
CONFIGEOF

# Step 6: Build
echo "--- Building ---"
NODE_OPTIONS="--max-old-space-size=8192" npm run build 2>&1 | tail -50

# Step 8: Copy build output to docs/<version>/
echo "--- Copying to docs/$VERSION/ ---"
OUTPUT_DIR="$REPO_DIR/docs/$VERSION"
rm -rf "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"
cp -r build/* "$OUTPUT_DIR/"

# Step 9: Rewire GitHub links that point at 'main' so the archived site
# references the ref it was actually built from (the tag, or the --ref
# branch). The mdx sources hardcode github.com/ogx-ai/ogx/{blob,tree,edit,
# raw}/main/... (plus Docusaurus's "edit this page" URLs); on an archived
# site those links silently track main and rot as main evolves.
echo "--- Rewriting GitHub links from main to $CHECKOUT_REF ---"
# (html + js + json: the JS bundles and the blog RSS feed embed the same links)
find "$OUTPUT_DIR" -type f \( -name '*.html' -o -name '*.js' -o -name '*.json' \) -exec sed -i \
  -e "s#ogx-ai/ogx/blob/main/#ogx-ai/ogx/blob/${CHECKOUT_REF}/#g" \
  -e "s#ogx-ai/ogx/tree/main/#ogx-ai/ogx/tree/${CHECKOUT_REF}/#g" \
  -e "s#ogx-ai/ogx/edit/main/#ogx-ai/ogx/edit/${CHECKOUT_REF}/#g" \
  -e "s#ogx-ai/ogx/raw/main/#ogx-ai/ogx/raw/${CHECKOUT_REF}/#g" \
  -e "s#raw\.githubusercontent\.com/ogx-ai/ogx/main/#raw.githubusercontent.com/ogx-ai/ogx/${CHECKOUT_REF}/#g" \
  {} +

echo "=== Done building $VERSION ==="
echo "Output: docs/$VERSION/"
du -sh "$OUTPUT_DIR"
