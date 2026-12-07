#!/usr/bin/env bash
# run.sh — start a container.
#
# OS concepts: PROCESS CREATION (fork/exec), NAMESPACES (PID, mount, UTS, IPC), FILE SYSTEMS
# (overlayfs copy-on-write, chroot). Exact sequence: docs/DESIGN.md §5.
#
#   overlay_mount → state "created" → unshare(+fork) → container-init.sh → chroot → exec cmd
#                 → record host PID, state "running" → wait → state "exited" → overlay_umount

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
    if mountpoint -q "$merged"; then
        umount "$merged" 2>/dev/null || umount -l "$merged"   # lazy if something still holds it
    fi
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

run_usage() {
    cat <<EOF
Usage: minibox run [options] <image> [cmd [args...]]

Run <cmd> (default: /bin/sh) as PID 1 of a new container built from <image>.

Options:
  -d, --detach        Run in the background and print the container ID   (Phase 4)
      --cpu N         CPU limit in cores, e.g. 0.5                       (Phase 3)
      --mem SIZE      Memory limit, e.g. 128M                            (Phase 3)
      --pids N        Maximum number of processes                        (Phase 3)
      --net           Give the container its own network                 (Phase 7)
  -h, --help          Show this help
EOF
}

# ---------------------------------------------------------------- run ----------------------------

run_container() {
    local detach=0 cpu="" mem="" pids="" net=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -d|--detach) detach=1; shift ;;
            --cpu)   cpu="${2:-}";  shift 2 || die "--cpu needs a value" ;;
            --cpu=*) cpu="${1#*=}"; shift ;;
            --mem)   mem="${2:-}";  shift 2 || die "--mem needs a value" ;;
            --mem=*) mem="${1#*=}"; shift ;;
            --pids)  pids="${2:-}"; shift 2 || die "--pids needs a value" ;;
            --pids=*) pids="${1#*=}"; shift ;;
            --net)   net=1; shift ;;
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

    # Features that belong to later phases — fail clearly rather than silently ignore them.
    (( detach == 0 )) || not_implemented "run --detach" "Phase 4"
    [[ -z "$cpu$mem$pids" ]] || not_implemented "resource limits (--cpu/--mem/--pids)" "Phase 3"
    (( net == 0 )) || not_implemented "run --net" "Phase 7"

    require_root
    ensure_dirs
    local lower
    lower="$(image_path "$image")"

    # Reserve an ID and write the initial state under the lock, so two concurrent `run`s
    # can never pick the same ID.
    local id dir merged
    state_lock
    id="$(new_container_id)"
    dir="$(overlay_dir "$id")"
    merged="$dir/merged"
    jq -n --arg id "$id" --arg image "$image" --arg at "$(now_iso)" \
          --arg cg "$MB_CGROUP_ROOT/$id" --arg rootfs "$merged" \
          --argjson detached false \
          '{id: $id, image: $image, command: $ARGS.positional, status: "created",
            pid: null, created_at: $at, finished_at: null, exit_code: null,
            limits: {cpu: null, mem: null, pids: null},
            cgroup: $cg, rootfs: $rootfs, detached: $detached, net: null}' \
          --args "${cmd[@]}" | state_write "$id"
    state_unlock

    # If anything fails before the container is running, undo everything we set up.
    # shellcheck disable=SC2064  # expand $id now, on purpose
    trap "_run_rollback '$id'" ERR

    overlay_mount "$id" "$lower"
    event_append "$id" created "image $image"

    # ---- Launch. ----
    # unshare creates new namespaces and forks; the child (PID 1 inside) runs container-init.sh,
    # which sets the hostname, builds /dev, then chroots and execs the command.
    #   --pid --fork       new PID namespace; the forked child is PID 1 in it
    #   --mount            private mount table (mounts inside don't reach the host)
    #   --uts              own hostname
    #   --ipc              own System V IPC / POSIX message queues
    #   --mount-proc=DIR   mount a /proc that shows only this PID namespace's processes
    #   --kill-child       if unshare dies, the kernel SIGKILLs the container
    # It runs as a background job so we can learn its PID; `<&0` keeps the terminal as its stdin
    # (non-interactive bash would otherwise give background jobs /dev/null).
    unshare --pid --fork --mount --uts --ipc \
            --mount-proc="$merged/proc" --kill-child \
            bash "$MB_HOME/lib/container-init.sh" "$id" "$merged" "${cmd[@]}" <&0 &
    local unshare_pid=$! cpid
    cpid="$(_find_container_pid "$unshare_pid")" || cpid=""

    trap - ERR
    if [[ -n "$cpid" ]]; then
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
        wait "$unshare_pid" || rc=$?
        kill -0 "$unshare_pid" 2>/dev/null || break   # really finished (not just interrupted)
    done
    trap - INT TERM HUP

    # ---- Container exited. ----
    state_update "$id" \
        '.status = "exited" | .pid = null | .exit_code = ($rc | tonumber) | .finished_at = $at' \
        --arg rc "$rc" --arg at "$(now_iso)"
    event_append "$id" exited "exit code $rc"
    overlay_umount "$id"
    return "$rc"
}

# Undo a partially started container (called from the ERR trap).
_run_rollback() {
    local id="$1"
    trap - ERR
    log_warn "setup of $id failed, rolling back"
    overlay_umount "$id"
    rm -rf "$(overlay_dir "$id")"
    state_delete "$id"
}
