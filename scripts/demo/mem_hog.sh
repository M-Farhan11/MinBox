#!/bin/sh
# mem_hog.sh [step_MB] [max_MB] — allocate memory step by step (default 4 MiB per step) and never
# free it. With max_MB it stops there and holds the memory; without, only a limit ends it.
# With `--mem 64M` the kernel's OOM killer ends the container once memory.max is reached:
# minibox then shows status oom_killed, and memory.events counts oom_kill.
# Each step stores a fresh copy of a <step> MiB string in a new variable (block_0, block_4, ...).
step="${1:-4}"
max="${2:-0}"
# shellcheck disable=SC2034  # used through eval below
chunk="$(head -c $((step * 1024 * 1024)) /dev/zero | tr '\0' 'x')"
total=0
while :; do
    eval "block_$total=\$chunk"
    total=$((total + step))
    echo "mem_hog: holding ~${total} MiB"
    if [ "$max" -gt 0 ] && [ "$total" -ge "$max" ]; then
        while :; do sleep 3600; done
    fi
    sleep 0.1
done
