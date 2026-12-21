#!/usr/bin/env bats
# Integration tests for `run -v` (bind mounts) and `run --no-net` (empty network namespace).

bats_require_minimum_version 1.5.0
load helpers

setup_file()    { import_alpine_once; }
teardown_file() { remove_all_containers; }
setup()         { require_container_env; mkdir -p "$BATS_TEST_TMPDIR/my dir"; echo host >"$BATS_TEST_TMPDIR/my dir/f"; }

@test "a volume is shared both ways; :ro makes it read-only" {
    v="$BATS_TEST_TMPDIR/my dir"
    run bash "$MB" run -v "$v:/data" alpine sh -c 'cat /data/f; echo inside >/data/g'
    [ "$status" -eq 0 ]
    [ "$output" = host ]
    [ "$(cat "$v/g")" = inside ]
    run bash "$MB" run -v "$v:/data:ro" alpine sh -c 'echo x >/data/f'
    [ "$status" -ne 0 ]
    [ "$(cat "$v/f")" = host ]
}

@test "a single file can be mounted, and mount points do not show up in diff" {
    bash "$MB" run -v "$BATS_TEST_TMPDIR/my dir/f:/one:ro" -v "$BATS_TEST_TMPDIR:/two" alpine cat /one
    run bash "$MB" diff "$(last_id)"
    [ -z "$output" ]
}

@test "bad volumes are rejected before anything is created" {
    before="$(ls "$MINIBOX_ROOT/containers" | wc -l)"
    for spec in "" /tmp /tmp:rel /tmp:/ /tmp:/proc/x /tmp:/x/../dev /nope:/x /tmp:/x:zz /tmp:/x:ro:y; do
        run bash "$MB" run -v "$spec" alpine true
        [ "$status" -eq 1 ]
    done
    [ "$(ls "$MINIBOX_ROOT/containers" | wc -l)" -eq "$before" ]
}

@test "--no-net: only a loopback interface that is down" {
    run bash "$MB" run --no-net alpine sh -c 'ls /proc/sys/net/ipv4/conf; ping -c1 -W1 127.0.0.1 >/dev/null 2>&1 || echo unreachable'
    [ "$output" = "$(printf 'all\ndefault\nlo\nunreachable')" ]
    run bash "$MB" run --no-net --net alpine true
    [ "$status" -eq 1 ]
}
