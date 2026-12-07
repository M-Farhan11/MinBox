"""Drawn instruments: the CPU trace under its rating line, and a load-vs-rating bar.

Colours come from component classes styled in app.tcss, never from this file.
"""

from __future__ import annotations

import math

from rich.text import Text
from textual.reactive import reactive
from textual.widget import Widget

EIGHTHS = " ▁▂▃▄▅▆▇█"


class TraceGraph(Widget):
    """Column chart of recent CPU % (newest on the right) with the cpu.max rating drawn as a
    dashed line. When the kernel throttles the group, the bars flatten just under that line.
    Bars stay one colour above the rating too: red is reserved for trips."""

    COMPONENT_CLASSES = {"trace--bar", "trace--rating"}

    values: reactive[tuple[float, ...]] = reactive((), layout=False)
    limit: reactive[float | None] = reactive(None)

    def render(self) -> Text:
        width, height = self.size.width, self.size.height
        if width <= 0 or height <= 0:
            return Text()
        data = list(self.values)[-width:]
        data = [0.0] * (width - len(data)) + data
        peak = max(data, default=0.0)
        bar = self.get_component_rich_style("trace--bar")
        rating = self.get_component_rich_style("trace--rating")
        # The rating sits on a fixed row (counted from the bottom) at ~3/4 height; the scale is
        # chosen so a trace exactly at the rating fills every row below it and the dashes rest
        # directly on top of it.
        lim_row = None
        top = max(peak * 1.1, 100.0)
        if self.limit:
            lim_row = max(1, min(height - 1, round(height * 0.75)))
            top = max(self.limit * height / lim_row, peak * 1.1)
        out = Text(no_wrap=True, overflow="crop")
        for b in range(height - 1, -1, -1):
            for v in data:
                # floor, not round: a near-zero load draws nothing rather than a sliver row
                fill = max(0, min(8, math.floor(v / top * height * 8) - b * 8))
                if fill:
                    out.append(EIGHTHS[fill], bar)
                elif b == lim_row:
                    out.append("╌", rating)
                else:
                    out.append(" ")
            if b:
                out.append("\n")
        return out


class LimitBar(Widget):
    """Horizontal bar: current reading as a share of its kernel limit (memory.max, pids.max).
    With no limit ("max") the track stays empty: there is nothing to measure against."""

    COMPONENT_CLASSES = {"limitbar--fill", "limitbar--track"}

    DEFAULT_CSS = "LimitBar { height: 1; }"

    value: reactive[float] = reactive(0.0)
    maximum: reactive[float | None] = reactive(None)

    def render(self) -> Text:
        width = self.size.width
        frac = 0.0
        if self.maximum:
            frac = max(0.0, min(1.0, self.value / self.maximum))
        filled = round(frac * width)
        if frac > 0 and filled == 0:
            filled = 1  # any load is visible
        out = Text(no_wrap=True, overflow="crop")
        out.append(" " * filled, self.get_component_rich_style("limitbar--fill"))
        out.append(" " * (width - filled), self.get_component_rich_style("limitbar--track"))
        return out
