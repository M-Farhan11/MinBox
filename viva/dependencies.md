# MiniBox: Dependencies

`sudo scripts/install.sh` installs everything needed to run MiniBox and checks the kernel features.

## Platform

| Need | Why | Check |
|---|---|---|
| Linux (Ubuntu 22.04 or newer, or WSL2) | Namespaces and cgroups are Linux kernel features | `uname -r` |
| cgroup v2 with `cpu`, `memory`, `pids` | Resource limits | `stat -fc %T /sys/fs/cgroup` prints `cgroup2fs` |
| overlayfs | Copy-on-write file system | `grep overlay /proc/filesystems` |
| Root access | Mounts, namespaces and cgroup writes are privileged | `sudo` |

Some kernel features are used only if present: `cgroup.kill` (5.14+), otherwise each process is
signalled in turn; `memory.peak` (5.19+), used by the judge to show peak memory.

## Engine

| Package | Tools used | Used for |
|---|---|---|
| `bash` 5 | | The engine itself |
| `util-linux` | `unshare`, `nsenter`, `mount`, `umount`, `flock`, `setsid`, `setpriv` | Namespaces, mounts, locking, dropping privileges |
| `coreutils` | `stat`, `realpath`, `mkfifo`, `timeout`, `sha256sum`, ... | Files and helpers |
| `jq` | | Reading and writing JSON state safely |
| `perl` | `syscall` | Calling `pivot_root` and `umount2` directly |
| `iproute2` | `ip` | Bridge and veth (`--net` only) |
| `iptables` | | NAT (`--net` only) |
| `curl` | | Downloading the Alpine image |

`perl` is already part of Ubuntu. The seccomp filter also needs util-linux **2.41** or newer, on
x86_64. Without it MiniBox still works, but does not filter system calls.

## Dashboard and web panel

Installed in their own virtual environment, `/opt/minibox-dash/venv`, so system Python is untouched.

| Package | Version | Used for |
|---|---|---|
| Python | 3.10 or newer | |
| `textual` | `>=8.2,<9` | Terminal dashboard |
| `aiohttp` | `>=3.10,<4` | Web server and WebSockets |
| `xterm.js` | Bundled in the repository | Terminals in the browser, no internet needed |

## Images

| Image | Source | Size |
|---|---|---|
| `alpine` | Alpine Linux mini root file system, SHA-256 checked by `scripts/fetch-alpine.sh` | About 8 MB extracted |
| `judge` | Built by `minibox judge --setup`: Alpine + gcc + Python | About 235 MB |

## Development and testing only

| Tool | Used for |
|---|---|
| `bats` | Bash unit and integration tests |
| `shellcheck` | Static checks on the shell scripts |
| `pytest` | Dashboard and web panel tests |

## Deliberately not used

Docker, Podman, containerd, runc, LXC, or any container library. The point of the project is to use
the kernel features directly.
