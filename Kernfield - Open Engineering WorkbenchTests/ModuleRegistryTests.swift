//
//  ModuleRegistryTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ModuleRegistryTests: XCTestCase {
    func testTopicFilterKeepsAllBuiltInsAndUserModulesDiscoverable() throws {
        let registry = ModuleRegistry.makeDefault()
        let builtIns = registry.modules.filter { !$0.id.hasPrefix("user.") }
        XCTAssertEqual(builtIns.count, 13)
        XCTAssertEqual(registry.modules(in: nil).count, registry.modules.count)
        XCTAssertTrue(builtIns.allSatisfy { !$0.topics.isEmpty })
        XCTAssertTrue(registry.modules(in: .combustionEngines).isEmpty)
        XCTAssertTrue(registry.modules(in: .electricMotors).isEmpty)

        let manifest = ScriptModuleManifest(id: "motor", title: "Motor", command: ["python3", "main.py"],
                                            topics: ["automotive", "electricMotors"])
        let entry = ScriptModuleLibrary.Entry(folder: URL(fileURLWithPath: "/tmp/motor.kfmodule"),
                                              manifest: manifest, error: nil, fingerprint: "test")
        let module = try XCTUnwrap(ScriptModule(entry: entry))
        registry.register(module)
        XCTAssertTrue(registry.modules(in: nil).contains { $0.id == "user.motor" })
        XCTAssertTrue(registry.modules(in: .automotive).contains { $0.id == "user.motor" })
        XCTAssertTrue(registry.modules(in: .electricMotors).contains { $0.id == "user.motor" })
    }

    func testDefaultRegistryIncludesCFDModule() {
        let registry = ModuleRegistry.makeDefault()
        let cfd = registry.module(id: "cfd.openfoam")

        XCTAssertNotNil(cfd)
        XCTAssertEqual(cfd?.title, "CFD")
        XCTAssertTrue(cfd?.isAvailable ?? false)
        XCTAssertTrue(cfd?.capabilities.contains(.cfd) ?? false)
    }

    func testDefaultRegistryIncludesFEMModule() {
        let registry = ModuleRegistry.makeDefault()
        let fem = registry.module(id: "fem.calculix")

        XCTAssertNotNil(fem)
        XCTAssertEqual(fem?.title, "FEM")
        XCTAssertTrue(fem?.isAvailable ?? false)
        XCTAssertTrue(fem?.capabilities.contains(.fem) ?? false)
    }

    func testDefaultRegistryIncludesTopologyOptimization() {
        let registry = ModuleRegistry.makeDefault()
        XCTAssertEqual(registry.modules.filter { !$0.id.hasPrefix("user.") }.count, 13)
        XCTAssertNil(registry.module(id: "fem"))
        let topo = registry.module(id: "optimization")
        XCTAssertEqual(topo?.title, "Topo-Opt")
        XCTAssertTrue(topo?.isAvailable ?? false)
        XCTAssertTrue(topo?.capabilities.contains(.optimization) ?? false)
        XCTAssertEqual(registry.availableModules.filter { !$0.id.hasPrefix("user.") }.count, 13)
        XCTAssertNotNil(registry.module(id: MissionPlanningModule().id))
        XCTAssertNotNil(registry.module(id: AeroVariantsModule().id))
        let generative = registry.module(id: GenerativeDesignModule.moduleID)
        XCTAssertTrue(generative?.capabilities.contains(.manufacturing) ?? false)
        let gears = registry.module(id: "transmission.gears")
        XCTAssertEqual(gears?.title, "Gears")
        XCTAssertTrue(gears?.capabilities.contains(.optimization) ?? false)
    }

    func testRegisterReplacesSameID() {
        let registry = ModuleRegistry()
        registry.register(CFDModule())
        registry.register(
            PlaceholderWorkbenchModule(
                id: "cfd.openfoam",
                title: "CFD Replacement",
                subtitle: "test",
                capabilities: [.cfd],
                isAvailable: true
            )
        )
        XCTAssertEqual(registry.modules.count, 1)
        XCTAssertEqual(registry.module(id: "cfd.openfoam")?.title, "CFD Replacement")
    }
}
