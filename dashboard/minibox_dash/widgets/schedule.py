"""The circuit schedule: one row per container, every reading beside its rating (limit)."""

from __future__ import annotations

from rich.text import Text
from textual.widgets import DataTable

from ..collectors import human_bytes
from ..model import Row

COLUMNS = (("id", "Container"), ("state", "State"), ("cpu", "CPU"), ("mem", "MEM"),
           ("pids", "PIDs"))
NUMERIC = {"cpu", "mem", "pids"}

TRIP_LABEL = {"oom": "OOM TRIP", "pids": "PIDS TRIP"}


class ScheduleTable(DataTable):
    """DataTable whose cells take their colours from component classes in app.tcss.
    Each usage cell reads "load/rating", the rating (kernel limit) in the rating colour."""

    COMPONENT_CLASSES = DataTable.COMPONENT_CLASSES | {
        "schedule--rating",
        "schedule--live",
        "schedule--paused",
        "schedule--trip",
        "schedule--dim",
        "schedule--load",
    }

    def __init__(self, **kw) -> None:
        super().__init__(cursor_type="row", zebra_stripes=False, **kw)
        for key, label in COLUMNS:
            self.add_column(Text(label, justify="right" if key in NUMERIC else "left"), key=key)

    @property
    def selected_id(self) -> str | None:
        if not self.row_count:
            return None
        return self.coordinate_to_cell_key(self.cursor_coordinate).row_key.value

    def show(self, rows: list[Row]) -> None:
        """Update cells in place when the set of containers is unchanged (no flicker, cursor and
        scroll stay put); rebuild only when containers were added or removed."""
        ids = [r.info.id for r in rows]
        current = [k.value for k in self.rows]
        selected = self.selected_id
        if ids == current:
            for row in rows:
                cells = self._cells(row, plain=row.info.id == selected)
                for (key, _), cell in zip(COLUMNS, cells):
                    self.update_cell(row.info.id, key, cell, update_width=True)
            return
        self.clear()
        for row in rows:
            self.add_row(*self._cells(row, plain=row.info.id == selected), key=row.info.id)
        if selected in ids:
            self.move_cursor(row=ids.index(selected), animate=False)

    # ----------------------------------------------------------------- cells

    def _style(self, name: str, plain: bool):
        # The cursor row is drawn plain so its text stays readable on the selection colour.
        return "" if plain else self.get_component_rich_style(f"schedule--{name}")

    def _pair(self, load: str, rating: str, plain: bool) -> Text:
        t = Text(justify="right")
        t.append(load, self._style("load", plain))
        t.append(f"/{rating}", self._style("rating", plain))
        return t

    def _state(self, row: Row, plain: bool) -> Text:
        if row.trip:  # a trip stays red even when selected
            return Text(f" {TRIP_LABEL[row.trip]} ", style=self._style("trip", False))
        label = row.state_label
        return Text(label, style=self._style(
            {"running": "live", "paused": "paused"}.get(label, "dim"), plain))

    def _cells(self, row: Row, plain: bool) -> list[Text]:
        u, lim = row.usage, row.info.limits
        cpu_r = (f"{u.cpu_limit_pct:.0f}%" if u.cpu_limit_pct is not None else "max") if u else (
            f"{float(lim['cpu']) * 100:.0f}%" if lim.get("cpu") else "max")
        cpu = "-" if row.cpu_pct is None else f"{row.cpu_pct:.0f}%"
        mem_r = human_bytes(u.mem_max) if u else str(lim.get("mem") or "max")
        pids_r = ("max" if u.pids_max is None else str(u.pids_max)) if u else str(
            lim.get("pids") or "max")
        return [
            Text(row.info.id, style=self._style("dim", plain) if not row.info.live else ""),
            self._state(row, plain),
            self._pair(cpu, cpu_r, plain),
            self._pair(human_bytes(u.mem_current) if u else "-", mem_r, plain),
            self._pair(str(u.pids_current) if u else "-", pids_r, plain),
        ]
