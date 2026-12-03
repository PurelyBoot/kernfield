//
//  FormulaStudentVCUControls.swift
//  Kernfield - Open Engineering Workbench
//
//  Point-mass approximation of a typical electric Formula Student drive
//  pipeline: driver request → TV (LUT) → TC (slip / tire bound) → battery
//  power scale. It is not a replay of any team's VCU firmware.
//

import Foundation

struct FormulaStudentVCUDriveCommand: Equatable, Sendable {
    /// Longitudinal drive force after the control pipeline [N].
    var forceNewtons: Double
    /// Which stage limited the request.
    var limiter: FormulaStudentVCUDriveLimiter
}

enum FormulaStudentVCUDriveLimiter: String, Sendable {
    case motorTorque
    case tractionControl
    case openLoopWheelspin
    case batteryPower
    case tireEnvelope
}

/// Generic torque-vectoring / traction / load-transfer helpers.
enum FormulaStudentVCUControls {
    /// Neutral example LUT: rows = |steer| bins (0…full lock), columns = speed
    /// bins (0…30 m/s). Values follow α = 1.5·√(δ/δ_full)·exp(−v / 12 m/s) and
    /// are illustrative only; they are not tuned for, or taken from, a real car.
    private static let tvLUT: [[Double]] = [
        [0, 0, 0, 0, 0, 0],
        [0.67, 0.41, 0.25, 0.15, 0.09, 0.06],
        [0.95, 0.58, 0.35, 0.21, 0.13, 0.08],
        [1.16, 0.70, 0.43, 0.26, 0.16, 0.10],
        [1.34, 0.81, 0.49, 0.30, 0.18, 0.11],
        [1.50, 0.91, 0.55, 0.33, 0.20, 0.12]
    ]

    // LUT axes: full steering input 24° and speed axis 0…30 m/s.
    private static let steerFullRadians: Double = 24 * .pi / 180
    private static let speedMaxMPS: Double = 30

    /// Relative inner-wheel reduction α ∈ [-1.5, 1.5] (VCU sign convention).
    static func torqueVectoringAlpha(steeringRadians: Double, speedMPS: Double) -> Double {
        let absSteer = abs(steeringRadians)
        let absSpeed = abs(speedMPS)
        let normSteer = min(Double(tvLUT.count - 1), max(0, absSteer / steerFullRadians * Double(tvLUT.count - 1)))
        let normSpeed = min(Double(tvLUT[0].count - 1), max(0, absSpeed / speedMaxMPS * Double(tvLUT[0].count - 1)))
        let i = min(tvLUT.count - 2, Int(normSteer))
        let j = min(tvLUT[0].count - 2, Int(normSpeed))
        let wx = normSteer - Double(i)
        let wy = normSpeed - Double(j)
        let val =
            (1 - wx) * (1 - wy) * tvLUT[i][j]
            + wx * (1 - wy) * tvLUT[i + 1][j]
            + (1 - wx) * wy * tvLUT[i][j + 1]
            + wx * wy * tvLUT[i + 1][j + 1]
        return steeringRadians >= 0 ? val : -val
    }

    /// Approximate steer from path curvature (bicycle): δ ≈ L · κ.
    static func steeringFromCurvature(curvaturePerMetre: Double, wheelbaseMetres: Double) -> Double {
        max(-steerFullRadians, min(steerFullRadians, curvaturePerMetre * wheelbaseMetres))
    }

    /// Tire longitudinal utilization vs slip setpoint (TC targets λ_allowed).
    /// Peak at λ_peak; rises to 1 at the peak, soft drop beyond.
    static func tractionControlGripFactor(allowedSlipPercent: Double, peakSlipPercent: Double) -> Double {
        let peak = max(peakSlipPercent, 0.1)
        let ratio = max(0, allowedSlipPercent) / peak
        if ratio <= 1 { return ratio * (2 - ratio) }
        return max(0.45, 1 - 0.28 * pow(ratio - 1, 2))
    }

    /// Invert only the stable, rising branch of the assumed tire curve. This
    /// is an algebraic slip estimate from delivered force, not wheel dynamics.
    static func risingBranchSlipPercent(forceNewtons: Double, peakGripNewtons: Double, peakSlipPercent: Double) -> Double {
        guard peakGripNewtons > 0, forceNewtons > 0 else { return 0 }
        let utilization = min(1, max(0, forceNewtons / peakGripNewtons))
        return max(0.1, peakSlipPercent) * (1 - sqrt(1 - utilization))
    }

    /// Approximate total longitudinal-force loss from a rule-based inner-wheel allocator.
    /// It reduces the two inner wheel torques; the point-mass model cannot resolve
    /// individual motors, regen clamps, or dynamic balance scaling.
    static func ruleBasedLongitudinalFactor(curvaturePerMetre: Double, speedMPS: Double, wheelbaseMetres: Double) -> Double {
        let steer = steeringFromCurvature(curvaturePerMetre: curvaturePerMetre, wheelbaseMetres: wheelbaseMetres)
        let alpha = abs(torqueVectoringAlpha(steeringRadians: steer, speedMPS: speedMPS))
        return 1 - 0.5 * min(1, alpha)
    }

    /// Static longitudinal load transfer.
    static func axleNormalLoads(
        massKg: Double,
        unsprungPerCornerKg: Double,
        gravity: Double,
        frontWeightDistribution: Double,
        aeroDownforceNewtons: Double,
        frontAeroBalance: Double,
        longitudinalAcceleration: Double,
        wheelbaseMetres: Double,
        cgHeightMetres: Double
    ) -> (front: Double, rear: Double) {
        let sprung = max(0, massKg - 4 * unsprungPerCornerKg)
        let transfer = sprung * longitudinalAcceleration * cgHeightMetres / max(wheelbaseMetres, 0.5)
        let front = massKg * gravity * frontWeightDistribution + aeroDownforceNewtons * frontAeroBalance - transfer
        let rear = massKg * gravity * (1 - frontWeightDistribution) + aeroDownforceNewtons * (1 - frontAeroBalance) + transfer
        return (max(0, front), max(0, rear))
    }

    /// Full drive pipeline for one integration step (order: TV → TC → power).
    /// - Driver always requests `motorForceNewtons` (100% APPS after motor map).
    /// - `controlsEnabled`: TC holds tire bound at the slip setpoint when over-grip;
    ///   otherwise open-loop kinetic grip while spinning.
    static func applyDrivePipeline(
        motorForceNewtons: Double,
        batteryPowerForceNewtons: Double,
        peakGripForceNewtons: Double,
        tireEnvelopeForceNewtons: Double,
        speedMPS: Double,
        curvaturePerMetre: Double,
        wheelbaseMetres: Double,
        allowedSlipPercent: Double,
        peakSlipPercent: Double,
        controlsEnabled: Bool,
        variant: FormulaStudentControllerVariant = .ruleBasedLUT
    ) -> FormulaStudentVCUDriveCommand {
        let motor = max(0, motorForceNewtons)
        let powerCap = max(0, batteryPowerForceNewtons)
        let peakGrip = max(0, peakGripForceNewtons)
        let envelope = max(0, tireEnvelopeForceNewtons)

        // 1) Torque vectoring. A yaw-MPC variant regulates yaw moment, which
        // cannot be reconstructed without yaw-rate, sideslip and wheel states.
        // In this quasi-steady point-mass estimate it therefore follows the path
        // without claiming an unverified longitudinal-force bonus.
        let afterTV = motor * (controlsEnabled && variant == .ruleBasedLUT
            ? ruleBasedLongitudinalFactor(
                curvaturePerMetre: curvaturePerMetre,
                speedMPS: speedMPS,
                wheelbaseMetres: wheelbaseMetres
              )
            : 1)

        // 2) Traction / tire bound
        let afterTC: Double
        let tcLimited: Bool
        if controlsEnabled {
            let tc = tractionControlGripFactor(
                allowedSlipPercent: allowedSlipPercent,
                peakSlipPercent: peakSlipPercent
            )
            let held = peakGrip * tc
            // TC intervenes only while the request exceeds the tire bound (launch).
            if afterTV > held {
                afterTC = held
                tcLimited = true
            } else {
                afterTC = afterTV
                tcLimited = false
            }
        } else if afterTV > peakGrip {
            // Open-loop wheelspin: kinetic grip, strongest at low speed.
            let launch = max(0, 1 - max(0, speedMPS) / 12.0)
            afterTC = peakGrip * (0.70 + 0.12 * (1 - launch))
            tcLimited = true
        } else {
            afterTC = afterTV
            tcLimited = false
        }

        let afterEnvelope = min(afterTC, envelope)

        // 3) Battery power scale (last).
        let applied = min(afterEnvelope, powerCap)

        let limiter: FormulaStudentVCUDriveLimiter
        if applied + 1e-6 >= powerCap && powerCap + 1e-6 < afterEnvelope {
            limiter = .batteryPower
        } else if afterEnvelope + 1e-6 < afterTC {
            limiter = .tireEnvelope
        } else if tcLimited {
            limiter = controlsEnabled ? .tractionControl : .openLoopWheelspin
        } else if applied + 1e-6 >= motor {
            limiter = .motorTorque
        } else {
            limiter = .motorTorque
        }

        return .init(forceNewtons: applied, limiter: limiter)
    }

    static func limiterDisplayName(_ limiter: FormulaStudentVCUDriveLimiter) -> String {
        switch limiter {
        case .motorTorque: return "motor torque / speed"
        case .tractionControl: return "tire grip"
        case .openLoopWheelspin: return "tire grip"
        case .batteryPower: return "battery power"
        case .tireEnvelope: return "tire grip"
        }
    }
}
