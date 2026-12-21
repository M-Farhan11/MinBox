# MiniBox: Architecture

MiniBox is a container engine written in Bash that asks the Linux kernel directly for isolation and
limits. There is no Docker, no container library and no background daemon. A terminal dashboard and
a web control panel (both Python) sit on top of it.

**In one sentence:** a container is an ordinary Linux process with a restricted *view*
(namespaces), a limited *budget* (cgroups), its own *files* (overlayfs) and few *privileges*
(capabilities and seccomp).

## 1. The three layers

```
 USER INTERFACES
 +----------------------+   +--------------------------+   +---------------------------+
 | minibox (CLI)        |   | minibox-dash (terminal)  |   | minibox-ui (web panel)    |
 | bin/minibox          |   | Python + Textual         |   | Python + aiohttp, :8090   |
 +----------+-----------+   +------+------------+------+   +------+-------------+------+
            |                      |            |                 |             |
            |        actions: run the minibox CLI                 |             |
            |<---------------------+------------------------------+             |
            |                                   |                               |
 ENGINE     v                                   | read only                     | read only
 +--------------------------------------+       |                               |
 | lib/*.sh                             |       v                               v
 | run  container-init  harden          |   +-------------------------------------------+
 | cgroup  lifecycle  net  state        |-->| State on disk: /var/lib/minibox            |
 | image  commit  judge  explain        |   | JSON per container, logs, events.log      |
 +------------------+-------------------+   +-------------------------------------------+
                    | system calls (unshare, mount, setns, kill) and writes to /sys/fs/cgroup
 KERNEL             v
 +-------------------------------------------------------------------------------------+
 | namespaces | cgroups v2 | overlayfs | capabilities, seccomp | veth, bridge, NAT | /proc |
 +-------------------------------------------------------------------------------------+
```

Two rules keep this simple:

1. **Only the CLI changes anything.** The dashboard and web panel read `/proc`, `/sys/fs/cgroup`
   and the state files. To stop or pause a container they run `minibox stop` or `minibox pause`, so
   every change goes through the same validation and the same lock.
2. **The kernel does the enforcing.** MiniBox writes `memory.max` once. From then on the kernel
   enforces it, even if every MiniBox program is closed.

## 2. Modules

| File | Responsibility | OS concept |
|---|---|---|
| `bin/minibox` | Parses the command and calls the right module | Shell scripting |
| `lib/common.sh` | Errors, paths, container IDs, size parsing | |
| `lib/state.sh` | State files, `flock`, atomic writes, events | Synchronization |
| `lib/image.sh` | `image import`, `images`, `image rm` | File systems |
| `lib/run.sh` | Overlay mount, `unshare`, the shim, recording how a container ended | Process creation |
| `lib/container-init.sh` | Runs as PID 1 inside the new namespaces and prepares the container | Namespaces |
| `lib/harden.sh` | `pivot_root`, capabilities, `no_new_privs`, seccomp filter | Protection |
| `lib/cgroup.sh` | Limits, usage, freeze, kill | CPU scheduling, memory |
| `lib/lifecycle.sh` | `ps`, `exec`, `stop`, `pause`, `resume`, `logs`, `rm` | Signals, process states |
| `lib/net.sh` | Bridge, veth pair, IP allocation, NAT | Networking |
| `lib/commit.sh` | `diff` and `commit` | Copy-on-write |
| `lib/judge.sh` | Grades untrusted programs from kernel evidence | Scheduling, memory, signals |
| `lib/explain.sh` | Describes a container in plain English, with proof | All of the above |
| `dashboard/minibox_dash/` | Terminal dashboard: `collectors.py` reads, `model.py` computes, `widgets/` draw | `/proc`, cgroup files |
| `dashboard/minibox_ui/` | Web panel: `server.py`, `commands.py`, `terminal.py`, `console.py` | Pseudo-terminals |

## 3. How a container starts

`minibox run --cpu 0.5 --mem 64M --pids 20 alpine sh`

```
 minibox (host)                                     container-init.sh (PID 1 inside)
 ---------------------------------------------      ----------------------------------------------
 1. validate limits, find the image
 2. take the lock, reserve an ID, state "created"
 3. mount the overlay (image + private layer)
 4. create the cgroup, write the limits
 5. unshare --pid --fork --mount --uts --ipc  --->  6. join the cgroup (before any user code)
                                                    7. set the hostname to the container ID
                                                    8. private /dev, /demo and volumes
    [--net] plug in veth, then write "ok"     --->  9. [--net] wait on the FIFO for "ok"
                                                   10. make /proc/sys read-only
                                                   11. pivot_root, detach the host's file system
                                                   12. drop capabilities, no_new_privs, seccomp
13. see that PID 1 switched root: "running"  <---  13. exec the user's command (still PID 1)
14. wait for it, then record how it ended
```

- If step 3 or 4 fails, a `trap` undoes everything: unmount, remove the cgroup, delete the state.
- Step 6 comes first on purpose. A child inherits its parent's cgroup, so nothing the user's
  program starts can be outside the limits.
- With `-d`, a small process called the **shim** does steps 5 to 14 in its own session, so the
  container survives when the terminal closes. The shim also collects the exit code.

## 4. Data on disk

```
/var/lib/minibox/
  images/<name>/rootfs/       base file system, never written to by a container
  containers/<id>.json        state: status, host PID, limits, network, exit code
  overlays/<id>/upper/        only the files this container changed
  overlays/<id>/work/         scratch space for overlayfs
  overlays/<id>/merged/       image + changes = the container's /
  logs/<id>.log               output of a detached container
  events.log                  one JSON line per event
  .lock                       the file flock locks
/sys/fs/cgroup/minibox/<id>/  the container's cgroup (kernel, not disk)
```

**Container status**

```
 created --> running <--> paused
                |
                +--> exited       the command finished
                +--> stopped      minibox stop was used
                +--> oom_killed   the kernel's OOM killer ended it
```

## 5. Network modes

| Option | What the container has |
|---|---|
| (none) | Shares the host's network |
| `--net` | Its own `eth0` (10.88.x.y) on bridge `mb0`, internet through NAT |
| `--no-net` | An empty network namespace: it can reach nothing |

```
 container eth0 10.88.0.2 ==veth pair== mbv<id> -- bridge mb0 10.88.0.1 -- NAT -- host NIC -- internet
```

## 6. Design decisions

| Decision | Why |
|---|---|
| Bash for the engine | Each step maps to one visible kernel tool (`unshare`, `mount`, `nsenter`) |
| No daemon | State is in files; each detached container has only its small shim |
| `flock` around state changes | Two commands at once cannot overwrite each other's update |
| Temp file, then `mv` | Rename is atomic, so readers never see half a file |
| `memory.swap.max = 0` | Otherwise excess memory goes to swap and the limit is not visible |
| `memory.oom.group = 1` | A container is one unit: it dies completely or not at all |
| `pivot_root`, not `chroot` | The host's file system is removed from the container, not just hidden |
| Interfaces call the CLI | One place changes state, so the interfaces cannot conflict with it |

## 7. Known limitations

- No user namespace: root inside is uid 0 on the host too, although with 11 of 41 capabilities.
- The seccomp filter needs x86_64 and util-linux 2.41 or newer. On older systems, such as a stock
  Ubuntu 24.04, containers still run with reduced capabilities but **without** the syscall filter.
- Without `--net` or `--no-net`, the container shares the host's network.
- IPv4 only, and no port publishing (`-p 8080:80`).
- No image registry. Images come from a tarball or from `commit`.
- If the shim is killed, the container's exit code is lost.
