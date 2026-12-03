//
//  CommandPaletteTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class CommandPaletteTests: XCTestCase {
    private func command(_ id: String, _ title: String, subtitle: String = "", enabled: Bool = true) -> PaletteCommand {
        PaletteCommand(id: id, title: title, subtitle: subtitle, systemImage: "circle", isEnabled: enabled, perform: {})
    }

    func testFuzzyMatchRanksPrefixAndWordStartsFirst() {
        let commands = [
            command("view", "CFD → View"),
            command("fem.mesh", "FEM → Mesh"),
            command("cfd.mesh", "CFD → Mesh"),
            command("format", "Format numbers"),
            command("materials", "Materials"),
        ]
        XCTAssertEqual(PaletteFuzzyMatcher.rank(commands, query: "cfd me", recents: []).map(\.id).first, "cfd.mesh")
        XCTAssertEqual(PaletteFuzzyMatcher.rank(commands, query: "mat", recents: []).map(\.id).first, "materials")
        // Subsequence across words: "cvw" → "CFD → View".
        XCTAssertEqual(PaletteFuzzyMatcher.rank(commands, query: "cvw", recents: []).map(\.id), ["view"])
        XCTAssertTrue(PaletteFuzzyMatcher.rank(commands, query: "xyz", recents: []).isEmpty)
        XCTAssertNil(PaletteFuzzyMatcher.score("zz", in: "Mesh"))
        // Case and diacritics do not matter.
        XCTAssertNotNil(PaletteFuzzyMatcher.score("STROMUNG", in: "Strömung"))
    }

    func testSubtitleMatchesRankBelowTitleMatches() {
        let commands = [
            command("a", "Start solver", subtitle: "CFD"),
            command("b", "CFD → Run", subtitle: "Workflow step"),
        ]
        XCTAssertEqual(PaletteFuzzyMatcher.rank(commands, query: "cfd", recents: []).map(\.id), ["b", "a"])
        XCTAssertEqual(PaletteFuzzyMatcher.rank(commands, query: "start cfd", recents: []).map(\.id), ["a"])
    }

    func testRegistryEnabledStateFollowsTheModel() {
        let model = WorkbenchModel()
        func isEnabled(_ id: String) -> Bool? {
            CommandPaletteRegistry.commands(for: model).first { $0.id == id }?.isEnabled
        }
        XCTAssertEqual(isEnabled("project.new"), true)
        XCTAssertEqual(isEnabled("project.save"), model.projectBundleURL != nil)
        XCTAssertEqual(isEnabled("cfd.solver.start"), false, "no case yet")
        XCTAssertEqual(isEnabled("cfd.solver.stop"), false)
        XCTAssertEqual(isEnabled("export.cfd.forces"), false)

        model.openFOAMCasePath = "/tmp/case"
        XCTAssertEqual(isEnabled("cfd.solver.start"), true)
        model.isSimulationRunning = true
        XCTAssertEqual(isEnabled("cfd.solver.start"), false)
        XCTAssertEqual(isEnabled("cfd.solver.stop"), true)
        model.isSimulationRunning = false
        model.openFOAMCasePath = ""

        model.isValidationRunning = true
        XCTAssertTrue(CommandPaletteRegistry.commands(for: model).filter { $0.id.hasPrefix("validation.") }.allSatisfy { !$0.isEnabled })
        model.isValidationRunning = false
    }

    func testRegistryCoversStepsTutorialsAndReferenceCases() {
        let model = WorkbenchModel()
        let commands = CommandPaletteRegistry.commands(for: model)
        let ids = Set(commands.map(\.id))
        XCTAssertEqual(ids.count, commands.count, "command ids are unique")
        XCTAssertTrue(ids.contains("step.cfd.openfoam.\(CFDWorkbenchStep.mesh.rawValue)"))
        XCTAssertTrue(ids.contains("settings.section.\(SettingsSectionID.validation.rawValue)"))
        for tutorial in TutorialCatalog.all { XCTAssertTrue(ids.contains("tutorial.\(tutorial.id)")) }
        for item in ValidationCatalog.all { XCTAssertTrue(ids.contains("validation.\(item.id)")) }
        for module in model.moduleRegistry.modules { XCTAssertTrue(ids.contains("open.module:\(module.id)")) }

        let mesh = commands.first { $0.id == "step.cfd.openfoam.\(CFDWorkbenchStep.mesh.rawValue)" }
        mesh?.perform()
        XCTAssertEqual(model.selection, .module("cfd.openfoam"))
        XCTAssertEqual(model.cfdStep, .mesh)
    }

    func testRecentCommandsComeFirst() {
        let recents = PaletteRecents(defaults: makeTemporaryDefaults("palette"))
        let commands = (1...5).map { command("c\($0)", "Command \($0)") }
        XCTAssertEqual(PaletteFuzzyMatcher.rank(commands, query: "", recents: recents.ids).map(\.id), ["c1", "c2", "c3", "c4", "c5"])

        recents.record("c3")
        recents.record("c5")
        recents.record("c3")
        XCTAssertEqual(recents.ids, ["c3", "c5"])
        XCTAssertEqual(PaletteFuzzyMatcher.rank(commands, query: "", recents: recents.ids).map(\.id), ["c3", "c5", "c1", "c2", "c4"])
        // With a query recency only breaks ties between equally good matches.
        XCTAssertEqual(PaletteFuzzyMatcher.rank(commands, query: "command", recents: recents.ids).map(\.id).prefix(2), ["c3", "c5"])

        for index in 0..<20 { recents.record("x\(index)") }
        XCTAssertEqual(recents.ids.count, PaletteRecents.limit)
    }

    func testDisabledCommandsSinkBelowEnabledMatches() {
        let commands = [command("off", "Mesh", enabled: false), command("on", "Mesh quality")]
        XCTAssertEqual(PaletteFuzzyMatcher.rank(commands, query: "mesh", recents: []).map(\.id), ["on", "off"])
    }
}
