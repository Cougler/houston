#!/bin/bash
# Builds the terminal dock's web chrome (web/dock + Trellis) into
# Sources/Houston/Resources/dock. The output is committed — `swift build`
# has no npm step — so run this after editing web/dock or bumping
# @danfessler/trellis:
#
#   npm install && scripts/build-dock.sh
set -euo pipefail

cd "$(dirname "$0")/.."

SRC=web/dock
OUT=Sources/Houston/Resources/dock
TRELLIS=node_modules/@danfessler/trellis

[ -d "$TRELLIS" ] || { echo "error: run 'npm install' first" >&2; exit 1; }

mkdir -p "$OUT"

npx esbuild "$SRC/main.js" \
  --bundle --format=iife --target=safari17 --minify \
  --outfile="$OUT/dock.js"

# Trellis's stylesheet first, Houston's overrides after.
cat "$TRELLIS/dist/style.css" "$SRC/dock.css" > "$OUT/dock.css"
cp "$SRC/dock.html" "$OUT/dock.html"

# Trellis's license travels with its bundled code.
cp "$TRELLIS"/LICENSE*.md "$OUT/"

VERSION=$(node -p "require('./$TRELLIS/package.json').version")
echo "==> dock built (Trellis $VERSION) → $OUT"
