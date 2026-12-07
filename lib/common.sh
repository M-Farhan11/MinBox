#!/usr/bin/env bash
# common.sh — shared constants and helpers. Sourced by bin/minibox; defines functions only.
# shellcheck disable=SC2034  # constants here are used by the other modules that source this file

readonly MB_VERSION="0.1.0-dev"

# All engine state lives here. Override for tests: MINIBOX_ROOT=/tmp/mbtest minibox ...
MB_ROOT="${MINIBOX_ROOT:-/var/lib/minibox}"
MB_IMAGES="$MB_ROOT/images"
MB_CONTAINERS="$MB_ROOT/containers"
MB_OVERLAYS="$MB_ROOT/overlays"
MB_LOGS="$MB_ROOT/logs"
MB_EVENTS="$MB_ROOT/events.log"
MB_LOCKFILE="$MB_ROOT/.lock"

# Parent cgroup for every container: /sys/fs/cgroup/minibox/<id>
MB_CGROUP_FS="${MINIBOX_CGROUP_FS:-/sys/fs/cgroup}"
MB_CGROUP_ROOT="$MB_CGROUP_FS/minibox"

log_info() { printf 'minibox: %s\n' "$*" >&2; }
log_warn() { printf 'minibox: warning: %s\n' "$*" >&2; }
die()      { printf 'minibox: error: %s\n' "$*" >&2; exit 1; }

not_implemented() { die "'$1' is not implemented yet (planned for $2 — see docs/PHASES.md)"; }

# Namespaces, mounts and cgroup writes all need CAP_SYS_ADMIN → run as root.
require_root() {
    [[ $EUID -eq 0 ]] || die "this command must be run as root (try: sudo minibox ...)"
}

# cgroup v2 exposes cgroup.controllers at the root of the unified hierarchy.
require_cgroup_v2() {
    [[ -f "$MB_CGROUP_FS/cgroup.controllers" ]] \
        || die "cgroup v2 not found at $MB_CGROUP_FS (see docs/SETUP.md)"
}

# Create the state directory tree if missing.
ensure_dirs() {
    mkdir -p "$MB_IMAGES" "$MB_CONTAINERS" "$MB_OVERLAYS" "$MB_LOGS"
    touch "$MB_EVENTS" "$MB_LOCKFILE"
}

# Current time in UTC, ISO-8601 with milliseconds (state files, events). Milliseconds keep
# containers started within the same second in the right order.
now_iso() { date -u +%Y-%m-%dT%H:%M:%S.%3NZ; }

# Generate a container ID: "mb_" + 6 random hex chars, e.g. mb_3f9a1c.
# The ID doubles as the container's hostname (UTS namespace).
gen_id() {
    local hex
    hex="$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')"
    printf 'mb_%s\n' "$hex"
}

# Convert a human size to bytes: 512K, 128M, 1G, 1.5G, 4096 (case-insensitive, optional B).
# Used for memory.max, which the kernel expects in bytes.
parse_size() {
    local input="${1:-}" num unit mult
    if [[ ! "$input" =~ ^([0-9]+(\.[0-9]+)?)([KkMmGg]?)[Bb]?$ ]]; then
        die "invalid size '$input' (examples: 64M, 512K, 1G)"
    fi
    num="${BASH_REMATCH[1]}"
    unit="${BASH_REMATCH[3]^^}"
    case "$unit" in
        "") mult=1 ;;
        K)  mult=1024 ;;
        M)  mult=$((1024 * 1024)) ;;
        G)  mult=$((1024 * 1024 * 1024)) ;;
    esac
    # awk handles fractional values like 1.5G; printf %d truncates to whole bytes.
    awk -v n="$num" -v m="$mult" 'BEGIN { printf "%d\n", n * m }'
}

# Bytes → short human form (for tables): 134217728 → 128M.
human_size() {
    awk -v b="${1:-0}" 'BEGIN {
        split("B K M G T", u, " "); i = 1
        while (b >= 1024 && i < 5) { b /= 1024; i++ }
        printf (b == int(b) ? "%d%s\n" : "%.1f%s\n"), b, u[i]
    }'
}
