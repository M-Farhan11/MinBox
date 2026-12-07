"""Headless app test: the dashboard mounts against a fake tree and shows its rows."""

from __future__ import annotations

import asyncio
from pathlib import Path

from minibox_dash.app import MiniBoxDashboard
from minibox_dash.widgets import ScheduleTable

from test_collectors import fake_cgroup, write_state


def test_app_shows_containers_and_acknowledges(tmp_path: Path) -> None:
    write_state(tmp_path / "st", "mb_3f9a1c", fake_cgroup(tmp_path / "cg/a"))
    write_state(tmp_path / "st", "mb_a41d07", tmp_path / "gone", status="oom_killed", pid=None,
                created_at="2026-12-07T21:40:00.000Z")

    async def run() -> None:
        app = MiniBoxDashboard(state_root=tmp_path / "st", proc_root=tmp_path / "proc")
        async with app.run_test(size=(160, 45)) as pilot:
            table = app.query_one(ScheduleTable)
            assert table.row_count == 2
            assert all(r.trip == "oom" for r in app.rows)
            await pilot.press("a")  # acknowledge the selected (first) row
            assert app.rows[0].trip is None and app.rows[1].trip == "oom"

    asyncio.run(run())


def test_app_empty_state(tmp_path: Path) -> None:
    async def run() -> None:
        app = MiniBoxDashboard(state_root=tmp_path / "nothing", proc_root=tmp_path)
        async with app.run_test(size=(120, 40)):
            assert app.query_one("#schedule-empty").display

    asyncio.run(run())
