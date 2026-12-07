"""The selected circuit: headline readings in block figures, CPU trace under its rating line,
memory and PIDs bars against memory.max and pids.max."""

from __future__ import annotations

from pathlib import PurePosixPath

from rich.text import Text
from textual.app import ComposeResult
from textual.containers import Horizontal, Vertical
from textual.widgets import Digits, Static

from ..collectors import human_bytes
from ..model import Row
from .common import Caption
from .graphs import LimitBar, TraceGraph


class Reading(Vertical):
    """One headline number with its unit and rating underneath."""

    def compose(self) -> ComposeResult:
        yield Digits("-", classes="reading-figure")
        yield Static("", classes="reading-unit")

    def set(self, figure: str, unit: str | Text) -> None:
        self.query_one(Digits).update(figure)
        self.query_one(".reading-unit", Static).update(unit)


class CircuitPanel(Vertical):
    COMPONENT_CLASSES = {"circuit--rating"}

    def compose(self) -> ComposeResult:
        yield Caption("No container selected", id="circuit-caption")
        with Vertical(id="instruments"):
            with Horizontal(id="readings"):
                yield Reading(id="read-cpu")
                yield Reading(id="read-mem")
                yield Reading(id="read-pids")
            yield Caption("CPU · last 2 min", "", classes="sub", id="cpu-caption")
            yield TraceGraph(id="cpu-trace")
            yield Caption("Memory", "memory.max", classes="sub", id="mem-caption")
            yield LimitBar(id="mem-bar")
            yield Caption("PIDs", "pids.max", classes="sub", id="pids-caption")
            yield LimitBar(id="pids-bar")
        yield Static("", id="circuit-note")

    def show(self, row: Row | None) -> None:
        cap = self.query_one("#circuit-caption", Caption)
        note = self.query_one("#circuit-note", Static)
        instruments = self.query_one("#instruments")
        if row is None:
            cap.set("No container selected", "")
            instruments.display = False
            note.update("Pick a container in the schedule (arrow keys).")
            return
        info, u = row.info, row.usage
        # "sh /demo/cpu_hog.sh 2" → cpu_hog.sh: the first path argument, else the program.
        prog = next((PurePosixPath(a).name for a in info.command[1:] if "/" in a),
                    PurePosixPath(info.command[0]).name) if info.command else "?"
        cap.set(f"{info.id} · {prog}", str(info.cgroup))
        if u is None:
            instruments.display = False
            code = "" if info.exit_code is None else f", exit code {info.exit_code}"
            why = ("The OOM killer ended it when memory.max was reached. "
                   if info.status == "oom_killed" else "")
            note.update(f"Not running ({row.state_label}{code}). {why}"
                        "Its cgroup was removed, so there are no live readings.")
            return
        instruments.display = True
        note.update(self._throttle_note(row))
        self._readings(row)
        self.query_one("#pids-bar").set_class(row.trip == "pids", "-tripped")
        trace = self.query_one("#cpu-trace", TraceGraph)
        trace.values, trace.limit = tuple(row.history), u.cpu_limit_pct
        quota = "max" if u.cpu_quota_usec is None else str(u.cpu_quota_usec)
        rating = "no limit" if u.cpu_limit_pct is None else f"rating {u.cpu_limit_pct:.0f}%"
        self.query_one("#cpu-caption", Caption).set(
            source=f"{rating} · cpu.max {quota} {u.cpu_period_usec}"
        )
        self._bar("mem", u.mem_current, u.mem_max,
                  f"Memory {human_bytes(u.mem_current)} / {human_bytes(u.mem_max)}")
        pmax = "max" if u.pids_max is None else str(u.pids_max)
        self._bar("pids", u.pids_current, u.pids_max, f"PIDs {u.pids_current} / {pmax}")

    # ----------------------------------------------------------------- parts

    def _readings(self, row: Row) -> None:
        u = row.usage
        assert u is not None
        rating = self.get_component_rich_style("circuit--rating")

        def unit(text: str, limit: str) -> Text:
            return Text.assemble(text, (limit, rating))

        cpu_lim = "no limit" if u.cpu_limit_pct is None else f"{u.cpu_limit_pct:.0f}% rating"
        cpu = "-" if row.cpu_pct is None else f"{row.cpu_pct:.0f}"
        self.query_one("#read-cpu", Reading).set(cpu, unit("% CPU of ", cpu_lim))
        mib = u.mem_current / (1024 * 1024)
        fig = f"{mib:.1f}" if mib < 10 else f"{mib:.0f}"
        self.query_one("#read-mem", Reading).set(fig, unit("MiB of ", human_bytes(u.mem_max)))
        pmax = "max" if u.pids_max is None else str(u.pids_max)
        self.query_one("#read-pids", Reading).set(str(u.pids_current), unit("PIDs of ", pmax))

    def _bar(self, name: str, value: int, maximum: int | None, label: str) -> None:
        bar = self.query_one(f"#{name}-bar", LimitBar)
        bar.value, bar.maximum = float(value), (float(maximum) if maximum else None)
        self.query_one(f"#{name}-caption", Caption).set(label=label)

    @staticmethod
    def _throttle_note(row: Row) -> str:
        u = row.usage
        assert u is not None
        parts = []
        if u.nr_throttled:
            parts.append(f"throttled in {u.nr_throttled} periods "
                         f"({u.throttled_usec / 1e6:.1f} s held back by cpu.max)")
        if u.pids_rejected:
            parts.append(f"{u.pids_rejected} fork() calls refused by pids.max")
        if u.frozen:
            parts.append("frozen by cgroup.freeze")
        return " · ".join(parts)
