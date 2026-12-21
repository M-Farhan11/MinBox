#!/usr/bin/env bats
# Integration tests for `minibox explain`.

bats_require_minimum_version 1.5.0
load helpers

setup_file()    { import_alpine_once; }
teardown_file() { remove_all_containers; }
setup()         { require_container_env; }

@test "explain a running container: PIDs, limits, files and privileges are the real ones" {
    id="$(bash "$MB" run -d --cpu 0.5 --cpu-weight 200 --mem 64M --pids 20 alpine sh -c 'echo x >/new; exec sleep 60')"
    wait_for 5 test -f "$MINIBOX_ROOT/overlays/$id/upper/new"
    pid="$(st "$id" .pid)"
    run bash "$MB" explain "$id"
    [ "$status" -eq 0 ]
    [[ "$output" == *"believes it is PID 1; the host knows it as PID $pid"* ]]
    [[ "$output" == *"own hostname: $id"* ]]
    [[ "$output" == *"SHARED with the host: it uses the host's network"* ]]
    [[ "$output" == *"at most 0.5 CPU cores"*"weight 200"* ]]
    [[ "$output" == *"at most 64M"* ]]
    [[ "$output" == *"at most 20, has 1"* ]]
    [[ "$output" == *"1 files added, changed or deleted"* ]]
    [[ "$output" == *"has 11 of root's"* ]]
    [[ "$output" == *"$(readlink "/proc/$pid/ns/pid")"* ]]
    bash "$MB" rm -f "$id"
}

@test "explain works without limits and with --no-net" {
    id="$(bash "$MB" run -d --no-net alpine sleep 60)"
    run bash "$MB" explain "$id"
    [ "$status" -eq 0 ]
    [[ "$output" == *"no cap"* && "$output" == *"no limit, using"* && "$output" == *"no limit, has 1"* ]]
    [[ "$output" == *"an empty network"* ]]
    bash "$MB" rm -f "$id"
}

@test "explain a container that has ended says why" {
    bash "$MB" run --mem 24M alpine sh /demo/mem_hog.sh >/dev/null || true
    run bash "$MB" explain "$(last_id)"
    [ "$status" -eq 0 ]
    [[ "$output" == *"OOM killer ended it"* && "$output" == *"ended by the OOM killer: "[1-9]* ]]
    bash "$MB" run alpine true
    run bash "$MB" explain "$(last_id)"
    [ "$status" -eq 0 ]
    [[ "$output" == *"finished by itself (exit code 0)"* ]]
    run bash "$MB" explain mb_nope
    [ "$status" -eq 1 ]
}
