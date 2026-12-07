# Product

<!-- impeccable:product-schema 1 -->

## Platform

terminal

(Not web/iOS/Android: the only visual surface is a Textual TUI rendered in a Linux terminal emulator.
Character-cell layout, one monospace face chosen by the terminal, colours via truecolor/256-colour
escape codes. Styling lives in Textual TCSS plus a Textual theme.)

## Users

- **The developer (student) operating containers**: starts, inspects, pauses and stops containers
  while building and rehearsing; uses the dashboard as a working tool next to the `minibox` CLI.
- **A viva examiner watching a live demo**: has to read what the kernel is doing (a CPU cap holding,
  memory climbing to an OOM kill, a fork bomb hitting `pids.max`) at a glance, while the developer
  narrates.

Both matter equally (confirmed).

## Product Purpose

MiniBox is a from-scratch container engine in Bash (namespaces, cgroups v2, overlayfs, chroot). The
dashboard shows, from real kernel data and on one screen, how each container is isolated and how its
limits are being enforced. Success: an observer understands each OS concept by watching it happen,
without the developer opening files by hand.

## Positioning

Unlike `top` or `docker stats`, it shows usage **against the kernel limit that bounds it** and **what
the process is isolated from** (host vs container PID, hostname, namespace inode IDs), each value
tied to the kernel file it came from (`cpu.max`, `memory.max`, `pids.max`, `/proc/<pid>/ns/*`).

## Operating Context

- Ubuntu 22.04/24.04 VM (or WSL2), run with `sudo minibox-dash`, often over SSH. Terminal size and
  theme vary.
- Demo is shown either projected/screen-shared to a room or on a laptop screen beside an examiner;
  the design must hold up in both (confirmed).
- Demo scenarios: CPU hog under `cpu.max`, memory hog until OOM kill, fork bomb under `pids.max`,
  pause/resume via `cgroup.freeze`.

## Capabilities and Constraints

- Read-only on the kernel: reads `/proc`, `/sys/fs/cgroup`, `/var/lib/minibox` state JSON; refresh 1 s.
- Actions (stop, pause, resume, exec, new) shell out to the `minibox` CLI.
- Container statuses: `created | running | paused | stopped | oom_killed | exited`.
- Content (proposal contract): container list, live CPU/memory/PIDs usage vs limits, isolation view,
  process tree, events log, keyboard actions. Layout and look are open (confirmed); the proposal's
  Figure 2 mockup is a sketch, not binding.
- Python 3.10+, Textual `>=0.80,<2`. Keyboard-first.

## Evidence on Hand

- Proposal: `docs/proposal/MiniBox_OS_Project_Proposal.docx` (Figure 2 dashboard mockup, sample values).
- Real data comes from running containers; any screenshot or demo value is live, never invented.

## Product Principles

1. Every number on screen is shown next to the limit and kernel file that governs it.
2. Kernel events (OOM kill, freeze, limit hit) are the moments that matter; they must be unmissable.
3. Readable from across a room, usable up close: hierarchy over density.
4. Keyboard first; the CLI stays the single way state changes.
