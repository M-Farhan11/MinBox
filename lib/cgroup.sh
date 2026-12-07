#!/usr/bin/env bash
# cgroup.sh — per-container cgroup v2: limits (cpu.max, memory.max, pids.max), usage, freeze, kill.
# OS concepts: CPU scheduling (CFS bandwidth), memory management + OOM killer, resource protection.
# Implemented in Phase 3: cg_init, cg_create, cg_set_limits, cg_add_pid, cg_usage,
#                         cg_freeze, cg_kill, cg_remove.
