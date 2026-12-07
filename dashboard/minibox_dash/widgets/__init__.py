"""Dashboard widgets. Each takes model/collector data and renders it; none reads the kernel."""

from .circuit import CircuitPanel
from .events import EventsPanel
from .isolation import IsolationPanel
from .processes import ProcessPanel
from .schedule import ScheduleTable

__all__ = ["CircuitPanel", "EventsPanel", "IsolationPanel", "ProcessPanel", "ScheduleTable"]
