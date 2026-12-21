#!/usr/bin/env bash
# container-init.sh — runs INSIDE the container's new namespaces, before the user's command.
#
# Started by run.sh as:  unshare --pid --fork --mount --uts --ipc --mount-proc=<root>/proc \
#                            bash container-init.sh <id> <root> <cgroup dir> <cmd...>
#
# At this point this process is already PID 1 of a new PID namespace, in its own mount, UTS and
# IPC namespaces, and a fresh /proc is mounted at <root>/proc. We still see the HOST filesystem
# (the root has not been switched yet), which lets us use host tools to finish the setup:
#
#   0. cgroup    → move ourselves into the container's cgroup BEFORE running any user code, so
#                  every process the container ever creates inherits it (fork copies cgroup
#                  membership) and cannot escape the limits.
#   1. hostname  → changes only the container's UTS namespace, not the host's name.
#   2. /dev      → a minimal private /dev (tmpfs + a few safe device nodes). Done in our private
#                  mount namespace, so none of these mounts are visible on the host and they all
#                  disappear automatically when the container's last process exits.
#   3. network   → (run --net only) wait until the host has plugged a veth into our network
#                  namespace: block on a FIFO (named pipe) until the host writes "ok" into it.
#   4. harden    → pivot_root into the overlay and detach the host's file system; drop
#                  capabilities and install the seccomp filter; then exec the user's command,
#                  which replaces this script and keeps PID 1.
set -Eeuo pipefail

# shellcheck source=lib/harden.sh
source "$(dirname "$0")/harden.sh"

id="$1"
root="$2"
cgroup="$3"
shift 3

# The image may have been made by `commit`, so its content is not trusted: refuse to mount on or
# create a path that a symlink in the image would redirect to somewhere on the host.
require_inside() {
    [[ "$(realpath -m "$root$1")" == "$(realpath "$root")$1" ]] \
        || { echo "minibox: image has a symlink at $1, refusing to use it" >&2; exit 1; }
}
require_inside /dev
require_inside /demo
require_inside /etc/resolv.conf

# 0. cgroup: "0" = the writing process itself (our host PID differs from our PID 1 here).
echo 0 >"$cgroup/cgroup.procs"

# 1. UTS namespace: our own hostname. /proc/sys/kernel/hostname is per-UTS-namespace, so this
#    write (the sethostname syscall underneath) changes only the container's name. We write it
#    directly because the `hostname` tool rejects '_' in names like mb_3f9a1c; the kernel doesn't.
printf '%s' "$id" >/proc/sys/kernel/hostname

# 2. Mount namespace: build a private /dev inside the container root.
mount -t tmpfs -o mode=755,nosuid,size=64k tmpfs "$root/dev"
for dev in null zero full random urandom tty; do
    touch "$root/dev/$dev"
    mount --bind "/dev/$dev" "$root/dev/$dev"     # bind the host's device node, not the whole /dev
done
mkdir -p "$root/dev/pts" "$root/dev/shm"
# A new devpts instance: the container gets its own pseudo-terminal numbering.
mount -t devpts -o newinstance,ptmxmode=0666,mode=620 devpts "$root/dev/pts"
ln -s pts/ptmx "$root/dev/ptmx"
mount -t tmpfs -o mode=1777,nosuid,nodev tmpfs "$root/dev/shm"
ln -s /proc/self/fd   "$root/dev/fd"
ln -s /proc/self/fd/0 "$root/dev/stdin"
ln -s /proc/self/fd/1 "$root/dev/stdout"
ln -s /proc/self/fd/2 "$root/dev/stderr"

# Demo workloads (cpu_hog.sh, mem_hog.sh, fork_bomb.sh) appear read-only at /demo. A bind mount
# in our private mount namespace: the host's mount table does not change.
demo="$(cd "$(dirname "$0")/../scripts/demo" 2>/dev/null && pwd)" || demo=""
if [[ -n "$demo" ]]; then
    mkdir -p "$root/demo"
    mount --bind -o ro "$demo" "$root/demo"
fi

# Volumes (run -v): one "source<TAB>target<TAB>mode" per line. A bind mount shows an existing host
# file or directory at a second place; nosuid/nodev: no setuid programs or devices through it.
while IFS=$'\t' read -r src dst mode; do
    [[ -n "$src" ]] || continue
    require_inside "$dst"
    if [[ -d "$src" ]]; then
        mkdir -p "$root$dst"
    else
        mkdir -p "$(dirname "$root$dst")"
        touch "$root$dst"
    fi
    mount --bind "$src" "$root$dst"
    mount -o "remount,bind,nosuid,nodev,$mode" "$root$dst"
done <<<"${MB_BINDS:-}"

# 3. Network (run --net): synchronise with the host. Opening the FIFO read-write never blocks
#    (we are a reader and a writer), so the host's open-for-write succeeds at once; `read` then
#    blocks until the host's verdict arrives — no busy waiting, and a timeout if it never does.
if [[ -n "${MB_NET_SYNC:-}" ]]; then
    exec {sync_fd}<>"$MB_NET_SYNC"
    verdict=""
    read -r -t 30 -u "$sync_fd" verdict || true
    exec {sync_fd}<&-
    [[ "$verdict" == ok ]] || { echo "minibox: network setup failed" >&2; exit 1; }
    # DNS: our own resolv.conf, bind-mounted in our private mount namespace (the image and the
    # host are untouched). Written by run.sh next to the FIFO.
    resolv="$(dirname "$MB_NET_SYNC")/resolv.conf"
    if [[ -f "$resolv" && -d "$root/etc" ]]; then
        touch "$root/etc/resolv.conf"
        mount --bind -o ro "$resolv" "$root/etc/resolv.conf"
    fi
fi

# 4. Protection: read-only kernel settings, then swap the root file system and exec the command
#    with a clean environment and without the privileges it does not need (lib/harden.sh).
#    exec keeps the PID (still 1).
harden_proc "$root"
harden_install_tools "$root"
seccomp=0
[[ ! -f "$root$MB_TOOLS/seccomp.bpf" ]] || seccomp=1
harden_prefix "$([[ -n "${MB_NET_SYNC:-}" ]] && echo 1 || echo 0)" "$seccomp"

# CPU time this setup has cost so far. It is charged to the container's cgroup, but `judge` must
# not count it against the program's time limit.
awk '$1 == "usage_usec" { print $2 }' "$cgroup/cpu.stat" >"$(dirname "$root")/setup_usec"

term="${TERM:-xterm}"
harden_pivot_root "$root"
for var in $(compgen -e); do unset "$var"; done
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export HOME=/root HOSTNAME="$id" TERM="$term"
exec "${MB_HARDEN[@]}" "$@"
