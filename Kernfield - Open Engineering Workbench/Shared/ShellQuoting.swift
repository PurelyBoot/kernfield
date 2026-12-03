//
//  ShellQuoting.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum ShellQuoting {
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func pythonString(_ path: String) -> String {
        "'" + path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'") + "'"
    }
}
