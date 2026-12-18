#!/usr/bin/env nix
#!nix shell --ignore-environment .#cacert .#coreutils .#curl .#gnugrep .#gnused .#nix .#bash --command bash

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

## Qt publishes no release feed for Clate; the product page links the current
## beta's installers, all under the same HubSpot file path, and older betas
## stay there (0.6.0 was still served after 0.7.0 came out).
PAGE_URL="https://www.qt.io/design/clate"
BASE_URL="https://www.qt.io/hubfs/Clate"

## Requested version, or the highest Linux installer the page links.
if [ -n "${1:-}" ]; then
    VERSION="$1"
else
    VERSION="$(curl -fsSL -A 'Mozilla/5.0' "$PAGE_URL" \
        | grep -oE 'hubfs/Clate/clate-[0-9][0-9.]*-linux-x86_64\.run' \
        | sed 's|.*/clate-\(.*\)-linux-x86_64\.run|\1|' \
        | sort --version-sort | tail --lines=1 || true)"
fi

if [ -z "$VERSION" ]; then
    echo "clate: no Linux installer link on $PAGE_URL" >&2
    exit 1
fi

FILENAME="clate-$VERSION-linux-x86_64.run"

## The installer is ~300 MB — skip the download when already pinned.
if [ -f manifest.json ] && grep -q "\"version\": \"$VERSION\"" manifest.json; then
    echo "clate $VERSION (already current)"
    exit 0
fi

## Upstream ships no checksums, so hash the installer itself. --executable
## matches fetchurl's `executable = true` in default.nix (a NAR hash, not a
## flat one), so the rebuild reuses this download.
PREFETCH="$(nix store prefetch-file --json --executable "$BASE_URL/$FILENAME")"
HASH="$(sed -n 's/.*"hash":"\([^"]*\)".*/\1/p' <<< "$PREFETCH")"
STORE_PATH="$(sed -n 's/.*"storePath":"\([^"]*\)".*/\1/p' <<< "$PREFETCH")"

if [ -z "$HASH" ] || [ -z "$STORE_PATH" ]; then
    echo "clate: prefetch of $BASE_URL/$FILENAME returned no hash" >&2
    exit 1
fi

## A Qt offline installer is an ELF binary; anything else (an HTML error page
## served with 200) must not become the pin.
if [ "$(head -c 4 "$STORE_PATH" | od -An -c | tr -d ' ')" != '177ELF' ]; then
    echo "clate: $FILENAME is not an ELF installer" >&2
    exit 1
fi

cat > manifest.json << EOF
{
  "version": "$VERSION",
  "filename": "$FILENAME",
  "hash": "$HASH"
}
EOF

echo "clate $VERSION"
