# MiniBox: Features

Every feature with the command that shows it and the kernel mechanism behind it.
`<id>` can be shortened to any unique prefix.

## Images

| Feature | Command | How it works |
|---|---|---|
| Import a base image | `sudo minibox image import alpine <tarball>` | Extracts to a temp directory, checks for `/bin/sh`, then renames into place |
| List / remove | `minibox images`, `sudo minibox image rm <name>` | Removal is refused while a container uses the image |
| See what changed | `sudo minibox diff <id>` | Lists the overlay's upper layer: `A` added, `C` changed, `D` deleted |
| Save as a new image | `sudo minibox commit <id> <name>` | Freezes the container, copies its merged file system, thaws it |

## Isolation

| Feature | Command or option | Kernel mechanism |
|---|---|---|
| Own process tree, program is PID 1 | `sudo minibox run alpine sh` | PID namespace |
| Own hostname (the container ID) | same | UTS namespace |
| Own mounts, private `/dev` and `/proc` | same | Mount namespace |
| Own shared memory and message queues | same | IPC namespace |
| Private copy-on-write file system | same | overlayfs + `pivot_root` |
| Own IP address and internet | `--net` | Network namespace, veth, bridge, NAT |
| No network at all | `--no-net` | Empty network namespace |
| Share a host folder | `-v /host/dir:/dir[:ro]` | Bind mount |

## Resource limits

| Option | Effect | Kernel file | When the limit is reached |
|---|---|---|---|
| `--cpu 0.5` | At most half a core | `cpu.max` | Throttled until the next 100 ms period |
| `--cpu-weight 200` | Bigger share of a busy CPU | `cpu.weight` | Not a cap: idle CPU is still free to use |
| `--mem 64M` | Hard memory limit | `memory.max` | OOM killer ends the container (exit code 137) |
| `--pids 20` | Maximum number of tasks | `pids.max` | `fork()` fails with `EAGAIN` |

## Protection (always on)

- **Capabilities:** container root keeps 11 of root's 41 privileges (12 with `--net`, for `ping`).
- **`no_new_privs`:** setuid programs cannot raise privileges.
- **seccomp:** 42 administrative system calls (`mount`, `reboot`, loading modules, ...) fail with
  `EPERM`. Needs x86_64 and util-linux 2.41 or newer.
- **`pivot_root`:** the host's file system is not mounted in the container at all.
- **Read-only `/proc/sys`:** kernel settings cannot be changed from inside.

## Lifecycle

| Command | What it does | Mechanism |
|---|---|---|
| `run [-d]` | Start in the foreground, or detached | `unshare`, `setsid` + shim |
| `ps [-a]` | List containers with live CPU, memory and process counts | cgroup files, two CPU samples |
| `exec <id> <cmd>` | Run a command inside | `setns()` through `nsenter` |
| `stop [-t secs] <id>` | Ask politely, then force | `SIGTERM`, then `cgroup.kill` |
| `pause` / `resume` | Freeze and continue | `cgroup.freeze` |
| `logs [-f] <id>` | Output of a detached container | Redirected stdout and stderr |
| `rm [-f] <id>` | Delete everything it owned | Unmount, `rmdir` the cgroup, delete state |

## Judge: grading untrusted programs

`sudo minibox judge [--time S] [--mem SIZE] [--pids N] <tests-dir> <solution...>`

Runs `.c`, `.py` and `.sh` solutions against `NAME.in` / `NAME.out` files. Each test gets a fresh
container with no network and a read-only solution. The verdict comes from kernel counters:

| Verdict | Evidence |
|---|---|
| Accepted / Wrong Answer | Exit code 0, output compared with the expected output |
| Time Limit | `cpu.stat` CPU time, or wall clock for a program that only sleeps |
| Memory Limit | `memory.events` `oom_kill` |
| Process Limit | `pids.events` `max` |
| Output Limit | Signal `SIGXFSZ` |
| Runtime Error | Any other signal, or a non-zero exit code |
| Compile Error | The compiler failed (it also runs in a container) |

Run `sudo minibox judge --setup` once first. It needs internet to install gcc and Python.

## Explain

`sudo minibox explain <id>` describes a container in plain English: what it can see, what it can
use, which files it has and what it may ask the kernel to do. Every line names the kernel file it
was read from, so it can be checked by hand.

## Interfaces

| | Terminal dashboard | Web control panel |
|---|---|---|
| Start | `sudo minibox-dash` | `sudo minibox-ui` |
| Shows | Usage against limits, isolation, process tree, events | Containers, limits, processes, output, what isolates each one |
| Actions | Keys: `n` new, `s` stop, `p` pause, `r` resume, `e` shell, `l` logs, `d` remove, `a` acknowledge | Buttons and forms, a work menu, shells in the browser |
| Refresh | Every second | Every second |
| Safety | Read-only; actions run the CLI | Also local only, a random key per start, checks for requests from other sites |

## Compared with the proposal

Everything in the proposal's scope is built, including the optional networking. Added beyond it:
`diff` and `commit`, volumes, `--no-net`, hardening (`pivot_root`, capabilities, seccomp), the
judge, `explain` and the web control panel.
