//
//  MultipassExecutableTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class MultipassExecutableTests: XCTestCase {
    func testResolveFindsKnownLocationWhenPresent() {
        let resolved = MultipassExecutable.resolve()
        // On this development Mac multipass is installed; keep assertion soft if absent in CI.
        if FileManager.default.isExecutableFile(atPath: "/usr/local/bin/multipass")
            || FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/multipass") {
            XCTAssertNotNil(resolved)
            XCTAssertTrue(resolved?.hasSuffix("/multipass") ?? false)
        }
    }

    func testEnrichedPATHContainsHomebrewLocations() {
        let path = MultipassExecutable.enrichedPATH(pathEnvironment: "/bin")
        XCTAssertTrue(path.contains("/usr/local/bin"))
        XCTAssertTrue(path.contains("/opt/homebrew/bin"))
        XCTAssertTrue(path.contains("/bin"))
    }
}
