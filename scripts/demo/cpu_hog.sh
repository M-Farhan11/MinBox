#!/bin/sh
# cpu_hog.sh [workers] — burn CPU in <workers> busy loops (default 1).
# With `--cpu 0.5` the whole container is held at ~50 % of one core no matter how many workers
# run: cpu.max is a budget for the cgroup, not per process. Watch nr_throttled grow in cpu.stat.
n="${1:-1}"
i=1
while [ "$i" -lt "$n" ]; do
    ( while :; do :; done ) &
    i=$((i + 1))
done
echo "cpu_hog: $n busy loop(s) running"
while :; do :; done
