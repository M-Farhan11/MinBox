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
lib/run.sh                  run_container, _run_prepare/_launch/_finalize, run_shim, overlay_mount/umount
lib/container-init.sh       runs inside the new namespaces: hostname, private /dev, chroot+exec
lib/lifecycle.sh            lc_ps, lc_exec, lc_stop, lc_pause, lc_resume, lc_logs, lc_rm
lib/net.sh                  (optional) net_init_bridge, net_setup, net_teardown
dashboard/minibox_dash/     Textual app: collectors.py (data), widgets/, app.py, app.tcss
scripts/install.sh          installs deps, symlinks minibox, installs dashboard, enables controllers
scripts/demo/               cpu_hog.sh, mem_hog.sh, fork_bomb.sh (mounted read-only at /demo in containers)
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
  "net": null,                    // or { "ip": "10.88.0.2", "veth": "mbv3f9a1c" }
  "stop_requested": false,        // set by `stop` → final status "stopped" instead of "exited"
  "monitor_pid": 48190            // process that waits for the container (foreground run / shim)
}
```

### Event line (`events.log`)

```json
{"ts":"2026-12-07T21:40:12Z","id":"mb_a41d07","type":"oom_kill","msg":"memory.max 64M reached"}
```

Types: `created`, `started`, `stopped`, `paused`, `resumed`, `exited`, `oom_kill`, `removed`.
The engine writes all of them. `oom_kill` replaces `exited` when the container ends with
`memory.events` `oom_kill` > 0 (recorded once, by `_run_finalize`).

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
3. **cgroup** (`cg_init` enables `+cpu +memory +pids` in root and `minibox/` subtree_control):
   `mkdir /sys/fs/cgroup/minibox/<id>`, then write
   - `cpu.max` ← `"$((cpu*100000)) 100000"` (quota/period in µs; `0.5` → `50000 100000`)
   - `memory.max` ← bytes; `memory.swap.max` ← `0` (so the OOM killer actually fires)
   - `pids.max` ← N; `memory.oom.group` ← `1` (OOM kills the whole container)
   Every container gets a cgroup, with or without limits (usage, freeze, kill need it).
4. **State**: `containers/<id>.json` with `status: created` is written under the lock *first*
   (step 1, reserving the ID); steps 2–3 run in `_run_prepare` with an `ERR`/`EXIT` rollback trap.
5. **Launch** (`_run_launch`; a background job with `<&0` so it keeps the terminal):
   ```
   unshare --pid --fork --mount --uts --ipc [--net] --mount-proc=<merged>/proc --kill-child \
       bash lib/container-init.sh <id> <merged> <cgroup dir> <cmd...>
   ```
   - `--fork` is required: the *child* of unshare becomes PID 1 in the new PID namespace.
   - `--mount` makes a private mount namespace (propagation private), so the container's `/proc`
     and `/dev` mounts are invisible to the host and vanish when the namespace dies.
   - `--kill-child`: if unshare dies, the kernel SIGKILLs the container.

   `lib/container-init.sh` (already PID 1, still seeing the host filesystem) then:
   - writes `0` to `<cgroup>/cgroup.procs` — joins the cgroup **before any user code runs**, so all
     descendants inherit it; unshare and minibox stay outside the cgroup,
   - writes the ID to `/proc/sys/kernel/hostname` (per-UTS-namespace; the `hostname` tool rejects `_`),
   - mounts a tmpfs `/dev` with bind-mounted `null zero full random urandom tty`, a new `devpts`
     instance, `/dev/shm`, and `fd/stdin/stdout/stderr` symlinks,
   - bind-mounts `scripts/demo` read-only at `/demo` (demo workloads),
   - `exec env -i PATH=... HOME=/root TERM=... chroot <merged> <cmd...>` — clean environment,
     PID stays 1.
6. **Record PID**: host PID of container PID 1 = the child of the `unshare` process
   (`/proc/<unshare_pid>/task/<unshare_pid>/children`). Update state → `running`, `started` event.
7. **Foreground**: minibox installs a no-op `INT` handler and waits. Ctrl-C therefore reaches the
   container, not minibox (a handler, not "ignore", because ignored signals are inherited across
   exec). Exit code of unshare = exit code of the command (127 if not found; 128+N if killed by
   signal N).
   **Detached (`-d`)**: `setsid -f minibox __shim <id> </dev/null >>logs/<id>.log 2>&1` — the
   shim runs `_run_launch` in its own session and waits instead; `run -d` polls the state until
   it leaves `created`, then prints the ID.
8. **Finalize** (`_run_finalize`, idempotent, under the lock): unmount `merged`, then status ←
   `oom_killed` if `memory.events` `oom_kill` > 0, else `stopped` if `stop_requested`, else
   `exited`; `pid` ← null, `exit_code`, `finished_at`. Keep `upper/` and the (empty) cgroup until
   `rm` (the changes can be inspected; the OOM counters stay readable).
9. **Rollback**: an `ERR`/`EXIT` trap during prepare unmounts, deletes the overlay dir, removes
   the cgroup and the state file.

## 6. Lifecycle commands

| Command | Mechanism |
|---|---|
| `ps [-a]` | list state files; if container PID *and* `monitor_pid` are dead, finalize (exit code unknown); CPU % from two `cpu.stat` samples 0.25 s apart; MEM/PIDS from `memory.current`/`pids.current` vs max |
| `exec <id> <cmd>` | `env -i ... sh -c 'echo $$ > cgroup.procs; exec nsenter --target <pid> --pid --mount --uts --ipc [--net] --root --wd -- <cmd>'` (join cgroup first); refused unless `running` |
| `stop [-t secs] <id...>` | `stop_requested=true`; thaw if paused; `SIGTERM` to PID 1; after `secs` (default 10) `cgroup.kill` + `SIGKILL`; wait for the shim to finalize (or finalize itself) |
| `pause` / `resume` | write `1`/`0` to `cgroup.freeze`; wait for `cgroup.events` `frozen` |
| `logs [-f] <id>` | `cat` / `tail -f --pid=<container pid>` of `logs/<id>.log` (detached only) |
| `rm [-f] <id...>` | must be stopped (or `-f` → stop with timeout 0); umount, delete overlay, `rmdir` cgroup, delete log + state |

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

- Textual 8.2 app, refresh every 1 s, **read-only**. Installed into `/opt/minibox-dash/venv`,
  linked as `/usr/local/bin/minibox-dash`. Structure:
  - `collectors.py` — pure functions returning dataclasses (`ContainerInfo`, `Usage`, `Isolation`,
    `Event`, `ProcNode`), plus `process_tree` and `list_images`.
  - `model.py` — `Monitor.poll()` → `Row` per container: CPU % from successive samples, 2-min
    history, trip latch (`oom_kill` / `pids.events max` above the acknowledged count).
  - `widgets/` — `ScheduleTable` (container table, load/rating cells), `CircuitPanel` (block-figure
    readings, `TraceGraph` CPU trace with `cpu.max` rating line, `LimitBar` memory/PIDs),
    `ProcessPanel` (tree under the schedule), `IsolationPanel`, `EventsPanel`.
  - `actions.py` — the only way the dashboard changes anything: `run_cli` runs `minibox <args>`
    (binary from `$MINIBOX_BIN` or `PATH`, `MINIBOX_ROOT` = the state dir shown); `run_args` builds
    `run -d …` from the form; `PRESETS` = demo workloads with their limits.
  - `screens.py` — modal screens: `ConfirmScreen` (stop/remove), `NewContainerScreen`, `LogScreen`.
  - `app.py` — layout + key bindings: `n` new, `s` stop (`-t 5`), `p` pause, `r` resume, `e` exec
    (suspends the app, runs `minibox exec <id> /bin/sh` in the terminal), `l` logs, `d` remove
    (`rm -f`), `a` acknowledge trip, `q` quit. CLI calls run in a worker thread; `check_action`
    greys out keys that don't fit the selected container's state; keys are off while a dialog is
    open.
  - `theme.py` + `app.tcss` — the *Panel Schedule* theme and all styling; widgets hold no colours.
    The visual system is recorded in `DESIGN.md` at the repository root.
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
