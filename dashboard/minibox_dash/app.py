"""Textual application: layout, 1 s refresh, key bindings.

Read-only: data comes from collectors via model.Monitor. Actions that change containers
(stop, pause, …) arrive in Phase 6 and will shell out to the `minibox` CLI.
"""

from __future__ import annotations

import os
from pathlib import Path

from textual.app import App, ComposeResult
from textual.containers import Horizontal, Vertical
from textual.widgets import DataTable, Footer, Static

from . import collectors as col
from .model import Monitor, Row
from .theme import PANEL_SCHEDULE
from .widgets import CircuitPanel, EventsPanel, IsolationPanel, ScheduleTable
from .widgets.common import Caption

REFRESH_SECONDS = 1.0


class MiniBoxDashboard(App):
    """MiniBox live dashboard: the Panel Schedule."""

    CSS_PATH = "app.tcss"
    ENABLE_COMMAND_PALETTE = False
    TITLE = "MiniBox"
    BINDINGS = [
        ("a", "acknowledge", "Acknowledge trip"),
        ("q", "quit", "Quit"),
    ]

    def __init__(self, state_root: Path = col.STATE_ROOT, proc_root: Path = col.PROC_ROOT):
        super().__init__()
        self.state_root, self.proc_root = state_root, proc_root
        self.monitor = Monitor(state_root)
        self.rows: list[Row] = []
        self._first_poll = True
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
            with Vertical(id="schedule", classes="field"):
                yield Caption("Circuit schedule", str(self.state_root / "containers"))
                yield ScheduleTable(id="schedule-table")
                yield Static("", id="schedule-empty")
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
        if self._first_poll and self.rows:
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

    def _selected(self) -> Row | None:
        sid = self.query_one(ScheduleTable).selected_id
        return next((r for r in self.rows if r.info.id == sid), None)

    def _detail(self) -> None:
        row = self._selected()
        self.query_one(CircuitPanel).show(row)
        iso_panel = self.query_one(IsolationPanel)
        if row is None:
            iso_panel.show(None, "Select a container to compare what the host and it see.")
        elif not row.info.live:
            iso_panel.show(None, "Not running: its namespaces ended with its last process.")
        else:
            iso_panel.show(col.read_isolation(row.info, self.proc_root),
                           f"Process {row.info.pid} is gone.")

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
