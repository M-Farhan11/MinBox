#!/usr/bin/env bash
# state.sh — container state as JSON files, mutated only inside an flock critical section.
#
# OS concept: SYNCHRONIZATION.
#   Two minibox commands may run at the same time (e.g. a `run` and a `stop`). Each does
#   read → modify → write on a state file. Without mutual exclusion one update can overwrite
#   the other ("lost update" race). state_lock() takes an exclusive advisory lock (flock(2))
#   on $MB_ROOT/.lock; only one process can be inside the critical section at once. The kernel
#   releases the lock automatically if the holder dies, so a crash cannot leave it stuck.
#
#   Writes go to a temp file followed by mv (rename(2)), which is atomic: lock-free readers such
#   as the dashboard see either the old file or the new one, never half of each.

MB_LOCK_FD=""
MB_LOCK_DEPTH=0

# Enter the critical section. Re-entrant: nested calls in the same process only count depth
# (a second flock on a new fd from the same process would deadlock against itself).
state_lock() {
    if (( MB_LOCK_DEPTH == 0 )); then
        ensure_dirs
        exec {MB_LOCK_FD}>>"$MB_LOCKFILE"
        flock -x "$MB_LOCK_FD"
    fi
    MB_LOCK_DEPTH=$((MB_LOCK_DEPTH + 1))
}

# Leave the critical section.
state_unlock() {
    (( MB_LOCK_DEPTH > 0 )) || return 0
    MB_LOCK_DEPTH=$((MB_LOCK_DEPTH - 1))
    if (( MB_LOCK_DEPTH == 0 )); then
        flock -u "$MB_LOCK_FD"
        exec {MB_LOCK_FD}>&-
        MB_LOCK_FD=""
    fi
}

state_file()   { printf '%s/%s.json\n' "$MB_CONTAINERS" "$1"; }
state_exists() { [[ -f "$(state_file "$1")" ]]; }

# Atomically replace a container's state with the JSON on stdin.
# Caller should hold the lock if this is part of a read-modify-write.
state_write() {
    local id="$1" file tmp
    file="$(state_file "$id")"
    tmp="$(mktemp "$MB_CONTAINERS/.$id.XXXXXX")"
    if ! jq . >"$tmp"; then
        rm -f "$tmp"
        die "refusing to write invalid JSON for $id"
    fi
    mv -f "$tmp" "$file"   # rename(2): atomic replacement
}

# Read state: state_get <id> [jq-filter]   e.g. state_get mb_3f9a1c .pid
state_get() {
    local id="$1" filter="${2:-.}"
    state_exists "$id" || die "no such container: $id"
    jq -r "$filter" "$(state_file "$id")"
}

# Read-modify-write under the lock:
#   state_update <id> <jq-expr> [jq args...]
#   state_update "$id" '.status = $s | .pid = ($p|tonumber)' --arg s running --arg p 123
state_update() {
    local id="$1" expr="$2" new
    shift 2
    state_lock
    if ! state_exists "$id"; then
        state_unlock
        die "no such container: $id"
    fi
    new="$(jq "$@" "$expr" "$(state_file "$id")")" || { state_unlock; die "state update failed for $id"; }
    printf '%s\n' "$new" | state_write "$id"
    state_unlock
}

state_delete() { rm -f "$(state_file "$1")"; }

# All container IDs, oldest first (by created_at).
state_list() {
    shopt -s nullglob
    local files=("$MB_CONTAINERS"/*.json)
    shopt -u nullglob
    (( ${#files[@]} )) || return 0
    jq -rs 'sort_by(.created_at) | .[].id' "${files[@]}"
}

# Turn a unique prefix into a full ID: resolve_id mb_3f → mb_3f9a1c. The "mb_" may be omitted.
resolve_id() {
    local prefix="${1:-}" id matches=()
    [[ -n "$prefix" ]] || die "container ID required"
    [[ "$prefix" == mb_* ]] || prefix="mb_$prefix"
    while IFS= read -r id; do
        [[ "$id" == "$prefix"* ]] && matches+=("$id")
    done < <(state_list)
    case ${#matches[@]} in
        0) die "no such container: $1" ;;
        1) printf '%s\n' "${matches[0]}" ;;
        *) die "ambiguous ID '$1' matches: ${matches[*]}" ;;
    esac
}

# Generate an ID that no existing container uses.
new_container_id() {
    local id
    while :; do
        id="$(gen_id)"
        state_exists "$id" || { printf '%s\n' "$id"; return; }
    done
}

# Append one event line to events.log (read by the dashboard's events panel).
# One short line written with a single write(2) in O_APPEND mode is atomic, so this needs no lock.
event_append() {
    local id="$1" type="$2" msg="${3:-}" line
    ensure_dirs
    line="$(jq -nc --arg ts "$(now_iso)" --arg id "$id" --arg type "$type" --arg msg "$msg" \
        '{ts: $ts, id: $id, type: $type, msg: $msg}')"
    printf '%s\n' "$line" >>"$MB_EVENTS"
}
