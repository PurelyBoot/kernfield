#!/usr/bin/env python3
"""Read-only MCP stdio adapter for Kernfield's on-disk project formats."""

import argparse
import json
import re
import sys
from datetime import datetime
from pathlib import Path
from uuid import UUID

APP = Path(__file__).resolve().parents[2]
WORKSPACE = APP.parent
SOURCE = APP / "Kernfield - Open Engineering Workbench"
MAX_BYTES = 8_000_000
STATUSES = {"draft", "ready", "running", "completed", "failed"}
OUTCOMES = {"success", "failed", "diverged", "cancelled", "info"}
KINDS = {"geometry", "caseCreated", "mesh", "cfdRun", "femRun", "topoRun", "rocketSizing", "rocketRun", "queueJob", "export", "report"}


def source(path, pointer=None):
    result = {"path": str(path)}
    if pointer is not None:
        result["pointer"] = pointer
    return result


def confined(root, requested):
    root = root.resolve()
    path = (root / requested).resolve()
    if path != root and root not in path.parents:
        raise ValueError("Pfad liegt außerhalb des konfigurierten Projektbereichs")
    return path


def read_json(path):
    if not path.is_file():
        raise FileNotFoundError(str(path))
    if path.stat().st_size > MAX_BYTES:
        raise ValueError("Datei überschreitet die Lesebegrenzung")
    return json.loads(path.read_text(encoding="utf-8"))


def valid_date(value):
    if not isinstance(value, str):
        return False
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).tzinfo is not None
    except ValueError:
        return False


def project_manifest(bundle):
    path = bundle / "project.json"
    data = read_json(path)
    if not isinstance(data, dict):
        raise ValueError("project.json muss ein JSON-Objekt sein")
    version = data.get("schemaVersion", 1)
    if type(version) is not int or not 1 <= version <= 4:
        raise ValueError(f"Nicht unterstützte Projekt-Schemaversion: {version}")
    for key in ("id", "name", "createdAt", "modifiedAt"):
        if not isinstance(data.get(key), str) or not data[key]:
            raise ValueError(f"Ungültiges Pflichtfeld: {key}")
    try:
        UUID(data["id"])
    except ValueError as exc:
        raise ValueError("Ungültige Projekt-ID") from exc
    for key in ("createdAt", "modifiedAt"):
        if not valid_date(data[key]):
            raise ValueError(f"Ungültiges Datum: {key}")
    for key in ("analyses", "geometryReferences"):
        if key in data and not isinstance(data[key], list):
            raise ValueError(f"Ungültiges Listenfeld: {key}")
    return data


class Kernfield:
    def __init__(self, projects_root, modules_root, docs_root=APP / "docs"):
        self.projects_root = Path(projects_root).resolve()
        self.modules_root = Path(modules_root).resolve()
        self.docs_root = Path(docs_root).resolve()

    def _bundle(self, name):
        if not isinstance(name, str) or not name.endswith(".kernfield"):
            raise ValueError("project muss ein .kernfield-Ordnername sein")
        path = confined(self.projects_root, name)
        if not path.is_dir():
            raise FileNotFoundError(str(path))
        return path

    def project_status(self, project=None):
        if project is None:
            if not self.projects_root.is_dir():
                return {"projects": [], "issues": ["Projektverzeichnis fehlt"], "source": source(self.projects_root)}
            found = []
            for bundle in sorted(self.projects_root.glob("*.kernfield")):
                try:
                    confined(self.projects_root, bundle)
                    data = project_manifest(bundle)
                    found.append({"bundle": bundle.name, "id": data["id"], "name": data["name"],
                                  "modifiedAt": data["modifiedAt"], "source": source(bundle / "project.json")})
                except (OSError, ValueError, json.JSONDecodeError) as exc:
                    found.append({"bundle": bundle.name, "error": str(exc), "source": source(bundle / "project.json")})
            return {"projects": found, "source": source(self.projects_root)}
        bundle = self._bundle(project)
        data = project_manifest(bundle)
        analyses, issues = [], []
        for index, item in enumerate(data.get("analyses", [])):
            pointer = f"/analyses/{index}"
            if not isinstance(item, dict) or not isinstance(item.get("moduleID"), str) or item.get("status") not in STATUSES:
                issues.append({"message": "Ungültiger Analyse-Eintrag", "source": source(bundle / "project.json", pointer)})
                continue
            case = item.get("caseDirectoryPath")
            analyses.append({"id": item.get("id"), "name": item.get("name"), "moduleID": item["moduleID"],
                             "recordedStatus": item["status"], "caseDirectoryPath": case,
                             "caseDirectoryExists": Path(case).is_dir() if isinstance(case, str) and case else None,
                             "validation": "nicht nachgewiesen", "source": source(bundle / "project.json", pointer)})
        return {"id": data["id"], "name": data["name"], "schemaVersion": data.get("schemaVersion", 1),
                "createdAt": data["createdAt"], "modifiedAt": data["modifiedAt"],
                "geometryCount": len(data.get("geometryReferences", [])), "analyses": analyses,
                "issues": issues, "source": source(bundle / "project.json")}

    def modules(self):
        registry = SOURCE / "Modules/Core/ModuleRegistry.swift"
        try:
            registered = re.findall(r"registry\.register\((\w+)\(\)\)", registry.read_text(encoding="utf-8"))
        except OSError as exc:
            return {"modules": [], "issues": [str(exc)], "source": source(registry)}
        builtins, issues = [], []
        module_root = SOURCE / "Modules"
        for name in registered:
            matches = sorted(module_root.glob(f"**/{name}.swift"))
            if not matches:
                matches = [path for path in module_root.glob("**/*.swift")
                           if re.search(rf"\bstruct\s+{re.escape(name)}\s*:\s*WorkbenchModule\b", path.read_text(encoding="utf-8"))]
            if not matches:
                issues.append(f"Quelldatei für {name} fehlt")
                continue
            path = matches[0]
            body = path.read_text(encoding="utf-8")
            match_id = re.search(r'(?:static let moduleID|let id)\s*=\s*"([^"]+)"', body)
            match_title = re.search(r'(?:let title\s*=|var title: String\s*\{\s*L\()\s*"([^"]+)"', body)
            if not match_id:
                issues.append(f"Modul-ID in {path.name} fehlt")
                continue
            builtins.append({"id": match_id.group(1), "title": match_title.group(1) if match_title else None,
                             "kind": "built-in", "validation": "nicht nachgewiesen", "source": source(path)})
        user = []
        if self.modules_root.is_dir():
            for folder in sorted(self.modules_root.glob("*.kfmodule")):
                manifest = folder / "module.json"
                try:
                    confined(self.modules_root, folder)
                    data = read_json(manifest)
                    if not isinstance(data, dict) or data.get("schemaVersion", 1) != 1 or not isinstance(data.get("id"), str) or not isinstance(data.get("title"), str) or not isinstance(data.get("command"), list):
                        raise ValueError("Ungültiges Modulmanifest")
                    user.append({"id": "user." + data["id"], "title": data["title"], "kind": "user",
                                 "topics": data.get("topics", []), "installationStatus": "nicht geprüft",
                                 "validation": "nicht nachgewiesen", "source": source(manifest)})
                except (OSError, ValueError, json.JSONDecodeError) as exc:
                    user.append({"error": str(exc), "source": source(manifest)})
        else:
            issues.append("Verzeichnis für Nutzermodule fehlt; keine installierten Module nachgewiesen")
        return {"modules": builtins + user, "issues": issues, "source": source(registry)}

    def results(self, project, limit=50):
        bundle = self._bundle(project)
        project_manifest(bundle)
        if type(limit) is not int or not 1 <= limit <= 200:
            raise ValueError("limit muss zwischen 1 und 200 liegen")
        path = bundle / "timeline.json"
        if not path.exists():
            return {"entries": [], "issues": ["timeline.json fehlt; keine aufgezeichneten Ergebnisse verfügbar"],
                    "validation": "nicht nachgewiesen", "source": source(path)}
        data = read_json(path)
        if not isinstance(data, list):
            raise ValueError("timeline.json muss eine JSON-Liste sein")
        entries, issues = [], []
        start = max(0, len(data) - limit)
        for index in range(start, len(data)):
            item = data[index]
            pointer = f"/{index}"
            if (not isinstance(item, dict) or item.get("kind") not in KINDS or not valid_date(item.get("date"))
                    or item.get("outcome", "info") not in OUTCOMES or not isinstance(item.get("title"), str)
                    or not isinstance(item.get("figures", []), list)):
                issues.append({"message": "Ungültiger Zeitleisteneintrag", "source": source(path, pointer)})
                continue
            entries.append({"date": item["date"], "kind": item["kind"], "module": item.get("module"),
                            "title": item.get("title"), "detail": item.get("detail", ""),
                            "outcome": item.get("outcome", "info"), "figures": item.get("figures", []),
                            "isRecorded": item.get("isRecorded", True), "validation": "nicht nachgewiesen",
                            "source": source(path, pointer)})
        return {"entries": entries, "issues": issues, "validation": "nicht nachgewiesen", "source": source(path)}

    def search_docs(self, query, limit=10):
        if not isinstance(query, str) or not query.strip():
            raise ValueError("query darf nicht leer sein")
        if type(limit) is not int or not 1 <= limit <= 50:
            raise ValueError("limit muss zwischen 1 und 50 liegen")
        terms = query.casefold().split()
        hits, issues = [], []
        if not self.docs_root.is_dir():
            return {"matches": [], "issues": ["Dokumentationsverzeichnis fehlt"], "source": source(self.docs_root)}
        for path in sorted(self.docs_root.glob("*.md")):
            try:
                confined(self.docs_root, path)
                for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                    if all(term in line.casefold() for term in terms):
                        hits.append({"text": line[:500], "source": {"path": str(path), "line": number}})
            except (OSError, UnicodeError, ValueError) as exc:
                issues.append({"message": str(exc), "source": source(path)})
        return {"matches": hits[:limit], "totalMatches": len(hits), "issues": issues, "source": source(self.docs_root)}


TOOLS = [
    ("project_status", "Read project manifests and recorded analysis states", {"project": {"type": "string", "description": "Optional .kernfield bundle name"}}),
    ("modules", "List built-in module source and installed user manifests", {}),
    ("results", "Read recorded project timeline entries; no validation inferred", {"project": {"type": "string"}, "limit": {"type": "integer"}}),
    ("search_docs", "Search local Markdown documentation with file and line sources", {"query": {"type": "string"}, "limit": {"type": "integer"}}),
]


def dispatch(server, message):
    method = message.get("method")
    if method == "initialize":
        return {"protocolVersion": "2024-11-05", "capabilities": {"tools": {}},
                "serverInfo": {"name": "kernfield-readonly", "version": "0.1.0"}}
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": [{"name": name, "description": desc,
                           "inputSchema": {"type": "object", "properties": props,
                                           "required": ["project"] if name == "results" else ["query"] if name == "search_docs" else [],
                                           "additionalProperties": False}} for name, desc, props in TOOLS]}
    if method == "tools/call":
        params = message.get("params") or {}
        name, args = params.get("name"), params.get("arguments") or {}
        if not isinstance(args, dict):
            raise ValueError("arguments muss ein Objekt sein")
        methods = {"project_status": server.project_status, "modules": server.modules,
                   "results": server.results, "search_docs": server.search_docs}
        if name not in methods:
            raise ValueError(f"Unbekanntes Werkzeug: {name}")
        try:
            result = methods[name](**args)
            return {"content": [{"type": "text", "text": json.dumps(result, ensure_ascii=False)}],
                    "structuredContent": result}
        except (OSError, ValueError, TypeError, json.JSONDecodeError) as exc:
            error = {"error": str(exc)}
            return {"content": [{"type": "text", "text": json.dumps(error, ensure_ascii=False)}], "isError": True}
    raise KeyError(method)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--projects-root", type=Path, default=WORKSPACE / "Entwicklung/Projekte")
    parser.add_argument("--modules-root", type=Path, default=Path.home() / "Library/Application Support/Kernfield/Modules")
    parser.add_argument("--docs-root", type=Path, default=APP / "docs")
    options = parser.parse_args()
    server = Kernfield(options.projects_root, options.modules_root, options.docs_root)
    for line in sys.stdin:
        try:
            message = json.loads(line)
            if "id" not in message:
                continue
            try:
                result = dispatch(server, message)
                reply = {"jsonrpc": "2.0", "id": message["id"], "result": result}
            except (KeyError, ValueError, TypeError) as exc:
                reply = {"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32601 if isinstance(exc, KeyError) else -32602, "message": str(exc)}}
        except (ValueError, TypeError) as exc:
            reply = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": str(exc)}}
        sys.stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
