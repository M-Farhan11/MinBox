"""Isolation: host view and container view twinned around a rail of keys.

A namespace is identified by the inode number behind /proc/<pid>/ns/<type>. Different inode
from the host's PID 1 = the container has its own namespace of that type.
"""

from __future__ import annotations

from rich.table import Table
from rich.text import Text
from textual.app import ComposeResult
from textual.containers import Vertical
from textual.widgets import Static

from ..collectors import NAMESPACES, Isolation
from .common import Caption


class IsolationPanel(Vertical):
    COMPONENT_CLASSES = {"iso--key", "iso--host", "iso--own", "iso--shared", "iso--head"}

    def compose(self) -> ComposeResult:
        yield Caption("Isolation · host vs container", id="iso-caption")
        yield Static("", id="iso-body")

    def show(self, iso: Isolation | None, reason: str = "") -> None:
        body = self.query_one("#iso-body", Static)
        if iso is None:
            self.query_one("#iso-caption", Caption).set(source="")
            body.update(reason)
            return
        self.query_one("#iso-caption", Caption).set(source=f"/proc/{iso.host_pid}/ns/*")
        body.update(self._table(iso))

    def _table(self, iso: Isolation) -> Table:
        st = self.get_component_rich_style
        t = Table.grid(expand=True, padding=(0, 1))
        t.add_column(justify="right", ratio=1)
        t.add_column(justify="center", width=12)
        t.add_column(justify="left", ratio=1)
        t.add_row(Text("host sees", st("iso--head")), Text(""),
                  Text("container sees", st("iso--head")))

        def row(key: str, host: object, inside: object, own: bool) -> None:
            t.add_row(Text(str(host), st("iso--host")), Text(key, st("iso--key")),
                      Text(str(inside), st("iso--own" if own else "iso--shared")))

        inner = "?" if iso.container_pid is None else iso.container_pid
        row("PID", iso.host_pid, inner, True)
        row("hostname", iso.host_hostname, iso.container_hostname, True)
        for ns in NAMESPACES:
            h, c = iso.host_ns.get(ns), iso.container_ns.get(ns)
            if c is None:
                row(f"{ns} ns", h or "?", "needs sudo", False)
            elif c == h:
                row(f"{ns} ns", h, f"{c} (shared)", False)
            else:
                row(f"{ns} ns", h if h is not None else "?", c, True)
        if iso.container_ip:
            row("IP", iso.host_ip or "?", iso.container_ip, True)
        else:
            row("IP", "host's interfaces", "same (no --net)", False)
        return t
