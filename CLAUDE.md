# CLAUDE.md — Working agreement for MiniBox

Guidance for Claude (and any contributor) working in this repository. Read this first, every session.

## What this project is

**MiniBox** — a lightweight container engine written from scratch in **Bash**, using Linux kernel
features directly (namespaces, cgroups v2, overlayfs, chroot), plus a live **Python + Textual**
terminal dashboard that shows real kernel data about each container.

Course: Operating Systems (CSC322), semester final project. The original proposal is
`docs/proposal/MiniBox_OS_Project_Proposal.docx`. **The proposal is the contract** — scope changes
must be noted in `docs/ROADMAP.md` under "Scope decisions".

## Where things live

| Path | Purpose |
|---|---|
| `bin/minibox` | CLI entry point. Parses the command, sources `lib/*.sh`, dispatches. |
| `lib/common.sh` | Shared helpers: logging, `die`, `require_root`, paths, ID generation. |
| `lib/image.sh` | `image import`, `images`, `image rm` |
| `lib/state.sh` | Container state JSON, guarded by `flock` |
| `lib/cgroup.sh` | cgroup v2 create/limit/usage/freeze/kill |
| `lib/run.sh` | overlayfs + `unshare` — starting containers |
| `lib/container-init.sh` | Runs inside the new namespaces: hostname, private `/dev`, volumes, root switch, exec |
| `lib/harden.sh` | Capabilities, `no_new_privs`, seccomp, `pivot_root` |
| `lib/lifecycle.sh` | `ps`, `exec`, `stop`, `pause`, `resume`, `logs`, `rm` |
| `lib/net.sh` | Optional: bridge + veth + network namespace |
| `lib/commit.sh`, `lib/judge.sh`, `lib/explain.sh` | `diff`/`commit`, `judge`, `explain` |
| `dashboard/` | Python package `minibox_dash` (Textual TUI) and `minibox_ui` (web panel). **Read-only** on the kernel. |
| `scripts/` | `install.sh`, `uninstall.sh`, demo workloads |
| `tests/bats/` | Bash tests (bats-core) |
| `tests/py/` | Dashboard tests (pytest) |
| `docs/` | All project documentation (see below) |

## Docs — keep them current

| File | Update when |
|---|---|
| `docs/PHASES.md` | Tick checkboxes as tasks finish; mark phase status. **Every working session.** |
| `docs/ROADMAP.md` | Timeline/milestone changes, scope decisions. |
| `docs/DESIGN.md` | Any change to architecture, file layout, state format, run sequence. |
| `docs/REVIEW.md` | **Every time a feature is built**: what it does, how it works, the kernel mechanism, the exact file/function, demo commands, likely viva questions. This is the viva study guide. |
| `docs/SETUP.md` | Environment/tooling changes. |
| `docs/TESTING.md` | New test suites or demo scenarios. |
| `viva/*.md`, `docs/vivaprep.docx` | Architecture, features, dependencies, user flow or viva answers change. |

A feature is not "done" until its `REVIEW.md` entry and `PHASES.md` checkbox are updated.

## Git workflow

- Single developer. **Work directly on `main`.** No branches/PRs unless the user creates them.
- Claude commits **and pushes** its own work after each meaningful, working step.
- Small, focused commits. Conventional-ish prefixes: `feat:`, `fix:`, `docs:`, `test:`, `chore:`, `refactor:`.
- Never commit rootfs tarballs, `/var/lib/minibox` data, venvs, or secrets (see `.gitignore`).

## Environment reality

- Development host is **Windows**; the engine only runs on **Linux** (Ubuntu 22.04/24.04 VM, or
  WSL2 Ubuntu for quick checks). Run and test engine code inside Linux, never claim it works
  without running it there.
- **Line endings:** shell scripts must be LF. `.gitattributes` enforces this — do not override it.
  A CRLF in a `.sh` file produces `$'\r': command not found`.
- Testing from this Windows host: `wsl -d Ubuntu -u root --cd "/mnt/d/University/5th Semester/Operating System/Final Project" -- bats tests/bats`
  (WSL root needs no password). Alpine tarball: `scripts/fetch-alpine.sh` → `images/` (gitignored).
- The engine needs **root** (`sudo minibox ...`). The dashboard also runs with sudo to read other
  processes' `/proc/<pid>/ns/*`.

## Bash conventions

- Every file starts with `#!/usr/bin/env bash` and (entry point only) `set -Eeuo pipefail`.
  Library files are sourced; they define functions only — no top-level side effects.
- Function names are namespaced by module: `image_import`, `cg_set_limits`, `state_write`, …
- Use `local` for all function variables. Quote every expansion (`"$var"`).
- Errors go through `die "message"` (stderr, non-zero exit). Info through `log_info`.
- Must pass `shellcheck`. Keep functions short and commented with the **OS concept** they use —
  the code is read in the viva.
- JSON is read/written with `jq` only; never hand-build JSON with string concatenation.
- Any read-modify-write of shared state happens inside `state_lock` (flock).

## Python conventions

- Python 3.10+, Textual. Code in `dashboard/minibox_dash/`.
- **Collectors** (pure functions reading `/proc`, `/sys/fs/cgroup`, state JSON) are separate from
  **widgets**. Collectors are unit-tested with fake directory trees.
- The dashboard never writes to cgroups/state. Actions (stop/pause/…) shell out to `minibox`.

## Frontend / UI

The dashboard's visual design will be done later with a dedicated design skill
(`impeccable` / similar). Until then: build functional, cleanly-structured widgets with styles in
`dashboard/minibox_dash/app.tcss` so restyling doesn't touch logic. Do not spend effort polishing
visuals in early phases.

## Definition of done (per task)

1. Code works when run in Linux (state the command you ran).
2. shellcheck / tests pass where applicable.
3. `docs/PHASES.md` ticked, `docs/REVIEW.md` updated if it's a feature.
4. Committed and pushed to `main`.
