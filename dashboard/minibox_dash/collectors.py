"""Collectors: pure functions that read kernel data for the dashboard.

They read (never write) the MiniBox state directory, /sys/fs/cgroup and /proc.
Every function takes its root paths as parameters so tests can use fake trees.
Implemented in Phase 5 (see docs/DESIGN.md §8).
"""

from __future__ import annotations

import os
from pathlib import Path

STATE_ROOT = Path(os.environ.get("MINIBOX_ROOT", "/var/lib/minibox"))
CGROUP_ROOT = Path(os.environ.get("MINIBOX_CGROUP_FS", "/sys/fs/cgroup")) / "minibox"
PROC_ROOT = Path("/proc")
