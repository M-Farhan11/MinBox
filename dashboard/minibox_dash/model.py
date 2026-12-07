"""Sampling model: turns successive collector reads into what the screen shows.

Collectors are stateless; CPU % and history need two samples over time, and the trip latch needs
to remember what the user already acknowledged. That state lives here, not in widgets, so it can
be tested with fake trees and an injected clock.
"""

from __future__ import annotations

import time
from collections import deque
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable

from . import collectors as col

HISTORY = 120  # CPU samples kept per container (one per refresh)
OBSERVED_MAX = 50  # dashboard-observed events kept


@dataclass
class Row:
    """Everything the dashboard shows for one container at one refresh."""

    info: col.ContainerInfo
    usage: col.Usage | None
    cpu_pct: float | None  # None until two samples exist, or when not live
    history: list[float]
    trip: str | None  # "oom" | "pids" while latched (not yet acknowledged), else None

    @property
    def state_label(self) -> str:
        if self.usage is not None and self.usage.frozen and self.info.status == "running":
            return "paused"  # cgroup.freeze took effect before state.json caught up
        return self.info.status.replace("_", " ")


@dataclass
class _Track:
    prev: col.Usage | None = None
    prev_t: float = 0.0
    history: deque[float] = field(default_factory=lambda: deque(maxlen=HISTORY))
    pids_rejected: int = 0  # last pids.events max seen, to notice new fork() refusals
    pids_burst: bool = False  # refusals rose on the previous poll too (one event per burst)


class Monitor:
    """Polls state + cgroups once per call and keeps per-container history and trip latches."""

    def __init__(
        self,
        state_root: Path = col.STATE_ROOT,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.state_root = state_root
        self.clock = clock
        self._tracks: dict[str, _Track] = {}
        # id -> (oom_kill, pids_rejected) counters the user has acknowledged
        self._acked: dict[str, tuple[int, int]] = {}
        # Enforcements the engine does not log itself (pids.max refusals happen inside the
        # container, no minibox command sees them), newest last.
        self.observed: deque[col.Event] = deque(maxlen=OBSERVED_MAX)

    def poll(self) -> list[Row]:
        now = self.clock()
        rows: list[Row] = []
        seen: set[str] = set()
        for info in col.list_containers(self.state_root):
            seen.add(info.id)
            track = self._tracks.setdefault(info.id, _Track())
            usage = col.read_usage(info.cgroup) if info.live else None
            cpu = None
            if usage is not None and track.prev is not None:
                cpu = col.cpu_percent(track.prev, usage, now - track.prev_t)
                track.history.append(cpu)
            track.prev, track.prev_t = (usage, now) if usage is not None else (None, 0.0)
            if usage is not None:
                rising = usage.pids_rejected > track.pids_rejected
                if rising and not track.pids_burst:  # a fork bomb refuses every second
                    self._observe_pids(info, usage, usage.pids_rejected - track.pids_rejected)
                track.pids_burst, track.pids_rejected = rising, usage.pids_rejected
            rows.append(Row(info, usage, cpu, list(track.history), self._trip(info, usage)))
        for gone in set(self._tracks) - seen:  # container removed with `minibox rm`
            self._tracks.pop(gone, None)
            self._acked.pop(gone, None)
        return rows

    def _observe_pids(self, info: col.ContainerInfo, usage: col.Usage, new: int) -> None:
        ts = datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")
        limit = "max" if usage.pids_max is None else str(usage.pids_max)
        self.observed.append(col.Event(ts, info.id, "pids_max",
                                       f"pids.max {limit} reached · {new} fork() refused"))

    # ----------------------------------------------------------------- trip latch

    @staticmethod
    def _counters(info: col.ContainerInfo, usage: col.Usage | None) -> tuple[int, int]:
        oom = usage.oom_kill if usage else 0
        if info.status == "oom_killed":
            oom = max(oom, 1)  # cgroup is gone after the kill; state.json remembers it
        return oom, (usage.pids_rejected if usage else 0)

    def _trip(self, info: col.ContainerInfo, usage: col.Usage | None) -> str | None:
        """A trip is a kernel enforcement the user has not acknowledged yet:
        memory.events oom_kill (OOM killer fired) or pids.events max (fork refused)."""
        oom, pids = self._counters(info, usage)
        a_oom, a_pids = self._acked.get(info.id, (0, 0))
        if oom > a_oom:
            return "oom"
        if pids > a_pids:
            return "pids"
        return None

    def acknowledge(self, row: Row) -> None:
        """Reset the latch for this container; a later kill or refusal trips it again."""
        self._acked[row.info.id] = self._counters(row.info, row.usage)
        row.trip = None
