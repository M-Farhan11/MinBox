#!/usr/bin/env bash
# run.sh — start a container: overlayfs root → cgroup → unshare (namespaces) → chroot.
# OS concepts: process creation (fork/exec), PID/mount/UTS/IPC namespaces, file systems.
# See docs/DESIGN.md §5 for the exact sequence.

run_container() { not_implemented "run" "Phase 2"; }
