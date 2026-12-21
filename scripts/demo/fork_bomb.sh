#!/bin/sh
# fork_bomb.sh [max] — create processes until the kernel refuses (or <max> were created).
# Every round starts another `sleep` that never exits. Without a limit this would fill the host's
# process table; with `--pids 50` fork() fails with EAGAIN ("Resource temporarily unavailable")
# once the container has 50 tasks, pids.events "max" counts the refusals, and the host is fine.
# (`( cmd & )` instead of `cmd &`: in busybox sh a failed background fork would end the script.)
max="${1:-0}"
n=0
while [ "$max" -eq 0 ] || [ "$n" -lt "$max" ]; do
    if ( sleep 3600 & ) 2>/dev/null; then
        n=$((n + 1))
        echo "fork_bomb: $n processes"
    else
        echo "fork_bomb: fork() refused (EAGAIN) after $n processes — pids.max reached"
        sleep 1
    fi
done
