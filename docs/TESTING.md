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
cd dashboard && pytest ../tests/py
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
| `int_run.bats` | 11 | PID 1, private /proc, hostname, ns inodes differ, exit codes, 127, CoW + whiteout, clean image per container, /dev, events, no leaked mounts |

Last run: 28/28 passing (WSL2 Ubuntu 26.04, kernel 6.18, 2026-12-07).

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
