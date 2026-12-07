---
version: 1
slug: "dashboard-minibox-dash-app-py"
primary_target: "dashboard/minibox_dash/app.py"
related_targets: ["dashboard/minibox_dash/app.tcss"]
---

# Surface: MiniBox live dashboard (Textual TUI)

Mode: Operate. Users: developer operating containers + viva examiner watching (both, see PRODUCT.md).
Task: see each container's usage against its kernel limit, its isolation, and kernel enforcement events, live (1 s).
Constraints: terminal character cells, one monospace face, read-only, actions via `minibox` CLI. Shown on a projector and on a laptop.
Build path: code-led (Operate surface). Platform: terminal, no web detector applies to TCSS.

## Direction contract

THESIS: Each container is a circuit on a distribution board with its printed rating; when the kernel enforces a limit, the circuit trips and the trip stays latched until acknowledged. Refuses the default boxed btop grid of equal panels with cyan borders.

OWN-WORLD: Enamel-grey enclosure ground (light, chosen for lit rooms and projectors), flat lighter fields for panels with no box-drawing borders, a copper header rail, IEC wire colours as data series (brown CPU, black memory, grey PIDs), blue for selection, red only for a trip, green for live, amber for frozen/paused. Ratings always in brown, beside the reading. Raises: strict citation of the kernel file in one fixed place per panel (from Catalog Sleeve); isolation twinned host | key rail | container (from Centre Rail); colour fields divide, not lines (from Guide Map); block-figure type ramp for the selected circuit's headline readings (from Metro); right-aligned tabular figures with fixed columns (from Datamatics).

STORY: The viewer sees how many circuits are live and whether anything tripped from the header, picks a circuit, reads its load against its rating in big figures with the CPU trace under its rating line, sees host vs container identity side by side, and reads why a trip happened in the events.

FIRST VIEWPORT: Copper rail (name, circuit count, live/tripped counts, host, refresh). Left ~half: circuit schedule table (container, state, CPU, MEM, PIDs, each cell load/rating with the rating in brown). The "No" column was dropped on purpose: the container id is the handle, and the width is needed at 120 columns. Right: selected circuit: three block-figure readings, CPU trace with dashed rating line, memory and PIDs bars with their kernel files. Lower left: isolation twinned around the copper key rail. Lower right: events, trips highlighted. Bottom: key bar.

FORM: Panel Schedule, position 5 of 7 on the grounded list (assigned by the roll). seed:2634198e6041f9cf

Signature interaction: the trip latch: a row whose container was OOM-killed or hit pids.max is marked tripped (red) in the schedule and events until `a` acknowledges it.

FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
