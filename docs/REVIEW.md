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

## 1. Process creation & PID namespace 📘

**What:** `minibox run` starts a new process tree where the user's command is PID 1.

**How:** `unshare --pid --fork`. `unshare(CLONE_NEWPID)` does not move the caller into the new
namespace — only its *next child* is. That's why `--fork` is required: unshare `fork()`s, and the
child becomes PID 1 of the new namespace, then `exec()`s our command.

**Key facts:**
- A process has a different PID in each namespace it's visible in. `/proc/<pid>/status` `NSpid:`
  line shows all of them (e.g. `NSpid: 48213 1`).
- PID 1 is special: orphans are re-parented to it, and the kernel ignores signals it has no
  handler for → why `stop` falls back to `SIGKILL`/`cgroup.kill`.
- When PID 1 of a namespace dies, the kernel kills every other process in that namespace.
- The container sees only its own processes because we mount a **new `/proc`** inside it
  (`--mount-proc`); `/proc` reflects the PID namespace of the mounting process.

**Code:** _(filled in Phase 2)_ · **Demo:** `minibox run alpine ps` → shows PID 1.

**Likely questions:**
- *Why is `--fork` needed?* — see above.
- *What PID does the host see?* — a normal PID (e.g. 48213); show `NSpid`.
- *What happens if PID 1 exits?* — all processes in the namespace are killed.

## 2. UTS, IPC and mount namespaces 📘

- **UTS** — own hostname/domainname. We set hostname = container ID inside it; host unaffected.
- **IPC** — own System V IPC objects & POSIX message queues; `ipcs` inside shows nothing from host.
- **Mount** — own mount table. Mounts done inside (e.g. `/proc`) are invisible to host. unshare
  sets propagation to private so mounts don't leak back.

**Namespace identity:** each namespace is an inode; `readlink /proc/<pid>/ns/pid` →
`pid:[4026532245]`. Two processes are in the same namespace iff the numbers match. The dashboard's
isolation panel compares the container's numbers to the host's (`/proc/1/ns/*`).

## 3. File system: overlayfs + chroot 📘

**overlayfs** merges a read-only `lowerdir` (the Alpine image) with a writable `upperdir` into a
`merged` view. Reads fall through to lower; the first write to a lower file **copies it up** into
upper (copy-on-write). Deletes create **whiteout** files in upper. `workdir` is overlayfs scratch
space (must be on the same filesystem as upper).

→ Many containers share one image on disk; each one's changes are private and removable.

**chroot** changes the process's root directory to `merged`, so `/` inside means `merged/`.
(Note: `chroot` alone is escapable by root; real engines use `pivot_root`. We discuss this as a
known limitation — combined with mount namespace it's adequate for this project.)

**Demo:** create a file inside → appears in `overlays/<id>/upper`, not in `images/alpine/rootfs`.

**Likely questions:** *What is copy-on-write?* *Why does workdir exist?* *chroot vs pivot_root?*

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

## 9. Synchronization — `flock` 📘

Two `minibox` commands could update state at the same time (race condition → lost update or
corrupt JSON). The read-modify-write of state is a **critical section** guarded by an exclusive
advisory lock (`flock -x` on `/var/lib/minibox/.lock`) — mutual exclusion. Writes use temp file +
`rename()` which is atomic, so lock-free readers (dashboard) never see a partial file.

**Likely questions:** *advisory vs mandatory lock?* *What if a process dies holding the lock?* —
the kernel releases flock locks when the file descriptor is closed, including on process death.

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
- `chroot` instead of `pivot_root`.
- No image registry; Alpine rootfs imported from a tarball.
- No seccomp / capability dropping.
