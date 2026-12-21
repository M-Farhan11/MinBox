# MiniBox

**A lightweight container engine with a live kernel dashboard** — built from scratch in Bash on
top of raw Linux kernel features, with a terminal dashboard and a web control panel.

> Operating Systems (CSC322) — Semester Final Project

```bash
sudo minibox image import alpine ./alpine-minirootfs.tar.gz
sudo minibox run --cpu 0.5 --mem 128M --pids 50 alpine /bin/sh
sudo minibox-dash     # live terminal dashboard
sudo minibox-ui       # web control panel
```

## What it does

- Runs any program in its own **PID, mount, UTS and IPC namespaces** (optional network namespace).
- Enforces hard **CPU, memory and process-count limits** with **cgroups v2**
  (`cpu.max`, `memory.max`, `pids.max`), plus proportional CPU shares (`cpu.weight`).
- Gives each container a **copy-on-write root file system** via **overlayfs** + `pivot_root`;
  `diff` lists its changes and `commit` saves them as a new image.
- Removes privileges a container does not need: **capabilities**, `no_new_privs`, **seccomp**.
- Grades untrusted C, Python and shell programs from kernel evidence (`minibox judge`).
- Describes any container in plain English, with proof (`minibox explain`).
- Keeps container state in JSON, protected by **`flock`** against concurrent commands.
- Shows everything live in a keyboard-driven **terminal dashboard**: usage vs. limits, host-vs-
  container isolation, process tree and kernel events (e.g. OOM kills).

No Docker, no container libraries — just `unshare`, `mount`, `pivot_root`, and `/sys/fs/cgroup`.

## Status

All planned features are built. Remaining: the test on a fresh VM and the final report. See [docs/PHASES.md](docs/PHASES.md) for progress and
[docs/ROADMAP.md](docs/ROADMAP.md) for the timeline.

## Documentation

| Doc | Contents |
|---|---|
| [viva/Architecture.md](viva/Architecture.md) | Short overview: layers, modules, how a container starts |
| [viva/features.md](viva/features.md) | Every feature, its command and its kernel mechanism |
| [viva/dependencies.md](viva/dependencies.md) | What MiniBox needs and why |
| [viva/userflow.md](viva/userflow.md) | Using MiniBox from installation to clean-up |
| [docs/vivaprep.docx](docs/vivaprep.docx) | Viva questions and answers, divided between the members |
| [docs/DESIGN.md](docs/DESIGN.md) | Architecture, module responsibilities, run sequence, state format |
| [docs/PHASES.md](docs/PHASES.md) | Phase-by-phase task checklist |
| [docs/ROADMAP.md](docs/ROADMAP.md) | 3-week timeline, milestones, scope decisions |
| [docs/REVIEW.md](docs/REVIEW.md) | Viva guide: how each feature works and why |
| [docs/SETUP.md](docs/SETUP.md) | Setting up the Ubuntu VM / WSL2 dev environment |
| [docs/TESTING.md](docs/TESTING.md) | Test strategy and demo scenarios |

## Requirements

Ubuntu 22.04 / 24.04 (cgroup v2), Bash 5, util-linux, jq, perl, iproute2, iptables, Python 3.10+. Root access.
The seccomp filter also needs x86_64 and util-linux 2.41 or newer.
