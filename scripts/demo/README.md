# Demo workloads

Copied into containers to demonstrate limits (Phase 3):

- `cpu_hog.sh` — busy loop; shows `cpu.max` throttling.
- `mem_hog.sh` — allocates memory steadily; triggers the OOM killer at `memory.max`.
- `fork_bomb.sh` — unbounded forking; stopped by `pids.max`.
