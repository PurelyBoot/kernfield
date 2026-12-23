import Foundation
import XCTest

/// Skips a test that evaluates CAD solids on a Mac without Gmsh (such as the CI runner).
nonisolated func requireGmsh() throws {
    let paths = ["/opt/homebrew/bin/gmsh", "/usr/local/bin/gmsh", "/Applications/Gmsh.app/Contents/MacOS/gmsh"]
    try XCTSkipUnless(paths.contains { FileManager.default.isExecutableFile(atPath: $0) }, "Gmsh is not installed on this Mac.")
}
