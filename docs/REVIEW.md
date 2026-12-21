# MiniBox — Viva & Review Guide

How every part of MiniBox works, why it was built that way, where it is in the code, how to
demonstrate it, and the questions an examiner is likely to ask.

> **Status markers:** 📘 concept explained (not built yet) · 🛠️ built — code pointers filled in.
> Each section is upgraded from 📘 to 🛠️ as the feature is implemented (see `PHASES.md`).

---

## 0. The 60-second pitch

MiniBox is a container engine written in Bash. A container is **not** a virtual machine — it is an
ordinary Linux process that the kernel has been told to (1) show a restricted view of the system
(**namespaces**), (2) limit in resources (**cgroups v2**), (3) give a private root directory
(**overlayfs + pivot_root**), and (4) strip of the privileges it does not need
(**capabilities + seccomp**). MiniBox issues those kernel requests directly with `unshare`, `mount`,
`pivot_root` and writes to `/sys/fs/cgroup`. The Python dashboard reads `/proc` and `/sys/fs/cgroup`
every second to show the kernel enforcing those rules live.

**Container vs VM:** a VM runs its own kernel on virtual hardware; containers share the host
kernel. Hence containers start in about a second (0.8 s measured in WSL2) and use MBs, but can only run Linux binaries for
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
`exec setpriv ... <cmd>`. `exec` replaces the program but keeps the PID, so the user's command is
PID 1. The chain is **fork once, exec three times** (bash → setpriv → cmd).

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

## 3. File system: overlayfs + pivot_root 🛠️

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

**pivot_root** makes `merged` the root of the container's whole mount namespace; the host's old
root is then unmounted, so it is not reachable at all (details: §13). `chroot` would only change
where one process starts looking up paths. The host's environment variables are removed before the
command starts.

**Code:** `lib/run.sh` → `overlay_mount`, `overlay_umount`; `lib/harden.sh` →
`harden_pivot_root`.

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

## 4. cgroups v2 — overview 🛠️

**What:** every container gets its own control group `/sys/fs/cgroup/minibox/<id>`, even without
limits — it is also how MiniBox measures usage, freezes (`pause`) and kills (`stop`) the container.

**How:** a cgroup is a directory in the cgroup2 filesystem. Every process belongs to exactly one
cgroup, and `fork()` puts the child in its parent's cgroup. Writing a PID to `cgroup.procs` moves
a process. v2 has a **single unified hierarchy** (v1 had one tree per controller).

1. `cg_init` writes `+cpu +memory +pids` to `cgroup.subtree_control` of the root and of
   `minibox/` — a controller can only be used in a cgroup if the parent delegates it.
   **No-internal-processes rule:** a non-root cgroup that delegates controllers may not hold
   processes itself, so `minibox/` stays empty; only the leaves `minibox/<id>` hold processes.
2. `cg_create` + `cg_set_limits` (in `_run_prepare`, before anything runs).
3. `container-init.sh` (the container's PID 1, before it `exec`s the user's command) writes `0` to
   `cgroup.procs` → "move the writing process". From then on everything the container creates
   inherits the cgroup and cannot leave it. `0` is used because a PID written to `cgroup.procs` is
   interpreted in the writer's PID namespace, where this process is PID 1.
   The launcher (`unshare`) and the shim stay **outside**, so `cgroup.procs` lists exactly the
   container's processes and a group OOM kill cannot take down the supervisor.

**Code:** `lib/cgroup.sh` — `cg_init`, `cg_create`, `cg_validate_limits`, `cg_set_limits`,
`cg_usage`, `cg_freeze`, `cg_kill`, `cg_remove`; `lib/container-init.sh` step 0.

**Demo:**
```bash
id=$(sudo minibox run -d --cpu 0.5 --mem 64M --pids 20 alpine sleep 600)
ls /sys/fs/cgroup/minibox/$id
cat /sys/fs/cgroup/minibox/$id/{cpu.max,memory.max,pids.max,cgroup.procs}
sudo minibox exec $id cat /proc/self/cgroup        # 0::/minibox/mb_xxxxxx
```

**Likely questions:** *Why not move the minibox process itself into the cgroup?* — then the
supervisor's memory would count against the container, and `cgroup.procs` would not be just the
container. *Why does `/proc/self/cgroup` inside show the full host path?* — there is no cgroup
namespace (`unshare --cgroup`); a possible extension. *What does v2 fix over v1?* — one tree for
all controllers, consistent rules, `cgroup.kill`, a proper freezer, PSI (`*.pressure`).

## 5. CPU scheduling — `cpu.max` 🛠️

**What:** `--cpu 0.5` caps the whole container at half of one CPU.

**How:** `cpu.max = "50000 100000"` → at most 50 000 µs of CPU time per 100 000 µs period,
summed over all CPUs and all processes of the group. Enforced by the CFS **bandwidth controller**:
when the quota of the current period is used up, the group's threads are **throttled** (taken off
the run queue) until the next period starts. `cpu.stat` shows `usage_usec`, `nr_throttled`,
`throttled_usec`. `--cpu 2` → `200000 100000` = two full cores.

**Code:** `cg_set_limits` (`lib/cgroup.sh`); CPU % in `lc_ps` = Δ`usage_usec` / Δwall-time,
sampled over 0.25 s.

**Demo:**
```bash
id=$(sudo minibox run -d --cpu 0.5 alpine sh /demo/cpu_hog.sh 2)   # 2 busy loops
sudo minibox ps                                    # CPU% ≈ 50, not 200
grep -E 'usage_usec|nr_throttled' /sys/fs/cgroup/minibox/$id/cpu.stat   # nr_throttled grows
```
Measured (test *"CPU: --cpu 0.5 holds two busy loops..."*): 1012 ms CPU in 2000 ms with 2 workers.

**Likely questions:** *Quota vs weight?* — `cpu.max` is a hard cap even when the CPU is idle;
`cpu.weight` (default 100) is only a relative share under contention. *Why can a burst exceed
50 % briefly?* — accounting is per period; within one 100 ms period it can run 50 ms flat out.
*Why a 100 ms period?* — kernel default; shorter = smoother but more overhead.

## 6. Memory management & the OOM killer — `memory.max` 🛠️

**What:** `--mem 64M` is a hard RAM limit; above it the container is OOM-killed and shows status
`oom_killed`.

**How:**
- `memory.max` ← bytes (`parse_size`). When an allocation would push the group above it, the
  kernel first **reclaims** (drops page cache, swaps); if that fails it invokes the **OOM killer
  for that cgroup only** — the host and other containers are not touched.
- `memory.swap.max = 0` — otherwise excess pages go to swap and the hog just gets slow.
- `memory.oom.group = 1` — the OOM killer kills **every** process in the group, not just the
  biggest: a container is one unit (a dead worker under a live shell is worse than a clean death).
- Detection: `_run_finalize` reads `memory.events` → `oom_kill` > 0 ⇒ status `oom_killed`, event
  `oom_kill`. Exit code 137 = 128 + 9 (SIGKILL).

**Code:** `cg_set_limits`, `cg_oom_count` (`lib/cgroup.sh`); `_run_finalize` (`lib/run.sh`);
workload `scripts/demo/mem_hog.sh` (stores 4 MiB strings in new shell variables).

**Demo:**
```bash
sudo minibox run --mem 64M alpine sh /demo/mem_hog.sh    # ... holding ~52 MiB, then killed
echo $?                                                  # 137
sudo minibox ps -a                                       # oom_killed(137)
cat /sys/fs/cgroup/minibox/<id>/memory.events            # oom_kill 1+, oom_group_kill 1
```

**Likely questions:** *Why killed at ~52 MiB of data and not 64?* — `memory.current` also counts
the shell, libraries, page cache and the temporary copy while building a string. *What does the
OOM killer pick without `oom.group`?* — the process with the highest `oom_score` (mostly RSS,
adjusted by `oom_score_adj`). *What is `memory.high`?* — a soft limit: throttles and reclaims
instead of killing.

## 7. Protection — `pids.max` and the fork bomb 🛠️

**What:** `--pids N` caps the number of tasks (processes + threads) in the container.

**How:** the `pids` controller makes `fork()`/`clone()` fail with **EAGAIN** once the group has
`pids.max` tasks. A fork bomb saturates at N inside the container while the host is unaffected
(no exhaustion of the global PID table / `kernel.pid_max`). `pids.events` `max` counts refusals.

**Code:** `cg_set_limits`; workload `scripts/demo/fork_bomb.sh` — starts never-ending `sleep`s;
uses `( sleep 3600 & )` because in busybox `sh` a failed `cmd &` fork ends the script.

**Demo:**
```bash
id=$(sudo minibox run -d --pids 20 alpine sh /demo/fork_bomb.sh)
sudo minibox ps                         # PIDS 20/20
sudo minibox logs $id | tail -2         # fork() refused (EAGAIN) after 18 processes
cat /sys/fs/cgroup/minibox/$id/pids.events     # max N
uptime                                  # host fine
sudo minibox rm -f $id                  # cgroup.kill clears all 20 at once
```

**Likely questions:** *Why 18 sleeps and not 20?* — PID 1 (`sh`) and the subshell doing the
fork count too. *Why is a fork bomb hard to kill with `kill`?* — new processes appear while you
kill; `cgroup.kill` kills the whole group atomically in the kernel, so nothing escapes.

## 8. Process states & signals — run -d, stop, pause, resume, exec 🛠️

### Detached containers and the shim
There is no daemon. `run -d` prepares the container, then starts a **shim**:
`setsid -f minibox __shim <id>` with stdout/stderr → `logs/<id>.log`, stdin `/dev/null`.
`setsid` gives it a new session with no controlling terminal, so closing the terminal (SIGHUP) or
Ctrl-C there can't reach it. The shim launches the container, `wait()`s for it (so it is
**reaped** — no zombie), and records the exit code and final status. `run -d` returns once the
state says `running`. Same role as `containerd-shim` in Docker.
`state.monitor_pid` = the waiting process. If both it and the container die (e.g. `kill -9`),
`ps` repairs the status to `exited` with unknown exit code (`_lc_refresh`).

### stop — SIGTERM, then SIGKILL
1. `stop_requested = true` in state (so the final status is `stopped`, not `exited`).
2. `SIGTERM` to the container's PID 1 — catchable: the program may clean up and exit.
3. After `-t` seconds (default 10): `cgroup.kill` (+ `SIGKILL` to PID 1).
   **Special rule for PID 1 of a namespace:** the kernel only delivers signals for which init
   has installed a handler — so `sh` or `sleep` as PID 1 *ignores* SIGTERM, and stop falls back to
   SIGKILL (exit 137). SIGKILL/SIGSTOP from an ancestor namespace are always delivered.
4. When PID 1 dies, the kernel SIGKILLs every other process in its PID namespace.
A paused container is thawed first — frozen tasks can't run their SIGTERM handler.

### pause / resume — the cgroup freezer
`cgroup.freeze ← 1`; wait until `cgroup.events` says `frozen 1`. Tasks stay in memory but are
never scheduled (CPU usage flat at 0). Unlike `SIGSTOP`, the processes cannot see, catch or
ignore it, and no `SIGCHLD` goes to their parent. `exec` into a paused container is refused
(the new process would freeze too).

### exec — joining namespaces
`exec <id> <cmd>`: a small `sh` moves itself into the container's cgroup (`cgroup.procs`), then
`exec nsenter --target <pid> --pid --mount --uts --ipc --root --wd <cmd>`. `nsenter` calls
`setns(2)` on `/proc/<pid>/ns/*`, `chroot`s to the container's root (`/proc/<pid>/root`) and
`chdir`s to its cwd. Joining a PID namespace only applies to *children*, so nsenter forks once
more; the command gets a new PID inside (not 1) and sees only the container's processes. The
environment is reset with `env -i` like in `run`.

### Process states
`/proc/<pid>/stat` field 3: R running, S sleeping, D uninterruptible, T stopped (SIGSTOP),
Z zombie (exited, not yet reaped by `wait()`). A frozen task shows as S/D — the freezer is not T.

**Code:** `lib/run.sh` — `_run_detach`, `run_shim`, `_run_launch`, `_run_finalize`;
`lib/lifecycle.sh` — `lc_ps`, `_lc_refresh`, `lc_exec`, `lc_stop`/`_lc_stop_one`, `lc_pause`,
`lc_resume`, `lc_logs`, `lc_rm`.

**Demo:**
```bash
id=$(sudo minibox run -d alpine sh /demo/cpu_hog.sh)
sudo minibox ps
sudo minibox pause $id; sudo minibox ps; grep frozen /sys/fs/cgroup/minibox/$id/cgroup.events
sudo minibox resume $id
sudo minibox exec $id sh -c 'hostname; ps'     # same namespaces, PID != 1
time sudo minibox stop -t 2 $id                # sh ignores SIGTERM as PID 1 → SIGKILL after 2 s
sudo minibox ps -a                             # stopped(137)
sudo minibox rm $id; ls /sys/fs/cgroup/minibox; findmnt | grep minibox   # nothing left
```

**Likely questions:** *Why does `docker stop` take 10 s for some containers?* — exactly the PID 1
SIGTERM rule above. *What is a zombie and who reaps the container?* — the shim's `wait`. *Freezer
vs SIGSTOP?* — see above. *Why not keep a daemon?* — simpler; the shim per container + state files
under flock give the same guarantees for this scale. *What does `rm` clean?* — overlay
(unmount + delete `upper/`), cgroup (`rmdir`, only possible when empty), log, state file.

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

Lifecycle commands use it too: `_run_finalize` checks-and-sets the final status under the lock,
so when the shim, `stop` and `ps` all try to record the end of a container, exactly one wins.

**Proof (test):** `tests/bats/unit_state.bats` → *"25 concurrent processes incrementing one
counter lose no updates"* — 25 separate bash processes each do read → +1 → write; the result is
always 25. Without the lock, updates are lost. `int_lifecycle.bats` → *"10 parallel run -d"*:
10 distinct IDs, 10 valid state files.

**Likely questions:** *Advisory vs mandatory lock?* — advisory only works if every writer calls
`flock`; all writers here go through `state_update`. *What if a process dies holding the lock?* —
the kernel releases flock locks when the last file descriptor is closed, including on process
death. *Why is rename atomic?* — `rename(2)` within one filesystem swaps the directory entry in
one step.

## 10. Inter-process communication 🛠️

IPC namespace isolation (above). MiniBox itself uses several IPC mechanisms:
- **Files**: CLI ↔ dashboard share state JSON (atomic `rename`) and the append-only events log.
- **Child processes + exit status**: the dashboard runs `minibox` (fork/exec), reads its stdout
  (new ID) and stderr (error message) through pipes, and its exit code (§12.2).
- **Signals**: `stop` (SIGTERM/SIGKILL), Ctrl-C forwarding (§8).
- **Named pipe (FIFO)**: the start-up handshake of `run --net` (§11).

## 11. Networking — `run --net` 🛠️

**What it does.** `minibox run --net …` gives the container its own network stack with one
interface, `eth0` (10.88.x.y/16), plugged into a virtual switch on the host. Containers reach each
other and the host directly, and the internet through the host (NAT). Without `--net` a container
shares the host's network (the isolation panel shows `net ns … (shared)`).

**Kernel mechanisms.**
- **Network namespace** (`unshare --net`): a private copy of the network stack — interfaces,
  IP addresses, routing table, iptables, port numbers. A fresh one contains only `lo`, down.
- **veth pair**: two virtual interfaces joined like a cable; a packet sent into one comes out of
  the other. One end is **moved into the container's namespace** (`ip link set mbc… netns <pid>` —
  a namespace is named by any process inside it) and renamed `eth0`.
- **Bridge** `mb0`: a software layer-2 switch in the host namespace; every container's host-side
  veth is a port on it, so containers talk to each other without routing. The bridge itself has
  10.88.0.1 — the containers' default gateway.
- **Routing + NAT**: `ip_forward=1` makes the host a router; `iptables -t nat … MASQUERADE`
  rewrites a container's source address to the host's own on the way out, and conntrack maps the
  replies back.

**Where.** `lib/net.sh`: `net_init_bridge` (bridge, forward, NAT — idempotent, `iptables -C`
before `-A`), `net_alloc` (IP under the lock), `net_setup` (veth, move, configure inside with
`nsenter --net`), `net_resolv_conf`, `net_teardown`, `net_destroy`. Wiring in `lib/run.sh`
(`_run_prepare`, `_run_launch`, `_run_release_net`) and `lib/container-init.sh` step 3.

**The ordering problem (IPC + synchronization).** The veth can only be moved into the namespace
after `unshare` has created it — but by then the container's PID 1 is already running. If it
went straight on to the user's command, that command would start without a network. Solution: a
**FIFO** (named pipe, `mkfifo overlays/<id>/net.sync`). `container-init.sh` opens it and does a
blocking `read` (sleeps in the kernel, no busy waiting); the host configures the network and then
writes `ok` into it, which wakes the container up. `fail` (or a 30 s timeout) makes it exit 1.
Opening the FIFO read-write on the container side means the host's open-for-write never blocks.

**Start-up race fixed alongside.** `run -d` used to report `running` as soon as PID 1 existed —
before `container-init.sh` had switched root. An immediate `exec` could then land in the host's
filesystem (seen once in the full test run: `ls /proc` showed the host's 59 processes). Now the
engine waits until `/proc/<pid>/root` (the process's root directory) has the same device:inode as
the overlay (`_wait_in_rootfs`), and only then records `running`.

**Demo.**
```bash
a=$(sudo minibox run -d --net alpine sh -c 'while :; do sleep 1; done')
b=$(sudo minibox run -d --net alpine sh -c 'while :; do sleep 1; done')
sudo minibox exec $a ip addr            # only lo + eth0 10.88.0.2/16 — none of the host's NICs
sudo minibox exec $a ip route           # default via 10.88.0.1 dev eth0
sudo minibox exec $a ping -c1 10.88.0.3 # container → container (through the bridge)
sudo minibox exec $a ping -c1 8.8.8.8   # → internet (routed + NAT by the host)
ping -c1 10.88.0.2                      # host → container
ip link show master mb0                 # the host ends of the veth cables
sudo iptables -t nat -S POSTROUTING     # the MASQUERADE rule
```

**Likely viva questions.**
- *How can the host move an interface into a container?* — `ip link set <dev> netns <pid>`: the
  kernel looks up the network namespace of that process (`/proc/<pid>/ns/net`) and moves the
  device; from then on only that namespace sees it.
- *What happens to the veth when the container exits?* — the last process leaving a network
  namespace destroys it; devices in it are deleted, and deleting one end of a veth deletes the
  pair. `net_teardown` is only a safety net.
- *Why NAT?* — 10.88.0.0/16 is private; the outside world can't route replies to it. MASQUERADE
  replaces the source with the host's address, conntrack remembers the mapping and reverses it.
- *Why is 127.0.0.53 not usable as DNS inside?* — it is the host's loopback; the container's `lo`
  is a different interface in a different namespace.
- *How do two concurrent `run --net` not get the same IP?* — `net_alloc` reads the used set and
  claims an address inside `state_lock`, in the same critical section that creates the container.
- *FIFO vs pipe?* — a pipe (`|`) only connects a parent with its children; a FIFO has a name in
  the file system, so two unrelated processes (here: the shim and the container's init, in
  different namespaces but seeing the same host directory before the root switch) can rendezvous on it.

## 12. The dashboard 🛠️

**What it does.** `sudo minibox-dash` opens a live terminal screen (Python + Textual) that, once a
second, shows every container with its usage *next to the kernel limit that bounds it*, what the
selected container is isolated from, and the engine's events. It never writes to the kernel or the
state: it only reads files.

**Where the numbers come from** (`dashboard/minibox_dash/collectors.py`, one pure function each):

| Screen | Function | Kernel / engine file |
|---|---|---|
| container rows | `list_containers` | `/var/lib/minibox/containers/*.json` (written atomically by `state_write`, so a reader never sees half a file) |
| CPU % | `read_usage` + `cpu_percent` | `cpu.stat usage_usec` sampled every second: CPU % = Δusage_usec / Δwall-time (µs) |
| CPU rating line | `Usage.cpu_limit_pct` | `cpu.max` "50000 100000" → 50 % of one CPU |
| throttling note | `read_usage` | `cpu.stat nr_throttled`, `throttled_usec` |
| memory bar | `read_usage` | `memory.current` vs `memory.max` |
| OOM trip | `read_usage` / state | `memory.events oom_kill`, or status `oom_killed` once the cgroup is gone |
| PIDs bar / PIDS trip | `read_usage` | `pids.current` vs `pids.max`; `pids.events max` = number of refused `fork()`s. No minibox command sees these refusals (they happen inside the container), so the dashboard itself adds a "PIDs limit" event, once per burst |
| paused | `read_usage` | `cgroup.events frozen 1` |
| isolation PID | `read_isolation` | `/proc/<pid>/status` `NSpid: 48213 1` (outer → inner PID) |
| namespace IDs | `read_isolation` | `readlink /proc/<pid>/ns/{pid,uts,mnt,ipc,net}` → `pid:[4026532245]`; compared with `/proc/1/ns/*` |
| events | `read_events` | `/var/lib/minibox/events.log` (JSON lines) |

**How it works.** `model.Monitor.poll()` calls the collectors, keeps the previous sample per
container (CPU % needs two samples), a 2-minute CPU history, and the **trip latch**: a container
"trips" when `oom_kill` or `pids.events max` rises above what the user last acknowledged (`a`). The
widgets in `widgets/` only draw what the model hands them; all colours live in `app.tcss` and the
`Panel Schedule` theme (`theme.py`).

**Design.** Each container is drawn as a circuit on an electrical panel with its limits printed as
*ratings* (e.g. `42M/128M`): a reading is never shown without its limit. When the kernel enforces
a limit, the circuit trips and stays red until acknowledged, so the examiner can't miss an OOM kill
that happened while you were talking. Light background because it is shown on projectors.

**Demo.**
```bash
sudo minibox run -d --cpu 0.5 --mem 128M alpine sh /demo/cpu_hog.sh   # trace flattens on the dashed 50 % line
sudo minibox run -d --mem 32M alpine sh /demo/mem_hog.sh              # OOM TRIP, event highlighted
sudo minibox run -d --pids 30 alpine sh /demo/fork_bomb.sh            # PIDs 30/30, PIDS TRIP, refused forks counted
sudo minibox-dash                                                     # ↑/↓ select, a acknowledge, q quit
# or drive it all from the dashboard: n (new, presets), p/r, e (shell inside), l (logs), s, d
```

**Likely viva questions.**
- *Why is CPU % computed, not read?* — the kernel only exposes cumulative CPU time
  (`usage_usec`); a rate needs two samples divided by the elapsed wall time.
- *How do you know the container has its own PID namespace?* — the inode behind
  `/proc/<pid>/ns/pid` differs from PID 1's; same inode = same namespace (that's why `net` shows
  "shared" for containers started without `--net`).
- *How do you get the PID the container sees?* — `NSpid` in `/proc/<pid>/status` lists the PID in
  each nested PID namespace; the last value is the innermost (1 for the container's init).
- *Why does the dashboard need root?* — `/proc/<pid>/ns/*` of another user's process can't be read
  without `CAP_SYS_PTRACE`-level access; cgroup files are world-readable.
- *Why not write to cgroups from the dashboard?* — one place changes state (the CLI, under
  `flock`); the dashboard shells out to `minibox`, so it can never race the engine.
- *How do you detect an OOM kill after the cgroup is deleted?* — `_run_finalize` records
  `oom_killed` in the state file (from `memory.events` before removal); the dashboard reads that.
- *Why a terminal UI?* — keyboard-fast, works over SSH on headless servers, fits the CLI workflow.

### 12.1 Process tree 🛠️

**What it shows.** Under the schedule, every process of the selected container as a tree:
host PID, the PID the container sees, state letter, resident memory, command line.

**How.** `collectors.read_processes(cgroup_dir, proc_root)`:
1. `cgroup.procs` of the container's cgroup lists the host PIDs of **every** process in the group —
   children inherit their parent's cgroup on `fork()`, so nothing the container starts is missing.
2. For each PID: `/proc/<pid>/stat` → state (`R` running, `S` sleeping, `D` uninterruptible disk
   wait, `Z` zombie, `T` stopped) and parent PID (field 4). `comm` is in parentheses and may contain
   spaces or `)`, so the line is split at the **last** `)`.
3. `/proc/<pid>/status` → `NSpid` (host PID … inner PID) and `VmRSS`; `/proc/<pid>/cmdline` → argv
   (NUL-separated; empty for a zombie, which has released its memory).
4. `collectors.process_tree` orders them parent-before-children (depth-first). The root is the
   process whose parent is **not** in the cgroup: the container's PID 1, whose parent is the
   host-side `unshare`.

A process that exits between reading `cgroup.procs` and `/proc/<pid>` is skipped (race-free read).

**Demo.** Start the fork bomb with `--pids 12`: the tree shows `sh /demo/fork_bomb.sh` (inside PID
1) with 11 `sleep 3600` children; inside PIDs go up by 2 (29, 31, 33…). Each round of
`( sleep 3600 & )` forks a subshell (one PID), which forks `sleep` (the next PID) and exits at
once. The orphaned `sleep` is **re-parented to the namespace's init** — the container's PID 1 —
which is why every `sleep` hangs directly under `sh /demo/fork_bomb.sh` in the tree.

**Viva.** *What is a zombie?* — a process that exited but whose parent has not `wait()`ed for it
yet; it keeps only its PID and exit status (state `Z`, no memory, no cmdline). *Why can the same
process have two PIDs?* — PID namespaces nest; the kernel gives the process a number in every
namespace from its own up to the root (`NSpid`). *Why is the container's PID 1 special?* — if it
exits the kernel kills every other process in its namespace, and it only gets signals it has a
handler for.

### 12.2 Actions from the dashboard 🛠️

**What it does.** Keys act on the selected container; keys that don't apply to its state are
greyed (`check_action` → `None`), e.g. Resume is only live for a paused container.

| Key | Runs | Kernel mechanism (see section) |
|---|---|---|
| `n` | form → `minibox run -d [--cpu] [--mem] [--pids] [--net] <image> <cmd>` | namespaces, overlay, cgroups (§1–7) |
| `s` | confirm → `minibox stop -t 5 <id>` | SIGTERM, then `cgroup.kill` (§8) |
| `p` / `r` | `minibox pause` / `resume` | `cgroup.freeze` (§8) |
| `e` | `minibox exec <id> /bin/sh` in the real terminal | `setns(2)` via nsenter (§8) |
| `l` | shows `logs/<id>.log`, following new output | shim's stdout/stderr redirect |
| `d` | confirm → `minibox rm -f <id>` | umount + rmdir cgroup (§8) |
| `a` | acknowledge trip (dashboard only) | — |

**How.** `actions.run_cli` runs the CLI as a **child process** (`subprocess.run` = fork + exec,
then `wait`), with `MINIBOX_ROOT` set to the state directory the dashboard is showing. It runs in a
Textual **worker thread** (`@work(thread=True)`), so a `stop` that waits 5 s for SIGTERM never
freezes the screen; the result comes back to the UI thread with `call_from_thread` and is shown as
a toast (errors in red, with the CLI's own message). For `exec`, the dashboard **suspends** itself
(`App.suspend()` restores the terminal), hands the terminal to `minibox exec`, and redraws when the
shell exits — two full-screen programs can't share one terminal.

The form (`screens.NewContainerScreen`) offers presets (CPU hog + `--cpu 0.5`, memory hog +
`--mem 64M`, fork bomb + `--pids 30`) and only builds the argument list (`actions.run_args`, which
splits the command like a shell with `shlex`). Limits are **validated by the CLI**
(`cg_validate_limits`), so the dashboard and the shell accept exactly the same input.

**Viva.** *Why not write `cgroup.freeze` directly — it's one line?* — then there would be two
writers of the state: the dashboard could freeze a container while `minibox stop` is halfway
through, and `state.json` would say "running" for a frozen container. Going through the CLI puts
every change behind the same `flock`. *Why a thread, not `async`?* — `subprocess.run` blocks;
a worker thread keeps the event loop (screen refresh, keys) running. *How does the user see
failures?* — exit status ≠ 0 → the `minibox: error:` line from stderr becomes the toast text.

## 13. Protection: capabilities, seccomp, pivot_root 🛠️

**What:** namespaces limit what a process can *see*, cgroups what it can *use*. This part limits what
it may *ask the kernel to do*. Always on, for `run` and `exec`.

**How:**
- **Capabilities:** root's power is split into 41 privileges on our kernel. All but 11 are removed
  from the bounding set, which no later `exec()` can grow. `--net` containers also keep `net_raw`
  for `ping`. `setpriv` does this.
- **`no_new_privs`:** setuid programs and file capabilities can no longer raise privileges.
- **seccomp:** a BPF program the kernel runs on every system call. 42 administrative calls return
  `EPERM`; `clone` with any `CLONE_NEW*` flag is also refused; `clone3` returns `ENOSYS`, so libc
  falls back to `clone`, whose flags the filter can read. MiniBox writes the BPF bytes itself.
- **`pivot_root`** swaps the root of the whole mount namespace, then the old root is unmounted.
  With `chroot` the host's tree stays mounted and root can escape.
- `/proc/sys` and similar are remounted read-only, because those settings are not namespaced.

**Code:** `lib/harden.sh`: `harden_prefix`, `harden_seccomp_filter`, `harden_pivot_root`,
`harden_proc`, `harden_install_tools`. **Tests:** `int_harden.bats`.

**Demo:**
```bash
sudo minibox run alpine mount -t tmpfs none /mnt        # permission denied, although uid 0
sudo minibox run alpine grep -E 'CapBnd|NoNewPrivs|Seccomp' /proc/self/status
```

**Likely questions:** *Why is `setpriv` bind-mounted from the host?* The image does not contain it,
and after `pivot_root` the host's programs are gone. *When is there no seccomp?* When util-linux is
older than 2.41 or the machine is not x86_64; `minibox explain` then says "NOT filtered".

## 14. diff, commit, volumes, --no-net, --cpu-weight 🛠️

- **`diff`** lists the overlay's upper directory: only in upper = added, also in the image =
  changed, character device 0:0 = deleted. **`commit`** freezes a running container, copies the
  merged view to a temp directory, renames it into place and thaws. Code: `lib/commit.sh`.
- **`-v SRC:DST[:ro]`** is a bind mount made in the container's own mount namespace, always with
  `nosuid,nodev`. Code: `run_add_bind`, `container-init.sh`.
- **`--no-net`** creates a network namespace and connects nothing to it.
- **`--cpu-weight N`** writes `cpu.weight`, a share that only matters when groups compete. Test:
  weights 300 and 100 on one CPU used 1131 ms and 376 ms, about 3:1.

**Demo:**
```bash
id=$(sudo minibox run -d alpine sh -c 'echo hi >/etc/new; rm /etc/motd; sleep 600')
sudo minibox diff $id              # D /etc/motd, A /etc/new
sudo minibox commit $id myimage2
```

## 15. Judge 🛠️

**What:** `minibox judge <tests-dir> <solution...>` grades untrusted `.c`, `.py` and `.sh` programs.

**How:** every test gets a fresh container with no network, one CPU, the solution mounted read-only
and the expected output kept outside. The verdict comes from counters the program cannot change:
`pids.events` (Process Limit), `memory.events` (Memory Limit), `cpu.stat` (Time Limit), signals and
the exit code (Output Limit, Runtime Error), and only then the output.

**Likely questions:** *Why CPU time?* It hardly depends on how busy the machine is; a wall-clock
limit still catches programs that only sleep. *Why check processes before memory?* A fork bomb can
also fill the memory, but a plain memory hog never forks. *Why is `sh` PID 1 and not the solution?*
The kernel does not deliver signals like `SIGXFSZ` to a namespace's PID 1 without a handler.

**Code:** `lib/judge.sh`: `_judge_run`, `_judge_verdict`. **Tests:** `int_judge.bats`.

## 16. explain 🛠️

`minibox explain <id>` says in plain English what a container can see, use, change and ask for. Each
statement is read from `/proc` or the cgroup at that moment and printed with its source, so it can
be checked with `cat` or `readlink`. It changes nothing. **Code:** `lib/explain.sh`.

## 17. Web control panel 🛠️

**What:** `sudo minibox-ui` serves a local page (port 8090) to create containers, give them work, and
open shells. It uses the dashboard's collectors to read, and runs the `minibox` CLI for every change.

**How:**
- **Access:** the server runs as root, so it listens on 127.0.0.1 only, every request needs a random
  key made at each start, and `Host` and `Origin` must be its own address. That stops other
  websites from sending it commands (CSRF, DNS rebinding).
- **Terminals:** `pty.openpty()` gives two connected devices. The program gets one end and behaves
  as on a real terminal; the server passes the other end to the browser over a WebSocket.
- **MiniBox terminal:** runs `minibox` commands only. Lines are split into arguments and never
  given to a shell, so `ps; reboot` cannot run `reboot`.

**Code:** `dashboard/minibox_ui/`: `server.py` (`guard`), `commands.py`, `terminal.py`, `console.py`.
**Tests:** `tests/py/test_ui.py`.

---

## Demo script (final)

Five-minute order: [viva/userflow.md](../viva/userflow.md). Per member: `docs/vivaprep.docx`.

## Known limitations (be upfront in the viva)

- No user namespace → container root is uid 0 on the host too, although with only 11 of 41
  capabilities.
- Networking is IPv4 only; no port publishing (`-p 8080:80`); the `mb0` bridge and its NAT rules
  stay after the last container (like `docker0`) until reboot or `net_destroy`.
- Without `--net` or `--no-net` a container shares the host's network.
- `tty` inside prints "not a tty": the terminal is the host's pty, which isn't in the container's
  private devpts instance. Interactive shells still work (we pass the open file descriptor).
- No image registry; Alpine rootfs imported from a tarball.
- The seccomp filter needs x86_64 and util-linux 2.41 or newer; without them (e.g. stock Ubuntu
  24.04) system calls are not filtered.
- No cgroup namespace: `/proc/self/cgroup` inside shows the host path `/minibox/<id>`.
- Demo workloads are bind-mounted read-only at `/demo` in every container (convenience;
  for your own folders use `-v`).
- If the shim is killed, the exit code of a container is lost (`ps` shows `exited(?)`).
