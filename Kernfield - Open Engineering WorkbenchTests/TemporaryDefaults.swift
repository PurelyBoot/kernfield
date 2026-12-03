//
//  TemporaryDefaults.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import Foundation
import XCTest

/// Isolated UserDefaults suites for tests.
///
/// A plain suite name (`UserDefaults(suiteName: "Kernfield…")`) is stored in
/// ~/Library/Preferences, and cfprefsd rewrites an empty plist there even after
/// `removePersistentDomain(forName:)` and deleting the file. Suites named by an absolute
/// path are stored at that path instead, so test suites live under the temporary
/// directory (`$TMPDIR/KernfieldTestDefaults/<label>.<UUID>.plist`) and never touch
/// the user's preferences.
enum TemporaryDefaults {
    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("KernfieldTestDefaults", isDirectory: true)

    static func makeSuiteName(_ label: String) -> String {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("\(label).\(UUID().uuidString)").path
    }

    static func remove(suiteName: String) {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(atPath: suiteName + ".plist")
    }
}

extension XCTestCase {
    /// A fresh, empty defaults suite that is removed when the test finishes.
    func makeTemporaryDefaults(_ label: String = "defaults") -> UserDefaults {
        let suiteName = TemporaryDefaults.makeSuiteName(label)
        addTeardownBlock { TemporaryDefaults.remove(suiteName: suiteName) }
        return UserDefaults(suiteName: suiteName)!
    }
}
