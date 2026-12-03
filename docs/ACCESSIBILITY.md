# Accessibility

Kernfield is a SwiftUI app. Standard controls (buttons, text fields, pickers,
toggles, sliders, forms) work with VoiceOver, Full Keyboard Access, Dynamic
Type and Increase Contrast without extra work. Swift Charts diagrams are
readable by VoiceOver, including Audio Graphs.

## What has been done

- Buttons that show only a symbol (copy, refresh, remove, play/pause, nudge
  arrows, full-screen viewer, info hints) have accessibility labels.
- Text buttons carry SF Symbols through `Button("…", systemImage:)`, so the
  spoken label stays the text.
- 3D views (SceneKit) are described as one element: the geometry file, or the
  shown quantity with its range, the number of streamlines and highlighted
  regions.
- Hand-drawn plots (`Canvas`) in Formula Student, Rocket and Gears have a
  label saying what they show. Strength and validation tables group their
  cells and speak pass/fail in words, not only in colour.
- Tutorial panel and introduction are VoiceOver-friendly: step x of y, done
  state and close button are spoken.
- Status is never shown by colour alone: icons (✓ / ⚠ / ✕) go with every
  coloured verdict.

## Known gaps

- **3D interaction:** picking faces, edges or loads in the 3D viewers needs a
  mouse or trackpad. For VoiceOver users the selection lists in the feature
  panels are the way in; a fully keyboard-driven 3D picker is not built yet.
- **CAD sketcher:** sketch entities drawn on the canvas are not yet exposed as
  individual accessibility elements. Dimensions and constraints can be edited
  in the panel, but drawing new geometry needs a pointer.
- **Hand-drawn plots** have a summary label but no per-point values. Swift
  Charts plots are fully navigable.
- **Videos** (vortex, jet) have no audio description; their data is available
  as CSV.

Tested with: none yet in a running VoiceOver session — please report anything
that is skipped, read twice or unclear.
