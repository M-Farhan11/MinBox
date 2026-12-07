"""Processes: the selected container's process tree, host PID beside the PID the container sees.

The list comes from the container's cgroup.procs (every process in the group), each described by
/proc/<pid>/stat (state, parent) and /proc/<pid>/status (NSpid, VmRSS).
"""

from __future__ import annotations

from rich.text import Text
from textual.app import ComposeResult
from textual.containers import Vertical
from textual.widgets import Static

from ..collectors import ProcNode, human_bytes
from .common import Caption


class ProcessPanel(Vertical):
    COMPONENT_CLASSES = {"procs--head", "procs--inner", "procs--branch", "procs--zombie",
                         "procs--running", "procs--row"}

    def compose(self) -> ComposeResult:
        yield Caption("Processes", "", id="procs-caption")
        yield Static("", id="procs-body")

    def show(self, tree: list[tuple[int, ProcNode]] | None, reason: str = "") -> None:
        cap = self.query_one("#procs-caption", Caption)
        body = self.query_one("#procs-body", Static)
        if tree is None:
            cap.set("Processes", "")
            body.update(reason)
            return
        cap.set(f"Processes · {len(tree)}", "cgroup.procs → /proc/<pid>/stat")
        body.update(self._lines(tree))

    def _lines(self, tree: list[tuple[int, ProcNode]]) -> Text:
        st = self.get_component_rich_style
        out = Text(no_wrap=True, overflow="ellipsis", style=st("procs--row"))
        out.append(f"{'HOST':>7} {'INSIDE':>6}  S {'RSS':>5}  COMMAND", st("procs--head"))
        if not tree:
            out.append("\n(no processes: the cgroup is empty)", st("procs--head"))
        for depth, p in tree:
            out.append("\n")
            out.append(f"{p.host_pid:>7} ")
            out.append(f"{p.inner_pid if p.inner_pid is not None else '?':>6}", st("procs--inner"))
            state_style = {"R": "procs--running", "Z": "procs--zombie"}.get(p.state)
            out.append(f"  {p.state}", st(state_style) if state_style else "")
            out.append(f" {human_bytes(p.rss) if p.rss else '-':>5}  ")
            if depth:
                out.append("  " * (depth - 1) + "└ ", st("procs--branch"))
            if p.state == "Z":
                out.append(f"[{p.name}] <defunct>", st("procs--zombie"))
            else:
                out.append(p.cmdline or f"[{p.name}]")
        return out
