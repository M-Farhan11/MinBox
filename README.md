# MiniBox

**A lightweight container engine with a live kernel dashboard** — built from scratch in Bash on
top of raw Linux kernel features, with a Python/Textual terminal dashboard.

> Operating Systems (CSC322) — Semester Final Project

```bash
sudo minibox image import alpine ./alpine-minirootfs.tar.gz
sudo minibox run --cpu 0.5 --mem 128M --pids 50 alpine /bin/sh
sudo minibox-dash
```

## What it does

- Runs any program in its own **PID, mount, UTS and IPC namespaces** (optional network namespace).
- Enforces hard **CPU, memory and process-count limits** with **cgroups v2**
  (`cpu.max`, `memory.max`, `pids.max`).
- Gives each container a **copy-on-write root file system** via **overlayfs** + `chroot`.
- Keeps container state in JSON, protected by **`flock`** against concurrent commands.
- Shows everything live in a keyboard-driven **terminal dashboard**: usage vs. limits, host-vs-
  container isolation, process tree and kernel events (e.g. OOM kills).

No Docker, no container libraries — just `unshare`, `mount`, `chroot`, and `/sys/fs/cgroup`.

## Status

🚧 In development. See [docs/PHASES.md](docs/PHASES.md) for progress and
[docs/ROADMAP.md](docs/ROADMAP.md) for the timeline.

## Documentation

| Doc | Contents |
|---|---|
| [docs/DESIGN.md](docs/DESIGN.md) | Architecture, module responsibilities, run sequence, state format |
| [docs/PHASES.md](docs/PHASES.md) | Phase-by-phase task checklist |
| [docs/ROADMAP.md](docs/ROADMAP.md) | 3-week timeline, milestones, scope decisions |
| [docs/REVIEW.md](docs/REVIEW.md) | Viva guide: how each feature works and why |
| [docs/SETUP.md](docs/SETUP.md) | Setting up the Ubuntu VM / WSL2 dev environment |
| [docs/TESTING.md](docs/TESTING.md) | Test strategy and demo scenarios |

## Requirements

Ubuntu 22.04 / 24.04 (cgroup v2), Bash 5, util-linux, jq, iproute2, Python 3.10+. Root access.
