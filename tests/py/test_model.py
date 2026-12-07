"""Monitor tests: CPU % from successive samples, and the trip latch."""

from __future__ import annotations

from pathlib import Path

from minibox_dash.model import Monitor

from test_collectors import fake_cgroup, write_state


class Clock:
    def __init__(self) -> None:
        self.t = 100.0

    def __call__(self) -> float:
        return self.t


def setup(tmp_path: Path, **cg) -> tuple[Monitor, Clock, Path]:
    cgdir = fake_cgroup(tmp_path / "cg" / "mb_x", **cg)
    write_state(tmp_path / "st", "mb_x", cgdir)
    clock = Clock()
    return Monitor(tmp_path / "st", clock=clock), clock, cgdir


def test_cpu_needs_two_samples_then_tracks_history(tmp_path: Path) -> None:
    mon, clock, cg = setup(tmp_path, **{"cpu.stat": "usage_usec 0\n"})
    first = mon.poll()[0]
    assert first.cpu_pct is None and first.history == []

    (cg / "cpu.stat").write_text("usage_usec 500000\n")
    clock.t += 1.0
    second = mon.poll()[0]
    assert round(second.cpu_pct or 0) == 50
    assert second.history == [second.cpu_pct]


def test_oom_trip_latches_until_acknowledged_and_retrips(tmp_path: Path) -> None:
    mon, _, cg = setup(tmp_path)  # fake cgroup has memory.events oom_kill 1, pids.events max 7
    row = mon.poll()[0]
    assert row.trip == "oom"
    assert mon.poll()[0].trip == "oom"  # still latched on the next refresh

    mon.acknowledge(row)
    assert mon.poll()[0].trip is None

    (cg / "memory.events").write_text("oom_kill 2\n")  # the kernel kills again
    assert mon.poll()[0].trip == "oom"


def test_pids_trip_for_fork_bomb(tmp_path: Path) -> None:
    mon, _, cg = setup(tmp_path, **{"memory.events": "oom_kill 0\n", "pids.events": "max 0\n"})
    assert mon.poll()[0].trip is None
    (cg / "pids.events").write_text("max 120\n")  # fork() refused by pids.max
    assert mon.poll()[0].trip == "pids"


def test_pids_refusals_logged_once_per_burst(tmp_path: Path) -> None:
    mon, _, cg = setup(tmp_path, **{"pids.events": "max 0\n"})
    mon.poll()
    for n in (5, 9, 14):  # a fork bomb keeps hitting pids.max every refresh
        (cg / "pids.events").write_text(f"max {n}\n")
        mon.poll()
    assert [e.type for e in mon.observed] == ["pids_max"]
    assert "pids.max 50 reached" in mon.observed[0].msg
    mon.poll()  # quiet refresh ends the burst
    (cg / "pids.events").write_text("max 20\n")
    mon.poll()
    assert len(mon.observed) == 2


def test_oom_killed_container_trips_without_cgroup(tmp_path: Path) -> None:
    write_state(tmp_path / "st", "mb_dead", tmp_path / "gone", status="oom_killed", pid=None)
    row = Monitor(tmp_path / "st").poll()[0]
    assert row.usage is None and row.trip == "oom" and row.state_label == "oom killed"


def test_frozen_cgroup_reads_as_paused(tmp_path: Path) -> None:
    mon, _, _ = setup(tmp_path, **{"cgroup.events": "frozen 1\n"})
    assert mon.poll()[0].state_label == "paused"
