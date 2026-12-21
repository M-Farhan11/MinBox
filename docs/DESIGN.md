# MiniBox — Design

This is the technical blueprint. Code should match this document; when they disagree, fix one of
them in the same commit.

## 1. Architecture

```
┌──────────────────────────┐   actions (shell out)   ┌──────────────────────────────┐
│  minibox CLI (Bash)      │◄────────────────────────│  minibox-dash, minibox-ui    │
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

Three layers: **user interface** (CLI, dashboard, web panel) → **engine** (Bash modules) → **kernel** (does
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
lib/container-init.sh       runs inside the new namespaces: hostname, private /dev, volumes, root switch, exec
lib/harden.sh               harden_prefix (capabilities, no_new_privs), harden_seccomp_filter, harden_proc,
                            harden_install_tools, harden_pivot_root
lib/lifecycle.sh            lc_ps, lc_exec, lc_stop, lc_pause, lc_resume, lc_logs, lc_rm
lib/net.sh                  (optional) net_init_bridge, net_setup, net_teardown
lib/commit.sh               ct_diff, ct_commit
lib/judge.sh                judge_main, judge_setup, _judge_run, _judge_verdict
lib/explain.sh              ct_explain
dashboard/minibox_dash/     Textual app: collectors.py (data), widgets/, app.py, app.tcss
dashboard/minibox_ui/       web control panel: server.py, commands.py, terminal.py, console.py, static/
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
  "limits": { "cpu": "0.5", "mem": "128M", "pids": 50, "cpu_weight": null },
  "cgroup": "/sys/fs/cgroup/minibox/mb_3f9a1c",
  "rootfs": "/var/lib/minibox/overlays/mb_3f9a1c/merged",
  "detached": true,
  "net": null,                    // run --net: {"ip": "10.88.0.2", "prefix": 16,
                                  //   "gateway": "10.88.0.1", "bridge": "mb0", "veth": "mbv3f9a1c"}
  "isolated_net": false,          // run --no-net
  "binds": [],                    // run -v: [{"src", "dst", "mode"}]
  "stop_requested": false,        // set by `stop` → final status "stopped" instead of "exited"
  "monitor_pid": 48190            // process that waits for the container (foreground run / shim)
}
```

### Event line (`events.log`)

```json
{"ts":"2026-12-07T21:40:12Z","id":"mb_a41d07","type":"oom_kill","msg":"memory.max 64M reached"}
```

Types: `created`, `network` (`run --net`), `started`, `stopped`, `paused`, `resumed`, `exited`,
`oom_kill`, `committed`, `removed`; the dashboard adds `pids_max` lines it observes itself.
The engine writes all of them. `oom_kill` replaces `exited` when the container ends with
`memory.events` `oom_kill` > 0 (recorded once, by `_run_finalize`).

## 4. IDs and naming

- Container ID: `mb_` + 6 hex chars from `/dev/urandom` (e.g. `mb_3f9a1c`). Also used as hostname.
- Commands accept a unique ID prefix (`mb_3f` → `mb_3f9a1c`).
- cgroup path: `/sys/fs/cgroup/minibox/<id>`.

## 5. The `run` sequence (core of the project)

`minibox run [-d] [--cpu N] [--cpu-weight N] [--mem SIZE] [--pids N] [--net | --no-net] [-v SRC:DST[:ro]] <image> <cmd...>`

1. **Validate**: root, image exists, limits parse. Generate ID.
2. **Filesystem (overlayfs)**:
   `mount -t overlay overlay -o lowerdir=<image rootfs>,upperdir=<upper>,workdir=<work> <merged>`
   The image is never modified; all writes land in `upper/`.
3. **cgroup** (`cg_init` enables `+cpu +memory +pids` in root and `minibox/` subtree_control):
   `mkdir /sys/fs/cgroup/minibox/<id>`, then write
   - `cpu.max` ← `"$((cpu*100000)) 100000"` (quota/period in µs; `0.5` → `50000 100000`)
   - `memory.max` ← bytes; `memory.swap.max` ← `0` (so the OOM killer actually fires)
   - `cpu.weight` ← 1..10000 (`--cpu-weight`)
   - `pids.max` ← N; `memory.oom.group` ← `1` (OOM kills the whole container)
   Every container gets a cgroup, with or without limits (usage, freeze, kill need it).
4. **State**: `containers/<id>.json` with `status: created` is written under the lock *first*
   (step 1, reserving the ID); with `--net`, `net_alloc` claims the lowest free IP in the same
   critical section. Steps 2–3 run in `_run_prepare` with an `ERR`/`EXIT` rollback trap; with
   `--net`, `net_init_bridge` then makes sure bridge `mb0`, `ip_forward` and the NAT rules exist.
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
   - bind-mounts `scripts/demo` read-only at `/demo` (demo workloads), then the
     volumes (`-v`) with `nosuid,nodev`,
   - (`--net`) blocks on the FIFO `overlays/<id>/net.sync` (opened read-write, `read -t 30`) until
     the host writes `ok`, then bind-mounts `overlays/<id>/resolv.conf` at `/etc/resolv.conf`,
   - makes `/proc/sys` and similar read-only, then `pivot_root`s into `<merged>` and unmounts the
     host's old root (`lib/harden.sh`),
   - clears the environment and `exec`s `setpriv` (capabilities, `no_new_privs`, seccomp), which
     `exec`s the command. PID stays 1.
6. **Record PID**: host PID of container PID 1 = the child of the `unshare` process
   (`/proc/<unshare_pid>/task/<unshare_pid>/children`).
   **Network** (`--net`, `_run_release_net` → `net_setup`): veth pair `mbv<hex>`/`mbc<hex>`, move
   `mbc…` into the container's netns (`ip link set … netns <pid>`), attach `mbv…` to `mb0`, then
   via `nsenter --net`: `lo` up, rename to `eth0`, address `/16`, default route via `10.88.0.1`.
   Write `ok` (or `fail`) into the FIFO; `network` event.
   **Ready**: wait until `/proc/<pid>/root` has the overlay's device:inode (`_wait_in_rootfs`,
   i.e. PID 1 has switched root). Only then state → `running`, `started` event — so `run -d` never
   returns a container whose `exec` would still land in the host's filesystem.
7. **Foreground**: minibox installs a no-op `INT` handler and waits. Ctrl-C therefore reaches the
   container, not minibox (a handler, not "ignore", because ignored signals are inherited across
   exec). Exit code of unshare = exit code of the command (127 if not found; 128+N if killed by
   signal N).
   **Detached (`-d`)**: `setsid -f minibox __shim <id> </dev/null >>logs/<id>.log 2>&1` — the
   shim runs `_run_launch` in its own session and waits instead; `run -d` polls the state until
   it leaves `created`, then prints the ID.
8. **Finalize** (`_run_finalize`, idempotent, under the lock): unmount `merged`, then status ←
   `oom_killed` if `memory.events` `oom_kill` > 0, else `stopped` if `stop_requested`, else
   `exited`; `pid` ← null, `exit_code`, `finished_at`; `net_teardown` deletes the host veth if it
   still exists (normally the kernel already did: the netns died with its last process, taking
   the inner end and so the pair). Keep `upper/` and the (empty) cgroup until
   `rm` (the changes can be inspected; the OOM counters stay readable).
9. **Rollback**: an `ERR`/`EXIT` trap during prepare unmounts, deletes the overlay dir, removes
   the cgroup and the state file.

## 6. Lifecycle commands

| Command | Mechanism |
|---|---|
| `ps [-a]` | list state files; if container PID *and* `monitor_pid` are dead, finalize (exit code unknown); CPU % from two `cpu.stat` samples 0.25 s apart; MEM/PIDS from `memory.current`/`pids.current` vs max |
| `exec <id> <cmd>` | `env -i ... sh -c 'echo $$ > cgroup.procs; exec nsenter --target <pid> --pid --mount --uts --ipc [--net] --root --wd -- setpriv ... <cmd>'` (join cgroup first, drop the same privileges); refused unless `running` |
| `stop [-t secs] <id...>` | `stop_requested=true`; thaw if paused; `SIGTERM` to PID 1; after `secs` (default 10) `cgroup.kill` + `SIGKILL`; wait for the shim to finalize (or finalize itself) |
| `pause` / `resume` | write `1`/`0` to `cgroup.freeze`; wait for `cgroup.events` `frozen` |
| `logs [-f] <id>` | `cat` / `tail -f --pid=<container pid>` of `logs/<id>.log` (detached only) |
| `diff <id>` | list `upper/`: added, changed, deleted (whiteout) |
| `commit <id> <image>` | freeze if running, copy `merged/` to a temp dir, rename into `images/` |
| `explain <id>` | print namespaces, limits, files and privileges with the kernel file of each |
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

## 10. Networking (optional, Phase 7) — `lib/net.sh`

- Without `--net` the container shares the host's network namespace (like `--net=host`).
- Bridge `mb0` 10.88.0.1/16 (created on first `run --net`, kept afterwards like `docker0`);
  `ip_forward=1`; iptables rules tagged `-m comment --comment minibox:mb0`:
  `nat POSTROUTING -s 10.88.0.0/16 ! -o mb0 -j MASQUERADE`, `filter FORWARD -i/-o mb0 -j ACCEPT`.
- Per container: veth pair, host end `mbv<hex>` on `mb0`, inner end renamed `eth0` with
  `10.88.x.y/16`, default route via 10.88.0.1; DNS = host nameservers (loopback stubs such as
  systemd-resolved's 127.0.0.53 replaced by 1.1.1.1), bind-mounted read-only.
- IP allocation (`net_alloc`): lowest address not used by a created/running/paused container,
  claimed under `state_lock` together with the container's creation. A stopped container's
  address is free again (it stays in its state file as history).
- Start-up ordering: the netns exists only after `unshare`, but user code must not run before the
  network is up → FIFO handshake (step 5/6 above).
- `exec` always enters the net namespace too (`nsenter --net`); for a non-`--net` container that is
  the host's own namespace, so nothing changes.
- Cleanup: finalize/`rm` call `net_teardown`; `net_destroy` removes the bridge and tagged rules
  (used by `tests/bats/int_net.bats`, which runs on its own `mbtest0` / 10.99.0.0/16 via
  `MINIBOX_BRIDGE` / `MINIBOX_NET_PREFIX`).

## 11. Web control panel: `dashboard/minibox_ui/`

- aiohttp server on 127.0.0.1:8090, run as root. Reads with the dashboard's collectors; every change
  runs the `minibox` CLI (`actions.run_cli`), so state still has one writer.
- `server.py` `guard`: random key per start (cookie), `Host` and `Origin` checks.
- `terminal.py`: one pty per browser terminal, connected by a WebSocket. `console.py`: a prompt that
  runs `minibox` commands only, never a shell.
- `commands.py`: form values to `run` arguments. The default is no network and no shared folders.
  Work that only stops at a limit is refused when that limit is not set.

## 12. Judge: `lib/judge.sh`

One fresh container per test: `--no-net`, one CPU, `/work` read-only, expected output kept outside.
The loop polls the cgroup every 50 ms and kills the container when a limit is passed. Set-up CPU time
(`overlays/<id>/setup_usec`) is subtracted. Verdict order: processes, memory, CPU time, wall clock,
output size, signal, exit code, output.

## 13. Error handling & cleanup

- `trap` on `ERR`/`EXIT` in `run` rolls back partial setup (umount, rmdir cgroup, delete state).
- Every module function returns non-zero on failure; `die` prints `minibox: error: ...`.
- `minibox` refuses to run without root and without cgroup v2 (`/sys/fs/cgroup/cgroup.controllers`).

## 14. Dependencies

bash ≥ 5, util-linux (`unshare`, `nsenter`, `mount`, `flock`, `setpriv`; ≥ 2.41 for seccomp), `jq`,
`perl` (`pivot_root`), `iproute2` + `iptables` (networking only), Python ≥ 3.10 + `textual` + `aiohttp`.
Details: [viva/dependencies.md](../viva/dependencies.md). Testing: `bats`, `pytest`,
`shellcheck`.
