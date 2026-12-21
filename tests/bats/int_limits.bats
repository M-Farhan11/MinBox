#!/usr/bin/env bats
# Integration tests for resource limits (Phase 3: cgroups v2). Needs root + the Alpine tarball.

bats_require_minimum_version 1.5.0
load helpers

setup_file()    { import_alpine_once; }
teardown_file() { remove_all_containers; }
setup()         { require_container_env; }

@test "limits are written to the container's cgroup files" {
    id="$(bash "$MB" run -d --cpu 0.5 --mem 64M --pids 20 alpine sleep 60)"
    cg="$(cgdir "$id")"
    [ "$(cat "$cg/cpu.max")" = "50000 100000" ]
    [ "$(cat "$cg/memory.max")" = 67108864 ]
    [ "$(cat "$cg/pids.max")" = 20 ]
    [ "$(cat "$cg/memory.oom.group")" = 1 ]
    [ "$(st "$id" .limits.cpu)" = 0.5 ]
    [ "$(st "$id" .limits.pids)" = 20 ]
    bash "$MB" rm -f "$id"
}

@test "without limits the cgroup exists but is unlimited" {
    id="$(bash "$MB" run -d alpine sleep 60)"
    cg="$(cgdir "$id")"
    [ "$(cat "$cg/cpu.max")" = "max 100000" ]
    [ "$(cat "$cg/memory.max")" = max ]
    [ "$(cat "$cg/pids.max")" = max ]
    bash "$MB" rm -f "$id"
}

@test "every container process is in the container's cgroup, the launcher is not" {
    run bash "$MB" run alpine sh -c 'cat /proc/self/cgroup; sleep 0.1 & cat /proc/$!/cgroup'
    [ "$status" -eq 0 ]
    id="$(last_id)"
    [ "${lines[0]}" = "0::/minibox/$id" ]
    [ "${lines[1]}" = "0::/minibox/$id" ]
}

@test "CPU: --cpu 0.5 holds two busy loops at about half a core" {
    id="$(bash "$MB" run -d --cpu 0.5 alpine sh /demo/cpu_hog.sh 2)"
    cg="$(cgdir "$id")"
    sleep 0.5
    u0="$(awk '$1 == "usage_usec" { print $2 }' "$cg/cpu.stat")"
    sleep 2
    u1="$(awk '$1 == "usage_usec" { print $2 }' "$cg/cpu.stat")"
    used=$(( (u1 - u0) / 1000 ))       # ms of CPU time in 2000 ms of wall time
    echo "used ${used}ms of CPU in 2000ms" >&3
    [ "$used" -gt 700 ]                # it did run...
    [ "$used" -lt 1250 ]               # ...but no more than ~0.5 cores (2 cores unthrottled = 4000)
    [ "$(awk '$1 == "nr_throttled" { print $2 }' "$cg/cpu.stat")" -gt 0 ]
    bash "$MB" rm -f "$id"
}

@test "memory: exceeding --mem triggers the OOM killer, status oom_killed" {
    run bash "$MB" run --mem 32M alpine sh /demo/mem_hog.sh
    [ "$status" -eq 137 ]              # 128 + SIGKILL
    id="$(last_id)"
    [ "$(st "$id" .status)" = oom_killed ]
    [ "$(st "$id" .exit_code)" = 137 ]
    [ "$(awk '$1 == "oom_kill" { print $2 }' "$(cgdir "$id")/memory.events")" -ge 1 ]
    grep -q "\"id\":\"$id\",\"type\":\"oom_kill\"" "$MINIBOX_ROOT/events.log"
}

@test "pids: a fork bomb stops at --pids and the host is unaffected" {
    id="$(bash "$MB" run -d --pids 15 alpine sh /demo/fork_bomb.sh)"
    cg="$(cgdir "$id")"
    wait_for 5 grep -q refused "$MINIBOX_ROOT/logs/$id.log"
    [ "$(cat "$cg/pids.current")" -le 15 ]
    [ "$(awk '$1 == "max" { print $2 }' "$cg/pids.events")" -ge 1 ]
    run true                           # the host can still fork
    [ "$status" -eq 0 ]
    [ "$(st "$id" .status)" = running ]
    bash "$MB" rm -f "$id"
    [ ! -d "$cg" ]
}

@test "invalid limits are rejected before anything is created" {
    before="$(ls "$MINIBOX_ROOT/containers" | wc -l)"
    run bash "$MB" run --cpu abc alpine true
    [ "$status" -eq 1 ]; [[ "$output" == *"invalid --cpu"* ]]
    run bash "$MB" run --cpu 0 alpine true
    [ "$status" -eq 1 ]
    run bash "$MB" run --pids 0 alpine true
    [ "$status" -eq 1 ]; [[ "$output" == *"invalid --pids"* ]]
    run bash "$MB" run --mem 12X alpine true
    [ "$status" -eq 1 ]; [[ "$output" == *"invalid size"* ]]
    [ "$(ls "$MINIBOX_ROOT/containers" | wc -l)" -eq "$before" ]
}

@test "CPU shares: weight 300 vs 100 on the same CPU gives about 3:1" {
    # Pinned to CPU 0 (affinity is inherited), so the two containers really compete.
    a="$(taskset -c 0 bash "$MB" run -d --cpu-weight 300 alpine sh /demo/cpu_hog.sh)"
    b="$(taskset -c 0 bash "$MB" run -d --cpu-weight 100 alpine sh /demo/cpu_hog.sh)"
    [ "$(cat "$(cgdir "$a")/cpu.weight")" = 300 ]
    [ "$(st "$b" .limits.cpu_weight)" = 100 ]
    use() { awk '$1 == "usage_usec" { print $2 }' "$(cgdir "$1")/cpu.stat"; }
    a0="$(use "$a")"; b0="$(use "$b")"
    sleep 3
    da=$(( $(use "$a") - a0 )); db=$(( $(use "$b") - b0 ))
    echo "weights 300:100 used ${da}us : ${db}us" >&3
    [ $(( da * 10 )) -gt $(( db * 22 )) ]      # ratio 2.2 .. 4.0
    [ $(( da * 10 )) -lt $(( db * 40 )) ]
    bash "$MB" rm -f "$a" "$b"
}

@test "invalid --cpu-weight is rejected" {
    for w in 0 10001 abc 1.5; do
        run bash "$MB" run --cpu-weight "$w" alpine true
        [ "$status" -eq 1 ]; [[ "$output" == *"invalid --cpu-weight"* ]]
    done
}
