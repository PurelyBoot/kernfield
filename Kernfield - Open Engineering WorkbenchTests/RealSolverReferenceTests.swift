//
//  RealSolverReferenceTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Runs the reference cases of Settings → Validation with the real solvers.
//  Skipped unless KERNFIELD_REFERENCE_CASES names them, because each case
//  needs the compute environment and up to several minutes:
//  TEST_RUNNER_KERNFIELD_REFERENCE_CASES="fem.,cfd.cube" xcodebuild test …
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class RealSolverReferenceTests: XCTestCase {
    func testReferenceCasesWithRealSolvers() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let selection = environment["KERNFIELD_REFERENCE_CASES"], !selection.isEmpty else {
            throw XCTSkip("Set KERNFIELD_REFERENCE_CASES to id prefixes to run reference cases with the real solvers.")
        }
        let prefixes = selection.split(separator: ",").map(String.init)
        // In the order asked for, so that short cases can go first.
        let cases = prefixes.flatMap { prefix in ValidationCatalog.all.filter { $0.id.hasPrefix(prefix) } }
        XCTAssertFalse(cases.isEmpty, "no reference case matches \(selection)")

        // Own preferences, so the settings of the installed app stay untouched.
        let suite = "KernfieldReferenceCases"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ComputeSettings(defaults: defaults)
        settings.provider = environment["KERNFIELD_REFERENCE_PROVIDER"].flatMap(ComputeProvider.init(rawValue:)) ?? .multipass
        settings.remotePath = "/home/ubuntu/Kernfield-mac"
        let model = WorkbenchModel(computeSettings: settings)
        ValidationCatalog.keepsCaseFolders = environment["KERNFIELD_REFERENCE_KEEP"] != nil

        // Reported at the end, so that one failure does not hold up the rest.
        var failures: [String] = []
        func log(_ line: String) {
            print("REFERENCE", line)
            guard let path = environment["KERNFIELD_REFERENCE_LOG"] else { return }
            let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            try? (old + line + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        for item in cases {
            let start = Date()
            var line: String
            do {
                let value = try await item.run(model)
                line = String(format: "%@ value %.5g expected %.5g %@ deviation %.2f %% of %.0f %% %@", item.id, value, item.expected, item.unit,
                              item.deviation(of: value) * 100, item.tolerance * 100, item.passes(value) ? "PASS" : "FAIL")
                if !item.passes(value) { failures.append(line) }
            } catch {
                line = "\(item.id) ERROR \(error.localizedDescription)"
                failures.append(line)
            }
            log(line + String(format: " (%.0f s)", Date().timeIntervalSince(start)))
        }
        log("DONE \(cases.count - failures.count) of \(cases.count) passed")
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }
}
