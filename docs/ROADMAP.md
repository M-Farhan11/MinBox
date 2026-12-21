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
- 2026-12-07 — Container PID 1 joins its cgroup (in `container-init.sh`) instead of the launcher joining before `unshare` — same inheritance guarantee, but the supervisor stays outside the cgroup, so `cgroup.procs` is exactly the container and a group OOM kill can't take the supervisor.
- 2026-12-07 — `memory.oom.group=1` — on OOM the whole container dies (clean `oom_killed`), not one random process.
- 2026-12-07 — Detached containers use a per-container "shim" (`setsid`) instead of a daemon — no long-running service needed; it reaps the container and records the exit.
- 2026-12-07 — Demo workloads bind-mounted read-only at `/demo` in every container — lets the demo run them without copying files into images.
- 2026-12-07 — Phase 4 finished in week 1 (ahead of plan).
- 2026-12-07 — Dashboard visual design done at the start of Phase 5 (not "later") using the impeccable skill; direction "Panel Schedule" chosen by the user. Proposal mockup (Figure 2) treated as a sketch, content kept, layout redesigned.
- 2026-12-07 — Textual pinned to `>=8.2,<9` (was `<2`; Textual 8 is current). Dashboard installed into its own venv `/opt/minibox-dash/venv` by `install.sh`.
- 2026-12-07 — Events panel and a "trip latch" (OOM kill / pids.max refusals stay highlighted until `a` acknowledges) added in Phase 5; process tree and stop/pause/exec/new actions remain Phase 6.
- 2026-12-07 — Phase 5 finished in week 1 (ahead of plan).
- 2026-12-07 — Dashboard gets `l` (logs viewer) and `d` (remove, `rm -f`) on top of the planned s/p/r/e/n — needed so a demo can be driven entirely from the dashboard, including cleanup. Stop from the dashboard uses `-t 5` (CLI default 10 s) to keep the demo moving.
- 2026-12-07 — Process tree placed under the schedule (left column) rather than as a separate tab — the isolation/events row stays as it was.
- 2026-12-07 — Phase 6 finished in week 1 (ahead of plan).
- 2026-12-07 — Networking: FIFO handshake so the user's command never starts before `eth0` is configured; DNS via a bind-mounted `resolv.conf` (not in the proposal, needed for `wget`/`nslookup` in the demo). Bridge/subnet overridable (`MINIBOX_BRIDGE`, `MINIBOX_NET_PREFIX`) so tests don't touch `mb0`.
- 2026-12-07 — `running` now means "PID 1 has chrooted" (`_wait_in_rootfs`) — fixes a start-up race found by the Phase 7 test run.
- 2026-12-07 — Phase 7 (optional) done in week 1 (ahead of plan).
- 2026-12-21 — Hardening added (capabilities, `no_new_privs`, seccomp, `pivot_root` instead of the proposal's `chroot`) — container root could otherwise escape to the host's file system.
- 2026-12-21 — `--cpu-weight` added — `cpu.weight` is listed in the proposal's concept table.
- 2026-12-21 — Beyond the proposal: `diff`/`commit`, volumes, `--no-net`, `judge`, `explain`, web control panel (`minibox-ui`, adds `aiohttp`).

## Risks

| Risk | Mitigation |
|---|---|
| Dev host is Windows | Develop in Ubuntu VM / WSL2; `.gitattributes` forces LF on scripts |
| WSL2 cgroup quirks | Final testing & demo on a real Ubuntu VM (cgroup v2 default) |
| Fork bomb / OOM harming host during demo | Always run under limits; test in VM snapshot first |
| Textual API changes | Pin version in `pyproject.toml` |
