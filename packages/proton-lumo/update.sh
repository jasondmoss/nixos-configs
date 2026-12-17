#!/usr/bin/env nix
#!nix shell --ignore-environment .#cacert .#coreutils .#curl .#gawk .#git .#gnugrep .#jq .#nix .#nix-prefetch-github .#bash --command bash

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

NAME="proton-lumo"
OWNER="ProtonLumo"
REPO="lumo-desktop"

## Upstream pushes no tags: each release is a merge commit on the default
## branch, and package.json at that commit carries the version. Pass a commit
## as $1 to pin (or roll back to) that one.
if [ -n "${1:-}" ]; then
    REV="$1"
else
    REV="$(git ls-remote "https://github.com/$OWNER/$REPO.git" HEAD | cut -f1)"
fi

if [ -z "$REV" ]; then
    echo "$NAME: could not resolve the head of $OWNER/$REPO" >&2
    exit 1
fi

if [ -f manifest.json ] && [ "$(jq -r .rev manifest.json)" = "$REV" ]; then
    echo "$NAME $(jq -r .version manifest.json) (already current)"
    exit 0
fi

VERSION="$(curl -fsSL "https://raw.githubusercontent.com/$OWNER/$REPO/$REV/package.json" | jq -r .version)"

if ! grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' <<< "$VERSION"; then
    echo "$NAME: unexpected upstream version '$VERSION' at ${REV:0:7}" >&2
    exit 1
fi

## A commit that does not change the version is not a release. nxmanifest
## compares versions to decide whether to run verify.nix, so moving the pin
## here would skip that check.
if [ -z "${1:-}" ] && [ -f manifest.json ] && [ "$(jq -r .version manifest.json)" = "$VERSION" ]; then
    echo "$NAME $VERSION (already current)"
    exit 0
fi

PREFETCH="$(nix-prefetch-github "$OWNER" "$REPO" --rev "$REV")"
REV="$(jq -r .rev <<< "$PREFETCH")"
HASH="$(jq -r .hash <<< "$PREFETCH")"

if [ -z "$HASH" ] || [ "$HASH" = "null" ] || [ -z "$REV" ] || [ "$REV" = "null" ]; then
    echo "$NAME: nix-prefetch-github returned no commit/hash for $REV" >&2
    exit 1
fi

## Cargo and npm dependency hashes: start from the previous ones and let Nix
## say whether they changed. Both derivation names carry the version, so every
## bump refetches; changed dependencies fail with the real hash in the message.
FAKE="sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
CARGO_HASH="$( { [ -f manifest.json ] && jq -r '.cargoHash // empty' manifest.json; } || true)"
NPM_HASH="$( { [ -f manifest.json ] && jq -r '.npmDepsHash // empty' manifest.json; } || true)"
CARGO_HASH="${CARGO_HASH:-$FAKE}"
NPM_HASH="${NPM_HASH:-$FAKE}"

BACKUP="$(mktemp)"
trap 'rm -f "$BACKUP"' EXIT
[ -f manifest.json ] && cp manifest.json "$BACKUP"

write_manifest() {
    cat > manifest.json << MANIFEST
{
  "version": "$VERSION",
  "rev": "$REV",
  "hash": "$HASH",
  "cargoHash": "$CARGO_HASH",
  "npmDepsHash": "$NPM_HASH"
}
MANIFEST
}

## Build one dependency attribute of verify.nix. Prints nothing when the
## current hash is right, the correct hash when it is not.
deps_hash() {
    local out got
    if out="$(nix-build --no-out-link verify.nix -A "$1" 2>&1)"; then
        return 0
    fi
    got="$(printf '%s\n' "$out" | grep -oE 'got: +sha256-[A-Za-z0-9+/=]+' | awk '{print $2}' | head -1)"
    if [ -z "$got" ]; then
        if [ -s "$BACKUP" ]; then cp "$BACKUP" manifest.json; else rm -f manifest.json; fi
        echo "$NAME: fetching $1 failed for $VERSION — keeping the current pin." >&2
        printf '%s\n' "$out" | tail -15 >&2
        return 1
    fi
    printf '%s\n' "$got"
}

write_manifest
GOT="$(deps_hash cargoDeps)"
CARGO_HASH="${GOT:-$CARGO_HASH}"
write_manifest
GOT="$(deps_hash npmDeps)"
NPM_HASH="${GOT:-$NPM_HASH}"
write_manifest

echo "$NAME $VERSION"
