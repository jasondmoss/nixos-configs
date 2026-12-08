#!/usr/bin/env nix
#!nix shell --ignore-environment .#cacert .#coreutils .#curl .#gnused .#nix .#bash --command bash

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

## electron-updater feed the app itself polls (resources/app-update.yml).
## It lists the AppImage and .deb; the tarball sits beside them under the
## same <version>-<buildId> path.
FEED_URL="https://antigravity-hub-auto-updater-974169037036.us-central1.run.app/manifest/latest-x64-linux.yml"
BASE_URL="https://storage.googleapis.com/antigravity-public/antigravity-hub"

FEED="$(curl -fsSL "$FEED_URL")"

VERSION="$(sed -n 's/^version: *//p' <<< "$FEED" | head -n 1)"
## …/antigravity-hub/2.38.0-4725664708952064/linux-x64/Antigravity.AppImage
BUILD_ID="$(sed -n "s|.*/antigravity-hub/$VERSION-\([0-9]*\)/linux-x64/.*|\1|p" <<< "$FEED" | head -n 1)"

if [ -z "$VERSION" ] || [ -z "$BUILD_ID" ]; then
    echo "antigravity-hub: could not read version/build ID from $FEED_URL" >&2
    exit 1
fi

## The tarball is ~215 MB — skip the download when already pinned.
if [ -f manifest.json ] && grep -q "\"version\": \"$VERSION\"" manifest.json; then
    echo "antigravity-hub $VERSION (already current)"
    exit 0
fi

## The feed's sha512 covers the AppImage, not the tarball, so hash the
## tarball itself; prefetching puts it in the store, so the rebuild reuses
## the download.
URL="$BASE_URL/$VERSION-$BUILD_ID/linux-x64/Antigravity.tar.gz"
SHA256="$(nix store prefetch-file --json "$URL" | sed -n 's/.*"hash":"\([^"]*\)".*/\1/p')"

if [ -z "$SHA256" ]; then
    echo "antigravity-hub: prefetch of $URL returned no hash" >&2
    exit 1
fi

cat > manifest.json << EOF
{
  "version": "$VERSION",
  "buildId": "$BUILD_ID",
  "sha256": "$SHA256"
}
EOF

echo "antigravity-hub $VERSION"
