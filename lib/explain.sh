#!/usr/bin/env bash
# explain.sh — `minibox explain <id>`: say in plain English what a container is.
#
# Every statement is read from the kernel at that moment and printed with the file it came from,
# so each line can be checked by hand with `cat` or `readlink`. Nothing here changes anything.
#
#   what it can SEE       namespaces    /proc/<pid>/ns/*
#   what it can USE       cgroup v2     /sys/fs/cgroup/minibox/<id>/*
#   which FILES it has    overlayfs     image (read-only) + upper (its changes)
#   what it may ASK FOR   capabilities, no_new_privs, seccomp     /proc/<pid>/status

_ex_title() { printf '\n%s\n' "$1"; }
_ex_line()  { printf '  %-10s %s\n' "$1" "$2"; }
_ex_proof() { printf '  %-10s   proof: %s\n' "" "$1"; }

# minibox explain <id>
ct_explain() {
    [[ $# -eq 1 ]] || die "usage: minibox explain <id>"
    require_root
    local id status pid cg cmd image
    id="$(_lc_target "$1")"
    status="$(state_get "$id" .status)"
    pid="$(state_get "$id" .pid)"
    image="$(state_get "$id" .image)"
    cmd="$(state_get "$id" '.command | join(" ")')"
    cg="$(cg_path "$id")"

    printf 'Container %s: "%s" from image "%s", %s\n' "$id" "$cmd" "$image" "$status"
    if _lc_is_live "$id"; then
        echo "It is not a virtual machine. It is host process $pid, running on this same kernel, with"
        echo "a restricted view (1), a limited budget (2), its own files (3) and few privileges (4)."
        _ex_namespaces "$id" "$pid"
    else
        _ex_ended "$id" "$status"
    fi
    [[ ! -d "$cg" ]] || _ex_cgroup "$cg"
    _ex_files "$id" "$image"
    if _lc_is_live "$id"; then _ex_privileges "$pid"; fi
}

_ex_ended() {
    local id="$1" code
    code="$(state_get "$id" '.exit_code // "unknown"')"
    case "$2" in
        oom_killed) echo "It has ended: it needed more memory than its limit, so the kernel's OOM killer ended it." ;;
        stopped)    echo "It has ended: 'minibox stop' asked it to (exit code $code)." ;;
        *)          echo "It has ended: the command finished by itself (exit code $code)." ;;
    esac
    echo "No process is left; what remains is its cgroup counters (2) and its files (3)."
}

_ex_namespaces() {
    local id="$1" pid="$2" ns mine host text
    _ex_title "1. What it can SEE (namespaces)"
    for ns in pid uts mnt ipc net; do
        mine="$(readlink "/proc/$pid/ns/$ns")"
        host="$(readlink "/proc/self/ns/$ns")"
        if [[ "$mine" == "$host" ]]; then
            _ex_line "$ns" "SHARED with the host$([[ $ns != net ]] || echo ": it uses the host's network (use --net or --no-net)")"
        else
            case "$ns" in
                pid) text="it believes it is PID $(awk '$1 == "NSpid:" { print $NF }' "/proc/$pid/status"); the host knows it as PID $pid" ;;
                uts) text="its own hostname: $(nsenter --target "$pid" --uts cat /proc/sys/kernel/hostname) (host: $(cat /proc/sys/kernel/hostname))" ;;
                mnt) text="its own mount table: $(wc -l <"/proc/$pid/mountinfo") mounts, without the host's file system" ;;
                ipc) text="its own shared memory and message queues" ;;
                net) if [[ "$(state_get "$id" '.net != null')" == true ]]; then
                         text="its own network card, IP address $(state_get "$id" .net.ip)"
                     else
                         text="an empty network: it cannot reach anything"
                     fi ;;
            esac
            _ex_line "$ns" "$text"
        fi
        _ex_proof "readlink /proc/$pid/ns/$ns = $mine, host $host"
    done
}

_ex_cgroup() {
    local cg="$1" u cur max
    _ex_title "2. What it can USE (cgroup limits, enforced by the kernel)"

    read -r cur max <"$cg/cpu.max"
    if [[ "$cur" == max ]]; then
        _ex_line cpu "no cap"
    else
        _ex_line cpu "at most $(awk -v q="$cur" -v p="$max" 'BEGIN { printf "%g", q / p }') CPU cores; paused by the scheduler $(_cg_key "$cg/cpu.stat" nr_throttled) times for passing it"
    fi
    _ex_line "" "share when CPUs are busy: weight $(cat "$cg/cpu.weight") (default 100); used so far: $(_cg_key "$cg/cpu.stat" usage_usec | awk '{ printf "%.2f", $1 / 1000000 }') s"
    _ex_proof "$cg/cpu.max, cpu.weight, cpu.stat"

    cur="$(human_size "$(cat "$cg/memory.current")")"
    max="$(cat "$cg/memory.max")"
    if [[ "$max" == max ]]; then
        _ex_line memory "no limit, using $cur"
    else
        _ex_line memory "at most $(human_size "$max"), using $cur; processes ended by the OOM killer: $(_cg_key "$cg/memory.events" oom_kill)"
    fi
    _ex_proof "$cg/memory.max, memory.current, memory.events"

    u="$(cat "$cg/pids.current")"
    max="$(cat "$cg/pids.max")"
    if [[ "$max" == max ]]; then
        _ex_line processes "no limit, has $u"
    else
        _ex_line processes "at most $max, has $u; fork() was refused $(_cg_key "$cg/pids.events" max) times"
    fi
    _ex_proof "$cg/pids.max, pids.current, pids.events"
}

_ex_files() {
    local id="$1" image="$2" upper n
    upper="$(overlay_dir "$id")/upper"
    n="$(ct_diff "$id" | wc -l)"
    _ex_title "3. Which FILES it has (overlayfs, copy-on-write)"
    _ex_line base "image \"$image\", read-only, shared by every container made from it"
    _ex_line changes "$n files added, changed or deleted (list them: minibox diff $id)"
    _ex_proof "$upper"
}

_ex_privileges() {
    local pid="$1" caps n=0 bit total
    caps="$(awk '$1 == "CapBnd:" { print $2 }' "/proc/$pid/status")"
    total=$(( $(cat /proc/sys/kernel/cap_last_cap) + 1 ))
    for (( bit = 0; bit < total; bit++ )); do n=$(( n + (0x$caps >> bit & 1) )); done
    _ex_title "4. What it may ASK the kernel to do (protection)"
    _ex_line root "its root user has $n of root's $total privileges (capabilities)"
    if [[ "$(awk '$1 == "NoNewPrivs:" { print $2 }' "/proc/$pid/status")" == 1 ]]; then
        _ex_line "" "and no program it runs can gain more (no_new_privs)"
    fi
    if [[ "$(awk '$1 == "Seccomp:" { print $2 }' "/proc/$pid/status")" == 2 ]]; then
        _ex_line syscalls "filtered: ${#MB_DENY_SYSCALLS[@]} administrative system calls (mount, reboot, ...) fail"
    else
        _ex_line syscalls "NOT filtered (seccomp needs x86_64 and util-linux 2.41 or newer)"
    fi
    _ex_proof "grep -E 'CapBnd|NoNewPrivs|Seccomp' /proc/$pid/status"
}
