# Kernfield – Design system (shell)

World: native-precise macOS. Standard controls, system materials and the
system font; Kernfield shows itself through the mark, one accent and the
project flow strip.

## Structure
- `NavigationSplitView` with a native source-list sidebar (`List`, `.sidebar`
  style, system material). Sections in workflow order: Project · Model ·
  Simulate · Optimize · Applications · My Modules. One line per row: symbol +
  title (+ maturity badge for beta/alpha). Module subtitles live in help tags.
- Sidebar footer: coloured load rings (CPU blue, memory of the VM orange,
  memory of the Mac purple; the percentage inside, the name below) above one
  compute row (status dot, environment name, Start/Stop). Details open in a
  popover. The rings are wanted at a glance while a solver runs.
- Toolbar: Run (⌘R), Report (⌥⌘E), Search & Commands (⌘K). Everything else is
  in the menu bar.
- Status bar: one line, the latest message and a progress bar while busy. No
  duplicated compute state.

## Menus
- File: New Project ⌘N, Open Project ⌘O, Open Recent ▸, Save ⌘S (asks for a
  location while the project is untitled), Show in Finder ⌥⌘R, Import
  Geometry ⇧⌘I, Export Report ⌥⌘E.
- Sketch (CAD studio): Line L, Rectangle R, Circle C, Arc A, Dimension D,
  Select Esc, Delete ⌫, Finish sketch ⌘↩. Bare-letter keys only while a
  sketch is open.
- Sheets: Cancel is always Esc, the confirming button is ↩.
- Go: Project ⌘1, Geometry ⌘2, Materials ⌘3, modules ⌘4 … ⌘9, Command
  palette ⌘K.
- Compute: Run ⌘R, Start/Stop compute environment, Refresh status ⇧⌘R.

## Colour
- Accent (Assets `AccentColor`): Kernfield teal, deep in light mode
  (#148F80-ish, ≥4.5:1 on white for text), bright in dark mode.
- Semantic: green done/running, orange warning/starting, red blocked/error,
  secondary for pending/stopped. No section tints in the sidebar: symbols use
  the accent only when selected (system behaviour).
- Grounds: system window background; no custom sidebar/workspace colours.

## Type
System font only. Large title for the project name, title2 for module
headers, headline for section titles, callout/caption for secondary.
Monospace only for paths, hashes and numeric readouts when shown.

## Workflow step bar
Numbered steps with status marks. When the bar does not fit, unselected steps
collapse to their number (title in help tag); the selected step keeps its
title. No horizontal scrolling.

## Module pages
- Every GroupBox renders through `KernfieldGroupBoxStyle`: headline label above
  a hairline-bordered container on the secondary background; a GroupBox
  inside another keeps only its subheading, never a second box.
- Back / continue exists once per step, in the shared footer (prominent
  "Continue to …", plain "Back to …"). Pages add no own navigation buttons.
- Step status: done = check ring, warning = orange disc, blocked = red disc,
  not yet run = neutral (never a warning).
- Module titles are plain text (title + secondary subtitle), no symbol;
  caveats such as "engineering estimate" are secondary, never orange.
- A check belongs to the step whose inputs it judges; steps do not repeat
  another step's warnings.
- Entry cards (Geometry): secondary background, accent icon, one prominent
  button per screen.

## CAD studio
- Fills the Geometry page edge to edge; its own bar (back to Geometry, part
  name, actions) replaces the page header. No outer frame or kind badge.
- Ribbon groups: neutral, caption-size sentence-case labels under the tools,
  no per-group tint. Tool labels shrink to fit before truncating; German labels
  stay short (Drehung, not "Rotation (Revolve)").

## Motion
150–250 ms, state changes only (step slide, panel collapse). Reduce Motion
falls back to fades.
