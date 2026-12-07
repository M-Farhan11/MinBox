#!/usr/bin/env bats
# Integration tests for detached containers and lifecycle commands (Phase 4):
# run -d, ps, exec, stop, pause, resume, logs, rm. Needs root + the Alpine tarball.

bats_require_minimum_version 1.5.0
load helpers

setup_file()    { import_alpine_once; }
teardown_file() { remove_all_containers; }
setup()         { require_container_env; }

# A container whose PID 1 handles SIGTERM by exiting 0.
graceful() { bash "$MB" run -d alpine sh -c 'trap "exit 0" TERM; while :; do sleep 0.1; done'; }

@test "run -d prints the ID, keeps running, captures output in the log" {
    run bash "$MB" run -d alpine sh -c 'echo hello from $(hostname); sleep 60'
    [ "$status" -eq 0 ]
    id="$output"
    [[ "$id" =~ ^mb_[0-9a-f]{6}$ ]]
    [ "$(st "$id" .status)" = running ]
    [ "$(st "$id" .detached)" = true ]
    kill -0 "$(st "$id" .pid)"
    wait_for 3 grep -q "hello from $id" "$MINIBOX_ROOT/logs/$id.log"
    run bash "$MB" logs "${id#mb_}"            # ID prefix without "mb_" works too
    [ "$output" = "hello from $id" ]
    bash "$MB" rm -f "$id"
}

@test "a detached container records its exit code when it finishes" {
    id="$(bash "$MB" run -d alpine sh -c 'exit 3')"
    wait_for 5 status_is "$id" exited
    [ "$(st "$id" .exit_code)" = 3 ]
    ! findmnt -rn -o TARGET | grep -q "$id"
}

@test "ps shows running containers with usage; ps -a includes finished ones" {
    a="$(bash "$MB" run -d --mem 64M --pids 10 alpine sleep 60)"
    bash "$MB" run alpine true
    b="$(last_id)"
    run bash "$MB" ps
    [ "$status" -eq 0 ]
    [[ "${lines[0]}" == CONTAINER* ]]
    [[ "$output" == *"$a"*running*"/64M"*"/10"* ]]
    [[ "$output" != *"$b"* ]]
    run bash "$MB" ps -a
    [[ "$output" == *"$b"*"exited(0)"* ]]
    bash "$MB" rm -f "$a"
}

@test "exec runs inside the container's namespaces and cgroup" {
    id="$(bash "$MB" run -d alpine sleep 60)"
    # Immediately after run -d returns (no sleep): "running" must already mean "inside its root".
    run bash "$MB" exec "$id" sh -c 'hostname; echo $$; cat /proc/self/cgroup; ls /proc | grep -c "^[0-9]"'
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "$id" ]                  # UTS namespace
    [ "${lines[1]}" -gt 1 ]                    # PID namespace: a new PID, not 1
    [ "${lines[2]}" = "0::/minibox/$id" ]      # joined the cgroup
    [ "${lines[3]}" -le 5 ]                    # sees only the container's processes
    run bash "$MB" exec "$id" sh -c 'exit 5'
    [ "$status" -eq 5 ]
    bash "$MB" rm -f "$id"
}

@test "stop: SIGTERM ends a container that handles it, status stopped" {
    id="$(graceful)"
    run bash "$MB" stop -t 5 "$id"
    [ "$status" -eq 0 ]
    [ "$(st "$id" .status)" = stopped ]
    [ "$(st "$id" .exit_code)" = 0 ]
    [ -z "$(cat "$(cgdir "$id")/cgroup.procs")" ]
    run bash "$MB" stop "$id"                  # stopping again is harmless
    [ "$status" -eq 0 ]
}

@test "stop: PID 1 without a SIGTERM handler is killed after the timeout" {
    id="$(bash "$MB" run -d alpine sleep 600)"
    start=$SECONDS
    run bash "$MB" stop -t 1 "$id"
    [ "$status" -eq 0 ]
    [[ "$output" == *"sending SIGKILL"* ]]
    [ $(( SECONDS - start )) -lt 5 ]
    [ "$(st "$id" .status)" = stopped ]
    [ "$(st "$id" .exit_code)" = 137 ]
}

@test "pause freezes the cgroup (no CPU used), resume continues" {
    id="$(bash "$MB" run -d alpine sh /demo/cpu_hog.sh)"
    cg="$(cgdir "$id")"
    bash "$MB" pause "$id"
    [ "$(st "$id" .status)" = paused ]
    grep -qx "frozen 1" "$cg/cgroup.events"
    u0="$(awk '$1 == "usage_usec" { print $2 }' "$cg/cpu.stat")"
    sleep 1
    u1="$(awk '$1 == "usage_usec" { print $2 }' "$cg/cpu.stat")"
    [ $(( u1 - u0 )) -lt 20000 ]               # < 20 ms of CPU in 1 s while frozen
    run bash "$MB" exec "$id" true             # exec into a frozen container is refused
    [ "$status" -eq 1 ]
    run bash "$MB" pause "$id"
    [ "$status" -eq 1 ]
    bash "$MB" resume "$id"
    [ "$(st "$id" .status)" = running ]
    grep -qx "frozen 0" "$cg/cgroup.events"
    bash "$MB" stop -t 0 "$id"
}

@test "stop and rm -f work on a paused container" {
    id="$(graceful)"
    bash "$MB" pause "$id"
    run bash "$MB" stop -t 5 "$id"
    [ "$status" -eq 0 ]
    [ "$(st "$id" .exit_code)" = 0 ]           # it was thawed and handled SIGTERM
    id2="$(bash "$MB" run -d alpine sleep 60)"
    bash "$MB" pause "$id2"
    bash "$MB" rm -f "$id2"
    [ ! -e "$MINIBOX_ROOT/containers/$id2.json" ]
}

@test "logs -f follows until the container exits" {
    id="$(bash "$MB" run -d alpine sh -c 'for i in 1 2 3; do echo line $i; sleep 0.3; done')"
    run timeout 10 bash "$MB" logs -f "$id"
    [ "$status" -eq 0 ]
    [ "${lines[2]}" = "line 3" ]
    run bash "$MB" run alpine true
    run bash "$MB" logs "$(last_id)"
    [ "$status" -eq 1 ]; [[ "$output" == *"only detached"* ]]
}

@test "rm refuses a running container; rm -f removes everything it owned" {
    id="$(bash "$MB" run -d --mem 32M alpine sleep 60)"
    run bash "$MB" rm "$id"
    [ "$status" -eq 1 ]; [[ "$output" == *"rm -f"* ]]
    run bash "$MB" rm -f "$id"
    [ "$status" -eq 0 ]
    [ ! -e "$MINIBOX_ROOT/containers/$id.json" ]
    [ ! -e "$MINIBOX_ROOT/overlays/$id" ]
    [ ! -e "$MINIBOX_ROOT/logs/$id.log" ]
    [ ! -d "$(cgdir "$id")" ]
    ! findmnt -rn -o TARGET | grep -q "$id"
    grep -q "\"id\":\"$id\",\"type\":\"removed\"" "$MINIBOX_ROOT/events.log"
    run bash "$MB" rm "$id"
    [ "$status" -eq 1 ]; [[ "$output" == *"no such container"* ]]
}

@test "ps repairs the status if both the container and its shim died" {
    id="$(bash "$MB" run -d alpine sleep 600)"
    kill -KILL "$(st "$id" .monitor_pid)"
    kill -KILL "$(st "$id" .pid)"
    wait_for 3 bash -c "! kill -0 $(st "$id" .pid) 2>/dev/null"
    run bash "$MB" ps -a
    [[ "$output" == *"$id"*"exited(?)"* ]]
    [ "$(st "$id" .status)" = exited ]
}

@test "concurrency: 10 parallel run -d give 10 distinct, consistent containers" {
    before="$(ls "$MINIBOX_ROOT/containers" | wc -l)"
    for i in $(seq 1 10); do
        bash "$MB" run -d alpine sleep 60 >"$BATS_TEST_TMPDIR/id.$i" 2>&1 &
    done
    wait
    cat "$BATS_TEST_TMPDIR"/id.* | sort -u >"$BATS_TEST_TMPDIR/ids"
    [ "$(grep -c '^mb_' "$BATS_TEST_TMPDIR/ids")" -eq 10 ]
    [ "$(ls "$MINIBOX_ROOT/containers" | wc -l)" -eq $(( before + 10 )) ]
    while read -r id; do
        jq -e . "$MINIBOX_ROOT/containers/$id.json" >/dev/null   # valid JSON, not torn
        [ "$(st "$id" .status)" = running ]
    done <"$BATS_TEST_TMPDIR/ids"
    run bash "$MB" ps
    [ "$(grep -c '^mb_' <<<"$output")" -ge 10 ]
    # shellcheck disable=SC2046
    bash "$MB" rm -f $(cat "$BATS_TEST_TMPDIR/ids")
    while read -r id; do [ ! -d "$(cgdir "$id")" ]; done <"$BATS_TEST_TMPDIR/ids"
}
