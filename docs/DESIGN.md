# MiniBox — Design

This is the technical blueprint. Code should match this document; when they disagree, fix one of
them in the same commit.

## 1. Architecture

```
┌──────────────────────────┐   actions (shell out)   ┌──────────────────────────────┐
│  minibox CLI (Bash)      │◄────────────────────────│  Dashboard (Python+Textual)  │
│  run ps stop exec rm ... │                         │  graphs, tree, isolation     │
└────────────┬─────────────┘                         └───────┬───────────────┬──────┘
             │ sources                                       │ reads         │ reads
┌────────────▼──────────────────────────────┐      ┌─────────▼─────────┐     │
│ Engine modules (lib/*.sh)                 │─────►│ State files       │     │
│ image  run  cgroup  lifecycle  net  state │      │ /var/lib/minibox  │     │
└────────────┬──────────────────────────────┘      └───────────────────┘     │
             │ syscalls via util-linux / sysfs writes                        │
┌────────────▼───────────────────────────────────────────────────────────────▼──┐
│ Linux kernel: namespaces │ cgroups v2 │ overlayfs │ /proc                     │
└───────────────────────────────────────────────────────────────────────────────┘
```

Three layers: **user interface** (CLI, dashboard) → **engine** (Bash modules) → **kernel** (does
the real isolation and enforcement). MiniBox itself holds no daemon; every command is a short-lived
process that reads/writes state on disk.

## 2. Repository layout

```
bin/minibox                 CLI entry: arg parsing + dispatch
lib/common.sh               log/die/require_root, constants, gen_id, parse_size, human_size, now_iso
lib/state.sh                state_lock/unlock, state_write, state_get, state_update, state_list,
                            resolve_id, new_container_id, event_append
lib/image.sh                image_import, image_list, image_rm, image_path
lib/cgroup.sh               cg_init, cg_create, cg_set_limits, cg_add_pid, cg_usage, cg_freeze, cg_kill, cg_remove
lib/run.sh                  run_container, overlay_mount/umount (overlay → cgroup → unshare)
lib/container-init.sh       runs inside the new namespaces: hostname, private /dev, chroot+exec
lib/lifecycle.sh            lc_ps, lc_exec, lc_stop, lc_pause, lc_resume, lc_logs, lc_rm
lib/net.sh                  (optional) net_init_bridge, net_setup, net_teardown
dashboard/minibox_dash/     Textual app: collectors.py (data), widgets/, app.py, app.tcss
scripts/install.sh          installs deps, symlinks minibox, installs dashboard, enables controllers
scripts/demo/               cpu_hog.sh, mem_hog.sh, fork_bomb.sh
tests/bats/  tests/py/
```

## 3. On-disk state (`/var/lib/minibox`, override with `MINIBOX_ROOT`)

```
/var/lib/minibox/
├── images/<name>/rootfs/          extracted base image (overlay lowerdir, read-only use)
├── images/<name>/meta.json        {name, source, imported_at, size_bytes}
├── containers/<id>.json           one state file per container
├── overlays/<id>/{upper,work,merged}
├── logs/<id>.log                  stdout+stderr of detached containers
├── events.log                     engine events, one JSON object per line
└── .lock                          flock target for all state mutations
```

### Container state file (`containers/<id>.json`)

```json
{
  "id": "mb_3f9a1c",
  "image": "alpine",
  "command": ["/bin/sh"],
  "status": "running",            // created | running | paused | stopped | oom_killed | exited
  "pid": 48213,                   // host PID of container's PID 1
  "created_at": "2026-12-07T21:39:55.123Z",  // ms precision keeps ordering stable
  "finished_at": null,
  "exit_code": null,
  "limits": { "cpu": "0.5", "mem": "128M", "pids": 50 },
  "cgroup": "/sys/fs/cgroup/minibox/mb_3f9a1c",
  "rootfs": "/var/lib/minibox/overlays/mb_3f9a1c/merged",
  "detached": true,
  "net": null                     // or { "ip": "10.88.0.2", "veth": "mbv3f9a1c" }
}
```

### Event line (`events.log`)

```json
{"ts":"2026-12-07T21:40:12Z","id":"mb_a41d07","type":"oom_kill","msg":"memory.max 64M reached"}
```

Types: `created`, `started`, `stopped`, `paused`, `resumed`, `exited`, `oom_kill`, `removed`.
The engine writes lifecycle events; `oom_kill` is detected from `memory.events` (by `ps`/the
dashboard on refresh) and recorded once.

## 4. IDs and naming

- Container ID: `mb_` + 6 hex chars from `/dev/urandom` (e.g. `mb_3f9a1c`). Also used as hostname.
- Commands accept a unique ID prefix (`mb_3f` → `mb_3f9a1c`).
- cgroup path: `/sys/fs/cgroup/minibox/<id>`.

## 5. The `run` sequence (core of the project)

`minibox run [-d] [--cpu N] [--mem SIZE] [--pids N] [--net] <image> <cmd...>`

1. **Validate**: root, image exists, limits parse. Generate ID.
2. **Filesystem (overlayfs)**:
   `mount -t overlay overlay -o lowerdir=<image rootfs>,upperdir=<upper>,workdir=<work> <merged>`
   The image is never modified; all writes land in `upper/`.
3. **cgroup**: `mkdir /sys/fs/cgroup/minibox/<id>`, then write
   - `cpu.max` ← `"$((cpu*100000)) 100000"` (quota/period in µs; `0.5` → `50000 100000`)
   - `memory.max` ← bytes; `memory.swap.max` ← `0` (so the OOM killer actually fires)
   - `pids.max` ← N
4. **State**: write `containers/<id>.json` with `status: created` (under lock).
5. **Launch** (as a background job with `<&0` so it keeps the terminal; Phase 3 adds: the
   launcher first moves *itself* into the cgroup so every descendant inherits the limits):
   ```
   unshare --pid --fork --mount --uts --ipc [--net] --mount-proc=<merged>/proc --kill-child \
       bash lib/container-init.sh <id> <merged> <cmd...>
   ```
   - `--fork` is required: the *child* of unshare becomes PID 1 in the new PID namespace.
   - `--mount` makes a private mount namespace (propagation private), so the container's `/proc`
     and `/dev` mounts are invisible to the host and vanish when the namespace dies.
   - `--kill-child`: if unshare dies, the kernel SIGKILLs the container.

   `lib/container-init.sh` (already PID 1, still seeing the host filesystem) then:
   - writes the ID to `/proc/sys/kernel/hostname` (per-UTS-namespace; the `hostname` tool rejects `_`),
   - mounts a tmpfs `/dev` with bind-mounted `null zero full random urandom tty`, a new `devpts`
     instance, `/dev/shm`, and `fd/stdin/stdout/stderr` symlinks,
   - `exec env -i PATH=... HOME=/root TERM=... chroot <merged> <cmd...>` — clean environment,
     PID stays 1.
6. **Record PID**: host PID of container PID 1 = the child of the `unshare` process
   (`/proc/<unshare_pid>/task/<unshare_pid>/children`). Update state → `running`, `started` event.
7. **Foreground**: minibox installs a no-op `INT` handler and waits. Ctrl-C therefore reaches the
   container, not minibox (a handler, not "ignore", because ignored signals are inherited across
   exec). Exit code of unshare = exit code of the command (127 if not found). State → `exited`
   (Phase 3: `oom_killed` if `memory.events` `oom_kill` increased).
   **Detached (`-d`, Phase 4)**: `setsid`, output to `logs/<id>.log`, return the ID.
8. **Rollback**: an `ERR` trap during setup unmounts, deletes the overlay dir and the state file.

After a foreground container exits: unmount `merged`, keep `upper/` (so `rm` is explicit and the
container's changes can still be inspected).

## 6. Lifecycle commands

| Command | Mechanism |
|---|---|
| `ps [-a]` | list state files; refresh status by checking `/proc/<pid>` + `memory.events` |
| `exec <id> <cmd>` | `nsenter --target <pid> --pid --mount --uts --ipc [--net] --root --wd chroot-less` then join cgroup |
| `stop <id> [-t secs]` | `SIGTERM` to PID 1, wait, then `cgroup.kill` (kernel ≥ 5.14) / `SIGKILL` |
| `pause` / `resume` | write `1`/`0` to `cgroup.freeze`; wait for `cgroup.events` `frozen` |
| `logs [-f] <id>` | `cat`/`tail -f` of `logs/<id>.log` |
| `rm [-f] <id>` | must be stopped (or `-f` → stop first); umount, `rmdir` cgroup, delete overlay + state |

## 7. Concurrency (synchronization)

All state mutations go through:

```bash
state_lock() { exec {MB_LOCK_FD}>"$MB_ROOT/.lock"; flock -x "$MB_LOCK_FD"; }
state_unlock() { flock -u "$MB_LOCK_FD"; exec {MB_LOCK_FD}>&-; }
```

The critical section is kept short: read JSON → modify with `jq` → write to temp file → `mv`
(atomic rename) — so readers (dashboard) never see half-written files even without the lock.

## 8. Resource usage reading (shared by `ps` and dashboard)

| Metric | Source |
|---|---|
| CPU % | delta of `cpu.stat` `usage_usec` over wall-clock delta |
| CPU throttling | `cpu.stat` `nr_throttled`, `throttled_usec` |
| Memory | `memory.current` vs `memory.max`; OOM from `memory.events` `oom_kill` |
| PIDs | `pids.current` vs `pids.max`; fork-bomb hits from `pids.events` `max` |
| Frozen | `cgroup.events` `frozen` |
| Processes | `cgroup.procs` → `/proc/<pid>/stat`, `/proc/<pid>/status` (`NSpid` gives inside-PID) |
| Isolation | `readlink /proc/<pid>/ns/{pid,uts,mnt,ipc,net}` vs `/proc/1/ns/*`; container hostname via `nsenter -u hostname` or state |

## 9. Dashboard

- Textual app, refresh every 1 s, **read-only**. Structure:
  - `collectors.py` — pure functions returning dataclasses (`ContainerInfo`, `Usage`, `ProcNode`, `Event`).
  - `widgets/` — `ContainerTable`, `UsagePanel` (CPU sparkline + mem/pids bars), `IsolationPanel`,
    `ProcessTree`, `EventsLog`.
  - `app.py` — layout + key bindings: `s` stop, `p` pause, `r` resume, `e` exec, `n` new, `q` quit.
    Actions call `minibox <cmd>` via `subprocess`.
  - `app.tcss` — all styling (restyled later with a design skill).
- Collectors take a root path parameter so tests can point them at a fake `/sys/fs/cgroup` tree.

## 10. Networking (optional, Phase 7)

Bridge `mb0` 10.88.0.1/16 on host; per container: `veth` pair, one end in container netns
renamed `eth0`, IP 10.88.0.N, default route via bridge; NAT with `iptables -t nat MASQUERADE`.
IP allocation stored in state under lock.

## 11. Error handling & cleanup

- `trap` on `ERR`/`EXIT` in `run` rolls back partial setup (umount, rmdir cgroup, delete state).
- Every module function returns non-zero on failure; `die` prints `minibox: error: ...`.
- `minibox` refuses to run without root and without cgroup v2 (`/sys/fs/cgroup/cgroup.controllers`).

## 12. Dependencies

bash ≥ 5, util-linux (`unshare`, `nsenter`, `mount`, `flock`, `chroot` from coreutils), `jq`,
`iproute2` + `iptables` (networking only), Python ≥ 3.10 + `textual`. Testing: `bats`, `pytest`,
`shellcheck`.
