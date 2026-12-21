#!/bin/bash
# Builds Nubo, packs it as Nubo.zip and publishes a GitHub release.
# The release notes get a "SHA-256:" line that the in-app updater checks before installing.
#
# Usage: ./scripts/release.sh 1.2 notes.md
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?Podaj wersję, np. 1.2}"
NOTES="${2:?Podaj plik z opisem wydania (Markdown)}"

# Keep the version in build.sh in step with the release.
sed -i '' "s/^VERSION=\"\${VERSION:-[0-9.]*}\"/VERSION=\"\${VERSION:-$VERSION}\"/" scripts/build.sh
BUILD=$(( $(git rev-list --count HEAD) + 1 ))
sed -i '' "s|<key>CFBundleVersion</key><string>[0-9]*</string>|<key>CFBundleVersion</key><string>$BUILD</string>|" scripts/build.sh

VERSION="$VERSION" ./scripts/build.sh
rm -f build/Nubo.zip
ditto -c -k --keepParent build/Nubo.app build/Nubo.zip
SHA=$(shasum -a 256 build/Nubo.zip | cut -d' ' -f1)

BODY=$(mktemp)
{ cat "$NOTES"; printf '\n\n---\nSHA-256: `%s`\n' "$SHA"; } > "$BODY"

git add scripts/build.sh
git diff --cached --quiet || git commit -m "Wersja $VERSION"
git push
gh release create "v$VERSION" build/Nubo.zip --title "Nubo $VERSION" --notes-file "$BODY"
rm -f "$BODY"
echo "Wydano Nubo $VERSION (SHA-256 $SHA)"
