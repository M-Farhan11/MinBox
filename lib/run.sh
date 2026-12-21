#!/usr/bin/env bash
# run.sh — start a container.
#
# OS concepts: PROCESS CREATION (fork/exec), NAMESPACES (PID, mount, UTS, IPC, net), FILE SYSTEMS
# (overlayfs copy-on-write, chroot), RESOURCE LIMITS (cgroups v2), IPC (a FIFO to hold the
# container until its network is ready). Sequence: docs/DESIGN.md §5.
#
#   _run_prepare:  state "created" (+ IP if --net) → overlay_mount → cgroup + limits (→ bridge)
#   _run_launch:   unshare(+fork) → container-init.sh (join cgroup, hostname, /dev, [wait for
#                  network], pivot_root, drop privileges, exec) → record host PID, state "running" → [veth + IP] → wait
#   _run_finalize: state "exited" | "stopped" | "oom_killed" → overlay_umount, veth removed
#
# Foreground: minibox itself runs _run_launch and waits. Detached (-d): a "shim" process started
# with setsid runs _run_launch in its own session, so it outlives the terminal and is the one that
# waits for the container and records how it ended (the same role containerd-shim plays).

# ---------------------------------------------------------------- overlayfs ----------------------

# Paths for a container's overlay: upper (its private changes), work (overlayfs scratch), merged
# (the combined view that becomes the container's /).
overlay_dir() { printf '%s/%s\n' "$MB_OVERLAYS" "$1"; }

# Mount <image rootfs> (read-only lower) + <upper> (writable) at <merged>.
# Reads come from upper if the file exists there, otherwise from lower. The first write to a
# lower file copies it up into upper (copy-on-write); the image itself is never modified.
overlay_mount() {
    local id="$1" lower="$2" dir
    dir="$(overlay_dir "$id")"
    mkdir -p "$dir/upper" "$dir/work" "$dir/merged"
    mount -t overlay overlay \
        -o "lowerdir=$lower,upperdir=$dir/upper,workdir=$dir/work" \
        "$dir/merged"
}

overlay_umount() {
    local merged
    merged="$(overlay_dir "$1")/merged"
    mountpoint -q "$merged" || return 0
    umount "$merged" 2>/dev/null && return 0
    mountpoint -q "$merged" || return 0                  # someone else unmounted it meanwhile
    umount -l "$merged"                                  # lazy if something still holds it
}

# ---------------------------------------------------------------- helpers ------------------------

# With `unshare --fork`, unshare itself stays in the old PID namespace and its single child is
# PID 1 of the new one. Find that child's host PID by reading the kernel's children list.
_find_container_pid() {
    local parent="$1" child="" _
    for _ in $(seq 1 100); do      # up to ~2s
        child="$(cat "/proc/$parent/task/$parent/children" 2>/dev/null | awk '{print $1}')"
        [[ -n "$child" ]] && { printf '%s\n' "$child"; return 0; }
        kill -0 "$parent" 2>/dev/null || return 1
        sleep 0.02
    done
    return 1
}

# /proc/<pid>/root is the process's root directory (what pivot_root changed). Its path reads "/" from
# any namespace, so compare identities instead: device:inode equal to the overlay's merged dir
# means the switch has happened. Gives up when the process exits or after ~5 s.
_wait_in_rootfs() {
    local pid="$1" root="$2" want _
    want="$(stat -c %d:%i "$root")"
    for _ in $(seq 1 250); do
        [[ "$(stat -L -c %d:%i "/proc/$pid/root" 2>/dev/null)" == "$want" ]] && return 0
        kill -0 "$pid" 2>/dev/null || return 1
        sleep 0.02
    done
    return 1
}

log_path() { printf '%s/%s.log\n' "$MB_LOGS" "$1"; }

run_usage() {
    cat <<EOF
Usage: minibox run [options] <image> [cmd [args...]]

Run <cmd> (default: /bin/sh) as PID 1 of a new container built from <image>.

Options:
  -d, --detach        Run in the background and print the container ID
      --cpu N         CPU limit in cores, e.g. 0.5           (cgroup cpu.max)
      --cpu-weight N  Share of a busy CPU, 1-10000, default 100 (cgroup cpu.weight)
      --mem SIZE      Memory limit, e.g. 128M; OOM-kill above (cgroup memory.max)
      --pids N        Maximum number of processes            (cgroup pids.max)
      --net           Own network namespace: eth0 on bridge mb0 (10.88.0.0/16), NAT out
      --no-net        Empty network namespace: no network at all
  -v, --volume SRC:DST[:ro]
                      Show host file/directory SRC at DST inside (bind mount)
  -h, --help          Show this help

Demo workloads are mounted read-only at /demo inside every container.
EOF
}

# ---------------------------------------------------------------- run ----------------------------

run_container() {
    local detach=0 cpu="" weight="" mem="" pids="" net=0 isolated=0 binds="[]"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -d|--detach) detach=1; shift ;;
            --cpu)   cpu="${2:-}";  shift 2 || die "--cpu needs a value" ;;
            --cpu=*) cpu="${1#*=}"; shift ;;
            --cpu-weight)   weight="${2:-}"; shift 2 || die "--cpu-weight needs a value" ;;
            --cpu-weight=*) weight="${1#*=}"; shift ;;
            --mem)   mem="${2:-}";  shift 2 || die "--mem needs a value" ;;
            --mem=*) mem="${1#*=}"; shift ;;
            --pids)  pids="${2:-}"; shift 2 || die "--pids needs a value" ;;
            --pids=*) pids="${1#*=}"; shift ;;
            --net)   net=1; shift ;;
            --no-net) isolated=1; shift ;;
            -v|--volume) binds="$(run_add_bind "$binds" "${2:-}")" || exit 1; shift 2 ;;
            --volume=*)  binds="$(run_add_bind "$binds" "${1#*=}")" || exit 1; shift ;;
            -h|--help) run_usage; return 0 ;;
            --) shift; break ;;
            -*) die "unknown option '$1' (see: minibox run --help)" ;;
            *)  break ;;
        esac
    done

    [[ $# -ge 1 ]] || { run_usage >&2; die "image name required"; }
    local image="$1"
    shift
    local cmd=("$@")
    (( ${#cmd[@]} )) || cmd=(/bin/sh)

    cg_validate_limits "$cpu" "$mem" "$pids" "$weight"
    (( net == 0 || isolated == 0 )) || die "--net and --no-net exclude each other"
    (( net == 0 )) || net_require

    require_root
    require_cgroup_v2
    ensure_dirs
    local lower id
    lower="$(image_path "$image")"

    id="$(_run_prepare "$image" "$lower" "$detach" "$net" "$cpu" "$mem" "$pids" "$weight" \
        "$isolated" "$binds" "${cmd[@]}")"

    if (( detach )); then
        _run_detach "$id"
    else
        _run_launch "$id"
    fi
}

# run_add_bind <json array> <src:dst[:ro]> — validate a -v option, print the array with it added.
run_add_bind() {
    local list="$1" spec="$2" src dst mode="" rest
    IFS=: read -r src dst mode rest <<<"$spec"
    [[ -n "$src" && "$dst" == /* && -z "$rest" && "$spec" != *[$'\t\n']* ]] \
        || die "invalid volume '$spec' (use: -v /host/path:/container/path[:ro])"
    [[ -z "$mode" || "$mode" == ro || "$mode" == rw ]] || die "invalid volume mode '$mode' (ro or rw)"
    [[ -e "$src" ]] || die "volume source does not exist: $src"
    dst="$(realpath -ms "$dst")"
    case "$dst/" in
        /|//|/proc/*|/dev/*) die "cannot mount a volume at '$dst'" ;;
    esac
    jq -c --arg src "$(readlink -f "$src")" --arg dst "$dst" --arg mode "${mode:-rw}" \
        '. + [{src: $src, dst: $dst, mode: $mode}]' <<<"$list"
}

# Create state, overlay and cgroup for a new container; print its ID. Rolls back on failure.
_run_prepare() {
    local image="$1" lower="$2" detach="$3" net="$4" cpu="$5" mem="$6" pids="$7" weight="$8" isolated="$9" binds="${10}"
    shift 10
    local id dir

    # Reserve an ID and write the initial state under the lock, so two concurrent `run`s
    # can never pick the same ID.
    state_lock
    id="$(new_container_id)"
    dir="$(overlay_dir "$id")"
    jq -n --arg id "$id" --arg image "$image" --arg at "$(now_iso)" \
          --arg cg "$(cg_path "$id")" --arg rootfs "$dir/merged" \
          --argjson detached "$( (( detach )) && echo true || echo false )" \
          --arg cpu "$cpu" --arg mem "$mem" --arg pids "$pids" --arg weight "$weight" \
          --argjson isolated "$isolated" --argjson binds "$binds" \
          '{id: $id, image: $image, command: $ARGS.positional, status: "created",
            pid: null, created_at: $at, finished_at: null, exit_code: null,
            limits: {cpu: ($cpu | if . == "" then null else . end),
                     mem: ($mem | if . == "" then null else . end),
                     pids: ($pids | if . == "" then null else tonumber end),
                     cpu_weight: ($weight | if . == "" then null else tonumber end)},
            cgroup: $cg, rootfs: $rootfs, detached: $detached, net: null,
            isolated_net: ($isolated == 1), binds: $binds,
            stop_requested: false}' \
          --args -- "$@" | state_write "$id"   # "--": a "-c" in the command is not a jq option

    # If anything fails before the container is launched (a failing command, or a `die` — this
    # runs in a $(...) subshell, so die's exit fires EXIT), undo everything we set up.
    # shellcheck disable=SC2064  # expand $id now, on purpose
    trap "_run_rollback '$id'" ERR EXIT
    # Claim an IP in the same critical section that created the container: two concurrent
    # `run --net` can never get the same address.
    if (( net )); then net_alloc "$id"; fi
    state_unlock

    overlay_mount "$id" "$lower"
    cg_create "$id"
    cg_set_limits "$id" "$cpu" "$mem" "$pids" "$weight"
    if (( net )); then net_init_bridge; fi
    trap - ERR EXIT

    local ip=""
    if (( net )); then ip="$(state_get "$id" .net.ip)"; fi
    event_append "$id" created "image $image${cpu:+, cpu $cpu}${weight:+, cpu weight $weight}${mem:+, mem $mem}${pids:+, pids $pids}${ip:+, ip $ip}"
    printf '%s\n' "$id"
}

# Undo a partially prepared container (called from the ERR/EXIT trap).
_run_rollback() {
    local id="$1"
    trap - ERR EXIT
    log_warn "setup of $id failed, rolling back"
    overlay_umount "$id"
    rm -rf "$(overlay_dir "$id")"
    rmdir "$(cg_path "$id")" 2>/dev/null || true
    state_delete "$id"
    exit 1
}

# Detached: start the shim in a new session with output going to the log file, wait until the
# container is running, print its ID.
#   setsid -f  fork + setsid(): new session, no controlling terminal → no SIGHUP/SIGINT from ours.
#   3>&-       don't leak extra file descriptors (e.g. a test harness's pipe) to the shim.
_run_detach() {
    local id="$1" log status _
    log="$(log_path "$id")"
    : >"$log"
    setsid -f bash "$MB_HOME/bin/minibox" __shim "$id" </dev/null >>"$log" 2>&1 3>&-
    for _ in $(seq 1 100); do
        status="$(state_get "$id" .status)"
        [[ "$status" != created ]] && break
        sleep 0.05
    done
    [[ "$status" != created ]] || die "container $id did not start (see: minibox logs $id)"
    printf '%s\n' "$id"
}

# Hidden verb used by _run_detach: `minibox __shim <id>`.
run_shim() {
    require_root
    _run_launch "$1"
}

# Start the container's processes and wait for them to finish. Returns the container's exit code.
_run_launch() {
    local id="$1" merged cg ip cmd=() sync=""
    merged="$(state_get "$id" .rootfs)"
    cg="$(state_get "$id" .cgroup)"
    ip="$(state_get "$id" '.net.ip // empty')"
    mapfile -t cmd < <(state_get "$id" '.command[]')
    local ns=(--pid --fork --mount --uts --ipc)
    if [[ -n "$ip" ]]; then
        # --net: a new, empty network namespace. The veth can only be moved into it once it
        # exists (after unshare), but the user's command must not start before it has a network.
        # So container-init blocks reading this FIFO (named pipe) until we write "ok" into it.
        ns+=(--net)
        sync="$(overlay_dir "$id")/net.sync"
        rm -f "$sync"
        mkfifo -m 600 "$sync"
        net_resolv_conf >"$(overlay_dir "$id")/resolv.conf"
    elif [[ "$(state_get "$id" .isolated_net)" == true ]]; then
        # --no-net: a new network namespace that nobody plugs a cable into (only a "down" lo).
        ns+=(--net)
    fi
    local binds
    binds="$(state_get "$id" '.binds // [] | .[] | "\(.src)\t\(.dst)\t\(.mode)"')"
    # Remember who is waiting for this container: `ps` only repairs the status of a dead
    # container itself if this process is gone too.
    state_update "$id" '.monitor_pid = ($p | tonumber)' --arg p "$$"

    # unshare creates new namespaces and forks; the child (PID 1 inside) runs container-init.sh,
    # which joins the cgroup, sets the hostname, builds /dev, then switches root and execs the command.
    #   --pid --fork       new PID namespace; the forked child is PID 1 in it
    #   --mount            private mount table (mounts inside don't reach the host)
    #   --uts              own hostname
    #   --ipc              own System V IPC / POSIX message queues
    #   --mount-proc=DIR   mount a /proc that shows only this PID namespace's processes
    #   --net              (with --net only) own network stack: interfaces, routes, ports
    #   --kill-child       if unshare dies, the kernel SIGKILLs the container
    # It runs as a background job so we can learn its PID; `<&0` keeps the terminal as its stdin
    # (non-interactive bash would otherwise give background jobs /dev/null).
    MB_NET_SYNC="$sync" MB_BINDS="$binds" unshare "${ns[@]}" \
            --mount-proc="$merged/proc" --kill-child \
            bash "$MB_HOME/lib/container-init.sh" "$id" "$merged" "$cg" "${cmd[@]}" <&0 &
    local unshare_pid=$! cpid
    cpid="$(_find_container_pid "$unshare_pid")" || cpid=""
    [[ -z "$sync" ]] || _run_release_net "$id" "$cpid" "$sync"

    # "running" only once PID 1 is inside its root filesystem: until container-init has
    # switched root, an `exec` (or anything else that trusts the status) would land in the host's /.
    if [[ -n "$cpid" ]]; then
        _wait_in_rootfs "$cpid" "$merged" || true
        state_update "$id" '.status = "running" | .pid = ($p | tonumber)' --arg p "$cpid"
        event_append "$id" started "pid $cpid, cmd ${cmd[*]}"
    fi

    # Ctrl-C reaches the whole foreground process group, including us. Install a no-op handler
    # (not "ignore": ignored signals would be inherited by the container) and keep waiting —
    # the container decides what Ctrl-C means. If we are told to terminate, take it down.
    trap ':' INT
    trap 'kill -TERM "$unshare_pid" 2>/dev/null' TERM HUP

    local rc=0
    while :; do
        rc=0
        # 2>/dev/null: no "Killed ..." job notice from bash when the container dies by a signal.
        wait "$unshare_pid" 2>/dev/null || rc=$?
        kill -0 "$unshare_pid" 2>/dev/null || break   # really finished (not just interrupted)
    done
    trap - INT TERM HUP

    _run_finalize "$id" "$rc"
    return "$rc"
}

# --net: plug the container into the bridge, then tell container-init (blocked on the FIFO)
# whether to go on. Opening a FIFO for writing blocks until the reader has it open: `timeout`
# covers a container that died before getting there.
_run_release_net() {
    local id="$1" cpid="$2" sync="$3" verdict=fail
    if [[ -n "$cpid" ]] && net_setup "$id" "$cpid"; then
        verdict=ok
        event_append "$id" network "eth0 $(state_get "$id" .net.ip)/16 on $MB_BRIDGE"
    else
        log_warn "network setup for $id failed; the container will exit"
    fi
    timeout 10 bash -c 'echo "$1" >"$2"' _ "$verdict" "$sync" 2>/dev/null || true
}

# Release the container's mount and record how it ended. Safe to call more than once and from
# different processes (the shim, `stop`, `ps`): only the first call — under the lock — changes
# anything. <rc> may be "" when the exit code is unknown (the waiting process died).
#   oom_killed  memory.events oom_kill > 0  (the kernel's OOM killer fired in this cgroup)
#   stopped     `minibox stop` asked for it
#   exited      the command finished by itself
_run_finalize() {
    local id="$1" rc="${2:-}" status oom
    state_lock
    status="$(state_get "$id" .status 2>/dev/null)" || { state_unlock; return 0; }
    if [[ "$status" != created && "$status" != running && "$status" != paused ]]; then
        state_unlock
        return 0
    fi
    # Unmount before the status changes: whoever sees the final status (e.g. `rm`) may rely on
    # the overlay being released.
    overlay_umount "$id"
    [[ "$(state_get "$id" '.net != null')" == false ]] || net_teardown "$id"
    oom="$(cg_oom_count "$id")"
    state_update "$id" \
        '.status = (if ($oom | tonumber) > 0 then "oom_killed"
                    elif .stop_requested then "stopped" else "exited" end)
         | .pid = null | .finished_at = $at
         | .exit_code = (if $rc == "" then null else ($rc | tonumber) end)' \
        --arg rc "$rc" --arg oom "$oom" --arg at "$(now_iso)"
    status="$(state_get "$id" .status)"
    state_unlock

    if [[ "$status" == oom_killed ]]; then
        event_append "$id" oom_kill             "memory.max $(state_get "$id" '.limits.mem // "?"') reached, exit code ${rc:-unknown}"
    else
        event_append "$id" "$status" "exit code ${rc:-unknown}"
    fi
}
