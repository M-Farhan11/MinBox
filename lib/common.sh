#!/usr/bin/env bash
# common.sh — shared constants and helpers. Sourced by bin/minibox; defines functions only.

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

# Phase 1 implements: gen_id, parse_size, resolve_id, now_iso.
