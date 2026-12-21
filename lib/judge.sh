#!/usr/bin/env bash
# judge.sh — `minibox judge`: run untrusted programs against test cases and grade them.
#
# This is what the engine is for. A submitted program may loop forever, eat all memory, fork
# without end or read files it should not. Every test runs in a FRESH container (no network, no
# extra privileges, solution mounted read-only, expected output never inside), and the verdict
# comes from what the KERNEL recorded in the container's cgroup, not from watching the program:
#
#   Memory Limit    memory.events oom_kill > 0     the OOM killer ended it
#   Process Limit   pids.events max > 0            fork() was refused
#   Time Limit      cpu.stat usage_usec > limit    CPU time, so a busy machine is not unfair
#                   and container setup is subtracted (or far too long by the clock: a program
#                   that only sleeps uses no CPU)
#   Output Limit    killed by SIGXFSZ              RLIMIT_FSIZE, set with ulimit -f
#   Runtime Error   other signal or exit code ≠ 0
#   Wrong Answer / Accepted                        output compared with the expected output
#
# OS concepts: SCHEDULING (CPU vs. wall-clock time), MEMORY, SIGNALS, PROTECTION, all combined.

MB_JUDGE_IMAGE="${MINIBOX_JUDGE_IMAGE:-judge}"
MB_JUDGE_OUTPUT_KB=16384

judge_usage() {
    cat <<EOF
Usage: minibox judge [options] <tests-dir> <solution...>
       minibox judge --setup          Build the '$MB_JUDGE_IMAGE' image (Alpine + gcc + python3)

Grade each solution (.c, .py or .sh) against <tests-dir>/NAME.in with expected NAME.out.
A program reads the test from standard input and writes its answer to standard output.

Options:
      --time SECS     CPU time limit per test (default 1)
      --mem SIZE      Memory limit (default 64M)
      --pids N        Process limit (default 16)

Exit code: 0 all accepted, 2 some solution was not accepted, 1 error.
EOF
}

judge_main() {
    local secs=1 mem=64M pids=16
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --setup) judge_setup; return ;;
            --time) secs="${2:-}"; shift 2 || die "--time needs a value" ;;
            --mem)  mem="${2:-}";  shift 2 || die "--mem needs a value" ;;
            --pids) pids="${2:-}"; shift 2 || die "--pids needs a value" ;;
            -h|--help) judge_usage; return 0 ;;
            -*) die "unknown option '$1' (see: minibox judge --help)" ;;
            *) break ;;
        esac
    done
    [[ $# -ge 2 ]] || { judge_usage >&2; die "a tests directory and at least one solution are required"; }
    local tests="$1" src
    shift
    if [[ ! "$secs" =~ ^[0-9]+(\.[0-9]+)?$ ]] \
       || ! awk -v s="$secs" 'BEGIN { exit !(s >= 0.1 && s <= 60) }'; then
        die "invalid --time '$secs' (seconds, 0.1 to 60)"
    fi
    [[ -n "$mem" && -n "$pids" ]] || die "--mem and --pids cannot be empty"
    cg_validate_limits "" "$mem" "$pids"

    [[ -d "$tests" ]] || die "no such tests directory: $tests"
    local inputs=() input
    mapfile -t inputs < <(find "$tests" -maxdepth 1 -type f -name '*.in' | sort -V)
    (( ${#inputs[@]} )) || die "no *.in files in $tests"
    for input in "${inputs[@]}"; do
        [[ -f "${input%.in}.out" ]] || die "missing expected output: ${input%.in}.out"
    done
    for src in "$@"; do
        [[ -f "$src" ]] || die "no such file: $src"
        [[ "$src" == *.c || "$src" == *.py || "$src" == *.sh ]] \
            || die "unsupported solution '$src' (.c, .py or .sh)"
    done

    require_root
    require_cgroup_v2
    ensure_dirs
    [[ -d "$(image_rootfs "$MB_JUDGE_IMAGE")" ]] \
        || die "image '$MB_JUDGE_IMAGE' not found. Build it once with: sudo minibox judge --setup"
    _judge_begin

    printf 'Limits per test: %s s CPU, %s memory, %s processes, no network\n' "$secs" "$mem" "$pids"
    local results=() rejected=0
    for src in "$@"; do
        _judge_solution "$src" "$secs" "$mem" "$pids" "${inputs[@]}"
        results+=("$(printf '%-24s %-16s %s/%s' "$(basename "$src")" "$J_RESULT" "$J_PASSED" "${#inputs[@]}")")
        [[ "$J_RESULT" == Accepted ]] || rejected=1
    done
    if (( $# > 1 )); then
        printf '\n%-24s %-16s %s\n' SOLUTION RESULT PASSED
        printf '%s\n' "${results[@]}"
    fi
    (( rejected == 0 )) || return 2
}

# Work directory plus a cleanup that also runs on errors and Ctrl-C. J_* are globals because the
# EXIT trap runs after the functions that set them have returned.
_judge_begin() {
    J_ID=""
    J_DIR="$(mktemp -d "$MB_ROOT/judge.XXXXXX")"
    trap _judge_cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

_judge_cleanup() {
    trap - EXIT INT TERM
    [[ -z "$J_ID" ]] || ( lc_rm -f "$J_ID" ) >/dev/null 2>&1 || true
    rm -rf "$J_DIR"
}

# Compile (or check) one solution, then run it on every test. Sets J_RESULT (the first verdict
# that is not Accepted) and J_PASSED.
_judge_solution() {
    local src="$1" secs="$2" mem="$3" pids="$4" input name cmd
    shift 4
    J_RESULT=Accepted J_PASSED=0
    printf '\n== %s\n' "$(basename "$src")"
    rm -rf "$J_DIR/work"
    mkdir "$J_DIR/work"
    cp "$src" "$J_DIR/work/solution.${src##*.}"

    case "$src" in
        *.c)  cmd=(/work/solution)
              _judge_compile gcc -O2 -o /work/solution /work/solution.c -lm || return 0 ;;
        *.py) cmd=(python3 /work/solution.py)
              _judge_compile python3 -c \
                  'compile(open("/work/solution.py").read(), "solution.py", "exec")' || return 0 ;;
        *.sh) cmd=(sh /work/solution.sh)
              _judge_compile sh -n /work/solution.sh || return 0 ;;
    esac

    printf '   %-12s %-16s %-9s %-9s %s\n' TEST VERDICT CPU MEMORY "KERNEL EVIDENCE"
    for input in "$@"; do
        name="$(basename "$input" .in)"
        # `sh -c` is PID 1 and the solution its child: the kernel does not deliver signals like
        # SIGXFSZ to a namespace's PID 1 unless it has a handler for them. ulimit -f counts
        # blocks of 512 bytes.
        # shellcheck disable=SC2016  # expanded by the shell in the container
        _judge_run ro 1 "$mem" "$pids" "$secs" "$input" \
            sh -c 'ulimit -f "$1"; shift; "$@"; exit $?' sh "$(( MB_JUDGE_OUTPUT_KB * 2 ))" "${cmd[@]}"
        _judge_verdict "$secs" "${input%.in}.out"
        printf '   %-12s %-16s %-9s %-9s %s\n' "$name" "$J_VERDICT" \
            "$(awk -v u="$J_CPU" 'BEGIN { printf "%.2f s", u / 1000000 }')" \
            "$(if [[ -n "$J_PEAK" ]]; then human_size "$J_PEAK"; else echo -; fi)" "$J_WHY"
        if [[ "$J_VERDICT" == Accepted ]]; then
            J_PASSED=$(( J_PASSED + 1 ))
        elif [[ "$J_RESULT" == Accepted ]]; then
            J_RESULT="$J_VERDICT"
        fi
    done
    printf '   => %s (%d/%d tests passed)\n' "$J_RESULT" "$J_PASSED" "$#"
}

# Compilers are run on untrusted input too, so they get a container with limits as well.
_judge_compile() {
    _judge_run rw 1 512M 32 10 /dev/null "$@"
    (( J_RC != 0 || J_TIMEOUT )) || return 0
    J_RESULT="Compile Error"
    echo "   => Compile Error"
    # Printable characters only: a submission must not send control codes to the terminal.
    head -n 12 "$J_DIR/err" | LC_ALL=C tr -cd '\11\12\40-\176' | sed 's/^/      /'
    return 1
}

# _judge_run <ro|rw> <cpus> <mem> <pids> <cpu seconds> <stdin file> <cmd...>
# Run one command in a new container with $J_DIR/work at /work, watching its cgroup; stop it when
# a limit is passed. Sets J_RC, J_CPU (µs), J_PEAK (bytes), J_OOM, J_PIDS_HIT, J_TIMEOUT.
_judge_run() {
    local mode="$1" cpu="$2" mem="$3" pids="$4" secs="$5" input="$6" cg job limit wall start binds
    shift 6
    limit="$(_judge_usec "$secs")"
    wall=$(( limit * 2 + 2000000 ))
    binds="$(run_add_bind "[]" "$J_DIR/work:/work:$mode")"
    J_TIMEOUT=0 J_RC=0
    J_ID="$(_run_prepare "$MB_JUDGE_IMAGE" "$(image_path "$MB_JUDGE_IMAGE")" 0 0 \
        "$cpu" "$mem" "$pids" "" 1 "$binds" "$@")"
    cg="$(cg_path "$J_ID")"

    ( _run_launch "$J_ID" ) <"$input" >"$J_DIR/out" 2>"$J_DIR/err" &
    job=$!
    start="$(_judge_now)"
    while kill -0 "$job" 2>/dev/null; do
        if (( $(_judge_cpu "$cg") > limit || $(_judge_now) - start > wall )); then
            J_TIMEOUT=1
            cg_kill "$J_ID"
            break
        fi
        # No point in letting a fork bomb burn its whole time limit.
        if (( $(_cg_key "$cg/pids.events" max) > 0 )); then
            cg_kill "$J_ID"
            break
        fi
        sleep 0.05
    done
    wait "$job" 2>/dev/null || J_RC=$?

    # The cgroup (and its counters) lives until the container is removed.
    J_CPU="$(_judge_cpu "$cg")"
    J_PEAK="$(cat "$cg/memory.peak" 2>/dev/null || true)"      # kernel ≥ 5.19
    J_OOM="$(_cg_key "$cg/memory.events" oom_kill)"
    J_PIDS_HIT="$(_cg_key "$cg/pids.events" max)"
    lc_rm -f "$J_ID" >/dev/null
    J_ID=""
}

# CPU time (µs) used since container-init.sh finished the setup; 0 while it is still at it.
_judge_cpu() {
    local setup
    setup="$(cat "$(overlay_dir "$J_ID")/setup_usec" 2>/dev/null || true)"
    if [[ -z "$setup" ]]; then echo 0; return 0; fi
    echo $(( $(_cg_key "$1/cpu.stat" usage_usec) - setup ))
}

_judge_now()  { echo $(( $(date +%s%N) / 1000 )); }
_judge_usec() { awk -v s="$1" 'BEGIN { printf "%d", s * 1000000 }'; }

# Turn the kernel's counters and the exit code into J_VERDICT and J_WHY. The order matters: the
# limit that ended the program is the cause, a bad exit code only the consequence.
_judge_verdict() {
    local expected="$2" limit
    limit="$(_judge_usec "$1")"
    # Processes before memory: a fork bomb can fill the memory too, a plain memory hog never forks.
    if (( J_PIDS_HIT > 0 )); then
        J_VERDICT="Process Limit"; J_WHY="pids.events: max $J_PIDS_HIT (fork refused)"
    elif (( J_OOM > 0 )); then
        J_VERDICT="Memory Limit";  J_WHY="memory.events: oom_kill $J_OOM"
    elif (( J_CPU > limit )); then
        J_VERDICT="Time Limit";    J_WHY="cpu.stat: usage_usec +$J_CPU > $limit"
    elif (( J_TIMEOUT )); then
        J_VERDICT="Time Limit";    J_WHY="wall clock: still running, but idle"
    elif (( J_RC == 153 )); then
        J_VERDICT="Output Limit";  J_WHY="signal XFSZ (RLIMIT_FSIZE)"
    elif (( J_RC > 128 && J_RC < 193 )); then
        J_VERDICT="Runtime Error"; J_WHY="signal $(kill -l $(( J_RC - 128 )))"
    elif (( J_RC != 0 )); then
        J_VERDICT="Runtime Error"; J_WHY="exit code $J_RC"
    elif _judge_same "$expected" "$J_DIR/out"; then
        J_VERDICT="Accepted";      J_WHY="exit code 0, output matches"
    else
        J_VERDICT="Wrong Answer";  J_WHY="exit code 0, output differs"
    fi
}

# Equal apart from spaces at line ends and empty lines at the end of the file.
_judge_same() { cmp -s <(_judge_normal "$1") <(_judge_normal "$2"); }
_judge_normal() {
    awk '{ sub(/[ \t\r]+$/, "") }
         $0 == "" { blank++; next }
         { while (blank > 0) { print ""; blank-- } print }' "$1"
}

# minibox judge --setup — build the judge image with the engine itself: start a container from
# alpine, install compilers in it, commit the result.
judge_setup() {
    require_root
    require_cgroup_v2
    ensure_dirs
    [[ ! -e "$(image_dir "$MB_JUDGE_IMAGE")" ]] \
        || die "image '$MB_JUDGE_IMAGE' already exists (to rebuild: minibox image rm $MB_JUDGE_IMAGE)"
    image_path alpine >/dev/null
    net_require
    log_info "installing gcc and python3 in a container (needs internet) ..."
    local rc=0
    _judge_begin
    J_ID="$(_run_prepare alpine "$(image_path alpine)" 0 1 "" "" "" "" 0 "[]" \
        apk add --no-cache gcc musl-dev python3)"
    ( _run_launch "$J_ID" ) </dev/null >&2 || rc=$?
    (( rc == 0 )) || die "installing the compilers failed (exit code $rc); is the internet reachable?"
    ct_commit "$J_ID" "$MB_JUDGE_IMAGE"
}
