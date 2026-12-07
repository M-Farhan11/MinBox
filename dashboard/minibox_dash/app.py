"""Textual application entry point. Layout and widgets arrive in Phases 5–6."""

from __future__ import annotations

from textual.app import App, ComposeResult
from textual.widgets import Footer, Header, Static


class MiniBoxDashboard(App):
    """MiniBox live dashboard."""

    CSS_PATH = "app.tcss"
    TITLE = "MiniBox Dashboard"
    BINDINGS = [("q", "quit", "Quit")]

    def compose(self) -> ComposeResult:
        yield Header()
        yield Static("Dashboard coming in Phase 5.", id="placeholder")
        yield Footer()


def main() -> None:
    MiniBoxDashboard().run()


if __name__ == "__main__":
    main()
