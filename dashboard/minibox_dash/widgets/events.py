"""Events: engine events from events.log, newest first; kernel enforcement lines stand out."""

from __future__ import annotations

from datetime import datetime

from rich.text import Text
from textual.app import ComposeResult
from textual.containers import Vertical
from textual.widgets import Static

from ..collectors import Event
from .common import Caption

ENFORCEMENT = {"oom_kill", "pids_max"}
LABELS = {"oom_kill": "OOM kill", "pids_max": "PIDs limit"}


def clock(ts: str) -> str:
    """ISO UTC timestamp -> local HH:MM:SS (fromisoformat needs +00:00, not Z, before 3.11)."""
    try:
        return datetime.fromisoformat(ts.replace("Z", "+00:00")).astimezone().strftime("%H:%M:%S")
    except ValueError:
        return ts[:8]


class EventsPanel(Vertical):
    COMPONENT_CLASSES = {"events--time", "events--trip", "events--empty"}

    def compose(self) -> ComposeResult:
        yield Caption("Events", "events.log")
        yield Static("", id="events-body")

    def show(self, events: list[Event], tripped: set[str]) -> None:
        st = self.get_component_rich_style
        out = Text(no_wrap=True, overflow="ellipsis")
        if not events:
            out.append("No events yet. Start a container with minibox run.", st("events--empty"))
        for i, e in enumerate(events):
            if i:
                out.append("\n")
            hot = e.type in ENFORCEMENT and e.id in tripped
            line = Text(no_wrap=True, overflow="ellipsis", style=st("events--trip") if hot else "")
            line.append(clock(e.ts), st("events--time") if not hot else "")
            kind = LABELS.get(e.type, e.type.replace("_", " "))
            line.append(f"  {e.id}  {kind}")
            if e.msg:
                line.append(f" · {e.msg}")
            if hot:
                line.append("  · a acknowledges")
            out.append_text(line)
        self.query_one("#events-body", Static).update(out)
