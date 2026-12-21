# Testing

## Layers

| Layer | Tool | Where | Runs as |
|---|---|---|---|
| Static | `shellcheck` | `bin/`, `lib/`, `scripts/` | user |
| Unit (Bash helpers) | bats-core | `tests/bats/unit_*.bats` | user (`MINIBOX_ROOT` = temp dir) |
| Integration (engine) | bats-core | `tests/bats/int_*.bats` | **root**, in VM |
| Unit (collectors) | pytest | `tests/py/` | user, fake `/proc` & cgroup trees |
| Demo scenarios | manual / script | below | root, in VM |

```bash
shellcheck -x bin/minibox lib/*.sh scripts/*.sh     # uses .shellcheckrc
scripts/fetch-alpine.sh                             # once: integration tests need the tarball
sudo bats tests/bats                                # all suites; int_* skip if not root
cd dashboard && /opt/minibox-dash/venv/bin/python -m pytest   # dashboard tests
```

From the Windows host via WSL:

```powershell
wsl -d Ubuntu -u root --cd "/mnt/d/University/5th Semester/Operating System/Final Project" -- bats tests/bats
```

Every test uses its own `MINIBOX_ROOT` under the bats temp dir — tests never touch `/var/lib/minibox`.

### Current suites

| File | Tests | Covers |
|---|---|---|
| `unit_common.bats` | 6 | parse_size, human_size, gen_id, die, CLI help/version/unknown |
| `unit_state.bats` | 9 | state round trip, atomic write, update, list order, resolve_id, **25-process flock race**, re-entrant lock, events |
| `int_image.bats` | 2 | import/list/rm, rejects duplicates / bad names / non-rootfs |
| `int_run.bats` | 12 | PID 1, private /proc, hostname, ns inodes differ, exit codes, 127, CoW + whiteout, clean image per container, /dev, events, no leaked mounts, args passed through verbatim |
| `int_limits.bats` | 9 | **CPU shares 3:1 by weight**, limit files written, unlimited default, all processes in the cgroup, **CPU cap measured**, **OOM → oom_killed**, **fork bomb held at pids.max**, invalid limits rejected |
| `int_net.bats` | 8 | own netns with only `lo` + `eth0`, IP/route from state, container ↔ bridge ↔ container + host → container ping, veth on bridge + NAT rule + ip_forward, no `--net` = host netns, **command starts after the network is up**, **6 parallel `run --net` → distinct IPs**, veth removed on stop/rm + IP reused, DNS without loopback stubs. Runs on its own bridge `mbtest0` / 10.99.0.0/16 and removes it afterwards |
| `int_lifecycle.bats` | 12 | run -d + logs, detached exit code, ps/ps -a, exec (ns + cgroup + exit code), stop via SIGTERM, stop → SIGKILL fallback, pause/resume (no CPU while frozen), stop/rm of paused, logs -f, rm cleanup (state/overlay/log/cgroup/mount), ps repairs dead shim, **10 parallel run -d** |
| `int_harden.bats` | 8 | capabilities, no_new_privs, seccomp, read-only kernel settings, pivot_root, clean environment, exec restricted too, symlinked image refused |
| `int_commit.bats` | 5 | diff added/changed/deleted, commit of stopped and running containers, bad names |
| `int_volumes.bats` | 4 | shared folder and `:ro`, single file, bad volumes, `--no-net` |
| `int_judge.bats` | 8 | every verdict, solution cannot see answers or use the network, C and Python examples |
| `int_explain.bats` | 3 | running, unlimited and ended containers |

Container suites remove every container they created in `teardown_file` (`remove_all_containers`).

Dashboard (pytest, `tests/py/`, no root needed, fake trees under `tmp_path`):

| File | Tests | Covers |
|---|---|---|
| `test_smoke.py` | 1 | package imports |
| `test_collectors.py` | 13 | state list order + bad JSON skipped, every cgroup file parsed, `max` = unlimited, missing cgroup, CPU % from two samples, ns inodes + NSpid from fake `/proc`, dead process, events newest-first, byte formatting, **process list + tree** (zombie, `)` in comm, PID gone mid-read), image list |
| `test_actions.py` | 5 | `run -d` args from the form (shlex, limits, `--net`), presets valid, fake CLI success/error message, missing binary |
| `test_ui.py` | 13 | form → `run` arguments, work refused without a limit, key and origin checks, shell over a pty, fake CLI |
| `test_model.py` | 6 | CPU needs two samples + history, OOM trip latches → acknowledge → re-trips on next kill, pids trip (fork bomb), pids.max refusals logged once per burst, oom_killed with no cgroup, frozen = paused |
| `test_app.py` | 5 | headless Textual: rows shown, `a` acknowledges the selected trip; empty state; **actions end-to-end with a fake `minibox`** (resume greyed for a running container, stop confirm → `stop -t 5`, failing pause → error toast, new-container form → `run -d --mem 64M …`); process panel |

Phase 6 run: 33/33 passing (WSL2, 2026-12-07). Live check from the dashboard alone: new fork bomb
(`--pids 12`) → tree 12/12 → pause → resume → logs → stop → remove, nothing left behind.

Phase 5 run: 23/23 passing (WSL2, Python 3.14, Textual 8.2.8, 2026-12-07). Live check: three real
containers (CPU hog at `--cpu 0.5`, mem hog at `--mem 32M`, fork bomb at `--pids 30`) — dashboard
showed CPU held at 50 %, `OOM TRIP`, and `PIDS TRIP` with 11 refused forks.

**Last full run (WSL2 Ubuntu, 2026-12-21): bats 86/86, pytest 59/59 (some of the 43 test functions
run with several inputs), shellcheck clean.** Not yet run on a fresh Ubuntu VM.

Phase 7 run: 56/56 passing, twice in a row, no leftover cgroups, mounts, bridge or rules (WSL2
Ubuntu 26.04, kernel 6.18, 2026-12-07). The first full run after Phase 7 exposed a start-up race
(exec right after `run -d` could see the host's `/proc`); fixed with `_wait_in_rootfs`, and the
exec test now runs immediately after `run -d` on purpose.

## Integration checklist (per command)

- Happy path, bad arguments, unknown ID, ambiguous ID prefix, not root.
- After `rm`: no entry in `findmnt | grep minibox`, no dir in `/sys/fs/cgroup/minibox/`, no state file.

## Demo scenarios (draft — finalised in Phase 9)

1. **Isolation** — `run alpine /bin/sh`: `ps` (PID 1), `hostname`, `touch /x` then show it's in `upper/` only.
2. **CPU cap** — `run -d --cpu 0.5 alpine sh /demo/cpu_hog.sh` → dashboard ~50 %, `nr_throttled` rising.
3. **OOM** — `run -d --mem 64M alpine sh /demo/mem_hog.sh` → status `oom_killed`, red event.
4. **Fork bomb** — `run -d --pids 50 alpine sh /demo/fork_bomb.sh` → pids 50/50, host responsive.
5. **Lifecycle** — pause (CPU drops to 0, frozen), resume, exec, logs, stop, rm.
6. **Concurrency** — 10 parallel `run -d` → `ps` shows 10 consistent entries.
7. **Networking** — two `run -d --net` containers: `exec ip addr` (only lo + eth0), ping each
   other, ping 8.8.8.8; `ip link show master mb0` on the host; dashboard IP row.
