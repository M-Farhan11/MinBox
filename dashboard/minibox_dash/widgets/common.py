"""Shared bits: the panel caption (label left, kernel source right)."""

from __future__ import annotations

from textual.app import ComposeResult
from textual.containers import Horizontal
from textual.widgets import Static


class Caption(Horizontal):
    """Panel heading with the kernel file the panel reads, always in the same place."""

    def __init__(self, label: str, source: str = "", **kw) -> None:
        super().__init__(**kw)
        self._label, self._source = label, source

    def compose(self) -> ComposeResult:
        yield Static(self._label, classes="caption-label")
        yield Static(self._source, classes="caption-src")

    def set(self, label: str | None = None, source: str | None = None) -> None:
        if label is not None:
            self.query_one(".caption-label", Static).update(label)
        if source is not None:
            self.query_one(".caption-src", Static).update(source)
