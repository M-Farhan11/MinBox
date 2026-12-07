---
name: MiniBox Dashboard
description: A live distribution board for containers; every reading beside its printed kernel rating.
colors:
  enamel: "#D8DBD7"
  field: "#F4F5F3"
  field-2: "#E7E9E6"
  copper: "#9A4F20"
  on-copper: "#FFF6EC"
  ink: "#1C1C1C"
  dim: "#545854"
  rating-brown: "#6B3F22"
  wire-grey: "#6F7275"
  selection-blue: "#2E64A8"
  on-selection: "#FFFFFF"
  live-green: "#24772F"
  paused-amber: "#E3A21A"
  trip-red: "#C42F25"
  trip-wash: "#F6DEDA"
  trip-ink: "#A8261B"
typography:
  display:
    fontFamily: "Textual Digits block figures, drawn in the terminal's monospace face"
    fontSize: "3 rows"
    fontWeight: 700
    lineHeight: 1
  title:
    fontFamily: "terminal monospace (chosen by the user's terminal)"
    fontSize: "1 cell"
    fontWeight: 700
    lineHeight: 1
  body:
    fontFamily: "terminal monospace (chosen by the user's terminal)"
    fontSize: "1 cell"
    fontWeight: 400
    lineHeight: 1
  label:
    fontFamily: "terminal monospace (chosen by the user's terminal)"
    fontSize: "1 cell"
    fontWeight: 400
    lineHeight: 1
spacing:
  edge: "2 cols"
  gutter-col: "2 cols"
  gutter-row: "1 row"
  field-pad: "1 row 2 cols"
  rail-pad: "0 2 cols"
  tag-pad: "0 1 col"
components:
  copper-rail:
    backgroundColor: "{colors.copper}"
    textColor: "{colors.on-copper}"
    padding: "0 2 cols"
    height: "1 row"
  rail-trip-badge:
    backgroundColor: "{colors.trip-red}"
    textColor: "{colors.on-selection}"
    typography: "{typography.title}"
    padding: "0 1 col"
  field:
    backgroundColor: "{colors.field}"
    textColor: "{colors.ink}"
    padding: "1 row 2 cols"
  caption:
    textColor: "{colors.dim}"
    typography: "{typography.title}"
    height: "1 row"
  schedule-row-selected:
    backgroundColor: "{colors.selection-blue}"
    textColor: "{colors.on-selection}"
  schedule-row-hover:
    backgroundColor: "{colors.field-2}"
  state-live:
    textColor: "{colors.live-green}"
  state-tag-paused:
    backgroundColor: "{colors.paused-amber}"
    textColor: "{colors.ink}"
    typography: "{typography.title}"
  state-tag-trip:
    backgroundColor: "{colors.trip-red}"
    textColor: "{colors.on-selection}"
    typography: "{typography.title}"
    padding: "0 1 col"
  reading:
    textColor: "{colors.ink}"
    typography: "{typography.display}"
    height: "4 rows"
  limit-bar-memory:
    backgroundColor: "{colors.ink}"
    height: "1 row"
  limit-bar-pids:
    backgroundColor: "{colors.wire-grey}"
    height: "1 row"
  limit-bar-tripped:
    backgroundColor: "{colors.trip-red}"
    height: "1 row"
  limit-bar-track:
    backgroundColor: "{colors.field-2}"
  isolation-key-rail:
    backgroundColor: "{colors.copper}"
    textColor: "{colors.on-copper}"
    width: "12 cols"
  event-line-trip:
    backgroundColor: "{colors.trip-wash}"
    textColor: "{colors.trip-ink}"
    typography: "{typography.title}"
  key-bar:
    backgroundColor: "{colors.ink}"
    textColor: "{colors.enamel}"
  key-bar-key:
    backgroundColor: "{colors.copper}"
    textColor: "{colors.on-copper}"
---

This is the visual design system of the MiniBox dashboard (Textual TUI); the engine's technical architecture lives in `docs/DESIGN.md`.

# Design System: MiniBox Dashboard

## Overview

**Creative North Star: "The Panel Schedule"**

Each container is a circuit on a distribution board, and the dashboard is that board's printed circuit directory. Every load is shown beside its printed rating (the kernel limit), and when the kernel enforces a limit the circuit trips and stays latched until someone acknowledges it. The look is an enclosure, not a monitoring grid: a light enamel ground, flat lighter fields laid onto it, a copper bus rail across the top, and wire colours carrying the data.

The surface is a character-cell terminal. There is one monospace face (whatever the user's terminal uses), no shadows, no radii, no motion beyond the 1 s data refresh. Hierarchy comes from tinted fields, bold weight, block-figure numerals and a small, strictly-assigned palette. The ground is light on purpose: the dashboard is projected in lit rooms as often as it is read on a laptop.

Density is moderate: hierarchy over density. Fields are separated by enamel gutters rather than lines, every panel cites the kernel file it reads in one fixed place, and the only saturated red on screen means a trip.

**Key Characteristics:**
- Light enamel ground with flat lighter fields; colour fields divide, not box-drawing borders.
- Copper rail on top and copper key rail at the centre of the isolation twin.
- IEC wire colours as data series: brown CPU, black memory, grey PIDs.
- Every reading paired with its rating in brown; kernel file cited top-right of each panel.
- Red is reserved for trips, and a trip stays latched until `a` acknowledges it.

## Colors

A restrained industrial palette: neutral-cool enamel and paper-pale fields, one copper metal, and status colours that each mean exactly one thing.

### Primary
- **Bus-Bar Copper** (copper): the header rail, the isolation key rail, the key-bar key caps, and the CPU trace's dashed rating line. Copper is structure: it marks the board's rails, never a value.
- **Rail Cream** (on-copper): all text set on copper.

### Secondary
- **Selector Blue** (selection-blue): the selected schedule row (with on-selection white text) and, as text, the container's own namespace values in the isolation twin. Blue means "this one" or "the container's own".

### Tertiary (series and status)
- **Rating Brown** (rating-brown): printed ratings (limits) beside every reading, and the CPU trace bars (IEC brown conductor).
- **Conductor Black** (ink, reused): the memory bar fill (IEC black conductor).
- **Conductor Grey** (wire-grey): the PIDs bar fill and the events scrollbar thumb (IEC grey conductor).
- **Live Green** (live-green): the word "running" in the schedule. Text only, never a fill.
- **Freeze Amber** (paused-amber): background of the "paused" tag, always with bold ink text. Amber is never text.
- **Trip Red** (trip-red): trip tags in the schedule, the rail's TRIPPED badge, and a tripped PIDs bar. White bold text on it.
- **Trip Wash / Trip Ink** (trip-wash, trip-ink): the whole-line background and bold text of a tripped enforcement event in the log.

### Neutral
- **Enclosure Enamel** (enamel): the screen ground and the gutters between fields; also the key-bar description text.
- **Schedule Paper** (field): every panel field and table background.
- **Recess Grey** (field-2): hover row, limit-bar tracks, and the CPU trace well.
- **Ink** (ink): primary text, headline figures, and the key-bar ground.
- **Caption Grey** (dim): panel captions, kernel-file citations, table headers, timestamps, stopped container ids, empty-state and note text.

### Named Rules
**The Red Means Trip Rule.** Trip red (and its wash/ink pair) appears only for an OOM kill or a `pids.max` hit that has not been acknowledged. A CPU trace above its rating stays brown; throttling is not a trip.

**The Wire Colour Rule.** CPU is brown, memory is black, PIDs are grey, everywhere they are drawn as series. Do not recolour a series for emphasis.

**The Rating Beside The Load Rule.** A reading is never shown without its limit, and the limit is always set in rating brown directly after the load (`42M/128M`, `% CPU of 50% rating`).

## Typography

**Display Font:** Textual `Digits` block figures (3 rows tall), rendered in the terminal's monospace face
**Body Font:** the terminal's monospace face (user's choice; no font tokens beyond that)

**Character:** One face throughout; scale is created only by block figures, weight, and colour. It reads like a stencilled panel schedule.

### Hierarchy
- **Display** (bold, 3-row block figures + 1-row unit line, 4 rows total): the selected circuit's three headline readings (CPU %, MiB, PIDs), each with its unit and rating underneath.
- **Title** (bold, 1 cell): panel captions in caption grey; the rail name `MINIBOX`; tags (trip, paused) and the TRIPPED badge.
- **Body** (regular, 1 cell): table cells, isolation values, event lines, sub-captions for the instruments (in ink, not bold). Loads in schedule cells are bold ink, their ratings regular brown.
- **Label** (regular, 1 cell, caption grey): kernel-file citations, right-aligned and ellipsised; table headers; timestamps.

### Named Rules
**The Cited Source Rule.** Every panel's caption carries the kernel file or path it reads, right-aligned in caption grey on the same row as the label, truncated with an ellipsis rather than wrapped.

**The Tabular Figures Rule.** Numeric columns are right-aligned in fixed columns; text columns are left-aligned. Nothing numeric is centred except the isolation key rail.

## Layout

A character-cell grid. The copper rail (1 row) runs across the top and the key bar (1 row) across the bottom. Between them, two rows of two equal-width fields: the upper row takes the remaining height (minimum 16 rows) and holds, on the left, the circuit schedule stacked over the selected container's process tree (equal heights, 1-row gutter) and, on the right, the selected circuit's instruments; the lower row is fixed at 14 rows (sized to the isolation table) and holds isolation (left) and events (right).

Spacing is in cells: a 2-column edge on left and right, a 2-column gutter between fields, a 1-row gutter between rows and above the key bar. Fields pad 1 row by 2 columns. Captions take 1 row plus a 1-row gap below.

Responsive behaviour is by height and truncation, not reflow: the CPU trace takes whatever height is left (minimum 3, maximum 10 rows), captions and kernel-file citations ellipsise, and event lines never wrap. The layout holds at 120 x 36 (laptop) and 160 x 45 (projector).

## Elevation & Depth

Flat. There are no shadows and no borders; depth is two tonal steps only. The enamel ground is the enclosure, fields are a lighter paper laid onto it, and recessed elements (bar tracks, trace well, hover) step one tone darker than the field.

### Named Rules
**The Fields Divide Rule.** Panels are separated by enamel gutters, not by box-drawing borders. Lines that belong to an instrument (the dashed `╌` rating line on the CPU trace) are part of the world and stay.

## Shapes

Rectangles of whole cells. No rounding is available or simulated. Tags and badges are solid colour runs padded with one space on each side; bars are 1-row runs of filled cells against a recess track; the CPU trace uses eighth-block glyphs (`▁▂▃▄▅▆▇█`) for sub-cell resolution.

## Components

### Copper Rail
- **Style:** 1 row of copper with rail-cream text, 2-column side padding. `MINIBOX` bold, then the circuit and live counts, then (only when something is tripped) the TRIPPED badge, then host, cgroup version and refresh rate right-aligned and ellipsised.
- **TRIPPED badge:** trip red, white bold text, 1-column padding, naming up to two tripped containers plus a count and the acknowledge key.

### Fields / Containers
- **Background:** schedule paper on the enamel ground. **Border:** none. **Padding:** 1 row by 2 columns. **Shadow:** none.
- Each field opens with a caption: label left (bold caption grey), kernel source right.

### Circuit Schedule (signature table)
- Row cursor only; no zebra stripes. Header row in caption grey, no bold.
- Each usage cell reads load/rating: load bold ink, `/rating` in rating brown.
- **States:** running in live green; paused as an amber tag with bold ink; stopped/exited ids and states in caption grey; trips as ` OOM TRIP ` / ` PIDS TRIP ` red tags.
- **Selected:** selector blue row with white text; the row's cells are drawn plain so they stay legible, except a trip tag, which stays red even when selected.
- **Hover:** recess grey.

### Readings and Instruments
- Three equal-width readings in block figures, each over a unit line that ends in the rating in brown.
- **CPU trace:** brown eighth-block columns (newest right) in a recess well, under a copper dashed rating line at about three-quarters height.
- **Limit bars:** 1 row; memory fill black, PIDs fill grey, a PIDs bar that hit `pids.max` fills red; track in recess grey. With no limit the track stays empty.
- A caption-grey note line explains throttling, refused forks, or a freeze in kernel terms.

### Isolation Twin
- Three columns: host values right-aligned in ink, a 12-column copper key rail centred with rail-cream labels, container values left-aligned. The container's own values are bold selector blue; shared or unreadable values are caption grey.

### Events Log
- Newest first, one line each, no wrap. Timestamps caption grey. An unacknowledged enforcement event (OOM kill, PIDs limit) is a full line of trip wash with bold trip ink and ends with "a acknowledges".

### Process Tree
- Under the schedule. Columns: host PID (ink), inside PID (bold selector blue: the container's own number, as in the isolation twin), state letter, RSS, command. Children indent under their parent with a rating-brown `└`. A running process's `R` is bold live green; zombies are italic caption grey with `<defunct>`. Header row in caption grey. Scrolls with the grey-conductor scrollbar, like the events log.

### Dialogs
- Modal fields centred over a 60 % enamel veil: field paper, 1×2 padding, a caption like any panel (the form cites `minibox run -d` as its source). Labels in caption grey above inputs; errors in bold trip red under the form. Buttons right-aligned; the destructive one (Stop, Remove) uses the error variant, the form's Run the primary variant.
- Notifications (toasts) report the CLI's outcome; failures use the error severity and carry the CLI's own message.

### Key Bar
- Ink ground; key caps copper with rail-cream text; descriptions in enamel. Keys that don't apply to the selected container's state are shown dimmed, never hidden, so the bar does not shift as the selection moves.

### Empty and Dead States
- Empty schedule and empty events show one caption-grey sentence telling the user the exact next command. A dead container hides the instruments and explains why in kernel terms (exit code, OOM killer, cgroup removed).

## Do's and Don'ts

### Do:
- **Do** set every limit in rating brown directly after its load.
- **Do** cite the kernel file in the caption's right slot for every panel and instrument.
- **Do** separate panels with enamel gutters (2 columns, 1 row) and flat field tints.
- **Do** keep CPU brown, memory black, PIDs grey wherever they are drawn as series.
- **Do** put text on amber and red only as bold ink (amber) or bold white (red).
- **Do** right-align figures in fixed columns and truncate with an ellipsis instead of wrapping.

### Don't:
- **Don't** draw box-drawing borders around panels; the boxed equal-panel grid with cyan borders is the rejected default.
- **Don't** use red for anything but an unacknowledged trip, including a CPU trace above its rating.
- **Don't** use green or amber as fills for anything except the paused tag (amber); green is text only.
- **Don't** hard-code colours in widget code; widgets take colours from component classes styled in `app.tcss`, which reads the `panel-schedule` theme.
- **Don't** introduce a second typeface, rounded corners, shadows or animation; the terminal cannot carry them and the world does not want them.
