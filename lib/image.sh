#!/usr/bin/env bash
# image.sh — base images.
#
# An "image" in MiniBox is just an extracted root filesystem (a directory tree with /bin, /etc,
# /lib, ...) stored at $MB_IMAGES/<name>/rootfs. It is never written to: every container mounts
# it as the read-only lower layer of an overlayfs (see run.sh), so many containers share one copy.

image_dir()   { printf '%s/%s\n' "$MB_IMAGES" "$1"; }
image_rootfs() { printf '%s/%s/rootfs\n' "$MB_IMAGES" "$1"; }

valid_image_name() { [[ "$1" =~ ^[a-z0-9][a-z0-9_.-]{0,63}$ ]]; }

# Return the rootfs path of an image, or fail.
image_path() {
    local name="$1"
    [[ -d "$(image_rootfs "$name")" ]] || die "no such image: '$name' (see: minibox images)"
    image_rootfs "$name"
}

# minibox image import <name> <tarball>
image_import() {
    local name="${1:-}" tarball="${2:-}" dest tmp size
    if [[ -z "$name" || -z "$tarball" ]]; then
        die "usage: minibox image import <name> <rootfs.tar[.gz|.xz]>"
    fi
    require_root   # extraction must preserve file ownership (root-owned /bin, /etc ...)
    valid_image_name "$name" || die "invalid image name '$name' (lowercase letters, digits, . _ -)"
    [[ -f "$tarball" ]] || die "file not found: $tarball"
    ensure_dirs

    dest="$(image_dir "$name")"
    [[ ! -e "$dest" ]] || die "image '$name' already exists (remove it first: minibox image rm $name)"

    # Extract into a temp dir, then rename into place, so a failed or interrupted import
    # never leaves a half-extracted image that looks valid.
    tmp="$(mktemp -d "$MB_IMAGES/.import-$name.XXXXXX")"
    mkdir -p "$tmp/rootfs"
    log_info "extracting $tarball ..."
    if ! tar -xf "$tarball" -C "$tmp/rootfs" --numeric-owner; then
        rm -rf "$tmp"
        die "failed to extract $tarball"
    fi

    # Sanity check: a usable rootfs needs a shell to run.
    if [[ ! -e "$tmp/rootfs/bin/sh" && ! -L "$tmp/rootfs/bin/sh" ]]; then
        rm -rf "$tmp"
        die "$tarball does not look like a root filesystem (no /bin/sh)"
    fi

    size="$(du -sb "$tmp/rootfs" | cut -f1)"
    jq -n --arg name "$name" --arg src "$(readlink -f "$tarball")" \
          --arg at "$(now_iso)" --argjson size "$size" \
          '{name: $name, source: $src, imported_at: $at, size_bytes: $size}' >"$tmp/meta.json"

    mv "$tmp" "$dest"
    log_info "imported image '$name' ($(human_size "$size"))"
}

# minibox images
image_list() {
    local dir name meta size at
    printf '%-20s %-10s %s\n' "NAME" "SIZE" "IMPORTED"
    shopt -s nullglob
    for dir in "$MB_IMAGES"/*/; do
        name="$(basename "$dir")"
        meta="$dir/meta.json"
        [[ -f "$meta" ]] || continue
        size="$(jq -r .size_bytes "$meta")"
        at="$(jq -r .imported_at "$meta")"
        printf '%-20s %-10s %s\n' "$name" "$(human_size "$size")" "$at"
    done
    shopt -u nullglob
}

# minibox image rm <name> — refuses while any container still uses the image.
image_rm() {
    local name="${1:-}" id
    [[ -n "$name" ]] || die "usage: minibox image rm <name>"
    require_root
    image_path "$name" >/dev/null
    while IFS= read -r id; do
        if [[ "$(state_get "$id" .image)" == "$name" ]]; then
            die "image '$name' is used by container $id (remove it first)"
        fi
    done < <(state_list)
    rm -rf "$(image_dir "$name")"
    log_info "removed image '$name'"
}
