//
//  OpenFOAMNumberFormatting.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum OpenFOAMNumberFormatting {
    private static let locale = Locale(identifier: "en_US_POSIX")

    static func formatOpenFOAMNumber(_ value: Double) -> String {
        if abs(value) < 1e-12 {
            return "0"
        }

        // No trailing zeros ("80", not "80.0000") and never a grouping
        // separator: OpenFOAM cannot parse "1,000".
        return value.formatted(
            .number
                .precision(.significantDigits(1...6))
                .grouping(.never)
                .locale(locale)
        )
    }

    static func formatOpenFOAMVector(_ components: (x: Double, y: Double, z: Double)) -> String {
        "(\(formatOpenFOAMNumber(components.x)) \(formatOpenFOAMNumber(components.y)) \(formatOpenFOAMNumber(components.z)))"
    }
}
