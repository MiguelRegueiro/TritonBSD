#!/bin/sh
set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
REPO=${TRITON_GITHUB_REPO:-MiguelRegueiro/TritonBSD}
OUT_DIR=
BOOT=0
DRAFT=0
TAG=

usage() {
    echo 'Usage: download-live-release.sh [--boot] [--draft] [--repo OWNER/NAME] [--out DIR] RELEASE_TAG'
    echo 'Verify and decompress a TritonBSD GitHub Release image. --boot starts QEMU.'
    echo 'Use --draft for an unpublished release with an authenticated GitHub CLI.'
}

fail() {
    echo "$*" >&2
    exit 1
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --boot) BOOT=1 ;;
        --draft) DRAFT=1 ;;
        --repo|--out)
            [ "$#" -ge 2 ] || fail "$1 requires a value"
            case "$1" in --repo) REPO=$2 ;; --out) OUT_DIR=$2 ;; esac
            shift
            ;;
        -*) fail "Unknown option: $1" ;;
        *) [ -z "$TAG" ] || fail "Unexpected argument: $1"; TAG=$1 ;;
    esac
    shift
done

case "$TAG" in
    ''|.|..|*[!A-Za-z0-9._-]*) usage >&2; exit 2 ;;
esac
if ! printf '%s\n' "$REPO" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'; then
    fail "Expected --repo OWNER/NAME"
fi
OUT_DIR=${OUT_DIR:-$PROJECT_DIR/artifacts/$TAG}
if [ "$DRAFT" -eq 1 ]; then
    client=gh
else
    client=curl
fi
for program in "$client" xz; do
    command -v "$program" >/dev/null 2>&1 || fail "Required program is missing: $program"
done
if command -v sha256sum >/dev/null 2>&1; then
    sha256_file() { sha256sum "$1" | awk '{ print $1 }'; }
elif command -v sha256 >/dev/null 2>&1; then
    sha256_file() { sha256 -q "$1"; }
else
    fail "Required program is missing: sha256sum or sha256"
fi

mkdir -p "$OUT_DIR"
OUT_DIR=$(CDPATH= cd -- "$OUT_DIR" && pwd)
cd "$OUT_DIR"
umask 077
WORK=.triton-download-$TAG
mkdir -p "$WORK"
mkdir "$WORK/lock" 2>/dev/null || fail "Download already locked: $OUT_DIR/$WORK/lock"
trap 'rmdir "$WORK/lock"' EXIT
trap 'exit 1' HUP INT TERM

BASE=https://github.com/$REPO/releases/download/$TAG
fetch_asset() {
    if [ "$DRAFT" -eq 1 ]; then
        gh release download "$TAG" --repo "$REPO" --pattern "$1" --output "$2" --clobber
    else
        url="$BASE/$1"
        destination=$2
        if [ "${3:-}" = resume ]; then
            set -- -C -
        else
            set --
        fi
        curl -fLsS --retry 3 "$@" "$url" -o "$destination"
    fi
}

fetch_asset SHA256SUMS "$WORK/SHA256SUMS"

# Validate names and ordering before using any manifest entry as a local path.
awk '
    NF != 2 || length($1) != 64 || $1 ~ /[^0-9a-f]/ { exit 1 }
    NR == 1 {
        if ($2 !~ /^TritonBSD-[A-Za-z0-9.-]+-amd64-live-memstick\.img\.xz$/) exit 1
        image = $2
        next
    }
    $2 != sprintf("%s.part-%03d", image, NR - 2) { exit 1 }
    END { if (NR == 0) exit 1 }
' "$WORK/SHA256SUMS" || fail "Invalid release checksum manifest"
read -r IMAGE_HASH IMAGE_XZ < "$WORK/SHA256SUMS"
IMAGE=${IMAGE_XZ%.xz}

download_asset() {
    asset=$1
    expected=$2
    if [ -f "$WORK/$asset" ] && [ "$(sha256_file "$WORK/$asset")" = "$expected" ]; then
        return
    fi
    if [ -f "$WORK/$asset" ]; then
        rm -f "$WORK/$asset"
    fi
    if [ ! -f "$WORK/$asset.download" ] || [ "$(sha256_file "$WORK/$asset.download")" != "$expected" ]; then
        fetch_asset "$asset" "$WORK/$asset.download" resume
    fi
    if [ "$(sha256_file "$WORK/$asset.download")" != "$expected" ]; then
        rm -f "$WORK/$asset.download"
        fail "Checksum mismatch for $asset. Rerun to download it again."
    fi
    mv "$WORK/$asset.download" "$WORK/$asset"
}

if [ -f "$IMAGE_XZ" ]; then
    [ "$(sha256_file "$IMAGE_XZ")" = "$IMAGE_HASH" ] || fail "Existing $IMAGE_XZ fails verification. Use --out with a different directory."
else
    if [ "$(wc -l < "$WORK/SHA256SUMS")" -eq 1 ]; then
        download_asset "$IMAGE_XZ" "$IMAGE_HASH"
    else
        : > "$WORK/$IMAGE_XZ"
        {
            read -r hash asset
            while read -r hash asset; do
                download_asset "$asset" "$hash"
                cat "$WORK/$asset" >> "$WORK/$IMAGE_XZ"
            done
        } < "$WORK/SHA256SUMS"
        [ "$(sha256_file "$WORK/$IMAGE_XZ")" = "$IMAGE_HASH" ] || fail "Reassembled image checksum mismatch"
    fi
    mv "$WORK/$IMAGE_XZ" "$IMAGE_XZ"
fi

if [ -f "$IMAGE" ]; then
    xz -t "$IMAGE_XZ"
    xz -dc "$IMAGE_XZ" | cmp -s - "$IMAGE" || fail "Existing $IMAGE differs from the verified release. Use --out with a different directory."
else
    xz -dc "$IMAGE_XZ" > "$WORK/$IMAGE"
    mv "$WORK/$IMAGE" "$IMAGE"
fi
cp "$WORK/SHA256SUMS" .
rm -f "$WORK/$IMAGE_XZ".part-[0-9][0-9][0-9]
printf 'Verified flashable image: %s/%s\n' "$OUT_DIR" "$IMAGE"
if [ "$BOOT" -eq 1 ]; then
    "$PROJECT_DIR/scripts/run-bootstrap-qemu.sh" "$OUT_DIR/$IMAGE"
fi
