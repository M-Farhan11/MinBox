# MiniBox — Phases

Each phase ends in something that **runs and can be demonstrated**. Tick boxes as work lands.
Status legend: ⬜ not started · 🟨 in progress · ✅ done

| # | Phase | Status | Week |
|---|---|---|---|
| 0 | Project bootstrap | ✅ | 1 |
| 1 | Foundations: CLI, images, state | ✅ | 1 |
| 2 | Isolation: overlayfs + namespaces + chroot | ✅ | 1 |
| 3 | Resource limits: cgroups v2 | ✅ | 1 |
| 4 | Lifecycle commands | ✅ | 1 |
| 5 | Dashboard core | ✅ | 1 |
| 6 | Dashboard advanced + actions | ✅ | 1 |
| 7 | Networking (optional) | ✅ | 1 |
| 8 | Testing, hardening, UI polish | 🟨 | 3 |
| 9 | Report, demo, viva prep | 🟨 | 3 |

---

## Phase 0 — Project bootstrap ✅

- [x] Read proposal, extract scope
- [x] Git repo, `.gitignore`, `.gitattributes` (LF for scripts), `.editorconfig`
- [x] Docs: README, CLAUDE, DESIGN, PHASES, ROADMAP, REVIEW, SETUP, TESTING
- [x] Skeleton: `bin/minibox`, `lib/*.sh` stubs, `dashboard/` package, `scripts/`, `tests/`
- [x] Pushed to GitHub (`origin` = github.com/M-Farhan11/MinBox)
- [x] WSL2 Ubuntu: cgroup v2 confirmed (cpu, memory, pids controllers present)
- [x] WSL2: jq, bats, shellcheck installed
- [ ] Ubuntu VM for final testing / demo

**Exit:** `bin/minibox --help` runs on Linux and lists commands.

## Phase 1 — Foundations ✅

- [x] `common.sh`: `log_info/warn`, `die`, `require_root`, `require_cgroup_v2`, `gen_id`, `parse_size` (`128M` → bytes), `human_size`, `now_iso` (ms precision)
- [x] CLI dispatch, exit codes, `run --help`
- [x] `state.sh`: `state_lock/unlock` (flock, re-entrant), `state_write` (atomic temp+mv), `state_get`, `state_update`, `state_list`, `resolve_id` (prefix match), `new_container_id`, `event_append`
- [x] `image.sh`: `image import <name> <tarball>` (temp dir + rename), `images`, `image rm` (refuses if in use)
- [x] `scripts/fetch-alpine.sh` downloads latest Alpine minirootfs + verifies sha256
- [x] `scripts/install.sh`: apt deps, kernel feature checks, symlink to `/usr/local/bin/minibox`, create `/var/lib/minibox` (cgroup controllers enabled by `cg_init` in Phase 3)
- [x] bats: `unit_common.bats`, `unit_state.bats` (incl. 25-process flock race test), `int_image.bats`
- [x] REVIEW.md: images, state & flock sections

**Exit:** ✅ `sudo minibox image import alpine images/alpine-minirootfs-3.25.0-x86_64.tar.gz && sudo minibox images` works (WSL2, 2026-12-07).

## Phase 2 — Isolation ✅

- [x] overlay mount/unmount helpers (lower=image, upper/work/merged per container)
- [x] `run` foreground: `unshare --pid --fork --mount --uts --ipc --mount-proc --kill-child` → `lib/container-init.sh` (hostname, private `/dev`) → `chroot` → exec
- [x] Capture host PID of container PID 1 (`/proc/<unshare>/task/*/children`); state `created → running → exited` with exit code
- [x] Rollback trap on setup failure; Ctrl-C passes to the container, not to minibox
- [x] Verified: PID 1, private /proc, hostname = ID, ns inodes differ (pid/mnt/uts/ipc), CoW + whiteouts, exit codes (incl. 127), no leaked mounts, interactive shell over a pty
- [x] bats: `int_run.bats` (11 tests)
- [x] REVIEW.md: namespaces, overlayfs, chroot, process creation

**Exit:** ✅ `sudo minibox run alpine /bin/sh` gives an isolated shell where `ps` shows only its processes.

## Phase 3 — Resource limits ✅

- [x] `cg_init`: enable `+cpu +memory +pids` in root and `minibox/` `cgroup.subtree_control`
- [x] `cg_create`, `cg_validate_limits`, `cg_set_limits` (`cpu.max`, `memory.max`, `memory.swap.max=0`, `pids.max`, `memory.oom.group=1`), `cg_add_pid`
- [x] Join cgroup before any user code runs — container PID 1 writes `0` to `cgroup.procs` in `container-init.sh` (launcher/shim stay outside the cgroup)
- [x] `cg_usage` (cpu usage_usec, throttling, memory.current/max, oom_kill, pids.current/max, pids.events, frozen)
- [x] Detect OOM-kill → status `oom_killed` + `oom_kill` event (`_run_finalize`)
- [x] Demo scripts: `cpu_hog.sh`, `mem_hog.sh`, `fork_bomb.sh` (bind-mounted at `/demo`) — each limit verified, host stays responsive
- [x] bats: `int_limits.bats` (7 tests)
- [x] REVIEW.md: cgroups v2, CPU scheduling quota, memory + OOM killer, pids/fork bomb

**Exit:** ✅ 2 busy loops under `--cpu 0.5` used 1012 ms CPU in 2000 ms; `mem_hog` under 64M
OOM-killed at ~52 MiB (exit 137, `oom_killed`); fork bomb held at 20/20 with host load 0.4
(WSL2, 2026-12-07).

## Phase 4 — Lifecycle ✅

- [x] `run -d` (shim via `setsid -f`, logs to file), prints ID; shim reaps the container and records the exit
- [x] `ps` / `ps -a` table with live status + usage (CPU %, MEM/limit, PIDS/limit); repairs status if container and shim died
- [x] `exec` via `nsenter` + join cgroup
- [x] `stop [-t]` (SIGTERM → timeout → `cgroup.kill`/SIGKILL; thaws a paused container first)
- [x] `pause` / `resume` via `cgroup.freeze`
- [x] `logs [-f]`
- [x] `rm [-f]` full cleanup (umount, rmdir cgroup, overlay, log, state)
- [x] Concurrency test: parallel `run -d` ×10 → state consistent
- [x] bats: `int_lifecycle.bats` (12 tests)
- [x] REVIEW.md: signals & process states, shim, freezer, exec/nsenter, synchronization

**Exit:** ✅ full lifecycle on detached containers with no stray mounts/cgroups after `rm`
(checked by tests + `ls /sys/fs/cgroup/minibox`, `findmnt`) — WSL2, 2026-12-07.

## Phase 5 — Dashboard core

- [x] Visual direction chosen with impeccable: **Panel Schedule** (see `DESIGN.md` at the root, `.impeccable/surfaces/`)
- [x] `pyproject.toml` (Textual 8.2), venv at `/opt/minibox-dash/venv`, `minibox-dash` entry point, installed by `scripts/install.sh`
- [x] `collectors.py`: containers from state, usage from cgroup, isolation from `/proc/<pid>/ns`, events
- [x] `model.py`: CPU % from successive samples, 2-min history, trip latch (OOM kill / pids.max) with acknowledge
- [x] Container table ("circuit schedule": load/rating per column), 1 s refresh
- [x] Usage panel: CPU trace with dashed `cpu.max` rating line, memory bar, pids bar, throttling note
- [x] Isolation panel: host vs container PID, hostname, 5 namespace inode IDs (shared ones marked)
- [x] Events panel (pulled forward from Phase 6, read-only): newest first; OOM kills and dashboard-observed pids.max refusals highlighted until acknowledged
- [x] pytest: collectors + model with fake `/sys/fs/cgroup` + `/proc` trees, headless app test (23 tests)
- [x] REVIEW.md: how the dashboard reads kernel data

**Exit:** dashboard shows live data for running containers.

## Phase 6 — Dashboard advanced ✅

- [x] Process tree (inside PID / host PID via `NSpid`): `read_processes` (cgroup.procs → `/proc/<pid>/stat|status|cmdline`), `process_tree`, `ProcessPanel` under the schedule
- [x] Events log (tail `events.log`, OOM highlighted) — done in Phase 5
- [x] Key actions: n/s/p/r/e/l/d/a/q → call `minibox` (`actions.py`, worker thread); keys greyed when they don't apply; confirmations for stop/remove; error toasts with the CLI's message
- [x] `e` exec: dashboard suspends, `minibox exec <id> /bin/sh` gets the terminal, dashboard resumes
- [x] `l` logs viewer (follows `logs/<id>.log`)
- [x] "New container" form (image, preset workload, command, cpu/mem/pids, `--net`)
- [x] pytest: process collector + tree, image list, CLI bridge (fake `minibox`), app actions end-to-end with a fake CLI, process panel (33 tests)
- [x] REVIEW.md: process tree, dashboard actions

**Exit:** ✅ in WSL2, from the dashboard only: new fork-bomb container (`--pids 12`) → tree showed
12 processes held at 12/12 → pause → resume → logs → stop → remove; no state, mount or cgroup
left (2026-12-07).

## Phase 7 — Networking (optional) ✅

- [x] `mb0` bridge + NAT (`net_init_bridge`, idempotent, tagged iptables rules), IP allocation under lock (`net_alloc`)
- [x] `run --net`: `unshare --net`, veth pair, move into netns, `eth0` + IP + route (`net_setup`); DNS via bind-mounted `resolv.conf`
- [x] FIFO handshake: user command starts only after the network is up
- [x] Fixed start-up race: `running` only once PID 1 has chrooted (`_wait_in_rootfs`)
- [x] `exec` enters the net namespace too; cleanup on stop/rm (`net_teardown`), `net_destroy` for tests
- [x] Dashboard: IP row in the isolation twin; `--net` checkbox in the new-container form
- [x] Demo: container pings host, another container and 8.8.8.8; `ip a` shows only `lo` + `eth0`
- [x] bats: `int_net.bats` (8 tests, own bridge `mbtest0` / 10.99.0.0/16)
- [x] REVIEW.md: network namespaces, veth, bridge, NAT, FIFO handshake

**Exit:** ✅ two `--net` containers: ping gateway, each other, 8.8.8.8, DNS lookup; host pings
them; veth gone after stop; full suite 56/56 twice in a row (WSL2, 2026-12-07).

## Phase 8 — Testing, hardening, UI polish

- [ ] bats suite for every command (incl. error paths), run as root in VM
- [x] pytest coverage for collectors
- [x] shellcheck clean (2026-12-21)
- [x] Hardening: capabilities, `no_new_privs`, seccomp, `pivot_root`, read-only `/proc/sys`
- [x] Extras: `--cpu-weight`, `diff`/`commit`, volumes, `--no-net`, `judge`, `explain`, web panel
- [x] Full suite in WSL2: bats 86/86, pytest 59/59 (2026-12-21)
- [ ] Leak check script: no stale mounts / cgroups / state after `rm`
- [ ] Dashboard visual redesign with design skill (impeccable / unslop) — `app.tcss` + layout
- [ ] Fresh-VM install test via `install.sh`

## Phase 9 — Report, demo, viva

- [x] `docs/REVIEW.md` complete — every feature, code pointer, Q&A
- [x] `viva/`: Architecture, features, dependencies, userflow
- [x] `docs/vivaprep.docx`: questions and answers, divided between the four members
- [ ] Demo script (`docs/TESTING.md` §Demo) rehearsed end-to-end, timed
- [ ] Final report (OS concept per feature, screenshots, test results)
- [ ] Screenshots / recording of dashboard
