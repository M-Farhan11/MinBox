#!/usr/bin/env bash
# lifecycle.sh — ps, exec, stop, pause, resume, logs, rm.
#
# OS concepts: SIGNALS and PROCESS STATES (SIGTERM → SIGKILL, zombies/reaping by the shim),
# the cgroup FREEZER (pause/resume), JOINING NAMESPACES with setns(2) (exec), and
# SYNCHRONIZATION (every state change goes through state_lock).

# ---------------------------------------------------------------- helpers ------------------------

_lc_pid_alive() { [[ -n "${1:-}" && "$1" != null ]] && kill -0 "$1" 2>/dev/null; }

# Bring a container's recorded status in line with reality. Normally the process waiting for the
# container (foreground `minibox run`, or the detached shim) records the exit itself; this only
# acts if that process is gone too (e.g. it was killed), so `ps` never shows a dead container
# as running. The exit code is then unknown.
_lc_refresh() {
    local id="$1" status pid mon
    status="$(state_get "$id" .status)"
    [[ "$status" == running || "$status" == paused ]] || return 0
    pid="$(state_get "$id" .pid)"
    mon="$(state_get "$id" '.monitor_pid // empty')"
    _lc_pid_alive "$pid" && return 0
    _lc_pid_alive "$mon" && return 0
    _run_finalize "$id" ""
}

_lc_is_live() {
    local status
    status="$(state_get "$1" .status)"
    [[ "$status" == running || "$status" == paused ]]
}

# Wait up to <secs> for the container's PID 1 to exit and its cgroup to empty.
_lc_wait_gone() {
    local id="$1" secs="$2" pid i
    pid="$(state_get "$id" .pid)"
    for (( i = 0; i <= secs * 20; i++ )); do
        if ! _lc_pid_alive "$pid" && cg_is_empty "$id"; then return 0; fi
        (( i < secs * 20 )) && sleep 0.05
    done
    return 1
}

# Wait up to <secs> for the waiting process to record the exit (status leaves running/paused).
_lc_wait_final() {
    local id="$1" secs="$2" i
    for (( i = 0; i < secs * 20; i++ )); do
        _lc_is_live "$id" || return 0
        sleep 0.05
    done
    return 1
}

# "3m ago" from an ISO timestamp.
_lc_age() {
    local start now d
    start="$(date -u -d "$1" +%s 2>/dev/null)" || { echo "?"; return; }
    now="$(date -u +%s)"
    d=$(( now - start ))
    if   (( d < 60 ));    then echo "${d}s ago"
    elif (( d < 3600 ));  then echo "$(( d / 60 ))m ago"
    elif (( d < 86400 )); then echo "$(( d / 3600 ))h ago"
    else                       echo "$(( d / 86400 ))d ago"
    fi
}

# Common opening of commands that take one container: resolve the ID and refresh its status.
_lc_target() {
    local id
    id="$(resolve_id "${1:-}")"
    _lc_refresh "$id"
    printf '%s\n' "$id"
}

# ---------------------------------------------------------------- ps -----------------------------

# minibox ps [-a]
# CPU % = (Δ cpu.stat usage_usec) / (Δ wall-clock µs) × 100, sampled over 0.25 s. 100 % = one
# full core; a container limited with --cpu 0.5 levels off at ~50 %.
lc_ps() {
    local all=0 id
    case "${1:-}" in
        -a|--all) all=1 ;;
        "") ;;
        *) die "usage: minibox ps [-a]" ;;
    esac
    require_root

    local ids=() live=()
    while IFS= read -r id; do
        _lc_refresh "$id"
        if _lc_is_live "$id"; then
            ids+=("$id"); live+=("$id")
        elif (( all )); then
            ids+=("$id")
        fi
    done < <(state_list)

    # Two samples of every live container's CPU time, one shared sleep.
    declare -A u0=() u1=()
    local t0 t1
    t0="$(date +%s%N)"
    for id in "${live[@]}"; do u0[$id]="$(_cg_key "$(cg_path "$id")/cpu.stat" usage_usec)"; done
    (( ${#live[@]} )) && sleep 0.25
    t1="$(date +%s%N)"
    for id in "${live[@]}"; do u1[$id]="$(_cg_key "$(cg_path "$id")/cpu.stat" usage_usec)"; done

    local fmt='%-11s %-8s %-16s %-7s %-6s %-14s %-8s %-9s %s\n'
    # shellcheck disable=SC2059  # the format string is a variable on purpose
    printf "$fmt" "CONTAINER" "IMAGE" "STATUS" "PID" "CPU%" "MEM" "PIDS" "CREATED" "COMMAND"
    local s status pid cpu mem pids usage cmd
    for id in "${ids[@]}"; do
        s="$(jq -c . "$(state_file "$id")")"
        status="$(jq -r .status <<<"$s")"
        pid="$(jq -r '.pid // "-"' <<<"$s")"
        cmd="$(jq -r '.command | join(" ")' <<<"$s")"
        (( ${#cmd} > 30 )) && cmd="${cmd:0:27}..."
        cpu="-"; mem="-"; pids="-"
        if [[ -n "${u0[$id]+x}" ]]; then
            cpu="$(awk -v a="${u0[$id]}" -v b="${u1[$id]}" -v ns=$(( t1 - t0 )) \
                'BEGIN { printf "%.1f", (b - a) * 1000 / ns * 100 }')"
            usage="$(cg_usage "$id")"
            mem="$(human_size "$(jq -r .mem_current <<<"$usage")")"
            [[ "$(jq -r .mem_max <<<"$usage")" == null ]] \
                || mem+="/$(human_size "$(jq -r .mem_max <<<"$usage")")"
            pids="$(jq -r '"\(.pids_current)" + (if .pids_max then "/\(.pids_max)" else "" end)' <<<"$usage")"
        fi
        case "$status" in
            exited|stopped|oom_killed) status+="($(jq -r '.exit_code // "?"' <<<"$s"))" ;;
        esac
        # shellcheck disable=SC2059
        printf "$fmt" "$id" "$(jq -r .image <<<"$s")" "$status" "$pid" "$cpu" "$mem" "$pids" \
            "$(_lc_age "$(jq -r .created_at <<<"$s")")" "$cmd"
    done
}

# ---------------------------------------------------------------- exec ---------------------------

# minibox exec <id> <cmd...>
# Run a new process inside a running container:
#   1. join the container's cgroup first (so the new process is limited and counted like the rest),
#   2. nsenter: setns(2) into the container's PID, mount, UTS, IPC and network namespaces (found
#      through /proc/<pid>/ns/*), chroot into its root (--root) and cd to its cwd (--wd). Without
#      --net the container's network namespace is the host's, so entering it changes nothing.
#   3. setpriv (from the container's read-only /dev/.minibox): give up the same privileges as the
#      container's own processes did, otherwise exec would hand out full root.
# Entering a PID namespace only affects children, so nsenter forks once more; the command then
# gets a fresh PID inside the container (not 1).
lc_exec() {
    [[ $# -ge 2 ]] || die "usage: minibox exec <id> <cmd...>"
    require_root
    local id pid cg status
    id="$(_lc_target "$1")"
    shift
    status="$(state_get "$id" .status)"
    [[ "$status" == running ]] || die "container $id is $status (exec needs a running container)"
    pid="$(state_get "$id" .pid)"
    cg="$(cg_path "$id")"
    [[ -f "/proc/$pid/root$MB_TOOLS/setpriv" ]] \
        || die "container $id was started by an older minibox, restart it to use exec"
    local net=0 seccomp=0
    [[ "$(state_get "$id" '.net != null')" == false ]] || net=1
    [[ ! -f "/proc/$pid/root$MB_TOOLS/seccomp.bpf" ]] || seccomp=1
    harden_prefix "$net" "$seccomp"

    # exec: this shell has nothing left to do. If it stayed as the parent, it would print a
    # "Killed ..." job notice into the user's terminal when the container is killed.
    exec env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
        HOME=/root HOSTNAME="$id" TERM="${TERM:-xterm}" \
        sh -c 'echo $$ > "$1/cgroup.procs" && shift && exec "$@"' sh "$cg" \
        "$(command -v nsenter)" --target "$pid" --pid --mount --uts --ipc --net --root --wd -- \
        "${MB_HARDEN[@]}" "$@"
}

# ---------------------------------------------------------------- stop ---------------------------

# minibox stop [-t SECS] <id...>
# 1. SIGTERM to the container's PID 1 — a polite request; the program may clean up and exit.
#    Note: PID 1 of a namespace only receives signals it has installed a handler for (the kernel
#    protects "init"), so a plain `sh` or `sleep` as PID 1 ignores SIGTERM.
# 2. After SECS (default 10) still alive → SIGKILL everything via cgroup.kill. SIGKILL cannot be
#    caught or ignored, not even by a namespace's init when it comes from the parent namespace.
# When PID 1 dies the kernel kills every other process in its PID namespace.
lc_stop() {
    local timeout=10
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -t|--time) timeout="${2:-}"; shift 2 || die "-t needs a value" ;;
            -t*) timeout="${1#-t}"; shift ;;
            --time=*) timeout="${1#*=}"; shift ;;
            -*) die "unknown option '$1' (usage: minibox stop [-t SECS] <id...>)" ;;
            *) break ;;
        esac
    done
    [[ "$timeout" =~ ^[0-9]+$ ]] || die "invalid timeout '$timeout' (whole seconds)"
    [[ $# -ge 1 ]] || die "usage: minibox stop [-t SECS] <id...>"
    require_root
    local arg
    for arg in "$@"; do _lc_stop_one "$(_lc_target "$arg")" "$timeout"; done
}

_lc_stop_one() {
    local id="$1" timeout="$2" pid
    if ! _lc_is_live "$id"; then
        log_info "$id is not running ($(state_get "$id" .status))"
        return 0
    fi
    state_update "$id" '.stop_requested = true'
    pid="$(state_get "$id" .pid)"

    # A frozen process cannot run its SIGTERM handler — thaw first.
    if [[ "$(state_get "$id" .status)" == paused ]]; then
        cg_freeze "$id" 0
        state_update "$id" '.status = "running"'
    fi

    if (( timeout > 0 )); then
        kill -TERM "$pid" 2>/dev/null || true
    fi
    if ! _lc_wait_gone "$id" "$timeout"; then
        (( timeout == 0 )) || log_info "$id did not exit within ${timeout}s, sending SIGKILL"
        cg_kill "$id"
        kill -KILL "$pid" 2>/dev/null || true
        _lc_wait_gone "$id" 5 || die "$id: processes still alive after SIGKILL"
    fi

    # The foreground run / shim records the exit code; if it is gone, record it ourselves.
    _lc_wait_final "$id" 5 || _run_finalize "$id" ""
    printf '%s\n' "$id"
}

# ---------------------------------------------------------------- pause / resume -----------------

# Freezer: writing 1 to cgroup.freeze stops every task in the group (they stay in memory but are
# never scheduled — state "frozen", shown as D/S in ps). Unlike SIGSTOP the processes cannot see
# or handle it, and no SIGCHLD reaches their parent. Writing 0 lets them continue exactly where
# they were.
lc_pause() {
    [[ $# -eq 1 ]] || die "usage: minibox pause <id>"
    require_root
    local id status
    id="$(_lc_target "$1")"
    status="$(state_get "$id" .status)"
    [[ "$status" == running ]] || die "container $id is $status (only a running container can be paused)"
    cg_freeze "$id" 1
    state_update "$id" '.status = "paused"'
    event_append "$id" paused "cgroup.freeze=1"
    printf '%s\n' "$id"
}

lc_resume() {
    [[ $# -eq 1 ]] || die "usage: minibox resume <id>"
    require_root
    local id status
    id="$(_lc_target "$1")"
    status="$(state_get "$id" .status)"
    [[ "$status" == paused ]] || die "container $id is $status (only a paused container can be resumed)"
    cg_freeze "$id" 0
    state_update "$id" '.status = "running"'
    event_append "$id" resumed "cgroup.freeze=0"
    printf '%s\n' "$id"
}

# ---------------------------------------------------------------- logs ---------------------------

# minibox logs [-f] <id> — output of a detached container (the shim points the container's
# stdout/stderr at logs/<id>.log). -f follows until the container exits.
lc_logs() {
    local follow=0
    case "${1:-}" in -f|--follow) follow=1; shift ;; esac
    [[ $# -eq 1 ]] || die "usage: minibox logs [-f] <id>"
    local id log pid
    id="$(_lc_target "$1")"
    log="$(log_path "$id")"
    [[ -f "$log" ]] || die "no logs for $id (only detached containers, run -d, have logs)"
    pid="$(state_get "$id" .pid)"
    if (( follow )) && _lc_pid_alive "$pid"; then
        tail -n +1 -f --pid="$pid" "$log"
    else
        cat "$log"
    fi
}

# ---------------------------------------------------------------- rm -----------------------------

# minibox rm [-f] <id...> — delete everything the container owns: overlay (upper = its changes),
# cgroup directory, log file, state file.
lc_rm() {
    local force=0
    case "${1:-}" in -f|--force) force=1; shift ;; esac
    [[ $# -ge 1 ]] || die "usage: minibox rm [-f] <id...>"
    require_root
    local arg id
    for arg in "$@"; do
        id="$(_lc_target "$arg")"
        if _lc_is_live "$id"; then
            (( force )) || die "container $id is $(state_get "$id" .status) (stop it first, or use rm -f)"
            _lc_stop_one "$id" 0 >/dev/null
        fi
        overlay_umount "$id"
        [[ "$(state_get "$id" '.net != null')" == false ]] || net_teardown "$id"
        rm -rf "$(overlay_dir "$id")"
        cg_remove "$id"
        rm -f "$(log_path "$id")"
        state_lock
        state_delete "$id"
        state_unlock
        event_append "$id" removed ""
        printf '%s\n' "$id"
    done
}
