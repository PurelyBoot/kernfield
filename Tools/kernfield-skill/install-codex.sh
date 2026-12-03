#!/bin/sh
# Installs the Kernfield skill for Codex and registers the read-only Kernfield MCP server.
# Usage: install-codex.sh [--uninstall] [-- extra server args, e.g. --projects-root /path]
# Environment: CODEX_HOME (default ~/.codex), CODEX_BIN (path to codex), PYTHON (default: python3 in PATH)
set -eu

repo=$(CDPATH= cd -P -- "$(dirname -- "$0")/../.." && pwd)
skill_src="$repo/.agents/skills/kernfield"
server="$repo/Tools/kernfield-mcp/server.py"
codex_home=${CODEX_HOME:-"$HOME/.codex"}
skill_dest="$codex_home/skills/kernfield"

codex=${CODEX_BIN:-}
if [ -z "$codex" ]; then
  if command -v codex >/dev/null 2>&1; then
    codex=$(command -v codex)
  else
    for candidate in /Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex \
                     /Applications/Codex.app/Contents/Resources/codex; do
      if [ -x "$candidate" ]; then codex=$candidate; break; fi
    done
  fi
fi
[ -n "$codex" ] || { echo "Codex CLI nicht gefunden; CODEX_BIN setzen." >&2; exit 1; }

mode=install
if [ "${1:-}" = "--uninstall" ]; then mode=uninstall; shift; fi
if [ "${1:-}" = "--" ]; then shift; fi

export CODEX_HOME="$codex_home"
"$codex" mcp remove kernfield >/dev/null 2>&1 || true
rm -rf "$skill_dest"

if [ "$mode" = uninstall ]; then
  echo "Kernfield-Skill und MCP-Eintrag entfernt ($codex_home)."
  exit 0
fi

python=${PYTHON:-$(command -v python3 || true)}
[ -n "$python" ] || { echo "python3 nicht gefunden; PYTHON setzen." >&2; exit 1; }
[ -f "$server" ] || { echo "MCP-Server fehlt: $server" >&2; exit 1; }

mkdir -p "$codex_home/skills"
cp -R "$skill_src" "$skill_dest"
"$codex" mcp add kernfield -- "$python" "$server" "$@"

echo "Installiert: Skill $skill_dest, MCP-Server 'kernfield' -> $server"
echo "Codex neu starten; danach z. B.: \$kernfield Welche Projekte haben fehlgeschlagene CFD-Läufe?"
