#!/usr/bin/env bash
# cgroup.sh — per-container cgroup v2: limits, usage, freeze, kill.
#
# OS concepts: RESOURCE MANAGEMENT. A cgroup (control group) is a directory in the cgroup2 file
# system (/sys/fs/cgroup). Every process belongs to exactly one cgroup, and children inherit their
# parent's cgroup on fork(). Controllers attached to the cgroup enforce limits on the whole group:
#
#   cpu     cpu.max = "<quota> <period>" — CFS bandwidth control: the group may run for <quota> µs
#           of CPU time per <period> µs, summed over all CPUs; then it is throttled (not
#           scheduled) until the next period.                                    → CPU SCHEDULING
#           cpu.weight = 1..10000 (default 100) — a proportional share, not a cap: when several
#           groups want the same CPU, each gets weight / (sum of weights). An idle CPU is never
#           withheld, so a low weight costs nothing while nobody else is running.
#   memory  memory.max — hard limit on RAM (anon + page cache). When reclaim cannot get the group
#           below it, the kernel's OOM killer kills a process in the group.     → MEMORY MGMT
#   pids    pids.max — fork()/clone() fail with EAGAIN once the group has this many tasks.
#           Stops fork bombs from taking down the host.                         → PROTECTION
#   (core)  cgroup.freeze — stop every task in the group (pause/resume); cgroup.kill — SIGKILL
#           every task in the group in one write (kernel ≥ 5.14).
#
# Layout: /sys/fs/cgroup/minibox/<id>. Limits can only be set on a child cgroup if the parent
# lists the controller in cgroup.subtree_control — that is what cg_init does.

MB_CG_CONTROLLERS=(cpu memory pids)
MB_CPU_PERIOD=100000   # µs (100 ms): the CFS bandwidth period, the kernel's default

cg_path() { printf '%s/%s\n' "$MB_CGROUP_ROOT" "$1"; }

# Enable cpu/memory/pids for minibox/ and for every container cgroup below it.
# "No internal processes" rule: a non-root cgroup that delegates controllers to children must not
# contain processes itself — minibox/ never does; only minibox/<id> holds processes.
cg_init() {
    require_cgroup_v2
    local c available
    available="$(cat "$MB_CGROUP_FS/cgroup.controllers")"
    for c in "${MB_CG_CONTROLLERS[@]}"; do
        [[ " $available " == *" $c "* ]] || die "cgroup controller '$c' is not available on this kernel"
    done
    mkdir -p "$MB_CGROUP_ROOT"
    for c in "${MB_CG_CONTROLLERS[@]}"; do
        _cg_enable "$MB_CGROUP_FS" "$c"
        _cg_enable "$MB_CGROUP_ROOT" "$c"
    done
}

# Add "+<controller>" to <dir>/cgroup.subtree_control unless it is already enabled.
_cg_enable() {
    local dir="$1" c="$2"
    grep -qw "$c" "$dir/cgroup.subtree_control" && return 0
    echo "+$c" >"$dir/cgroup.subtree_control" \
        || die "could not enable the $c controller in $dir"
}

cg_create() {
    cg_init
    mkdir "$(cg_path "$1")"
}

# Validate limit strings before anything is created. Prints nothing; dies on bad input.
cg_validate_limits() {
    local cpu="$1" mem="$2" pids="$3" weight="${4:-}"
    if [[ -n "$cpu" ]]; then
        if [[ ! "$cpu" =~ ^[0-9]+(\.[0-9]+)?$ ]] \
           || ! awk -v c="$cpu" 'BEGIN { exit !(c >= 0.01) }'; then
            die "invalid --cpu '$cpu' (number of CPUs, at least 0.01, e.g. 0.5 or 2)"
        fi
    fi
    [[ -z "$mem" ]] || parse_size "$mem" >/dev/null
    if [[ -n "$pids" ]]; then
        if [[ ! "$pids" =~ ^[0-9]+$ ]] || (( pids < 1 )); then
            die "invalid --pids '$pids' (positive integer)"
        fi
    fi
    if [[ -n "$weight" ]]; then
        if [[ ! "$weight" =~ ^[1-9][0-9]{0,4}$ ]] || (( weight > 10000 )); then
            die "invalid --cpu-weight '$weight' (integer from 1 to 10000, default 100)"
        fi
    fi
}

# cg_set_limits <id> <cpu> <mem> <pids> [weight] — any of them may be empty ("no limit").
cg_set_limits() {
    local dir cpu="$2" mem="$3" pids="$4" weight="${5:-}" quota
    dir="$(cg_path "$1")"
    if [[ -n "$cpu" ]]; then
        # 0.5 CPUs → 50000 µs of CPU time every 100000 µs.
        quota="$(awk -v c="$cpu" -v p="$MB_CPU_PERIOD" 'BEGIN { printf "%d", c * p }')"
        echo "$quota $MB_CPU_PERIOD" >"$dir/cpu.max"
    fi
    if [[ -n "$mem" ]]; then
        parse_size "$mem" >"$dir/memory.max"
        # Without this the kernel would push the excess into swap instead of OOM-killing.
        [[ ! -f "$dir/memory.swap.max" ]] || echo 0 >"$dir/memory.swap.max"
    fi
    [[ -z "$pids" ]] || echo "$pids" >"$dir/pids.max"
    [[ -z "$weight" ]] || echo "$weight" >"$dir/cpu.weight"
    # On OOM, kill the whole container rather than one process in it: a container is one unit,
    # and a half-killed container (e.g. a dead worker under a live shell) is worse than a dead one.
    [[ ! -f "$dir/memory.oom.group" ]] || echo 1 >"$dir/memory.oom.group"
}

# Move a process into the cgroup. Writing "0" means "the writing process itself" — used by
# container-init.sh, whose PID would otherwise have to be translated between PID namespaces.
cg_add_pid() { echo "$2" >"$(cg_path "$1")/cgroup.procs"; }

# Read "<key> <value>" from a flat-keyed cgroup file (cpu.stat, memory.events, cgroup.events).
_cg_key() { awk -v k="$2" '$1 == k { print $2; found = 1 } END { if (!found) print 0 }' "$1" 2>/dev/null || echo 0; }

# Current usage as one JSON object (used by ps; the dashboard reads the same files itself).
# "max" in a limit file means unlimited → null.
cg_usage() {
    local dir
    dir="$(cg_path "$1")"
    [[ -d "$dir" ]] || { echo null; return 0; }
    jq -n \
        --argjson cpu_usec       "$(_cg_key "$dir/cpu.stat" usage_usec)" \
        --argjson nr_throttled   "$(_cg_key "$dir/cpu.stat" nr_throttled)" \
        --argjson throttled_usec "$(_cg_key "$dir/cpu.stat" throttled_usec)" \
        --arg     cpu_max        "$(cat "$dir/cpu.max" 2>/dev/null)" \
        --argjson mem_current    "$(cat "$dir/memory.current" 2>/dev/null || echo 0)" \
        --arg     mem_max        "$(cat "$dir/memory.max" 2>/dev/null)" \
        --argjson oom_kill       "$(_cg_key "$dir/memory.events" oom_kill)" \
        --argjson pids_current   "$(cat "$dir/pids.current" 2>/dev/null || echo 0)" \
        --arg     pids_max       "$(cat "$dir/pids.max" 2>/dev/null)" \
        --argjson pids_rejected  "$(_cg_key "$dir/pids.events" max)" \
        --argjson frozen         "$(_cg_key "$dir/cgroup.events" frozen)" \
        'def lim: if . == "max" or . == "" then null else tonumber end;
         {cpu_usec: $cpu_usec, nr_throttled: $nr_throttled, throttled_usec: $throttled_usec,
          cpu_quota: ($cpu_max | split(" ") | .[0] | lim),
          mem_current: $mem_current, mem_max: ($mem_max | lim), oom_kill: $oom_kill,
          pids_current: $pids_current, pids_max: ($pids_max | lim), pids_rejected: $pids_rejected,
          frozen: ($frozen == 1)}'
}

cg_oom_count() { _cg_key "$(cg_path "$1")/memory.events" oom_kill; }

# PIDs (host view) of every process in the container.
cg_procs() { cat "$(cg_path "$1")/cgroup.procs" 2>/dev/null; }

cg_is_empty() { [[ -z "$(cg_procs "$1")" ]]; }

# Freeze (1) or thaw (0) every task in the group, then wait until the kernel reports the new
# state in cgroup.events ("frozen 1"/"frozen 0"). Frozen tasks are not scheduled at all, unlike
# SIGSTOP they cannot notice or block it, and their parent is not notified.
cg_freeze() {
    local dir state="$2" _
    dir="$(cg_path "$1")"
    echo "$state" >"$dir/cgroup.freeze"
    for _ in $(seq 1 100); do
        [[ "$(_cg_key "$dir/cgroup.events" frozen)" == "$state" ]] && return 0
        sleep 0.05
    done
    die "timed out waiting for cgroup.freeze=$state on $1"
}

# SIGKILL every process in the container. cgroup.kill does it atomically in the kernel (no race
# with processes that fork while we are killing); older kernels: signal each PID ourselves.
cg_kill() {
    local dir pid
    dir="$(cg_path "$1")"
    [[ -d "$dir" ]] || return 0
    if [[ -f "$dir/cgroup.kill" ]]; then
        echo 1 >"$dir/cgroup.kill"
    else
        while read -r pid; do kill -KILL "$pid" 2>/dev/null || true; done <"$dir/cgroup.procs"
    fi
}

# Wait (up to <secs>) until no process is left in the cgroup.
cg_wait_empty() {
    local id="$1" secs="${2:-5}" i
    for (( i = 0; i < secs * 20; i++ )); do
        cg_is_empty "$id" && return 0
        sleep 0.05
    done
    cg_is_empty "$id"
}

# Delete the cgroup. rmdir only succeeds on an empty cgroup; the kernel frees it then.
cg_remove() {
    local dir
    dir="$(cg_path "$1")"
    [[ -d "$dir" ]] || return 0
    cg_is_empty "$1" || { cg_kill "$1"; cg_wait_empty "$1" 5 || true; }
    rmdir "$dir" 2>/dev/null || { sleep 0.2; rmdir "$dir"; }
}
