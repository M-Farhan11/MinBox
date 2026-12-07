# MiniBox — Roadmap

Duration: **3 weeks** (per proposal dated 23 Nov 2026). Work starts 7 Dec 2026.
Detailed tasks live in [PHASES.md](PHASES.md); this file is the calendar and the scope ledger.

## Timeline

| Week | Dates | Phases | Milestone (demo-able) |
|---|---|---|---|
| 1 | 7 – 13 Dec | 0, 1, 2, 3 | Isolated container running with enforced CPU, memory and PID limits |
| 2 | 14 – 20 Dec | 4, 5 | Working CLI (full lifecycle) and core dashboard with live graphs |
| 3 | 21 – 27 Dec | 6, 7*, 8, 9 | Final system, tests, report, rehearsed live demo |

\* Phase 7 (networking) is optional — only if Phases 4–6 are solid by mid-week 3.

## Milestones

- **M1 — "It's a container"** (end of Phase 2): PID 1 inside, own hostname, CoW filesystem.
- **M2 — "The kernel says no"** (end of Phase 3): CPU capped, OOM kill, fork bomb contained.
- **M3 — "Usable tool"** (end of Phase 4): run -d / ps / exec / stop / pause / logs / rm.
- **M4 — "You can see it"** (end of Phase 6): dashboard drives a full demo.
- **M5 — "Ship"** (end of Phase 9): fresh-VM install, tests green, report + viva guide done.

## Priorities if time runs short

1. Must: run + namespaces + overlay + cgroup limits + ps/stop/rm + basic dashboard (table + usage).
2. Should: exec, pause/resume, logs, isolation panel, process tree, events.
3. Could: dashboard actions & new-container form, networking, UI redesign.

## Scope decisions

Record any deviation from the proposal here (date — decision — reason).

- 2026-12-07 — Added `jq` as a dependency — safe JSON handling in Bash; hand-built JSON is error-prone.
- 2026-12-07 — `memory.swap.max=0` set per container — otherwise memory spills into swap and the OOM demo is unreliable.
- 2026-12-07 — Added `image rm` (not in proposal) — needed to re-import images cleanly; trivial.
- 2026-12-07 — Container gets a private minimal `/dev` (tmpfs + safe nodes + new devpts) — Alpine rootfs ships an empty `/dev`; binding the host's `/dev` would expose host disks.
- 2026-12-07 — Hostname set via `/proc/sys/kernel/hostname` — the `hostname` tool rejects `_` in IDs like `mb_3f9a1c`.

## Risks

| Risk | Mitigation |
|---|---|
| Dev host is Windows | Develop in Ubuntu VM / WSL2; `.gitattributes` forces LF on scripts |
| WSL2 cgroup quirks | Final testing & demo on a real Ubuntu VM (cgroup v2 default) |
| Fork bomb / OOM harming host during demo | Always run under limits; test in VM snapshot first |
| Textual API changes | Pin version in `pyproject.toml` |
