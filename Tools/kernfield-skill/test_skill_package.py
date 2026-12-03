"""Checks the Kernfield Codex skill package end to end without touching the real ~/.codex.

Installs into a temporary CODEX_HOME, reads the MCP entry back through `codex mcp get`,
launches exactly that command and calls the tools the skill names.
"""

import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SKILL = REPO / ".agents/skills/kernfield"
INSTALLER = REPO / "Tools/kernfield-skill/install-codex.sh"
VALIDATOR = Path.home() / ".codex/skills/.system/skill-creator/scripts/quick_validate.py"
CODEX_CANDIDATES = [os.environ.get("CODEX_BIN"), shutil.which("codex"),
                    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"]
CODEX = next((c for c in CODEX_CANDIDATES if c and os.access(c, os.X_OK)), None)


def skill_tools():
    text = (SKILL / "SKILL.md").read_text(encoding="utf-8")
    return set(re.findall(r"`(project_status|modules|results|search_docs)`", text))


class McpSession:
    def __init__(self, command, args):
        self.proc = subprocess.Popen([command, *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, text=True, encoding="utf-8")
        self.next_id = 0

    def call(self, method, params=None):
        self.next_id += 1
        self.proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.next_id, "method": method,
                                          "params": params or {}}) + "\n")
        self.proc.stdin.flush()
        reply = json.loads(self.proc.stdout.readline())
        if "error" in reply:
            raise AssertionError(reply["error"])
        return reply["result"]

    def tool(self, name, **arguments):
        result = self.call("tools/call", {"name": name, "arguments": arguments})
        if result.get("isError"):
            raise AssertionError(result["content"][0]["text"])
        return result["structuredContent"]

    def close(self):
        self.proc.stdin.close()
        self.proc.wait(timeout=10)
        self.proc.stdout.close()
        self.proc.stderr.close()


class SkillPackageTests(unittest.TestCase):
    def test_skill_frontmatter_is_valid(self):
        text = (SKILL / "SKILL.md").read_text(encoding="utf-8")
        self.assertRegex(text, r"^---\nname: kernfield\ndescription: .+\n---\n")
        self.assertIn("nicht nachgewiesen", text)
        has_yaml = subprocess.run(["python3", "-c", "import yaml"], capture_output=True).returncode == 0
        if VALIDATOR.is_file() and has_yaml:
            run = subprocess.run(["python3", str(VALIDATOR), str(SKILL)], capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)

    @unittest.skipUnless(CODEX, "Codex CLI nicht gefunden")
    def test_installed_mcp_entry_serves_skill_tools_with_sources(self):
        with tempfile.TemporaryDirectory() as home:
            env = {**os.environ, "CODEX_HOME": home, "CODEX_BIN": CODEX}
            subprocess.run([str(INSTALLER)], env=env, check=True, capture_output=True, text=True)
            self.assertTrue((Path(home) / "skills/kernfield/SKILL.md").is_file())

            entry = json.loads(subprocess.run([CODEX, "mcp", "get", "kernfield", "--json"], env=env,
                                              check=True, capture_output=True, text=True).stdout)
            transport = entry["transport"]
            self.assertTrue(entry["enabled"])
            self.assertEqual(transport["type"], "stdio")

            session = McpSession(transport["command"], transport["args"])
            try:
                session.call("initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                            "clientInfo": {"name": "skill-test", "version": "0"}})
                listed = {tool["name"] for tool in session.call("tools/list")["tools"]}
                self.assertEqual(skill_tools(), {"project_status", "modules", "results", "search_docs"})
                self.assertLessEqual(skill_tools(), listed)

                docs = session.tool("search_docs", query="Kernfield", limit=3)
                self.assertTrue(docs["matches"])
                for match in docs["matches"]:
                    self.assertTrue(Path(match["source"]["path"]).is_file())
                    self.assertIsInstance(match["source"]["line"], int)

                modules = session.tool("modules")
                self.assertTrue(modules["modules"])
                self.assertTrue(Path(modules["source"]["path"]).is_file())

                projects = session.tool("project_status")
                bundles = [p["bundle"] for p in projects.get("projects", []) if "bundle" in p]
                if not bundles:
                    self.skipTest("Keine lokalen .kernfield-Projekte für den Ergebnisabruf vorhanden")
                results = session.tool("results", project=bundles[0], limit=5)
                self.assertEqual(results["validation"], "nicht nachgewiesen")
                for item in results["entries"]:
                    self.assertEqual(item["validation"], "nicht nachgewiesen")
                    self.assertTrue(item["source"]["pointer"].startswith("/"))
            finally:
                session.close()

            subprocess.run([str(INSTALLER), "--uninstall"], env=env, check=True, capture_output=True, text=True)
            self.assertFalse((Path(home) / "skills/kernfield").exists())
            gone = subprocess.run([CODEX, "mcp", "get", "kernfield", "--json"], env=env,
                                  capture_output=True, text=True)
            self.assertNotEqual(gone.returncode, 0)


if __name__ == "__main__":
    unittest.main()
