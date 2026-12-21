"""Headless app test: the dashboard mounts against a fake tree and shows its rows."""

from __future__ import annotations

import asyncio
import os
import stat
from pathlib import Path

import pytest
from textual.widgets import Input, Static

from minibox_dash import actions
from minibox_dash.app import MiniBoxDashboard
from minibox_dash.screens import ConfirmScreen, NewContainerScreen
from minibox_dash.widgets import ScheduleTable

from test_collectors import fake_cgroup, fake_proc, write_state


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


def test_long_schedule_keeps_its_caption(tmp_path: Path) -> None:
    for i in range(30):
        write_state(tmp_path / "st", f"mb_{i:06x}", tmp_path / "gone", status="exited", pid=None)

    async def run() -> None:
        app = MiniBoxDashboard(state_root=tmp_path / "st", proc_root=tmp_path)
        async with app.run_test(size=(120, 36)) as pilot:
            await pilot.press("end")
            await pilot.pause()
            assert app.query_one("#schedule").max_scroll_y == 0  # the table scrolls, not its field

    asyncio.run(run())


# --------------------------------------------------------------------------- actions


@pytest.fixture
def fake_cli(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """A fake `minibox` that appends its arguments to calls.log and prints a new ID for run."""
    calls = tmp_path / "calls.log"
    fake = tmp_path / "minibox"
    fake.write_text(f'#!/bin/sh\necho "$*" >> "{calls}"\n'
                    '[ "$1" = run ] && echo mb_c0ffee\n'
                    '[ "$1" = pause ] && { echo "minibox: error: cgroup busy" >&2; exit 1; }\n'
                    'exit 0\n')
    fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setattr(actions, "MINIBOX_BIN", str(fake))
    return calls


@pytest.mark.skipif(os.name == "nt", reason="runs a shell script")
def test_app_actions_call_the_cli(tmp_path: Path, fake_cli: Path) -> None:
    st = tmp_path / "st"
    write_state(st, "mb_3f9a1c", fake_cgroup(tmp_path / "cg/a"))
    (st / "images" / "alpine" / "rootfs").mkdir(parents=True)

    async def run() -> None:
        app = MiniBoxDashboard(state_root=st, proc_root=tmp_path / "proc")
        async with app.run_test(size=(160, 45)) as pilot:
            # resume needs a paused container: greyed out, pressing it runs nothing
            assert app.check_action("resume", ()) is None
            assert app.check_action("stop", ()) is True
            await pilot.press("r")

            await pilot.press("s")  # confirm dialog
            assert isinstance(app.screen, ConfirmScreen)
            assert app.check_action("stop", ()) is False  # app keys off while a dialog is open
            await pilot.press("y")
            await app.workers.wait_for_complete()
            await pilot.pause()

            await pilot.press("p")  # the fake CLI fails: error toast, no crash
            await app.workers.wait_for_complete()
            await pilot.pause()
            assert any("cgroup busy" in str(n.message) for n in app._notifications)

            await pilot.press("n")
            form = app.screen
            assert isinstance(form, NewContainerScreen)
            form.query_one("#command", Input).value = "sh /demo/mem_hog.sh"
            form.query_one("#mem", Input).value = "64M"
            await pilot.click("#run")
            await app.workers.wait_for_complete()
            await pilot.pause()

        assert fake_cli.read_text().splitlines() == [
            "stop -t 5 mb_3f9a1c",
            "pause mb_3f9a1c",
            "run -d --mem 64M alpine sh /demo/mem_hog.sh",
        ]

    asyncio.run(run())


def test_app_process_panel(tmp_path: Path) -> None:
    proc, cg = tmp_path / "proc", fake_cgroup(tmp_path / "cg/a")
    fake_proc(proc, 48213, 48200, "sh", argv=["sh", "/demo/fork_bomb.sh"], nspid="1")
    fake_proc(proc, 48300, 48213, "sleep", argv=["sleep", "3600"], nspid="7")
    (cg / "cgroup.procs").write_text("48213\n48300\n")
    write_state(tmp_path / "st", "mb_3f9a1c", cg)

    async def run() -> None:
        app = MiniBoxDashboard(state_root=tmp_path / "st", proc_root=proc)
        async with app.run_test(size=(160, 45)):
            caption = app.query_one("#procs-caption .caption-label", Static)
            body = str(app.query_one("#procs-body", Static).render())
            assert "Processes · 2" in str(caption.render())
            assert "48300" in body and "└ sleep 3600" in body

    asyncio.run(run())
