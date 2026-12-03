---
name: kernfield
description: Answer questions about local Kernfield engineering projects, modules, recorded analysis results and Kernfield documentation by querying the read-only `kernfield` MCP server, citing file and line or JSON-pointer sources. Use when the user mentions Kernfield, a `.kernfield` project, Kernfield modules or Kernfield docs.
---

# Kernfield

Kernfield project data is read only through the MCP server `kernfield` (tools `project_status`, `modules`, `results`, `search_docs`). It reads `.kernfield/project.json`, `timeline.json`, the module registry, installed `.kfmodule` manifests and `docs/*.md`. It never runs solvers or writes files.

## Workflow

1. If the `kernfield` MCP tools are not available, stop and tell the user to run `Tools/kernfield-skill/install-codex.sh` from the Kernfield repository and restart Codex. Do not substitute guesses or read project files directly as a silent fallback.
2. Pick the narrowest tool:
   - Overview or a named project → `project_status` (optional `project`: bundle name such as `Test-01.kernfield`).
   - Available functionality → `modules`.
   - What ran and how it ended → `results` with `project` (optional `limit` 1–200).
   - How something works, validation scope, installation → `search_docs` with a short literal `query` (all words must appear on one line; retry with fewer or different words, also try German and English terms).
3. Answer from the tool output only.

## Answer rules

- Cite every factual statement with the `source` returned by the tool: `path:line` for docs, `path#pointer` for timeline entries, the file path otherwise.
- Recorded outcomes (`success`, `completed`, figures) are **not** validation. Every result carries `"validation": "nicht nachgewiesen"`; say so and never call a calculation verified, validated or approved unless a cited document (e.g. `docs/VALIDATION.md`) states it for that exact case.
- Report `issues` and tool errors verbatim instead of hiding them; missing `timeline.json` means no recorded results, not a failed run.
- If no source supports an answer, say that nothing was found and which queries were tried.
