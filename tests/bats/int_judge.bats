#!/usr/bin/env bats
# Integration tests for `minibox judge`. The .sh tests need only Alpine; the .c/.py examples use
# the real judge image if `minibox judge --setup` has been run on this machine.

bats_require_minimum_version 1.5.0
load helpers

setup_file() {
    import_alpine_once
    [[ $EUID -eq 0 ]] || return 0
    [[ ! -d /var/lib/minibox/images/judge ]] || ln -s /var/lib/minibox/images/judge "$MINIBOX_ROOT/images/judge"
}
teardown_file() { remove_all_containers; }
setup() {
    require_container_env
    T="$BATS_TEST_TMPDIR/t"
    mkdir "$T"
    echo 5 >"$T/1.in"; echo 10 >"$T/1.out"
    export MINIBOX_JUDGE_IMAGE=alpine
}

sol() { cat >"$BATS_TEST_TMPDIR/s.sh"; }
judge() { run bash "$MB" judge "$@" "$T" "$BATS_TEST_TMPDIR/s.sh"; }

nothing_left() {
    [ -z "$(ls "$MINIBOX_ROOT/containers")" ]
    [ -z "$(compgen -G "$MINIBOX_ROOT/judge.*")" ]
}

@test "accepted: exit code 0, trailing blanks ignored, nothing left behind" {
    sol <<<'read n; echo "$((n * 2))  "; echo'
    judge
    [ "$status" -eq 0 ]
    [[ "$output" == *"=> Accepted (1/1"* ]]
    nothing_left
}

@test "wrong answer: exit code 2" {
    sol <<<'echo 11'
    judge
    [ "$status" -eq 2 ]
    [[ "$output" == *"=> Wrong Answer (0/1"* ]]
}

@test "runtime error: exit code and signal are reported" {
    sol <<<'exit 3'
    judge
    [[ "$output" == *"Runtime Error"*"exit code 3"* ]]
    sol <<<'kill -SEGV $$'
    judge
    [[ "$output" == *"Runtime Error"*"signal SEGV"* ]]
}

@test "time limit: busy loop by CPU time, sleeper by wall clock" {
    sol <<<'while :; do :; done'
    judge --time 0.5
    [ "$status" -eq 2 ]
    [[ "$output" == *"Time Limit"*usage_usec* ]]
    sol <<<'sleep 60'
    judge --time 0.5
    [[ "$output" == *"Time Limit"*"wall clock"* ]]
    nothing_left
}

@test "memory, process and output limits" {
    sol <<<'x=xxxxxxxx; while :; do x="$x$x"; done'
    judge --mem 24M --time 5
    [[ "$output" == *"Memory Limit"*oom_kill* ]]
    sol <<<'while :; do ( sleep 60 & ); done'
    judge --pids 10
    [[ "$output" == *"Process Limit"* ]]
    sol <<<'exec yes'
    judge --time 10
    [[ "$output" == *"Output Limit"* ]]
}

@test "a solution cannot see the expected output, change itself or use the network" {
    sol <<<'ls /work; (echo x >>/work/solution.sh) 2>/dev/null || echo ro; ls /proc/sys/net/ipv4/conf'
    printf 'solution.sh\nro\nall\ndefault\nlo\n' >"$T/1.out"
    judge
    [[ "$output" == *"=> Accepted"* ]]
}

@test "bad arguments are rejected" {
    sol <<<'true'
    for t in 0 abc 1000; do judge --time "$t"; [ "$status" -eq 1 ]; done
    run bash "$MB" judge "$T" /nonexistent.c
    [ "$status" -eq 1 ]
    rm "$T/1.out"
    judge
    [ "$status" -eq 1 ]
    [[ "$output" == *"missing expected output"* ]]
}

@test "the C and Python examples get their expected verdicts" {
    [[ -e "$MINIBOX_ROOT/images/judge" ]] || skip "no judge image (run: sudo minibox judge --setup)"
    export MINIBOX_JUDGE_IMAGE=judge
    cd "$REPO/examples/judge"
    run bash "$MB" judge tests correct.c correct.py wrong_answer.c infinite_loop.c memory_hog.c \
        fork_bomb.c crash.c compile_error.c
    echo "$output"
    [ "$status" -eq 2 ]
    for want in "correct.c +Accepted +3/3" "correct.py +Accepted +3/3" "wrong_answer.c +Wrong Answer +2/3" \
        "infinite_loop.c +Time Limit +0/3" "memory_hog.c +Memory Limit +0/3" \
        "fork_bomb.c +Process Limit +0/3" "crash.c +Runtime Error +0/3" "compile_error.c +Compile Error +0/3"; do
        grep -Eq "^$want" <<<"$output"
    done
    nothing_left
}
