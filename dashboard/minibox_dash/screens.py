"""Modal screens: confirm a destructive action, the new-container form, a container's log.

None of them change anything themselves: the confirm and form screens return what the user chose
and the app runs the matching `minibox` command (actions.py).
"""

from __future__ import annotations

from pathlib import Path

from textual.app import ComposeResult
from textual.containers import Horizontal, Vertical
from textual.screen import ModalScreen
from textual.widgets import Button, Checkbox, Input, Label, Log, Select, Static

from . import actions
from .widgets.common import Caption


class ConfirmScreen(ModalScreen[bool]):
    """Yes/no question. y or Enter confirms, n or Escape cancels."""

    BINDINGS = [("y", "answer(True)", "Yes"), ("n,escape", "answer(False)", "No")]

    def __init__(self, title: str, body: str, yes: str) -> None:
        super().__init__()
        self._title, self._body, self._yes = title, body, yes

    def compose(self) -> ComposeResult:
        with Vertical(classes="dialog"):
            yield Caption(self._title, "")
            yield Static(self._body, classes="dialog-body")
            with Horizontal(classes="dialog-buttons"):
                yield Button(self._yes, id="yes", variant="error")
                yield Button("Cancel", id="no")

    def on_mount(self) -> None:
        self.query_one("#yes", Button).focus()

    def on_button_pressed(self, event: Button.Pressed) -> None:
        self.dismiss(event.button.id == "yes")

    def action_answer(self, yes: bool) -> None:
        self.dismiss(yes)


class NewContainerScreen(ModalScreen["list[str] | None"]):
    """Form for `minibox run -d`: image, command, limits, network. Returns the CLI arguments."""

    BINDINGS = [("escape", "cancel", "Cancel")]

    def __init__(self, images: list[str]) -> None:
        super().__init__()
        self._images = images

    def compose(self) -> ComposeResult:
        with Vertical(classes="dialog", id="new-dialog"):
            yield Caption("New container", "minibox run -d")
            yield Label("Image")
            yield Select([(i, i) for i in self._images], id="image", allow_blank=not self._images,
                         value=self._images[0] if self._images else Select.BLANK,
                         prompt="no images: minibox image import …")
            yield Label("Workload preset")
            yield Select([(name, i) for i, (name, _, _) in enumerate(actions.PRESETS)],
                         id="preset", prompt="custom")
            yield Label("Command")
            yield Input(placeholder="sh /demo/cpu_hog.sh", id="command")
            with Horizontal(id="limits"):
                with Vertical():
                    yield Label("CPU (cores)")
                    yield Input(placeholder="no limit", id="cpu")
                with Vertical():
                    yield Label("Memory")
                    yield Input(placeholder="no limit", id="mem")
                with Vertical():
                    yield Label("PIDs")
                    yield Input(placeholder="no limit", id="pids")
            yield Checkbox("Own network (--net: veth on bridge mb0)", id="net")
            yield Static("", id="form-error")
            with Horizontal(classes="dialog-buttons"):
                yield Button("Run", id="run", variant="primary")
                yield Button("Cancel", id="cancel")

    def on_mount(self) -> None:
        self.query_one("#preset", Select).focus()

    def on_select_changed(self, event: Select.Changed) -> None:
        if event.select.id != "preset" or event.value is Select.BLANK:
            return
        _, command, limits = actions.PRESETS[int(event.value)]  # type: ignore[arg-type]
        self.query_one("#command", Input).value = command
        for key in ("cpu", "mem", "pids"):
            self.query_one(f"#{key}", Input).value = limits.get(key, "")

    def on_input_submitted(self, _: Input.Submitted) -> None:
        self._submit()

    def on_button_pressed(self, event: Button.Pressed) -> None:
        if event.button.id == "run":
            self._submit()
        else:
            self.dismiss(None)

    def action_cancel(self) -> None:
        self.dismiss(None)

    def _submit(self) -> None:
        image = self.query_one("#image", Select).value
        try:
            args = actions.run_args(
                "" if image is Select.BLANK else str(image),
                self.query_one("#command", Input).value,
                *(self.query_one(f"#{k}", Input).value for k in ("cpu", "mem", "pids")),
                net=self.query_one("#net", Checkbox).value,
            )
        except ValueError as e:
            self.query_one("#form-error", Static).update(str(e))
            return
        self.dismiss(args)


class LogScreen(ModalScreen[None]):
    """Follows logs/<id>.log (stdout/stderr of a detached container), like `minibox logs -f`.
    Reading a file is all it does; new bytes are appended once a second."""

    BINDINGS = [("escape,l,q", "close", "Close")]

    def __init__(self, cid: str, path: Path) -> None:
        super().__init__()
        self.cid, self.path, self._offset = cid, path, 0

    def compose(self) -> ComposeResult:
        with Vertical(classes="dialog", id="log-dialog"):
            yield Caption(f"Logs · {self.cid}", str(self.path))
            yield Log(id="log-body", highlight=False)
            yield Static("Esc closes · follows new output", classes="dialog-hint")

    def on_mount(self) -> None:
        self._pull()
        self.set_interval(1.0, self._pull)

    def _pull(self) -> None:
        log = self.query_one(Log)
        try:
            with self.path.open("rb") as f:
                f.seek(self._offset)
                data = f.read(256 * 1024)
        except OSError:
            if self._offset == 0 and not log.line_count:
                log.write_line("No log file: only detached containers (run -d) have logs.")
            return
        self._offset += len(data)
        if data:
            log.write(data.decode(errors="replace"))

    def action_close(self) -> None:
        self.dismiss(None)
