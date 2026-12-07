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
shellcheck bin/minibox lib/*.sh scripts/*.sh
bats tests/bats/unit_*.bats
sudo bats tests/bats/int_*.bats
cd dashboard && pytest ../tests/py
```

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
