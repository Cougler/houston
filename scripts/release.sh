#!/bin/bash
# Ships a Houston release end to end, no agent needed:
#
#   scripts/release.sh X.Y.Z
#
# 1. Preflight: tracked files committed, branch pushed, tag unused.
# 2. Package a signed + notarized DMG (scripts/package.sh).
# 3. Publish the GitHub release the in-app updater reads (vX.Y.Z + DMG),
#    notes from the commit subjects since the previous release.
# 4. Put the same DMG on the site, bump its version, deploy to Vercel.
# 5. Verify both ends.
#
# The branch page's Release button runs this in a terminal tab.
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/release.sh X.Y.Z}"
SITE="${HOUSTON_SITE_DIR:-$HOME/Apps/houston-fos}"
export SIGN_ID="${SIGN_ID:-Developer ID Application: Aaron Cougle (4CDVHNL984)}"

fail() { echo "✗ $*" >&2; exit 1; }

echo "→ preflight"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "version must look like 1.2.3"
[ -z "$(git status --porcelain --untracked-files=no)" ] \
  || fail "uncommitted changes. Commit (and push) them first."
git fetch -q origin
UPSTREAM="$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)" \
  || fail "this branch isn't on GitHub yet. Push it first."
[ "$(git rev-parse HEAD)" = "$(git rev-parse "$UPSTREAM")" ] \
  || fail "this branch and $UPSTREAM differ. Push or pull first."
if gh release view "v$VERSION" >/dev/null 2>&1; then fail "v$VERSION is already released."; fi
[ -d "$SITE" ] || fail "site folder $SITE not found (set HOUSTON_SITE_DIR)."
PREV="$(gh release view --json tagName -q .tagName 2>/dev/null || true)"

scripts/package.sh "$VERSION"
spctl -a -t open --context context:primary-signature dist/Houston.dmg 2>/dev/null \
  || fail "Gatekeeper rejected the DMG; nothing was published."

echo "→ GitHub release v$VERSION"
if [ -n "$PREV" ]; then RANGE="$PREV..HEAD"; else RANGE="HEAD~20..HEAD"; fi
NOTES="$(git log --no-merges --format='- %s' "$RANGE" | head -40)"
[ -n "$NOTES" ] || NOTES="- Maintenance release"
gh release create "v$VERSION" dist/Houston.dmg --title "Houston $VERSION" --notes "$NOTES"

echo "→ site"
cp dist/Houston.dmg "$SITE/public/Houston.dmg"
sed -i '' -E "s/(version: *\")[0-9.]+(\")/\1$VERSION\2/" "$SITE/lib/site.ts"
(cd "$SITE" && npx vercel deploy --prod --yes)

echo "→ verify"
TAG="$(curl -s https://api.github.com/repos/Cougler/houston/releases/latest | grep -o '"tag_name": *"[^"]*"' | grep -o 'v[0-9.]*')"
[ "$TAG" = "v$VERSION" ] && echo "✓ GitHub latest: $TAG" || echo "! GitHub latest reads $TAG (may lag a minute)"
curl -sI https://tryhoustonapp.com/Houston.dmg | grep -i last-modified || true
echo "✓ Houston $VERSION released: https://github.com/Cougler/houston/releases/tag/v$VERSION"
