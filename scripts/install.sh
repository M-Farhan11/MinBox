#!/usr/bin/env bash
# install.sh — install MiniBox on Ubuntu 22.04 / 24.04 (or newer). Run as root:
#   sudo scripts/install.sh
#
# Installs dependencies, links `minibox` into /usr/local/bin, creates /var/lib/minibox and checks
# the kernel features MiniBox needs, and installs the dashboard into its own virtualenv
# (/opt/minibox-dash/venv) with `minibox-dash` and `minibox-ui` linked into /usr/local/bin.
set -Eeuo pipefail

[[ $EUID -eq 0 ]] || { echo "install.sh: run as root (sudo scripts/install.sh)" >&2; exit 1; }

repo="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
ok()   { printf '  [ok]   %s\n' "$*"; }
fail() { printf '  [FAIL] %s\n' "$*" >&2; exit 1; }

echo "==> Installing packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq util-linux coreutils jq curl iproute2 iptables python3 python3-venv >/dev/null
# python3-venv can lag behind a newer default python3; install the exact versioned package too.
pyver="$(python3 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')"
apt-get install -y -qq "python${pyver}-venv" >/dev/null 2>&1 || true
ok "util-linux jq curl iproute2 iptables python3"

echo "==> Checking kernel features"
[[ "$(stat -fc %T /sys/fs/cgroup)" == "cgroup2fs" ]] || fail "cgroup v2 is not mounted at /sys/fs/cgroup"
ok "cgroup v2"
for c in cpu memory pids; do
    grep -qw "$c" /sys/fs/cgroup/cgroup.controllers || fail "cgroup controller '$c' not available"
done
ok "cgroup controllers: cpu memory pids"
grep -qw overlay /proc/filesystems || modprobe overlay || fail "overlayfs not available"
ok "overlayfs"
unshare --pid --fork --mount --uts --ipc true || fail "unshare could not create namespaces"
ok "namespaces (pid mount uts ipc)"
command -v setpriv >/dev/null || fail "setpriv (util-linux) is required"
command -v perl >/dev/null || fail "perl is required"
if [[ "$(uname -m)" == x86_64 && "$(setpriv --help)" == *--seccomp-filter* ]]; then
    ok "capabilities + seccomp"
else
    echo "  [note] capabilities only: seccomp needs x86_64 and util-linux 2.41 or newer"
fi

echo "==> Installing minibox"
chmod +x "$repo/bin/minibox" "$repo"/scripts/*.sh
ln -sfn "$repo/bin/minibox" /usr/local/bin/minibox
ok "/usr/local/bin/minibox -> $repo/bin/minibox"
mkdir -p /var/lib/minibox/{images,containers,overlays,logs}
touch /var/lib/minibox/{events.log,.lock}
ok "/var/lib/minibox"

echo "==> Installing dashboard and control panel"
venv=/opt/minibox-dash/venv
[[ -x "$venv/bin/python" ]] || python3 -m venv "$venv" || fail "could not create $venv"
"$venv/bin/pip" install -q --upgrade pip
"$venv/bin/pip" install -q "$repo/dashboard" || fail "pip install of the dashboard failed"
ln -sfn "$venv/bin/minibox-dash" /usr/local/bin/minibox-dash
ok "/usr/local/bin/minibox-dash (Textual, in $venv)"
ln -sfn "$venv/bin/minibox-ui" /usr/local/bin/minibox-ui
install -D -m 644 "$repo/scripts/minibox.desktop" /usr/local/share/applications/minibox.desktop
ok "/usr/local/bin/minibox-ui (control panel) and a MiniBox entry in the applications menu"

echo
echo "Done. Next:"
echo "  scripts/fetch-alpine.sh"
echo "  sudo minibox image import alpine images/alpine-minirootfs-*.tar.gz"
echo "  sudo minibox run alpine /bin/sh"
echo "  sudo minibox-ui              # control panel in the browser"
echo "  sudo minibox-dash            # live dashboard (another terminal)"
