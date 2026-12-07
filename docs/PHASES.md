# MiniBox — Phases

Each phase ends in something that **runs and can be demonstrated**. Tick boxes as work lands.
Status legend: ⬜ not started · 🟨 in progress · ✅ done

| # | Phase | Status | Week |
|---|---|---|---|
| 0 | Project bootstrap | ✅ | 1 |
| 1 | Foundations: CLI, images, state | ✅ | 1 |
| 2 | Isolation: overlayfs + namespaces + chroot | ✅ | 1 |
| 3 | Resource limits: cgroups v2 | ⬜ | 1 |
| 4 | Lifecycle commands | ⬜ | 2 |
| 5 | Dashboard core | ⬜ | 2 |
| 6 | Dashboard advanced + actions | ⬜ | 3 |
| 7 | Networking (optional) | ⬜ | 3 |
| 8 | Testing, hardening, UI polish | ⬜ | 3 |
| 9 | Report, demo, viva prep | ⬜ | 3 |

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

## Phase 3 — Resource limits

- [ ] `cg_init`: enable `+cpu +memory +pids` in root and `minibox/` `cgroup.subtree_control`
- [ ] `cg_create`, `cg_set_limits` (`cpu.max`, `memory.max`, `memory.swap.max=0`, `pids.max`), `cg_add_pid`
- [ ] Join cgroup **before** unshare so all descendants inherit
- [ ] `cg_usage` (cpu usage_usec, memory.current, pids.current, oom_kill count, throttled)
- [ ] Detect OOM-kill → status `oom_killed` + event
- [ ] Demo scripts: `cpu_hog.sh`, `mem_hog.sh`, `fork_bomb.sh` — verify each limit holds, host stays responsive
- [ ] REVIEW.md: cgroups v2, CPU scheduling quota, memory + OOM killer, pids/fork bomb

**Exit:** CPU hog capped at 50 %, mem hog OOM-killed at limit, fork bomb stops at pids.max.

## Phase 4 — Lifecycle

- [ ] `run -d` (detached via `setsid`, logs to file), prints ID
- [ ] `ps` / `ps -a` table with live status + usage
- [ ] `exec` via `nsenter` + join cgroup
- [ ] `stop` (SIGTERM → timeout → `cgroup.kill`/SIGKILL)
- [ ] `pause` / `resume` via `cgroup.freeze`
- [ ] `logs [-f]`
- [ ] `rm [-f]` full cleanup (umount, rmdir cgroup, overlay, state)
- [ ] Concurrency test: parallel `run -d` ×10 → state consistent
- [ ] REVIEW.md: signals & process states, freezer, synchronization

**Exit:** full lifecycle on 3 detached containers without leaks (no stray mounts/cgroups).

## Phase 5 — Dashboard core

- [ ] `pyproject.toml`, venv, `minibox-dash` entry point
- [ ] `collectors.py`: containers from state, usage from cgroup, isolation from `/proc/<pid>/ns`
- [ ] Container table (ID, status, CPU, MEM, PIDS), 1 s refresh
- [ ] Usage panel: CPU sparkline with limit line, memory bar, pids bar
- [ ] Isolation panel: host vs container PID, hostname, namespace inode IDs
- [ ] pytest for collectors with fake `/sys/fs/cgroup` + `/proc` fixtures
- [ ] REVIEW.md: how the dashboard reads kernel data

**Exit:** dashboard shows live data for running containers.

## Phase 6 — Dashboard advanced

- [ ] Process tree (inside PID / host PID via `NSpid`)
- [ ] Events log (tail `events.log`, OOM highlighted)
- [ ] Key actions: s/p/r/e/n/q → call `minibox`; confirmations; error toasts
- [ ] "New container" form (image, cmd, limits)

**Exit:** a demo can be driven entirely from the dashboard.

## Phase 7 — Networking (optional)

- [ ] `mb0` bridge + NAT, IP allocation under lock
- [ ] `run --net`: veth pair, move into netns, `eth0` + IP + route
- [ ] Cleanup on stop/rm
- [ ] Demo: container pings host and another container; `ip a` isolated
- [ ] REVIEW.md: network namespaces, veth, bridge, NAT

## Phase 8 — Testing, hardening, UI polish

- [ ] bats suite for every command (incl. error paths), run as root in VM
- [ ] pytest coverage for collectors
- [ ] shellcheck clean
- [ ] Leak check script: no stale mounts / cgroups / state after `rm`
- [ ] Dashboard visual redesign with design skill (impeccable / unslop) — `app.tcss` + layout
- [ ] Fresh-VM install test via `install.sh`

## Phase 9 — Report, demo, viva

- [ ] `docs/REVIEW.md` complete — every feature, code pointer, Q&A
- [ ] Demo script (`docs/TESTING.md` §Demo) rehearsed end-to-end, timed
- [ ] Final report (OS concept per feature, screenshots, test results)
- [ ] Screenshots / recording of dashboard
