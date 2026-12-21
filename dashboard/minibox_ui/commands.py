"""Turn what the user clicked into `minibox` command lines.

The control panel has no private way to change containers: like the dashboard it only runs the CLI
(minibox_dash.actions). This module is the single place where form values become arguments, so the
command shown on the page is exactly the command that runs.
"""

from __future__ import annotations

import shlex
from dataclasses import dataclass
from typing import Any

from minibox_dash import actions

# PID 1 of a container that waits for work. A loop, not `sleep infinity`: the shell also reaps
# orphaned processes, which is the job of PID 1 in every PID namespace.
IDLE = "sh -c 'while :; do sleep 1; done'"

NETWORKS = ("none", "private", "host")
MAX_LOOPS, MAX_PROCS = 64, 500
MIB = 1024 * 1024


def _text(form: dict[str, Any], key: str) -> str:
    value = form.get(key)
    return "" if value is None else str(value).strip()


def _volumes(form: dict[str, Any]) -> list[str]:
    rows = form.get("volumes") or []
    if not isinstance(rows, list) or not all(isinstance(v, dict) for v in rows):
        raise ValueError("Shared folders are not in the expected form.")
    out = []
    for v in rows:
        src, dst = _text(v, "src"), _text(v, "dst")
        if not src and not dst:
            continue  # an empty row the user added and did not fill in
        if not src.startswith("/") or not dst.startswith("/"):
            raise ValueError("A shared folder needs two full paths, both starting with /.")
        if ":" in src or ":" in dst:
            raise ValueError("Shared folder paths cannot contain a colon.")
        out.append(f"{src}:{dst}:{'rw' if v.get('mode') == 'rw' else 'ro'}")
    return out


def run_args(form: dict[str, Any], images: list[str]) -> list[str]:
    """New-container form -> `run -d ...`. Limits are validated by the CLI, not here."""
    image = _text(form, "image")
    if not image:
        raise ValueError("Choose an image.")
    if image not in images:
        raise ValueError(f"There is no image called {image}.")
    network = _text(form, "network") or "none"
    if network not in NETWORKS:
        raise ValueError("Choose a network option.")
    return actions.run_args(
        image, _text(form, "command") or IDLE,
        cpu=_text(form, "cpu"), mem=_text(form, "mem"), pids=_text(form, "pids"),
        weight=_text(form, "weight"), net=network == "private", no_net=network == "none",
        volumes=_volumes(form))


def display(args: list[str]) -> str:
    """The command as the user would type it in a shell."""
    return shlex.join(["sudo", "minibox", *args])


@dataclass(frozen=True)
class Room:
    """What bounds the work: the container's own limits and the host's free memory."""

    mem_max: int | None
    pids_max: int | None
    host_mem_free: int


def _number(amount: Any, low: int, high: int, what: str) -> str:
    try:
        n = int(amount)
    except (TypeError, ValueError):
        raise ValueError(f"Enter a whole number of {what}.") from None
    if not low <= n <= high:
        raise ValueError(f"Choose between {low} and {high} {what}.")
    return str(n)


def work_args(cid: str, kind: str, amount: Any, room: Room) -> list[str]:
    """A work button -> `exec <id> sh /demo/...`. Work that only stops at a limit is refused
    when that limit is not set: without it, the host itself would be what runs out."""
    if kind == "cpu":
        script = ["cpu_hog.sh", _number(amount, 1, MAX_LOOPS, "busy loops")]
    elif kind == "mem":
        # Asking for more than the container's limit is fine (that is the OOM demonstration);
        # without a limit, never take more than half of what the host has free.
        high = 65536 if room.mem_max else max(4, room.host_mem_free // 2 // MIB)
        script = ["mem_hog.sh", "4", _number(amount, 4, high, "MB")]
    elif kind == "mem-max":
        if room.mem_max is None:
            raise ValueError("This container has no memory limit, so this would fill the host.")
        script = ["mem_hog.sh"]
    elif kind == "procs":
        script = ["fork_bomb.sh", _number(amount, 1, MAX_PROCS, "processes")]
    elif kind == "procs-max":
        if room.pids_max is None:
            raise ValueError("This container has no process limit, so this would fill the host.")
        script = ["fork_bomb.sh"]
    else:
        raise ValueError("Unknown kind of work.")
    return ["exec", cid, "sh", f"/demo/{script[0]}", *script[1:]]


def end_all_args(cid: str) -> list[str]:
    # kill(-1) signals every process the caller can see except itself and PID 1. Inside the
    # container's PID namespace that is exactly the container's work, and never a host process.
    return ["exec", cid, "kill", "-9", "-1"]


def end_one_args(cid: str, inner_pid: Any) -> list[str]:
    try:
        pid = int(inner_pid)
    except (TypeError, ValueError):
        raise ValueError("Not a process number.") from None
    if pid <= 1:
        raise ValueError("Process 1 is the container itself. Use Stop.")
    return ["exec", cid, "kill", "-9", str(pid)]
