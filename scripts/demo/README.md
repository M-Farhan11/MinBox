# Demo workloads

Bind-mounted read-only at `/demo` inside every container (`lib/container-init.sh`):

- `cpu_hog.sh [workers]` — busy loop(s); shows `cpu.max` throttling.
  `sudo minibox run -d --cpu 0.5 alpine sh /demo/cpu_hog.sh 2`
- `mem_hog.sh [step_MB] [max_MB]` — allocates memory steadily; triggers the OOM killer at `memory.max`.
  `sudo minibox run --mem 64M alpine sh /demo/mem_hog.sh`
- `fork_bomb.sh [max]` — forks until refused; stopped by `pids.max`.
  `sudo minibox run -d --pids 20 alpine sh /demo/fork_bomb.sh`
