"""The panel's MiniBox terminal: a prompt that runs `minibox` commands and nothing else.

The server runs as root, so handing the browser a root shell would mean handing over the machine.
Here a line is split into words and passed to minibox as arguments (execve); no shell ever
interprets it, so `ps; reboot` or `$(...)` are just odd arguments that minibox rejects.
"""

from __future__ import annotations

import shlex
import signal
import subprocess

from minibox_dash import actions
from minibox_dash import collectors as col

VERBS = ["commit", "diff", "exec", "explain", "help", "image", "images", "judge", "logs", "pause",
         "ps", "resume", "rm", "run", "stop", "version"]


def parse(line: str) -> list[str]:
    """`sudo minibox ps -a`, `minibox ps -a` and `ps -a` all mean the same here."""
    words = shlex.split(line)
    if words[:1] == ["sudo"]:
        words = words[1:]
    if words[:1] == ["minibox"]:
        words = words[1:] or ["help"]
    if words and words[0].startswith("__"):  # the engine's internal verbs
        raise ValueError(f"unknown command '{words[0]}'")
    return words


def complete(text: str, state: int) -> str | None:
    options = [*VERBS, *(c.id for c in col.list_containers()), *col.list_images()]
    hits = [o + " " for o in options if o.startswith(text)]
    return hits[state] if state < len(hits) else None


def main() -> None:
    try:
        import readline
        readline.set_completer(complete)
        readline.set_completer_delims(" ")
        readline.parse_and_bind("tab: complete")
    except ImportError:
        pass
    print("MiniBox terminal. Type any minibox command, for example: ps -a")
    print("Tab completes commands and container names. Up arrow repeats.\n")
    while True:
        try:
            words = parse(input("minibox> "))
        except EOFError:
            print()
            return
        except KeyboardInterrupt:
            print()
            continue
        except ValueError as e:
            print(f"minibox: error: {e}")
            continue
        if not words:
            continue
        if words[0] in ("exit", "quit"):
            return
        if words[0] == "clear":
            print("\033[2J\033[H", end="", flush=True)
            continue
        # Ctrl-C belongs to the running command. A no-op handler (not SIG_IGN, which the child
        # would inherit) keeps this prompt alive meanwhile.
        old = signal.signal(signal.SIGINT, lambda *_: None)
        try:
            subprocess.run([actions.MINIBOX_BIN, *words], check=False)
        except OSError as e:
            print(f"minibox: error: {e}")
        finally:
            signal.signal(signal.SIGINT, old)


if __name__ == "__main__":
    main()
