# Kernfield – Product

## What it is
Kernfield is a native macOS engineering workbench: import or build geometry,
define an engineering problem, mesh, simulate (OpenFOAM, CalculiX), read the
result fields, optimise, validate and hand off to manufacturing. Solvers run in
a managed Linux environment the user should rarely have to think about.

## Who uses it
Engineering students and small teams (Formula Student, rocketry, design
projects) on a Mac, often at a desk with a large display, sometimes on a
laptop. They know their physics; they do not want to learn a solver's file
format. Sessions are long and task-focused.

## Surface mode
Operate. The tool should disappear into the task. Familiar macOS patterns earn
their place; brand lives in precise details (the mark, one accent colour).

## Principles
- The project is the frame; modules are tools inside it.
- Navigation follows the engineering flow: model → simulate → optimise →
  applications. Every module is one click from the sidebar and one shortcut
  (⌘1 …) from the keyboard.
- One place per fact. Compute state lives in the sidebar footer and the Compute
  menu, nowhere else.
- Menus carry the complete command set; the toolbar carries only what is used
  every few minutes (run, report, search).
- Technical detail (paths, hashes, backend names) is available on demand
  (help tags, context menus, popovers), never the first thing read.

## Anti-references
- Toolbars of a dozen unlabeled icons.
- Dashboards of identical cards repeating what the sidebar already says.
- Monospace used as a "technical" costume. Rings only for the live load in the
  sidebar footer.
