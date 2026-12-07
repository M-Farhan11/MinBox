"""Collector tests against fake /sys/fs/cgroup, /proc and state trees (no root, no Linux needed
except for the symlink-based namespace test)."""

from __future__ import annotations

import json
import os
from pathlib import Path

import pytest

from minibox_dash import collectors as c


# --------------------------------------------------------------------------- fixtures


def write_state(root: Path, cid: str, cgroup: Path, **over) -> None:
    s = {
        "id": cid,
        "image": "alpine",
        "command": ["/bin/sh"],
        "status": "running",
        "pid": 48213,
        "created_at": "2026-12-07T21:39:55.123Z",
        "exit_code": None,
        "limits": {"cpu": "0.5", "mem": "128M", "pids": 50},
        "cgroup": str(cgroup),
    }
    s.update(over)
    (root / "containers").mkdir(parents=True, exist_ok=True)
    (root / "containers" / f"{cid}.json").write_text(json.dumps(s))


def fake_cgroup(d: Path, **files: str) -> Path:
    base = {
        "cpu.stat": "usage_usec 1000000\nuser_usec 900000\nsystem_usec 100000\n"
        "nr_periods 40\nnr_throttled 12\nthrottled_usec 600000\n",
        "cpu.max": "50000 100000",
        "memory.current": str(42 * 1024 * 1024),
        "memory.max": str(128 * 1024 * 1024),
        "memory.events": "low 0\nhigh 0\nmax 3\noom 1\noom_kill 1\noom_group_kill 0\n",
        "pids.current": "3",
        "pids.max": "50",
        "pids.events": "max 7\n",
        "cgroup.events": "populated 1\nfrozen 0\n",
    }
    base.update(files)
    d.mkdir(parents=True, exist_ok=True)
    for name, text in base.items():
        (d / name).write_text(text)
    return d


# --------------------------------------------------------------------------- state


def test_list_containers_sorted_and_skips_bad(tmp_path: Path) -> None:
    write_state(tmp_path, "mb_bbbbbb", tmp_path / "cg/b", created_at="2026-12-07T21:40:00.000Z")
    write_state(tmp_path, "mb_aaaaaa", tmp_path / "cg/a", created_at="2026-12-07T21:39:00.000Z",
                status="oom_killed", pid=None)
    (tmp_path / "containers" / "mb_broken.json").write_text("{not json")

    got = c.list_containers(tmp_path)

    assert [x.id for x in got] == ["mb_aaaaaa", "mb_bbbbbb"]
    assert got[0].status == "oom_killed" and not got[0].live
    assert got[1].live and got[1].limits["mem"] == "128M"


def test_list_containers_empty_root(tmp_path: Path) -> None:
    assert c.list_containers(tmp_path) == []


# --------------------------------------------------------------------------- cgroup


def test_read_usage_parses_every_file(tmp_path: Path) -> None:
    u = c.read_usage(fake_cgroup(tmp_path / "mb_x"))

    assert u is not None
    assert u.cpu_usec == 1_000_000 and u.nr_throttled == 12 and u.throttled_usec == 600_000
    assert u.cpu_quota_usec == 50_000 and u.cpu_period_usec == 100_000
    assert u.cpu_limit_pct == 50.0
    assert u.mem_current == 42 * 1024 * 1024 and u.mem_max == 128 * 1024 * 1024
    assert u.oom_kill == 1
    assert (u.pids_current, u.pids_max, u.pids_rejected) == (3, 50, 7)
    assert u.frozen is False


def test_read_usage_max_means_unlimited(tmp_path: Path) -> None:
    d = fake_cgroup(tmp_path / "mb_x", **{"cpu.max": "max 100000", "memory.max": "max",
                                          "pids.max": "max", "cgroup.events": "frozen 1\n"})
    u = c.read_usage(d)

    assert u is not None
    assert u.cpu_quota_usec is None and u.cpu_limit_pct is None
    assert u.mem_max is None and u.pids_max is None
    assert u.frozen is True


def test_read_usage_missing_cgroup(tmp_path: Path) -> None:
    assert c.read_usage(tmp_path / "gone") is None


def test_cpu_percent_from_two_samples(tmp_path: Path) -> None:
    a = c.read_usage(fake_cgroup(tmp_path / "a", **{"cpu.stat": "usage_usec 1000000\n"}))
    b = c.read_usage(fake_cgroup(tmp_path / "b", **{"cpu.stat": "usage_usec 1500000\n"}))
    assert a and b
    # 0.5 s of CPU in 1 s of wall clock = 50% of one CPU (what cpu.max 50000 100000 allows)
    assert c.cpu_percent(a, b, 1.0) == pytest.approx(50.0)
    assert c.cpu_percent(b, a, 1.0) == 0.0  # counter never goes backwards; clamp
    assert c.cpu_percent(a, b, 0) == 0.0


# --------------------------------------------------------------------------- /proc


@pytest.mark.skipif(os.name == "nt", reason="needs POSIX symlinks")
def test_read_isolation(tmp_path: Path) -> None:
    proc = tmp_path / "proc"
    for pid, inodes in (("1", 4026531836), ("48213", 4026532245)):
        ns = proc / pid / "ns"
        ns.mkdir(parents=True)
        for name in c.NAMESPACES:
            os.symlink(f"{name}:[{inodes}]", ns / name)
    (proc / "48213" / "status").write_text("Name:\tsh\nNSpid:\t48213\t1\n")
    (proc / "sys" / "kernel").mkdir(parents=True)
    (proc / "sys" / "kernel" / "hostname").write_text("DESKTOP-7TAJE95\n")
    write_state(tmp_path / "st", "mb_3f9a1c", tmp_path / "cg")
    info = c.list_containers(tmp_path / "st")[0]

    iso = c.read_isolation(info, proc)

    assert iso is not None
    assert (iso.host_pid, iso.container_pid) == (48213, 1)
    assert (iso.host_hostname, iso.container_hostname) == ("DESKTOP-7TAJE95", "mb_3f9a1c")
    assert iso.host_ns["pid"] == 4026531836 and iso.container_ns["pid"] == 4026532245
    assert iso.host_ns["pid"] != iso.container_ns["pid"]
    assert iso.container_ip is None  # started without --net

    write_state(tmp_path / "st", "mb_3f9a1c", tmp_path / "cg",
                net={"ip": "10.88.0.2", "prefix": 16, "gateway": "10.88.0.1", "bridge": "mb0",
                     "veth": "mbv3f9a1c"})
    iso = c.read_isolation(c.list_containers(tmp_path / "st")[0], proc)
    assert iso is not None
    assert (iso.host_ip, iso.container_ip) == ("10.88.0.1 mb0", "10.88.0.2 eth0")


def test_read_isolation_dead_process(tmp_path: Path) -> None:
    write_state(tmp_path, "mb_x", tmp_path / "cg", pid=999999)
    assert c.read_isolation(c.list_containers(tmp_path)[0], tmp_path / "proc") is None


# --------------------------------------------------------------------------- events / format


def test_read_events_newest_first_with_limit(tmp_path: Path) -> None:
    lines = [
        {"ts": "2026-12-07T21:39:55Z", "id": "mb_a", "type": "started", "msg": "cpu 0.5"},
        {"ts": "2026-12-07T21:40:12Z", "id": "mb_b", "type": "oom_kill", "msg": "memory.max"},
    ]
    (tmp_path / "events.log").write_text(
        "\n".join(json.dumps(x) for x in lines[:1]) + "\ngarbage\n" + json.dumps(lines[1]) + "\n"
    )

    got = c.read_events(tmp_path)
    assert [e.type for e in got] == ["oom_kill", "started"]
    assert len(c.read_events(tmp_path, limit=1)) == 1


@pytest.mark.parametrize(
    ("n", "want"),
    [(None, "max"), (512, "512B"), (1536, "1.5K"), (42 * 1024**2, "42M"), (3 * 1024**3, "3.0G")],
)
def test_human_bytes(n: int | None, want: str) -> None:
    assert c.human_bytes(n) == want


# --------------------------------------------------------------------------- processes


def fake_proc(proc: Path, pid: int, ppid: int, comm: str, state: str = "S",
              argv: list[str] | None = None, nspid: str = "", rss_kb: int = 1024) -> None:
    d = proc / str(pid)
    d.mkdir(parents=True)
    (d / "stat").write_text(f"{pid} ({comm}) {state} {ppid} {pid} {pid} 0 -1 4194560 0 0\n")
    (d / "status").write_text(f"Name:\t{comm}\nState:\t{state}\nNSpid:\t{pid}\t{nspid}\n"
                              f"VmRSS:\t{rss_kb} kB\n")
    (d / "cmdline").write_bytes(b"\0".join(a.encode() for a in (argv or [])) + b"\0")


def test_read_processes_and_tree(tmp_path: Path) -> None:
    proc, cg = tmp_path / "proc", tmp_path / "cg"
    cg.mkdir()
    # PID 1 of the container (host 500, parent = unshare 499 outside the cgroup), two children,
    # one grandchild, a zombie, and a PID that exits between cgroup.procs and /proc (601).
    fake_proc(proc, 500, 499, "sh", argv=["sh", "/demo/cpu_hog.sh", "2"], nspid="1")
    fake_proc(proc, 510, 500, "sh", "R", ["sh", "/demo/cpu_hog.sh", "2"], nspid="2")
    fake_proc(proc, 520, 500, "sleep", argv=["sleep", "60"], nspid="3")
    fake_proc(proc, 530, 520, "odd) name", "Z", nspid="4", rss_kb=0)
    (cg / "cgroup.procs").write_text("520\n500\n530\n601\n510\n")

    procs = c.read_processes(cg, proc)

    assert {p.host_pid for p in procs} == {500, 510, 520, 530}
    init = next(p for p in procs if p.host_pid == 500)
    assert (init.inner_pid, init.ppid, init.state) == (1, 499, "S")
    assert init.cmdline == "sh /demo/cpu_hog.sh 2" and init.rss == 1024 * 1024
    zombie = next(p for p in procs if p.host_pid == 530)
    assert zombie.name == "odd) name" and zombie.state == "Z" and zombie.cmdline == ""

    tree = c.process_tree(procs)
    assert [(d, p.host_pid) for d, p in tree] == [(0, 500), (1, 510), (1, 520), (2, 530)]


def test_read_processes_missing_cgroup(tmp_path: Path) -> None:
    assert c.read_processes(tmp_path / "gone", tmp_path) == []


def test_list_images(tmp_path: Path) -> None:
    (tmp_path / "images" / "alpine" / "rootfs").mkdir(parents=True)
    (tmp_path / "images" / "half-imported").mkdir()
    assert c.list_images(tmp_path) == ["alpine"]
    assert c.list_images(tmp_path / "none") == []
