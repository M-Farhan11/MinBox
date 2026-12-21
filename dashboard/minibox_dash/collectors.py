"""Collectors: pure functions that read kernel data for the dashboard.

They read (never write) the MiniBox state directory, /sys/fs/cgroup and /proc.
Every function takes its root paths as parameters so tests can point them at fake trees.
See docs/DESIGN.md §8 for which kernel file each value comes from.
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass, field
from pathlib import Path

STATE_ROOT = Path(os.environ.get("MINIBOX_ROOT", "/var/lib/minibox"))
CGROUP_ROOT = Path(os.environ.get("MINIBOX_CGROUP_FS", "/sys/fs/cgroup")) / "minibox"
PROC_ROOT = Path("/proc")

# Namespaces shown in the isolation panel, in display order.
NAMESPACES = ("pid", "uts", "mnt", "ipc", "net")

LIVE_STATUSES = ("running", "paused")


# --------------------------------------------------------------------------- data types


@dataclass(frozen=True)
class ContainerInfo:
    """One container as recorded in containers/<id>.json (written by lib/state.sh)."""

    id: str
    image: str
    command: list[str]
    status: str
    pid: int | None
    created_at: str
    limits: dict[str, str | int | None]
    cgroup: Path
    exit_code: int | None = None
    net: dict[str, str | int] | None = None  # run --net: {ip, prefix, gateway, bridge, veth}

    isolated_net: bool = False  # run --no-net: a network namespace with nothing in it
    binds: list[dict[str, str]] = field(default_factory=list)  # run -v: [{src, dst, mode}]

    @property
    def live(self) -> bool:
        return self.status in LIVE_STATUSES


@dataclass(frozen=True)
class Usage:
    """One sample of a container's cgroup v2 files. Limits are None when set to "max"."""

    cpu_usec: int  # cpu.stat usage_usec: total CPU time used by every task in the group
    nr_throttled: int  # cpu.stat: periods in which the group hit its quota
    throttled_usec: int  # cpu.stat: total time the group was held back by cpu.max
    cpu_quota_usec: int | None  # cpu.max first field  (e.g. 50000)
    cpu_period_usec: int  # cpu.max second field (e.g. 100000)
    mem_current: int  # memory.current, bytes
    mem_max: int | None  # memory.max, bytes
    oom_kill: int  # memory.events oom_kill: processes killed by the OOM killer
    pids_current: int  # pids.current
    pids_max: int | None  # pids.max
    pids_rejected: int  # pids.events max: fork()s refused because pids.max was reached
    frozen: bool  # cgroup.events frozen (set by `minibox pause` via cgroup.freeze)

    @property
    def cpu_limit_pct(self) -> float | None:
        """cpu.max as a percentage of one CPU (50000/100000 -> 50.0)."""
        if self.cpu_quota_usec is None or self.cpu_period_usec <= 0:
            return None
        return 100.0 * self.cpu_quota_usec / self.cpu_period_usec


@dataclass(frozen=True)
class Isolation:
    """What the host sees vs what the container sees (PID, hostname, namespace inodes)."""

    host_pid: int
    container_pid: int | None  # last NSpid field in /proc/<pid>/status (1 for PID 1)
    host_hostname: str
    container_hostname: str
    host_ns: dict[str, int | None] = field(default_factory=dict)  # /proc/1/ns/*
    container_ns: dict[str, int | None] = field(default_factory=dict)  # /proc/<pid>/ns/*
    host_ip: str | None = None  # bridge address, e.g. "10.88.0.1 mb0" (run --net only)
    container_ip: str | None = None  # eth0 address inside the container's network namespace


@dataclass(frozen=True)
class ProcNode:
    """One process of a container, as the host's /proc describes it."""

    host_pid: int  # PID in the host's PID namespace (what cgroup.procs lists)
    inner_pid: int | None  # PID the container sees (last NSpid field)
    ppid: int  # parent's host PID (/proc/<pid>/stat field 4)
    state: str  # R running, S sleeping, D uninterruptible, Z zombie, T stopped
    name: str  # comm: executable name, at most 15 chars
    cmdline: str  # full argv joined by spaces ("" for zombies and kernel threads)
    rss: int  # resident memory in bytes (VmRSS)


@dataclass(frozen=True)
class Event:
    """One line of events.log."""

    ts: str
    id: str
    type: str
    msg: str


# --------------------------------------------------------------------------- small readers


def _read(path: Path) -> str | None:
    try:
        return path.read_text().strip()
    except OSError:
        return None


def _int(text: str | None, default: int = 0) -> int:
    try:
        return int(text) if text is not None else default
    except ValueError:
        return default


def _limit(text: str | None) -> int | None:
    """cgroup v2 writes the literal "max" for "no limit"."""
    if text is None or text == "" or text == "max":
        return None
    return _int(text)


def _keyed(path: Path) -> dict[str, int]:
    """Parse flat-keyed cgroup files such as cpu.stat or memory.events ("key value" lines)."""
    out: dict[str, int] = {}
    for line in (_read(path) or "").splitlines():
        parts = line.split()
        if len(parts) == 2:
            out[parts[0]] = _int(parts[1])
    return out


# --------------------------------------------------------------------------- collectors


def list_containers(state_root: Path = STATE_ROOT) -> list[ContainerInfo]:
    """Every container state file, oldest first. Unreadable or half-written files are skipped
    (the engine writes via temp file + rename, so this only happens on a corrupt file)."""
    out: list[ContainerInfo] = []
    for f in sorted((state_root / "containers").glob("*.json")):
        try:
            s = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        out.append(
            ContainerInfo(
                id=s["id"],
                image=s.get("image", "?"),
                command=list(s.get("command") or []),
                status=s.get("status", "?"),
                pid=s.get("pid"),
                created_at=s.get("created_at", ""),
                limits=dict(s.get("limits") or {}),
                cgroup=Path(s.get("cgroup") or ""),
                exit_code=s.get("exit_code"),
                net=s.get("net") or None,
                isolated_net=bool(s.get("isolated_net")),
                binds=list(s.get("binds") or []),
            )
        )
    out.sort(key=lambda c: c.created_at)
    return out


def read_usage(cgroup_dir: Path) -> Usage | None:
    """Sample a container's cgroup. None if the cgroup is gone (container removed)."""
    if not cgroup_dir.is_dir():
        return None
    cpu = _keyed(cgroup_dir / "cpu.stat")
    cpu_max = (_read(cgroup_dir / "cpu.max") or "max 100000").split()
    return Usage(
        cpu_usec=cpu.get("usage_usec", 0),
        nr_throttled=cpu.get("nr_throttled", 0),
        throttled_usec=cpu.get("throttled_usec", 0),
        cpu_quota_usec=_limit(cpu_max[0]),
        cpu_period_usec=_int(cpu_max[1] if len(cpu_max) > 1 else None, 100000),
        mem_current=_int(_read(cgroup_dir / "memory.current")),
        mem_max=_limit(_read(cgroup_dir / "memory.max")),
        oom_kill=_keyed(cgroup_dir / "memory.events").get("oom_kill", 0),
        pids_current=_int(_read(cgroup_dir / "pids.current")),
        pids_max=_limit(_read(cgroup_dir / "pids.max")),
        pids_rejected=_keyed(cgroup_dir / "pids.events").get("max", 0),
        frozen=_keyed(cgroup_dir / "cgroup.events").get("frozen", 0) == 1,
    )


def cpu_percent(prev: Usage, cur: Usage, wall_seconds: float) -> float:
    """CPU use as % of one CPU between two samples: Δusage_usec / Δwall-clock.
    With cpu.max = 50000 100000 the kernel holds this at about 50%."""
    if wall_seconds <= 0:
        return 0.0
    delta = max(0, cur.cpu_usec - prev.cpu_usec)
    return 100.0 * delta / (wall_seconds * 1_000_000)


def _ns_inode(link: Path) -> int | None:
    """/proc/<pid>/ns/pid is a symlink like 'pid:[4026531836]'; the number is the namespace's
    inode. Two processes are in the same namespace iff the inodes match."""
    try:
        target = os.readlink(link)
    except OSError:
        return None
    start, end = target.find("["), target.find("]")
    if start == -1 or end <= start:
        return None
    return _int(target[start + 1 : end]) or None


def _inner_pid(status_file: Path) -> int | None:
    """NSpid lists the PID in every nested PID namespace, outermost first; the last one is the
    PID the container itself sees (1 for its init)."""
    for line in (_read(status_file) or "").splitlines():
        if line.startswith("NSpid:"):
            pids = line.split()[1:]
            return _int(pids[-1]) if pids else None
    return None


def read_isolation(c: ContainerInfo, proc_root: Path = PROC_ROOT) -> Isolation | None:
    """Compare the container's PID 1 with the host's PID 1. None if the process is gone."""
    if c.pid is None or not (proc_root / str(c.pid)).is_dir():
        return None
    pdir, host = proc_root / str(c.pid), proc_root / "1"
    return Isolation(
        host_pid=c.pid,
        container_pid=_inner_pid(pdir / "status"),
        host_hostname=_read(proc_root / "sys" / "kernel" / "hostname") or "?",
        # The engine writes the ID into the container's UTS namespace (lib/container-init.sh).
        container_hostname=c.id,
        host_ns={ns: _ns_inode(host / "ns" / ns) for ns in NAMESPACES},
        container_ns={ns: _ns_inode(pdir / "ns" / ns) for ns in NAMESPACES},
        # Addresses come from the state file (net_alloc in lib/net.sh), not from inside the
        # namespace: reading them there would mean entering it (setns), which a viewer must not.
        host_ip=f"{c.net.get('gateway', '?')} {c.net.get('bridge', '')}".strip() if c.net else None,
        container_ip=f"{c.net.get('ip', '?')} eth0" if c.net else None,
    )


def _parse_stat(text: str) -> tuple[str, str, int] | None:
    """/proc/<pid>/stat is "pid (comm) state ppid ...". comm may itself contain spaces or ')',
    so split at the LAST ')'. Returns (comm, state, ppid)."""
    open_, close = text.find("("), text.rfind(")")
    if open_ == -1 or close <= open_:
        return None
    rest = text[close + 1 :].split()
    if len(rest) < 2:
        return None
    return text[open_ + 1 : close], rest[0], _int(rest[1])


def _status_fields(status_file: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in (_read(status_file) or "").splitlines():
        key, _, value = line.partition(":")
        out[key] = value.strip()
    return out


def read_processes(cgroup_dir: Path, proc_root: Path = PROC_ROOT) -> list[ProcNode]:
    """Every process in a container: cgroup.procs lists the host PIDs of all processes in the
    group (children inherit their parent's cgroup on fork, so nothing escapes it). Details come
    from /proc/<pid>/stat, status and cmdline. Processes that exit while we read are skipped."""
    out: list[ProcNode] = []
    for pid_text in (_read(cgroup_dir / "cgroup.procs") or "").split():
        pid = _int(pid_text, -1)
        pdir = proc_root / str(pid)
        stat = _parse_stat(_read(pdir / "stat") or "")
        if pid < 0 or stat is None:
            continue
        comm, state, ppid = stat
        fields = _status_fields(pdir / "status")
        nspid = fields.get("NSpid", "").split()
        rss_kb = fields.get("VmRSS", "0 kB").split()[0]
        try:
            argv = (pdir / "cmdline").read_bytes().split(b"\0")
            cmdline = " ".join(a.decode(errors="replace") for a in argv if a)
        except OSError:
            cmdline = ""
        out.append(ProcNode(pid, _int(nspid[-1]) if nspid else None, ppid, state, comm,
                            cmdline, _int(rss_kb) * 1024))
    return out


def process_tree(procs: list[ProcNode]) -> list[tuple[int, ProcNode]]:
    """Order processes as a tree (parent before children, depth-first, by PID) and return
    (depth, node) pairs. Roots are processes whose parent is outside the list — the container's
    PID 1, whose parent is the host-side unshare."""
    pids = {p.host_pid for p in procs}
    children: dict[int, list[ProcNode]] = {}
    for p in procs:
        children.setdefault(p.ppid if p.ppid in pids else -1, []).append(p)
    out: list[tuple[int, ProcNode]] = []
    stack = [(0, p) for p in sorted(children.get(-1, []), key=lambda n: n.host_pid, reverse=True)]
    while stack:
        depth, node = stack.pop()
        out.append((depth, node))
        kids = sorted(children.get(node.host_pid, []), key=lambda n: n.host_pid, reverse=True)
        stack.extend((depth + 1, k) for k in kids)
    return out


def list_images(state_root: Path = STATE_ROOT) -> list[str]:
    """Names of imported images (images/<name>/rootfs, see lib/image.sh)."""
    d = state_root / "images"
    if not d.is_dir():
        return []
    return sorted(p.name for p in d.iterdir() if (p / "rootfs").is_dir())


def read_events(state_root: Path = STATE_ROOT, limit: int = 50) -> list[Event]:
    """Newest-first tail of events.log (one JSON object per line). Bad lines are skipped."""
    lines = (_read(state_root / "events.log") or "").splitlines()
    out: list[Event] = []
    for line in reversed(lines):
        try:
            e = json.loads(line)
        except ValueError:
            continue
        out.append(Event(e.get("ts", ""), e.get("id", ""), e.get("type", ""), e.get("msg", "")))
        if len(out) >= limit:
            break
    return out


# --------------------------------------------------------------------------- formatting


def human_bytes(n: int | None) -> str:
    """Compact binary size: 44040192 -> '42M'. None (no limit) -> 'max'."""
    if n is None:
        return "max"
    size = float(n)
    for unit in ("B", "K", "M", "G"):
        if size < 1024 or unit == "G":
            return f"{size:.0f}{unit}" if unit == "B" or size >= 10 else f"{size:.1f}{unit}"
        size /= 1024
    return f"{size:.0f}G"
