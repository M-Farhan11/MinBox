#!/usr/bin/env bash
# fetch-alpine.sh — download the latest Alpine Linux minirootfs (~3 MB) and verify its checksum.
#
#   scripts/fetch-alpine.sh            → images/alpine-minirootfs-<ver>-<arch>.tar.gz
#   sudo bin/minibox image import alpine images/alpine-minirootfs-*.tar.gz
set -Eeuo pipefail

MIRROR="${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine}"
BRANCH="${ALPINE_BRANCH:-latest-stable}"

case "$(uname -m)" in
    x86_64)  arch=x86_64 ;;
    aarch64) arch=aarch64 ;;
    *) echo "fetch-alpine: unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

repo="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
out_dir="$repo/images"
mkdir -p "$out_dir"

base="$MIRROR/$BRANCH/releases/$arch"
# latest-releases.yaml lists every flavor; pick the minirootfs entry.
manifest="$(curl -fsSL "$base/latest-releases.yaml")"
file="$(grep -oE "alpine-minirootfs-[0-9.]+-$arch\.tar\.gz" <<<"$manifest" | head -n1)"
[[ -n "$file" ]] || { echo "fetch-alpine: minirootfs not found in manifest" >&2; exit 1; }

if [[ -f "$out_dir/$file" ]]; then
    echo "already downloaded: images/$file"
else
    echo "downloading $file ..."
    curl -fL --progress-bar -o "$out_dir/$file.part" "$base/$file"
    expected="$(curl -fsSL "$base/$file.sha256" | awk '{print $1}')"
    actual="$(sha256sum "$out_dir/$file.part" | awk '{print $1}')"
    if [[ "$expected" != "$actual" ]]; then
        rm -f "$out_dir/$file.part"
        echo "fetch-alpine: checksum mismatch" >&2
        exit 1
    fi
    mv "$out_dir/$file.part" "$out_dir/$file"
    echo "verified sha256, saved images/$file"
fi

echo "next: sudo bin/minibox image import alpine images/$file"
