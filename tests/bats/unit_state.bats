#!/usr/bin/env bats
# Unit tests for lib/state.sh — JSON state and the flock critical section.

load helpers

setup() {
    load_libs
    ensure_dirs
}

mk() { # mk <id> <created_at>
    jq -n --arg id "$1" --arg at "$2" '{id: $id, created_at: $at, status: "created", n: 0}' | state_write "$1"
}

@test "state_write + state_get round trip" {
    mk mb_aaaaaa 2026-01-01T00:00:00Z
    [ "$(state_get mb_aaaaaa .status)" = created ]
    [ "$(state_get mb_aaaaaa .id)" = mb_aaaaaa ]
}

@test "state_write refuses invalid JSON and leaves no temp files" {
    run bash -c "source '$REPO/lib/common.sh'; source '$REPO/lib/state.sh'; echo '{bad' | state_write mb_bad"
    [ "$status" -ne 0 ]
    [ ! -e "$MB_CONTAINERS/mb_bad.json" ]
    [ -z "$(ls -A "$MB_CONTAINERS")" ]
}

@test "state_update modifies a field with jq args" {
    mk mb_aaaaaa 2026-01-01T00:00:00Z
    state_update mb_aaaaaa '.status = $s | .pid = ($p|tonumber)' --arg s running --arg p 42
    [ "$(state_get mb_aaaaaa .status)" = running ]
    [ "$(state_get mb_aaaaaa .pid)" = 42 ]
}

@test "state_get on unknown container fails" {
    run state_get mb_nothere .id
    [ "$status" -eq 1 ]
}

@test "state_list is ordered by creation time" {
    mk mb_cccccc 2026-01-03T00:00:00Z
    mk mb_aaaaaa 2026-01-01T00:00:00Z
    mk mb_bbbbbb 2026-01-02T00:00:00Z
    run state_list
    [ "${lines[0]}" = mb_aaaaaa ]
    [ "${lines[1]}" = mb_bbbbbb ]
    [ "${lines[2]}" = mb_cccccc ]
}

@test "resolve_id: full ID, prefix, prefix without mb_, ambiguous, missing" {
    mk mb_3f9a1c 2026-01-01T00:00:00Z
    mk mb_3f0000 2026-01-02T00:00:00Z
    mk mb_7c21e0 2026-01-03T00:00:00Z
    [ "$(resolve_id mb_3f9a1c)" = mb_3f9a1c ]
    [ "$(resolve_id mb_3f9)" = mb_3f9a1c ]
    [ "$(resolve_id 7c)" = mb_7c21e0 ]
    run resolve_id mb_3f;  [ "$status" -eq 1 ]; [[ "$output" == *ambiguous* ]]
    run resolve_id mb_ff;  [ "$status" -eq 1 ]; [[ "$output" == *"no such container"* ]]
}

@test "flock: 25 concurrent processes incrementing one counter lose no updates" {
    mk mb_aaaaaa 2026-01-01T00:00:00Z
    for _ in $(seq 25); do
        MINIBOX_ROOT="$MINIBOX_ROOT" bash -c "
            source '$REPO/lib/common.sh'; source '$REPO/lib/state.sh'
            state_update mb_aaaaaa '.n += 1'" &
    done
    wait
    [ "$(state_get mb_aaaaaa .n)" = 25 ]
}

@test "state_lock is re-entrant within one process" {
    state_lock
    state_lock
    state_unlock
    state_unlock
    [ "$MB_LOCK_DEPTH" -eq 0 ]
}

@test "event_append writes one valid JSON line per event" {
    event_append mb_aaaaaa started "pid 42"
    event_append mb_aaaaaa exited "exit code 0"
    [ "$(wc -l < "$MB_EVENTS")" -eq 2 ]
    [ "$(head -n1 "$MB_EVENTS" | jq -r .type)" = started ]
    [ "$(tail -n1 "$MB_EVENTS" | jq -r .msg)" = "exit code 0" ]
}
