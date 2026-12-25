//
//  KernfieldUITesting.swift
//  Kernfield - Open Engineering Workbench
//
//  Launch-argument helpers for XCUITests. Kept out of production paths unless
//  `-ui-testing` is present.
//

import Foundation

enum KernfieldUITesting {
    static let launchArgument = "-ui-testing"

    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains(launchArgument)
    }

    /// UI or unit tests.
    static var isTesting: Bool { isEnabled || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    /// Tests run inside the app and share its preferences domain. Choices they
    /// make must not replace the user's own.
    static let preferences: UserDefaults = {
        guard isEnabled || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil else { return .standard }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldTestPreferences-\(ProcessInfo.processInfo.processIdentifier)").path
        return UserDefaults(suiteName: path) ?? .standard
    }()
}
