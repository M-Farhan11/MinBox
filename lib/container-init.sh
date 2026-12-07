#!/usr/bin/env bash
# container-init.sh — runs INSIDE the container's new namespaces, just before chroot.
#
# Started by run.sh as:  unshare --pid --fork --mount --uts --ipc --mount-proc=<root>/proc \
#                            bash container-init.sh <id> <root> <cgroup dir> <cmd...>
#
# At this point this process is already PID 1 of a new PID namespace, in its own mount, UTS and
# IPC namespaces, and a fresh /proc is mounted at <root>/proc. We still see the HOST filesystem
# (chroot has not happened yet), which lets us use host tools to finish the setup:
#
#   0. cgroup    → move ourselves into the container's cgroup BEFORE running any user code, so
#                  every process the container ever creates inherits it (fork copies cgroup
#                  membership) and cannot escape the limits.
#   1. hostname  → changes only the container's UTS namespace, not the host's name.
#   2. /dev      → a minimal private /dev (tmpfs + a few safe device nodes). Done in our private
#                  mount namespace, so none of these mounts are visible on the host and they all
#                  disappear automatically when the container's last process exits.
#   3. chroot    → change the root directory to the overlay; then exec the user's command, which
#                  replaces this script and keeps PID 1.
set -Eeuo pipefail

id="$1"
root="$2"
cgroup="$3"
shift 3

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

# 3. Filesystem: switch root and exec the command with a clean environment.
#    exec keeps the PID (still 1); env -i drops the host's environment variables.
chroot_bin="$(command -v chroot)"
exec env -i \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    HOME=/root HOSTNAME="$id" TERM="${TERM:-xterm}" \
    "$chroot_bin" "$root" "$@"
