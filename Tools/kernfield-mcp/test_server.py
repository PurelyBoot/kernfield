import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from server import Kernfield


ROOT = Path(__file__).resolve().parents[3]


class KernfieldTests(unittest.TestCase):
    def setUp(self):
        self.server = Kernfield(ROOT / "Entwicklung/Projekte", ROOT / "Tools/kernfield-mcp/no-modules")

    def test_real_project_and_failed_result_are_not_validated(self):
        status = self.server.project_status("Test-18.kernfield")
        self.assertEqual(status["name"], "Test-18")
        self.assertTrue(any(a["recordedStatus"] == "failed" for a in status["analyses"]))
        self.assertTrue(all(a["validation"] == "nicht nachgewiesen" for a in status["analyses"]))
        results = self.server.results("Test-18.kernfield", 200)
        self.assertTrue(any(e["outcome"] == "diverged" for e in results["entries"]))
        self.assertTrue(all(e["source"]["pointer"].startswith("/") for e in results["entries"]))

    def test_builtin_modules_from_registry(self):
        result = self.server.modules()
        self.assertEqual(len([m for m in result["modules"] if m.get("kind") == "built-in"]), 11)
        self.assertFalse(any("Quelldatei" in issue for issue in result["issues"]))

    def test_docs_line_sources(self):
        result = self.server.search_docs("Validierung", 3)
        self.assertTrue(result["matches"])
        self.assertTrue(all(m["source"]["line"] > 0 for m in result["matches"]))

    def test_user_module_manifest_and_invalid_manifest(self):
        with tempfile.TemporaryDirectory() as temp:
            module_root = Path(temp)
            good = module_root / "sample.kfmodule"
            good.mkdir()
            (good / "module.json").write_text(json.dumps({
                "schemaVersion": 1, "id": "sample", "title": "Sample", "command": ["python3", "run.py"]
            }), encoding="utf-8")
            bad = module_root / "broken.kfmodule"
            bad.mkdir()
            (bad / "module.json").write_text("{broken", encoding="utf-8")
            modules = Kernfield(ROOT / "Entwicklung/Projekte", module_root).modules()["modules"]
            self.assertTrue(any(item.get("id") == "user.sample" for item in modules))
            self.assertTrue(any("error" in item and item["source"]["path"].endswith("broken.kfmodule/module.json") for item in modules))

    def test_missing_and_invalid_files(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "Missing.kernfield").mkdir()
            server = Kernfield(root, root / "modules", root / "docs")
            self.assertIn("error", server.project_status()["projects"][0])
            with self.assertRaises(FileNotFoundError):
                server.project_status("Missing.kernfield")
            bundle = root / "Broken.kernfield"
            bundle.mkdir()
            (bundle / "project.json").write_text('{"schemaVersion": 99}', encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "Schemaversion"):
                server.project_status("Broken.kernfield")
            with self.assertRaisesRegex(ValueError, "außerhalb"):
                server.project_status("../outside.kernfield")

    def test_invalid_timeline_and_missing_timeline(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            bundle = root / "Case.kernfield"
            bundle.mkdir()
            (bundle / "project.json").write_text(json.dumps({
                "id": "11111111-1111-4111-8111-111111111111", "name": "Case", "createdAt": "2026-01-01T00:00:00Z",
                "modifiedAt": "2026-01-01T00:00:00Z"}), encoding="utf-8")
            server = Kernfield(root, root / "modules")
            self.assertIn("fehlt", server.results("Case.kernfield")["issues"][0])
            (bundle / "timeline.json").write_text('[{"kind":"cfdRun","date":"2026-01-01T00:00:00Z","outcome":"unknown"}]', encoding="utf-8")
            result = server.results("Case.kernfield")
            self.assertEqual(result["entries"], [])
            self.assertEqual(result["issues"][0]["source"]["pointer"], "/0")

    def test_stdio_protocol(self):
        script = Path(__file__).with_name("server.py")
        requests = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "project_status", "arguments": {"project": "Test-18.kernfield"}}},
        ]
        process = subprocess.run([sys.executable, str(script), "--modules-root", str(ROOT / "Tools/kernfield-mcp/no-modules")],
                                 input="\n".join(json.dumps(item) for item in requests) + "\n", text=True,
                                 capture_output=True, check=True)
        replies = [json.loads(line) for line in process.stdout.splitlines()]
        self.assertEqual(len(replies), 3)
        self.assertEqual(len(replies[1]["result"]["tools"]), 4)
        self.assertEqual(replies[2]["result"]["structuredContent"]["name"], "Test-18")


if __name__ == "__main__":
    unittest.main()
