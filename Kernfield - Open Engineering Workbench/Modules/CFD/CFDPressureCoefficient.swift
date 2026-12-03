//
//  CFDPressureCoefficient.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Converts OpenFOAM incompressible (kinematic) pressure to pressure coefficient.
///
/// With \(p_\infty = 0\) (typical far-field BC): \(C_p = p / (½ U_\infty^2)\).
enum CFDPressureCoefficient {
    static func convert(
        kinematicPressure values: [Float],
        inletVelocity: Double,
        referencePressure: Float = 0
    ) -> [Float] {
        let dynamic = Float(0.5 * inletVelocity * inletVelocity)
        guard dynamic > 1e-12 else {
            return Array(repeating: 0, count: values.count)
        }
        return values.map { ($0 - referencePressure) / dynamic }
    }

    /// Incompressible total-pressure coefficient: \(C_{pt} = C_p + (|U|/U_\infty)^2\).
    static func totalPressureCoefficient(
        kinematicPressure: Float,
        speed: Float,
        inletVelocity: Double,
        referencePressure: Float = 0
    ) -> Float {
        let uInf = Float(max(inletVelocity, 1e-6))
        let dynamic = 0.5 * uInf * uInf
        let cp = (kinematicPressure - referencePressure) / dynamic
        let speedRatio = speed / uInf
        return cp + speedRatio * speedRatio
    }

    /// Symmetric half-range around 0 for diverging Cp legends (STAR-CCM style).
    static func divergingHalfRange(min minValue: Float, max maxValue: Float) -> Float {
        Swift.max(abs(minValue), abs(maxValue), 1e-6)
    }

    /// Robust symmetric legend range. A few singular or unconverged samples may
    /// remain visible in the extrema callouts without washing the complete body
    /// white. Values outside the range naturally clamp to saturated blue/red.
    static func robustDivergingHalfRange(
        values: [Float],
        percentile: Double = 0.95
    ) -> Float {
        let magnitudes = values
            .filter(\.isFinite)
            .map(abs)
            .sorted()
        guard !magnitudes.isEmpty else { return 1e-6 }
        let p = min(1, max(0, percentile))
        let index = Int((Double(magnitudes.count - 1) * p).rounded())
        return max(magnitudes[index], 1e-6)
    }
}
