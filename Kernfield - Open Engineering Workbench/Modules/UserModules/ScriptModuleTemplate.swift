//
//  ScriptModuleTemplate.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// "New module from template": a working example (cantilever beam in plain
/// Python, no packages) that shows every part of the protocol — inputs of each
/// type, progress lines, figures with status, a table, a chart series and a
/// result file. Copy it, rename it, replace the maths.
enum ScriptModuleTemplate {
    static func create(named name: String, in directory: URL = ScriptModuleLibrary.defaultDirectory) throws -> URL {
        let slug = name.lowercased().unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? String($0) : "-" }
            .joined()
            .split(separator: "-").joined(separator: "-")
        let id = slug.isEmpty ? "my-module" : slug
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory.appendingPathComponent("\(id).\(ScriptModuleManifest.folderExtension)", isDirectory: true)
        var suffix = 2
        while fm.fileExists(atPath: folder.path) {
            folder = directory.appendingPathComponent("\(id)-\(suffix).\(ScriptModuleManifest.folderExtension)", isDirectory: true)
            suffix += 1
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        let manifest = ScriptModuleManifest(
            id: folder.deletingPathExtension().lastPathComponent,
            title: name.isEmpty ? L("My module") : name,
            subtitle: L("Example: cantilever beam with an end load"),
            systemImage: "ruler",
            command: ["python3", "main.py"],
            timeoutSeconds: 120,
            inputs: [
                .init(id: "length", label: L("Length"), unit: "m", defaultValue: .number(1), min: 0.01, max: 100,
                      help: L("Free length of the cantilever.")),
                .init(id: "force", label: L("End load"), unit: "N", defaultValue: .number(500), min: 0),
                .init(id: "material", label: L("Material"), kind: .choice, defaultValue: .text("Steel"),
                      options: ["Steel", "Aluminium", "Titanium"]),
                .init(id: "width", label: L("Width"), unit: "mm", defaultValue: .number(20), min: 0.1),
                .init(id: "height", label: L("Height"), unit: "mm", defaultValue: .number(40), min: 0.1),
                .init(id: "writeCsv", label: L("Write deflection CSV"), kind: .bool, defaultValue: .bool(true)),
            ],
            author: NSFullUserName(),
            version: "1.0"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(manifest).write(to: folder.appendingPathComponent(ScriptModuleManifest.fileName))
        try mainPy.write(to: folder.appendingPathComponent("main.py"), atomically: true, encoding: .utf8)
        try readme.write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        return folder
    }

    static let mainPy = #"""
    #!/usr/bin/env python3
    """Kernfield user module: cantilever beam with an end load.

    Kernfield passes the inputs in the JSON file named by KERNFIELD_INPUT and
    reads the results from KERNFIELD_OUTPUT. Lines "PROGRESS <0..1> <text>" on
    stdout move the progress bar; anything else ends up in log.txt.
    """
    import json, os

    with open(os.environ["KERNFIELD_INPUT"]) as f:
        job = json.load(f)
    inp = job["inputs"]
    run_dir = job["runDirectory"]

    print("PROGRESS 0.1 Reading inputs", flush=True)
    E = {"Steel": 210e9, "Aluminium": 70e9, "Titanium": 114e9}[inp["material"]]
    yield_strength = {"Steel": 355e6, "Aluminium": 240e6, "Titanium": 880e6}[inp["material"]]
    L = inp["length"]
    F = inp["force"]
    b = inp["width"] / 1000
    h = inp["height"] / 1000
    I = b * h**3 / 12

    print("PROGRESS 0.5 Computing deflection", flush=True)
    tip = F * L**3 / (3 * E * I)
    stress = F * L * (h / 2) / I
    safety = yield_strength / stress if stress > 0 else float("inf")
    curve = [[x, 1000 * F * x**2 * (3 * L - x) / (6 * E * I)] for x in [L * i / 50 for i in range(51)]]

    files = []
    if inp.get("writeCsv"):
        with open(os.path.join(run_dir, "deflection.csv"), "w") as f:
            f.write("x_m,w_mm\n")
            f.writelines(f"{x:.6g},{w:.6g}\n" for x, w in curve)
        files.append("deflection.csv")

    print("PROGRESS 1 Done", flush=True)
    output = {
        "figures": [
            {"label": "Tip deflection", "value": tip * 1000, "unit": "mm"},
            {"label": "Max bending stress", "value": stress / 1e6, "unit": "MPa"},
            {"label": "Safety factor", "value": safety,
             "status": "ok" if safety >= 1.5 else ("warning" if safety >= 1 else "fail")},
        ],
        "tables": [{
            "title": "Section",
            "columns": ["Property", "Value"],
            "rows": [["I [mm^4]", I * 1e12], ["E [GPa]", E / 1e9]],
        }],
        "series": [{"title": "Deflection line", "xLabel": "x [m]", "yLabel": "w [mm]", "points": curve}],
        "files": files,
        "messages": [f"{inp['material']}: {L} m, {F} N"],
    }
    with open(os.environ["KERNFIELD_OUTPUT"], "w") as f:
        json.dump(output, f, indent=2)
    """#

    static let readme = """
    # Kernfield user module

    This folder is a Kernfield module. Edit `module.json` (inputs, title,
    command) and `main.py` (the calculation), then choose
    **Settings → Modules → Reload**. Editing `module.json` asks for permission
    again before the next run.

    - Inputs: `number`, `integer`, `bool`, `choice` (with `options`), `text`;
      each with `id`, `label`, optional `unit`, `default`, `min`, `max`, `help`.
    - `runtime`: `mac` (default) or `compute` (runs in the OpenFOAM/CalculiX
      container; the project STL is copied next to the input when
      `usesGeometry` is true).
    - The script reads `$KERNFIELD_INPUT` and writes `$KERNFIELD_OUTPUT` with
      `figures`, `tables`, `series`, `images`, `files` and `messages` (all
      optional). Files are written into `runDirectory`; results land in the
      project under `exports/Modules/<title>/<time>/`.

    Full reference: docs/MODULES.md in the Kernfield repository.
    """
}
