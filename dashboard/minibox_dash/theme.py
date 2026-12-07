"""The Panel Schedule theme: a distribution board and its printed circuit directory.

Colours (see DESIGN.md at the project root):
- enamel enclosure ground, lighter flat fields for panels (no box borders)
- copper header rail and key rail
- IEC wire colours as data series: brown = CPU, black = memory, grey = PIDs
- blue = selection, red = trip only, green = live, amber = frozen/paused
Light ground on purpose: the dashboard is shown on projectors in lit rooms.
"""

from __future__ import annotations

from textual.theme import Theme

ENAMEL = "#D8DBD7"  # neutral-cool enclosure enamel (RAL 7035 family), not cream
FIELD = "#F4F5F3"
FIELD_2 = "#E7E9E6"
COPPER = "#9A4F20"
INK = "#1C1C1C"

PANEL_SCHEDULE = Theme(
    name="panel-schedule",
    primary=COPPER,
    secondary="#2E64A8",
    accent="#2E64A8",
    foreground=INK,
    background=ENAMEL,
    surface=FIELD,
    panel=FIELD_2,
    success="#24772F",
    warning="#E3A21A",  # amber: used as a tag background (paused), with ink text
    error="#C42F25",
    dark=False,
    variables={
        "rating": "#6B3F22",  # brown: printed ratings (limits) and the CPU series
        "wire-mem": INK,  # black conductor: memory series
        "wire-pids": "#6F7275",  # grey conductor: PIDs series
        "dim": "#545854",  # captions, kernel-file citations
        "on-copper": "#FFF6EC",
        "trip-wash": "#F6DEDA",  # background of a tripped event line
        "trip-ink": "#A8261B",  # text on the trip wash (≈5.5:1)
        "footer-key-foreground": "#FFF6EC",
        "footer-key-background": COPPER,
        "footer-description-foreground": ENAMEL,
        "footer-background": INK,
        "block-cursor-background": "#2E64A8",
        "block-cursor-foreground": "#FFFFFF",
        "block-cursor-text-style": "none",
    },
)
