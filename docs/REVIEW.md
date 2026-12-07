# MiniBox — Viva & Review Guide

How every part of MiniBox works, why it was built that way, where it is in the code, how to
demonstrate it, and the questions an examiner is likely to ask.

> **Status markers:** 📘 concept explained (not built yet) · 🛠️ built — code pointers filled in.
> Each section is upgraded from 📘 to 🛠️ as the feature is implemented (see `PHASES.md`).

---

## 0. The 60-second pitch

MiniBox is a container engine written in Bash. A container is **not** a virtual machine — it is an
ordinary Linux process that the kernel has been told to (1) show a restricted view of the system
(**namespaces**), (2) limit in resources (**cgroups v2**), and (3) give a private root directory
(**overlayfs + chroot**). MiniBox issues those kernel requests directly with `unshare`, `mount`,
`chroot` and writes to `/sys/fs/cgroup`. The Python dashboard reads `/proc` and `/sys/fs/cgroup`
every second to show the kernel enforcing those rules live.

**Container vs VM:** a VM runs its own kernel on virtual hardware; containers share the host
kernel. Hence containers start in milliseconds and use MBs, but can only run Linux binaries for
the same kernel.

---

## A. Images 🛠️

**What:** an image is just an extracted root filesystem (Alpine minirootfs, ~3 MB compressed,
~8 MB extracted) in `/var/lib/minibox/images/<name>/rootfs`. Containers never write to it.

**How:** `minibox image import alpine <tarball>` extracts into a temp dir (`mktemp -d`), checks
for `/bin/sh`, writes `meta.json`, then `mv`s the dir into place, so an interrupted import never
leaves a half-image. `--numeric-owner` keeps file ownership as UIDs (root = 0), which is why
import needs root.

**Code:** `lib/image.sh` — `image_import`, `image_list`, `image_rm` (refuses if a container uses
it), `image_path`. Download: `scripts/fetch-alpine.sh` (reads `latest-releases.yaml`, verifies
sha256).

**Demo:**
```bash
scripts/fetch-alpine.sh
sudo minibox image import alpine images/alpine-minirootfs-*.tar.gz
sudo minibox images
```

**Likely questions:** *How is this different from a Docker image?* — Docker images are stacks of
layers with metadata, pulled from a registry; ours is one directory. Overlayfs supports multiple
lower layers, so layering could be added. *Why must containers not modify it?* — it's shared by
all containers; overlayfs gives each a private writable layer on top.

## 1. Process creation & PID namespace 🛠️

**What:** `minibox run` starts a new process tree where the user's command is PID 1.

**How:** `unshare --pid --fork`. `unshare(CLONE_NEWPID)` does not move the caller into the new
namespace — only its *next child* is. That's why `--fork` is required: unshare `fork()`s, and the
child becomes PID 1 of the new namespace. That child runs `container-init.sh`, which ends with
`exec chroot ... <cmd>`. `exec` replaces the program but keeps the PID, so the user's command is
PID 1. The chain is **fork once, exec three times** (bash → env → chroot → cmd).

**Finding the host PID:** unshare stays outside the namespace; its only child is the container.
The kernel lists children in `/proc/<unshare_pid>/task/<unshare_pid>/children`
(`_find_container_pid`). That host PID is saved in the state file.

**Key facts:**
- A process has a different PID in each namespace it's visible in. `/proc/<pid>/status` `NSpid:`
  line shows all of them (e.g. `NSpid: 48213 1`).
- PID 1 is special: orphans are re-parented to it, and the kernel does not deliver signals to it
  that it has no handler for (even SIGTERM/SIGINT) → why `stop` will fall back to `SIGKILL`/`cgroup.kill`.
- When PID 1 of a namespace dies, the kernel kills every other process in that namespace.
- The container sees only its own processes because unshare mounts a **new `/proc`** in it
  (`--mount-proc`); a proc mount shows the PID namespace of whoever mounted it.

**Code:** `lib/run.sh` → `run_container` (the `unshare` line), `_find_container_pid`;
`lib/container-init.sh` (final `exec`).

**Demo:**
```bash
sudo minibox run alpine sh -c 'echo $$; ps'
# 1
# PID   USER     TIME  COMMAND
#     1 root      0:00 sh -c echo $$; ps
#    25 root      0:00 ps
```

**Likely questions:**
- *Why is `--fork` needed?* — see above.
- *What PID does the host see?* — a normal PID (stored as `pid` in the state JSON); `NSpid` shows both.
- *What happens if PID 1 exits?* — all processes in the namespace are killed; minibox records the exit code.
- *What's `--kill-child`?* — if `unshare` itself dies, the kernel SIGKILLs the container (`PR_SET_PDEATHSIG`), so no orphans.
- *Why does Ctrl-C reach the container and not kill minibox?* — Ctrl-C sends SIGINT to the whole
  foreground process group. minibox installs a do-nothing handler (`trap ':' INT`) and keeps
  waiting. It can't use "ignore" (`trap '' INT`) because ignored signals are inherited across
  `exec` — the container would ignore Ctrl-C too.

## 2. UTS, IPC and mount namespaces 🛠️

- **UTS:** own hostname. `container-init.sh` writes the container ID to
  `/proc/sys/kernel/hostname`. That file is per-UTS-namespace, so the host's name is untouched.
  (The `hostname` tool rejects `_` in names; the kernel accepts it, so we write the file.)
- **IPC:** own System V IPC objects (shared memory, semaphores, message queues) and POSIX
  message queues. `ipcs` inside shows nothing created on the host.
- **Mount:** own copy of the mount table. unshare makes it **private** (no propagation), so
  everything mounted inside — the new `/proc`, the tmpfs `/dev`, `devpts`, `/dev/shm` — is
  invisible on the host. When the container's last process exits, the namespace is destroyed and
  those mounts disappear automatically. The only host-side mount is the overlay, which `run`
  unmounts after exit.

**Private `/dev`:** the Alpine rootfs has an empty `/dev`. `container-init.sh` mounts a small
tmpfs there and bind-mounts only safe device nodes from the host (`null zero full random urandom
tty`), a **new devpts instance** (its own pseudo-terminal numbering), and `/dev/shm`. The container
can't reach host disks (`/dev/sda`) because they aren't there.

**Namespace identity:** each namespace is an inode; `readlink /proc/<pid>/ns/pid` →
`pid:[4026532245]`. Two processes are in the same namespace iff the numbers match. The tests check
that pid/mnt/uts/ipc numbers differ from the host's; the dashboard's isolation panel will show it.

**Code:** `lib/run.sh` (`--mount --uts --ipc`), `lib/container-init.sh` (hostname, `/dev`).

**Demo:**
```bash
hostname                                         # host name
sudo minibox run alpine hostname                 # mb_xxxxxx
readlink /proc/self/ns/uts                       # uts:[4026531838]
sudo minibox run alpine readlink /proc/self/ns/uts   # different number
sudo minibox run alpine ls /dev                  # only the safe nodes
```

## 3. File system: overlayfs + chroot 🛠️

**overlayfs** merges a read-only `lowerdir` (the Alpine image) with a writable `upperdir` into a
`merged` view. Reads fall through to lower; the first write to a lower file **copies it up** into
upper (copy-on-write). Deletes create **whiteout** files in upper — a character device with
number 0/0 that hides the lower file. `workdir` is overlayfs scratch space, used to make copy-up
atomic (it must be on the same filesystem as upper).

→ Many containers share one image on disk; each one's changes are private and removable. Every
new container starts from the clean image.

```
/var/lib/minibox/overlays/<id>/
  upper/   ← only what this container changed
  work/    ← overlayfs internal
  merged/  ← lower+upper combined = the container's /
```

**chroot** changes the process's root directory to `merged`, so `/` inside means `merged/`.
It runs through `env -i` so no host environment variables leak in. (Note: `chroot` alone is
escapable by a root process; real engines use `pivot_root` and drop capabilities. With a private
mount namespace it's adequate for this project — listed under known limitations.)

**Code:** `lib/run.sh` → `overlay_mount`, `overlay_umount`; `lib/container-init.sh` → `chroot`.

**Demo:**
```bash
sudo minibox run alpine sh -c 'echo hello > /etc/cow-test; rm /etc/motd'
ID=$(ls -t /var/lib/minibox/containers | head -1 | sed 's/.json//')
ls -l /var/lib/minibox/overlays/$ID/upper/etc       # cow-test, and motd as c 0,0 (whiteout)
ls /var/lib/minibox/images/alpine/rootfs/etc/motd   # still in the image
```

**Likely questions:** *What is copy-on-write?* *What is a whiteout?* *Why does workdir exist?*
*chroot vs pivot_root?* *Why mount the overlay on the host and not inside the container?* — so
the host (and later `exec`, the dashboard) can see the container's files, and the `upper/` survives
after exit for inspection until `rm`.

## 4. cgroups v2 — overview 📘

Control groups organise processes in a hierarchy at `/sys/fs/cgroup`. Each directory is a group;
writing a PID to `cgroup.procs` moves the process there. Children of a process start in the
parent's cgroup → we move the launcher **before** starting the container so everything inherits.
Controllers (`cpu`, `memory`, `pids`) must be enabled in the parent's `cgroup.subtree_control`.
v2 has a **single unified hierarchy** (v1 had one tree per controller).

## 5. CPU scheduling — `cpu.max` / `cpu.weight` 📘

- `cpu.max = "50000 100000"` → at most 50 ms of CPU time per 100 ms period = 0.5 CPU. Enforced by
  the CFS **bandwidth controller**: once the quota is used, the group is **throttled** until the
  next period (`cpu.stat` → `nr_throttled`, `throttled_usec`).
- `cpu.weight` (1–10000, default 100) → proportional share only under contention.
- Quota = hard cap; weight = relative priority.

**Demo:** `cpu_hog.sh` in `--cpu 0.5` → `top` on host shows ~50 %.

## 6. Memory management & the OOM killer — `memory.max` 📘

- `memory.max` is a hard limit. When the group exceeds it, the kernel first tries reclaim; if it
  can't free enough, the **OOM killer** kills a process *inside that cgroup* (not elsewhere).
- `memory.events` `oom_kill` counter increments → how MiniBox detects an OOM kill.
- We set `memory.swap.max = 0` so the process can't escape the limit into swap.
- `memory.current` = live usage (includes page cache).

**Demo:** `mem_hog.sh` in `--mem 64M` → killed; status `oom_killed`; event in dashboard.

## 7. Protection — `pids.max` and the fork bomb 📘

`pids.max` caps the number of tasks in the group. `fork()`/`clone()` fail with `EAGAIN` once it is
reached, so a fork bomb (`:(){ :|:& };:`) saturates at N processes inside the container while the
host keeps running. `pids.events` `max` counts refused forks.

## 8. Process states & signals — stop / pause / resume 📘

- `stop`: `SIGTERM` (polite, can be handled) → wait → `SIGKILL` (cannot be caught) or write `1` to
  `cgroup.kill` (kills every process in the cgroup atomically, kernel ≥ 5.14).
- `pause`: write `1` to `cgroup.freeze`. All tasks are frozen (cannot be scheduled), like a
  group-wide SIGSTOP but invisible to the processes and can't be caught/ignored.
- Process states seen in `/proc/<pid>/stat`: R running, S sleeping, D uninterruptible, T stopped,
  Z zombie.

## 9. Synchronization — `flock` 🛠️

Two `minibox` commands could update state at the same time (race condition → lost update or
corrupt JSON). The read-modify-write of state is a **critical section** guarded by an exclusive
advisory lock (`flock -x` on `/var/lib/minibox/.lock`) — mutual exclusion. Writes use temp file +
`rename()` which is atomic, so lock-free readers (dashboard) never see a partial file.

- Container IDs are reserved under the lock too, so two parallel `run`s can't pick the same ID.
- The lock is **re-entrant** within one process (a depth counter). A process that opened the lock
  file a second time and called `flock` again would block on itself (deadlock).
- `event_append` takes no lock: one short line written with one `write()` to a file opened with
  `O_APPEND` is appended atomically.

**Code:** `lib/state.sh` — `state_lock`, `state_unlock`, `state_write`, `state_update`,
`new_container_id`, `event_append`.

**Proof (test):** `tests/bats/unit_state.bats` → *"25 concurrent processes incrementing one
counter lose no updates"* — 25 separate bash processes each do read → +1 → write; the result is
always 25. Without the lock, updates are lost.

**Likely questions:** *Advisory vs mandatory lock?* — advisory only works if every writer calls
`flock`; all writers here go through `state_update`. *What if a process dies holding the lock?* —
the kernel releases flock locks when the last file descriptor is closed, including on process
death. *Why is rename atomic?* — `rename(2)` within one filesystem swaps the directory entry in
one step.

## 10. Inter-process communication 📘

IPC namespace isolation (above). Also MiniBox itself: CLI ↔ dashboard communicate through files
(state JSON, events log) and the dashboard invokes the CLI as a child process.

## 11. Networking (optional) 📘

Network namespace = own interfaces, routes, iptables. A **veth pair** is a virtual cable: one end
in the container (`eth0`), one on the host attached to bridge `mb0`. NAT (`MASQUERADE`) lets
containers reach outside through the host's IP.

## 12. The dashboard 📘

Textual TUI, refresh 1 s. Read-only: reads state JSON, `/sys/fs/cgroup/minibox/<id>/*`, `/proc`.
CPU % = Δ`usage_usec` / Δwall-time. Actions shell out to `minibox` so all logic stays in the engine.
Terminal UI chosen: keyboard-fast, works over SSH on headless servers.

---

## Demo script (final)

_(written in Phase 9 — see `TESTING.md` §Demo for the draft)_

## Known limitations (be upfront in the viva)

- No user namespace → container root is real root (rootful). 
- `chroot` instead of `pivot_root`; no capability dropping, so container root could escape the chroot.
- `tty` inside prints "not a tty": the terminal is the host's pty, which isn't in the container's
  private devpts instance. Interactive shells still work (we pass the open file descriptor).
- No image registry; Alpine rootfs imported from a tarball.
- No seccomp.
