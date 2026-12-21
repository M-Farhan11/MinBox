#!/usr/bin/env bash
# commit.sh — see what a container changed (`diff`) and save it as a new image (`commit`).
#
# OS concept: FILE SYSTEMS (overlayfs copy-on-write). A container's / is two layers: the image
# (lower, read-only) and the container's own upper directory. Every change it ever made is a file
# in upper, so "what changed?" is answered by listing that one directory:
#
#   in upper, not in lower          → Added
#   in upper and in lower           → Changed (copied up on first write)
#   character device 0:0 in upper   → Deleted: a "whiteout", overlayfs's marker for "hide the
#                                     lower file of this name" (the image itself is untouched)
#
# `commit` copies the merged view into a new image directory. This is the "build" half of a
# container engine: start from a base image, change it, freeze the result as a new base.

# Files the engine itself puts in upper (mount points), not changes made by the container.
_diff_is_engine_file() {
    local upper="$1" rel="$2" binds="$3"
    if [[ $'\n'"$binds"$'\n' == *$'\n'"/$rel"$'\n'* ]]; then       # mount point of a volume
        [[ -z "$(find "$upper/$rel" -maxdepth 0 -empty)" ]] || return 0
    fi
    case "$rel" in
        demo) [[ -d "$upper/demo" && -z "$(ls -A "$upper/demo")" ]] ;;
        etc/resolv.conf) [[ -f "$upper/$rel" && ! -s "$upper/$rel" ]] ;;
        *) return 1 ;;
    esac
}

# minibox diff <id> — one line per change: "A path", "C path" or "D path".
# A directory that already exists in the image is not listed itself, only what changed in it.
ct_diff() {
    [[ $# -eq 1 ]] || die "usage: minibox diff <id>"
    require_root
    local id upper lower path rel binds
    id="$(_lc_target "$1")"
    upper="$(overlay_dir "$id")/upper"
    lower="$(image_path "$(state_get "$id" .image)")"
    [[ -d "$upper" ]] || die "no overlay for $id"
    binds="$(state_get "$id" '.binds // [] | .[].dst')"

    # -print0: file names may contain anything except NUL, even newlines.
    while IFS= read -r -d '' path; do
        rel="${path#"$upper"/}"
        _diff_is_engine_file "$upper" "$rel" "$binds" && continue
        if [[ -c "$path" && "$(stat -c %t:%T "$path")" == 0:0 ]]; then
            printf 'D /%s\n' "$rel"
        elif [[ -e "$lower/$rel" || -L "$lower/$rel" ]]; then
            [[ -d "$path" && ! -L "$path" ]] || printf 'C /%s\n' "$rel"
        else
            printf 'A /%s\n' "$rel"
        fi
    done < <(find "$upper" -mindepth 1 -print0 | sort -z)
}

# minibox commit <id> <new image> — save the container's file system as a new image.
ct_commit() {
    [[ $# -eq 2 ]] || die "usage: minibox commit <id> <new-image-name>"
    require_root
    local id name="$2" dest
    id="$(_lc_target "$1")"
    valid_image_name "$name" || die "invalid image name '$name' (lowercase letters, digits, . _ -)"
    dest="$(image_dir "$name")"
    [[ ! -e "$dest" ]] || die "image '$name' already exists (remove it first: minibox image rm $name)"
    ( _commit_copy "$id" "$name" "$dest" )      # subshell: its EXIT trap undoes freeze/mount/temp
    event_append "$id" committed "image $name"
    log_info "committed $id as image '$name' ($(human_size "$(jq -r .size_bytes "$dest/meta.json")"))"
}

# Copy into a temp dir, then rename into place: a failed commit never leaves half an image.
_commit_copy() {
    local id="$1" name="$2" dest="$3" merged size
    merged="$(state_get "$id" .rootfs)"
    tmp="$(mktemp -d "$MB_IMAGES/.commit-$name.XXXXXX")"
    thaw=0 mounted=0
    # shellcheck disable=SC2064  # expand now, on purpose
    trap "_commit_cleanup '$id' '$tmp'" EXIT

    if [[ "$(state_get "$id" .status)" == running ]]; then
        # Freeze the container while copying, so no file is caught halfway through a write.
        thaw=1
        cg_freeze "$id" 1
    elif ! mountpoint -q "$merged"; then
        # A stopped container's overlay is unmounted; its upper layer is still there.
        mounted=1
        overlay_mount "$id" "$(image_path "$(state_get "$id" .image)")"
    fi

    # The host sees only the overlay here: /proc, /dev and /demo were mounted in the container's
    # private mount namespace, so they are not copied.
    mkdir "$tmp/rootfs"
    cp -a "$merged/." "$tmp/rootfs/" || die "could not copy the file system of $id"
    size="$(du -sb "$tmp/rootfs" | cut -f1)"
    jq -n --arg name "$name" --arg src "container $id ($(state_get "$id" .image))" \
          --arg at "$(now_iso)" --argjson size "$size" \
          '{name: $name, source: $src, imported_at: $at, size_bytes: $size}' >"$tmp/meta.json"
    chmod 755 "$tmp"
    mv -T "$tmp" "$dest" || die "could not create image '$name'"
}

_commit_cleanup() {
    (( thaw == 0 )) || cg_freeze "$1" 0
    (( mounted == 0 )) || overlay_umount "$1"
    rm -rf "$2"
}
