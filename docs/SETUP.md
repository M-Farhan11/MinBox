# Development Setup

The engine needs a real Linux kernel with **cgroup v2**. The repo is edited on Windows; code runs
in Linux.

## Option A — Ubuntu VM (recommended for final testing & demo)

1. VirtualBox / VMware / Hyper-V, Ubuntu 24.04 (or 22.04) Server/Desktop, 2 vCPU, 2–4 GB RAM.
2. **Take a snapshot** before running fork-bomb / OOM demos.
3. Clone the repo inside the VM (or use a shared folder — but clone is safer for permissions).

## Option B — WSL2 Ubuntu (quick iteration on this machine)

```powershell
wsl -d Ubuntu
cd "/mnt/d/University/5th Semester/Operating System/Final Project"
```

Check cgroup v2: `stat -fc %T /sys/fs/cgroup` → must print `cgroup2fs`. If it prints `tmpfs`, add
to `%UserProfile%\.wslconfig`:

```ini
[wsl2]
kernelCommandLine = cgroup_no_v1=all systemd.unified_cgroup_hierarchy=1
```

then `wsl --shutdown`. Note: overlayfs `upperdir` cannot be on `/mnt/d` (NTFS via 9p) — MiniBox
keeps state under `/var/lib/minibox` (ext4), so this is fine.

## Install dependencies (inside Linux)

```bash
sudo apt update
sudo apt install -y util-linux jq iproute2 iptables curl perl shellcheck bats python3-venv python3-pip
```

Or run `sudo scripts/install.sh` (Phase 1+).

## Verify the kernel features

```bash
stat -fc %T /sys/fs/cgroup                 # cgroup2fs
cat /sys/fs/cgroup/cgroup.controllers      # should include: cpu memory pids
grep overlay /proc/filesystems             # nodev overlay
unshare --version                          # util-linux; the seccomp filter needs >= 2.41
```

## Base image

```bash
scripts/fetch-alpine.sh                    # downloads alpine-minirootfs-*.tar.gz into ./images/
sudo bin/minibox image import alpine images/alpine-minirootfs-*.tar.gz
```

## Dashboard

`sudo scripts/install.sh` creates `/opt/minibox-dash/venv`, installs the dashboard (Textual 8.2)
into it and links `/usr/local/bin/minibox-dash`. Then:

```bash
sudo minibox-dash          # needs root to read other processes' /proc/<pid>/ns
```

The same script installs the web control panel: `sudo minibox-ui` (`--port`, `--no-open`).

For development, install it editable with the test extras into the same venv:

```bash
sudo /opt/minibox-dash/venv/bin/pip install -e './dashboard[dev]'
cd dashboard && sudo /opt/minibox-dash/venv/bin/python -m pytest
```

If `python3 -m venv` fails with "ensurepip is not available", install the versioned package
(`apt install python3.X-venv`); `install.sh` does this automatically.
