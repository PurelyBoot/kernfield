//
//  UserModuleTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class UserModuleTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldModules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testManifestReadsTheDocumentedJSON() throws {
        let json = """
        {"id": "beam", "title": "Beam", "command": ["python3", "main.py"],
         "inputs": [{"id": "L", "label": "Length", "type": "number", "unit": "m", "default": 2, "min": 0},
                    {"id": "m", "label": "Material", "type": "choice", "options": ["A", "B"]},
                    {"id": "csv", "type": "bool", "default": true}]}
        """
        let manifest = try JSONDecoder().decode(ScriptModuleManifest.self, from: Data(json.utf8))
        XCTAssertEqual(manifest.moduleID, "user.beam")
        XCTAssertEqual(manifest.runtime, .mac)
        XCTAssertEqual(manifest.inputs[0].initialValue, .number(2))
        XCTAssertEqual(manifest.inputs[1].initialValue, .text("A"))
        XCTAssertEqual(manifest.inputs[2].label, "csv")
        XCTAssertEqual(manifest.inputs[2].initialValue, .bool(true))
        XCTAssertTrue(manifest.validationErrors.isEmpty, manifest.validationErrors.joined())

        var broken = manifest
        broken.id = "a b"
        broken.command = []
        broken.inputs.append(.init(id: "L", label: "Again"))
        XCTAssertEqual(broken.validationErrors.count, 3, broken.validationErrors.joined(separator: " | "))
    }

    func testProgressLinesAndRangeChecks() {
        XCTAssertEqual(ScriptModuleRunner.progress(fromLine: "PROGRESS 0.4 Meshing")?.0, 0.4)
        XCTAssertEqual(ScriptModuleRunner.progress(fromLine: "PROGRESS 2")?.0, 1)
        XCTAssertNil(ScriptModuleRunner.progress(fromLine: "progress 0.4"))
        let input = ScriptModuleManifest.Input(id: "L", label: "Length", min: 0, max: 10)
        XCTAssertNil(ScriptModuleView.rangeMessage(input, value: .number(5)))
        XCTAssertNotNil(ScriptModuleView.rangeMessage(input, value: .number(11)))
    }

    func testTemplateLoadsRunsAndNeedsNewTrustAfterAnEdit() async throws {
        let folder = try ScriptModuleTemplate.create(named: "Beam test", in: directory)
        let entries = ScriptModuleLibrary.scan(directory)
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        let manifest = try XCTUnwrap(entry.manifest, entry.error ?? "")
        XCTAssertEqual(manifest.id, "beam-test")

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "KernfieldModuleTrust-\(UUID().uuidString)"))
        XCTAssertFalse(ScriptModuleLibrary.isTrusted(entry, defaults: defaults))
        ScriptModuleLibrary.setTrusted(true, entry: entry, defaults: defaults)
        XCTAssertTrue(ScriptModuleLibrary.isTrusted(entry, defaults: defaults))

        let registry = ModuleRegistry()
        registry.reloadUserModules(from: directory)
        XCTAssertNotNil(registry.module(id: "user.beam-test"))

        // A real run of the template (skipped where python3 is missing).
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")
                || FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/python3") else {
            throw XCTSkip("python3 not installed")
        }
        let run = directory.appendingPathComponent("run", isDirectory: true)
        let input = ScriptModuleInputFile(
            module: manifest.id,
            inputs: Dictionary(uniqueKeysWithValues: manifest.inputs.map { ($0.id, $0.initialValue) }),
            projectName: "Test",
            runDirectory: run.path
        )
        let result = try await ScriptModuleRunner.runOnMac(manifest: manifest, moduleFolder: folder, input: input, runDirectory: run) { _, _ in }
        // 500 N on 1 m steel, 20 × 40 mm: w = F L³ / 3EI = 7.44 mm.
        let tip = try XCTUnwrap(result.output.figures.first { $0.label == "Tip deflection" }?.value.number)
        let inertia: Double = 0.02 * pow(0.04, 3) / 12
        let expected: Double = 500 / (3 * 210e9 * inertia) * 1000
        XCTAssertEqual(tip, expected, accuracy: 1e-6)
        XCTAssertEqual(result.output.series.first?.points.count, 51)
        XCTAssertEqual(result.output.files, ["deflection.csv"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: run.appendingPathComponent("deflection.csv").path))

        try "{\"id\": \"beam-test\", \"title\": \"Edited\", \"command\": [\"rm\", \"-rf\", \"/\"]}"
            .write(to: folder.appendingPathComponent("module.json"), atomically: true, encoding: .utf8)
        let edited = try XCTUnwrap(ScriptModuleLibrary.scan(directory).first)
        XCTAssertFalse(ScriptModuleLibrary.isTrusted(edited, defaults: defaults), "an edited command needs a new OK")
    }

    func testFailingScriptReportsStatusAndOutput() async throws {
        let folder = directory.appendingPathComponent("fail.kfmodule", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest = ScriptModuleManifest(id: "fail", title: "Fail", command: ["/bin/sh", "-c", "echo broken; exit 3"])
        let run = directory.appendingPathComponent("run-fail", isDirectory: true)
        let input = ScriptModuleInputFile(module: "fail", inputs: [:], projectName: "Test", runDirectory: run.path)
        do {
            _ = try await ScriptModuleRunner.runOnMac(manifest: manifest, moduleFolder: folder, input: input, runDirectory: run) { _, _ in }
            XCTFail("expected a failure")
        } catch let error as ScriptModuleRunError {
            XCTAssertEqual(error, .failed(status: 3, output: "broken"))
        }
    }

    func testComputeCommandExportsTheProtocolVariables() {
        let command = ScriptModuleRunner.remoteCommand(bootstrap: "true", remoteStage: "/cases/kernfield-modules/r1", command: ["python3", "main.py"])
        XCTAssertTrue(command.contains("cd '/cases/kernfield-modules/r1/module'"), command)
        XCTAssertTrue(command.contains("export KERNFIELD_INPUT='/cases/kernfield-modules/r1/run/input.json'"), command)
        XCTAssertTrue(command.contains("'python3' 'main.py' >"), command)
    }
}
