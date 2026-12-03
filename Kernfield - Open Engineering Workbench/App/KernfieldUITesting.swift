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
}
