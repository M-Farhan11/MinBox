"""Textual application: layout, 1 s refresh, key bindings.

Reads come from collectors via model.Monitor. Actions that change containers (new, stop,
pause, resume, exec, remove) never touch the kernel or state directly: they run the `minibox` CLI
as a child process (actions.py), in a worker thread so the screen keeps refreshing meanwhile.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

from textual import work
from textual.app import App, ComposeResult, SuspendNotSupported
from textual.containers import Horizontal, Vertical
from textual.screen import ModalScreen
from textual.widgets import DataTable, Footer, Static

from . import actions
from . import collectors as col
from .model import Monitor, Row
from .screens import ConfirmScreen, LogScreen, NewContainerScreen
from .theme import PANEL_SCHEDULE
from .widgets import CircuitPanel, EventsPanel, IsolationPanel, ProcessPanel, ScheduleTable
from .widgets.common import Caption

REFRESH_SECONDS = 1.0
STOP_TIMEOUT = 5  # seconds between SIGTERM and SIGKILL when stopping from the dashboard

# Which container states each action needs; anything else shows the key greyed out.
ACTION_NEEDS = {
    "stop": ("running", "paused"),
    "pause": ("running",),
    "resume": ("paused",),
    "exec": ("running",),
    "logs": None,  # any selected container
    "remove": None,
}


class MiniBoxDashboard(App):
    """MiniBox live dashboard: the Panel Schedule."""

    CSS_PATH = "app.tcss"
    ENABLE_COMMAND_PALETTE = False
    TITLE = "MiniBox"
    BINDINGS = [
        ("n", "new", "New"),
        ("s", "stop", "Stop"),
        ("p", "pause", "Pause"),
        ("r", "resume", "Resume"),
        ("e", "exec", "Exec sh"),
        ("l", "logs", "Logs"),
        ("d", "remove", "Remove"),
        ("a", "acknowledge", "Ack trip"),
        ("q", "quit", "Quit"),
    ]

    def __init__(self, state_root: Path = col.STATE_ROOT, proc_root: Path = col.PROC_ROOT):
        super().__init__()
        self.state_root, self.proc_root = state_root, proc_root
        self.monitor = Monitor(state_root)
        self.rows: list[Row] = []
        self._first_poll = True
        self._select_next: str | None = None  # a container just started from the form
        # Registered before the stylesheet is parsed: app.tcss uses this theme's variables.
        self.register_theme(PANEL_SCHEDULE)
        self.theme = PANEL_SCHEDULE.name

    def get_theme_variable_defaults(self) -> dict[str, str]:
        return dict(PANEL_SCHEDULE.variables)

    def compose(self) -> ComposeResult:
        with Horizontal(id="rail"):
            yield Static("MINIBOX", id="rail-name")
            yield Static("", id="rail-status")
            yield Static("", id="rail-trips")
            yield Static("", id="rail-host")
        with Horizontal(id="upper"):
            with Vertical(id="left"):
                with Vertical(id="schedule", classes="field"):
                    yield Caption("Circuit schedule", str(self.state_root / "containers"))
                    yield ScheduleTable(id="schedule-table")
                    yield Static("", id="schedule-empty")
                yield ProcessPanel(id="processes", classes="field")
            yield CircuitPanel(id="circuit", classes="field")
        with Horizontal(id="lower"):
            yield IsolationPanel(id="isolation", classes="field")
            yield EventsPanel(id="events", classes="field")
        yield Footer()

    def on_mount(self) -> None:
        self.query_one(ScheduleTable).focus()
        self.refresh_data()
        self.set_interval(REFRESH_SECONDS, self.refresh_data)

    # ----------------------------------------------------------------- refresh

    def refresh_data(self) -> None:
        self.rows = self.monitor.poll()
        table = self.query_one(ScheduleTable)
        table.show(self.rows)
        ids = [r.info.id for r in self.rows]
        if self._select_next in ids:
            table.move_cursor(row=ids.index(self._select_next), animate=False)
            self._select_next = None
        elif self._first_poll and self.rows:
            # Open on the first live container so the instruments have something to show.
            live = [i for i, r in enumerate(self.rows) if r.info.live]
            if live:
                table.move_cursor(row=live[0], animate=False)
            self._first_poll = False
        self._empty_state()
        self._rail()
        self._detail()
        tripped = {r.info.id for r in self.rows if r.trip}
        events = col.read_events(self.state_root, limit=40) + list(self.monitor.observed)
        events.sort(key=lambda e: e.ts, reverse=True)
        self.query_one(EventsPanel).show(events[:40], tripped)
        self.refresh_bindings()  # a status change may enable or disable keys

    def _selected(self) -> Row | None:
        sid = self.query_one(ScheduleTable).selected_id
        return next((r for r in self.rows if r.info.id == sid), None)

    def _detail(self) -> None:
        row = self._selected()
        self.query_one(CircuitPanel).show(row)
        iso_panel = self.query_one(IsolationPanel)
        procs = self.query_one(ProcessPanel)
        if row is None:
            iso_panel.show(None, "Select a container to compare what the host and it see.")
            procs.show(None, "Select a container to see its processes.")
        elif not row.info.live:
            iso_panel.show(None, "Not running: its namespaces ended with its last process.")
            procs.show(None, "Not running: no processes left in its cgroup.")
        else:
            iso_panel.show(col.read_isolation(row.info, self.proc_root),
                           f"Process {row.info.pid} is gone.")
            procs.show(col.process_tree(col.read_processes(row.info.cgroup, self.proc_root)))

    def _rail(self) -> None:
        live = sum(r.info.live for r in self.rows)
        trips = sum(bool(r.trip) for r in self.rows)
        n = len(self.rows)
        self.query_one("#rail-status", Static).update(
            f"{n} circuit{'s' if n != 1 else ''} · {live} live")
        badge = self.query_one("#rail-trips", Static)
        tripped = [r.info.id for r in self.rows if r.trip]
        ids = ", ".join(tripped[:2]) + (f" +{len(tripped) - 2}" if len(tripped) > 2 else "")
        badge.update(f"TRIPPED {ids} · a to acknowledge" if trips else "")
        badge.display = bool(trips)
        host = (self.proc_root / "sys/kernel/hostname")
        name = host.read_text().strip() if host.exists() else "?"
        self.query_one("#rail-host", Static).update(f"host {name} · cgroup v2 · refresh 1 s")

    def _empty_state(self) -> None:
        empty = self.query_one("#schedule-empty", Static)
        self.query_one(ScheduleTable).set_class(not self.rows, "-empty")
        if self.rows:
            empty.display = False
            return
        empty.display = True
        if not (self.state_root / "containers").is_dir():
            empty.update(f"No MiniBox state at {self.state_root}.\n"
                         "Install first: sudo scripts/install.sh")
        else:
            empty.update("No containers yet. Start one:\n"
                         "sudo minibox run -d --cpu 0.5 --mem 128M alpine /demo/cpu_hog.sh")

    # ----------------------------------------------------------------- events

    def on_data_table_row_highlighted(self, _: DataTable.RowHighlighted) -> None:
        self.query_one(ScheduleTable).show(self.rows)  # re-plain the newly selected row
        self._detail()
        self.refresh_bindings()

    # ----------------------------------------------------------------- actions (via the CLI)

    def check_action(self, action: str, parameters: tuple[object, ...]) -> bool | None:
        """Grey out keys that do not apply to the selected container (None = shown disabled)."""
        if action in ("quit",):
            return True
        if isinstance(self.screen, ModalScreen):
            return False  # a dialog is open: its own keys only
        if action not in ACTION_NEEDS:
            return True
        row = self._selected()
        if row is None:
            return None
        needs = ACTION_NEEDS[action]
        return True if needs is None or row.state_label in needs else None

    @work(thread=True, group="cli")
    def _cli(self, args: list[str], done: str) -> None:
        """Run `minibox <args>` off the UI thread; report the outcome as a toast."""
        res = actions.run_cli(args, self.state_root)
        self.call_from_thread(self._cli_done, args, res, done)

    def _cli_done(self, args: list[str], res: actions.Result, done: str) -> None:
        if res.ok:
            self.notify(done.format(out=res.output), timeout=3)
            if args[0] == "run":
                self._select_next = res.output.splitlines()[-1] if res.output else None
        else:
            self.notify(res.error, title=f"minibox {args[0]} failed", severity="error",
                        timeout=8)
        self.refresh_data()

    def action_new(self) -> None:
        def chosen(args: list[str] | None) -> None:
            if args:
                self.notify(f"minibox {' '.join(args)}", title="Starting", timeout=3)
                self._cli(args, "Started {out}.")
        self.push_screen(NewContainerScreen(col.list_images(self.state_root)), chosen)

    def action_stop(self) -> None:
        row = self._selected()
        if row is None:
            return
        cid = row.info.id

        def confirmed(yes: bool | None) -> None:
            if yes:
                self.notify(f"Stopping {cid}…", timeout=2)
                self._cli(["stop", "-t", str(STOP_TIMEOUT), cid], "Stopped {out}.")
        self.push_screen(ConfirmScreen(
            f"Stop {cid}?",
            f"SIGTERM to its PID 1; if it is still alive after {STOP_TIMEOUT} s, SIGKILL to "
            "every process in its cgroup (cgroup.kill).", "Stop"), confirmed)

    def action_pause(self) -> None:
        if row := self._selected():
            self._cli(["pause", row.info.id], "Paused {out}: cgroup.freeze = 1.")

    def action_resume(self) -> None:
        if row := self._selected():
            self._cli(["resume", row.info.id], "Resumed {out}: cgroup.freeze = 0.")

    def action_remove(self) -> None:
        row = self._selected()
        if row is None:
            return
        cid, live = row.info.id, row.info.live

        def confirmed(yes: bool | None) -> None:
            if yes:
                self._cli(["rm", "-f", cid], "Removed {out}.")
        self.push_screen(ConfirmScreen(
            f"Remove {cid}?",
            ("It is still running and will be killed first. " if live else "")
            + "Deletes its overlay (all its file changes), cgroup, log and state.", "Remove"),
            confirmed)

    def action_logs(self) -> None:
        if row := self._selected():
            self.push_screen(LogScreen(row.info.id,
                                       self.state_root / "logs" / f"{row.info.id}.log"))

    def action_exec(self) -> None:
        """Hand the terminal to `minibox exec <id> /bin/sh` (setns into the container), then
        come back. The dashboard is suspended meanwhile: one terminal, one foreground program."""
        row = self._selected()
        if row is None:
            return
        cid = row.info.id
        try:
            with self.suspend():
                print(f"\n  minibox exec {cid} /bin/sh   (type exit to return to the dashboard)\n",
                      flush=True)
                subprocess.run([actions.MINIBOX_BIN, "exec", cid, "/bin/sh"],
                               env=actions.cli_env(self.state_root), check=False)
        except SuspendNotSupported:
            self.notify(f"Run it in a shell: sudo minibox exec {cid} /bin/sh",
                        title="Exec needs a real terminal", severity="warning")
        except OSError as e:
            self.notify(str(e), title="minibox exec failed", severity="error")
        self.refresh_data()

    def action_acknowledge(self) -> None:
        row = self._selected()
        if row is None or not row.trip:
            tripped = [i for i, r in enumerate(self.rows) if r.trip]
            if not tripped:
                self.notify("Nothing is tripped.", timeout=2)
                return
            # Jump to the first tripped circuit; a second press acknowledges it.
            self.query_one(ScheduleTable).move_cursor(row=tripped[0], animate=False)
            self.notify(f"Press a again to acknowledge {self.rows[tripped[0]].info.id}.",
                        timeout=3)
            return
        self.monitor.acknowledge(row)
        self.refresh_data()


def main() -> None:
    if hasattr(os, "geteuid") and os.geteuid() != 0:
        print("note: run with sudo to read other processes' namespaces (/proc/<pid>/ns).")
    MiniBoxDashboard().run()


if __name__ == "__main__":
    main()
