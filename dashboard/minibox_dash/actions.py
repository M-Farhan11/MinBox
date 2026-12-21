"""Actions: the dashboard's only way to change anything is to run the `minibox` CLI.

The dashboard never writes cgroup files or state JSON itself. Stop, pause, new container, …
become `minibox <verb> …` child processes (fork + exec), so every change goes through the same
code path, the same validation and the same flock as a command typed in a shell.
"""

from __future__ import annotations

import os
import shlex
import shutil
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Sequence

# MINIBOX_BIN lets tests point at a fake CLI; otherwise use the installed one.
MINIBOX_BIN = os.environ.get("MINIBOX_BIN") or shutil.which("minibox") or "minibox"

# Preset commands for the new-container form (scripts/demo is mounted at /demo in every
# container). Each pairs a workload with the limit it demonstrates.
PRESETS: list[tuple[str, str, dict[str, str]]] = [
    ("CPU hog (cpu.max)", "sh /demo/cpu_hog.sh 2", {"cpu": "0.5"}),
    ("Memory hog (OOM killer)", "sh /demo/mem_hog.sh", {"mem": "64M"}),
    ("Fork bomb (pids.max)", "sh /demo/fork_bomb.sh", {"pids": "30"}),
    ("Idle shell loop", "sh -c 'while :; do sleep 1; done'", {}),
]


@dataclass(frozen=True)
class Result:
    ok: bool
    output: str  # stdout, stripped (e.g. the new container's ID)
    error: str  # the CLI's error message without the "minibox: error: " prefix


def cli_env(state_root: Path) -> dict[str, str]:
    """Run the CLI against the same state directory the dashboard is showing."""
    return {**os.environ, "MINIBOX_ROOT": str(state_root)}


def run_cli(args: list[str], state_root: Path, timeout: float = 60) -> Result:
    """Run `minibox <args>` and wait for it (called from a worker thread, never the UI)."""
    try:
        p = subprocess.run([MINIBOX_BIN, *args], capture_output=True, text=True,
                           timeout=timeout, env=cli_env(state_root), stdin=subprocess.DEVNULL)
    except FileNotFoundError:
        return Result(False, "", f"{MINIBOX_BIN} not found (install with scripts/install.sh)")
    except subprocess.TimeoutExpired:
        return Result(False, "", f"minibox {args[0]} did not finish within {timeout:.0f} s")
    return Result(p.returncode == 0, p.stdout.strip(), error_text(p.stderr, p.returncode))


def error_text(stderr: str, code: int) -> str:
    lines = [ln for ln in stderr.strip().splitlines() if ln.strip()]
    errors = [ln.removeprefix("minibox: error: ") for ln in lines if "error:" in ln]
    if errors:
        return errors[-1]
    return lines[-1].removeprefix("minibox: ") if lines else f"exit code {code}"


def run_args(image: str, command: str, cpu: str = "", mem: str = "", pids: str = "",
             net: bool = False, weight: str = "", no_net: bool = False,
             volumes: Sequence[str] = ()) -> list[str]:
    """Build `minibox run -d …` arguments from the new-container form. Limit values are passed
    through unchanged: the CLI validates them (cg_validate_limits) and its message is shown."""
    if not image:
        raise ValueError("choose an image")
    try:
        argv = shlex.split(command)
    except ValueError as e:  # unbalanced quotes
        raise ValueError(f"command: {e}") from None
    args = ["run", "-d"]
    for flag, value in (("--cpu", cpu), ("--mem", mem), ("--pids", pids),
                        ("--cpu-weight", weight)):
        if value.strip():
            args += [flag, value.strip()]
    if net:
        args.append("--net")
    if no_net:
        args.append("--no-net")
    for v in volumes:  # SRC:DST[:ro]
        args += ["-v", v]
    # Option parsing in `minibox run` stops at the image name, so the command needs no "--".
    return [*args, image, *argv]
