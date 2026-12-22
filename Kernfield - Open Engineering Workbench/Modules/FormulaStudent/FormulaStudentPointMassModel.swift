import Foundation

struct FormulaStudentTracePoint: Equatable, Sendable {
    var timeSeconds: Double
    var distanceMetres: Double
    var speedMetresPerSecond: Double
    var accelerationMetresPerSecondSquared: Double
    var batteryPowerKW: Double
    var motorRPM: Double = 0
    var wheelRPMFrontLeft: Double = 0
    var wheelRPMFrontRight: Double = 0
    var wheelRPMRearLeft: Double = 0
    var wheelRPMRearRight: Double = 0
    var wheelTorqueNm: Double = 0
    var yawMomentNm: Double = 0
    /// Inferred drive slip on the stable tire-curve branch; not a wheel-state solution.
    var estimatedDriveSlipPercent: Double = 0
}

private struct FormulaStudentDrivetrainTelemetry {
    var motorRPM: Double
    var wheelRPMFrontLeft: Double
    var wheelRPMFrontRight: Double
    var wheelRPMRearLeft: Double
    var wheelRPMRearRight: Double
    var wheelTorqueNm: Double
    var yawMomentNm: Double
    var estimatedDriveSlipPercent: Double
}

struct FormulaStudentSimulationResult: Equatable, Sendable {
    var event: FormulaStudentEvent
    var elapsedSeconds: Double
    var peakSpeedMetresPerSecond: Double
    var energyUsedKWh: Double
    var trace: [FormulaStudentTracePoint]
    var notes: [String]
    /// Per-lap elapsed times for multi-lap Endurance estimates.
    var lapTimesSeconds: [Double] = []
}

struct FormulaStudentOptimizationPoint: Equatable, Sendable {
    var parameterValue: Double
    var elapsedSeconds: Double
    var result: FormulaStudentSimulationResult
}

struct FormulaStudentEventSweep: Equatable, Sendable {
    var event: FormulaStudentEvent
    var points: [FormulaStudentOptimizationPoint]

    var best: FormulaStudentOptimizationPoint? {
        points.filter { $0.elapsedSeconds.isFinite && $0.elapsedSeconds > 0 }
            .min(by: { $0.elapsedSeconds < $1.elapsedSeconds })
    }
}

struct FormulaStudentMultiEventOptimization: Equatable, Sendable {
    var parameter: FormulaStudentOptimizedParameter
    var sweeps: [FormulaStudentEventSweep]
}

struct FormulaStudentSlipRatioPoint: Equatable, Sendable {
    var gearRatio: Double
    var slipPercent: Double
    var elapsedSeconds: Double
}

enum FormulaStudentPointMassModel {
    private static let gravity = 9.80665
    private static let airDensity = 1.225
    private static let inchToMetre = 0.0254

    /// Translational equivalent for rolling wheel rotational kinetic energy.
    /// This assumes near-rolling wheel speed and does not integrate wheel spin.
    static func longitudinalEffectiveMass(_ s: FormulaStudentSettings) -> Double {
        let radius = max(0.05, s.wheelDiameterInches * inchToMetre / 2)
        return s.massKg + 2 * (max(0, s.frontWheelInertiaKgM2) + max(0, s.rearWheelInertiaKgM2)) / (radius * radius)
    }

    static func simulate(settings input: FormulaStudentSettings) -> FormulaStudentSimulationResult {
        let s = sanitized(input)
        var result: FormulaStudentSimulationResult
        switch s.event {
        case .acceleration: result = simulateAcceleration(s)
        case .skidpad: result = simulateSkidpad(s)
        case .autocross, .endurance:
            let track: [FormulaStudentTrackSample]
            if s.useCustomTrack && s.customTrack.count > 10 {
                track = s.customTrack
            } else {
                track = FormulaStudentTrackBuilder.layout(for: s.builtInTrack).samples
            }
            result = simulateTrack(s, track: track)
        }
        result.notes.append(contentsOf: motorLoadCollectiveNotes(s))
        return result
    }

    private static func motorLoadCollectiveNotes(_ s: FormulaStudentSettings) -> [String] {
        guard !s.motorLoadCollectives.isEmpty else { return [] }
        var notes = [L("Imported FL/FR/RL/RR load collectives are observed rpm/torque histograms. They check the assumed motor map; they are not a maximum-torque map or a thermal time series.")]
        for collective in s.motorLoadCollectives {
            let rpmBins = Set(collective.bins.map(\.rpm)).sorted()
            let conflicts = rpmBins.compactMap { rpm -> (Double, Double)? in
                guard let observed = collective.observedPositiveTorqueQuantile(atRPM: rpm),
                      observed > motorTorque(at: rpm, curve: s.torqueCurve) + 1 else { return nil }
                return (rpm, observed - motorTorque(at: rpm, curve: s.torqueCurve))
            }
            let label = collective.motor.uppercased()
            if let worst = conflicts.max(by: { $0.1 < $1.1 }) {
                notes.append(String(format: L("%@: observed positive-torque 99th percentile exceeds the entered motor curve in %d rpm bins (largest gap %.1f Nm at %.0f rpm). Check torque-map calibration; observed use proves capability there, not the maximum available torque."), label, conflicts.count, worst.1, worst.0))
            } else {
                notes.append(L("\(label): the entered motor curve covers the observed 99th-percentile positive torque at sampled speeds; unused capability cannot be inferred."))
            }
            if let highBin = collective.bins.filter({ $0.count > 0 }).max(by: { $0.rpmMax < $1.rpmMax }), highBin.rpmMin >= s.motorMaxRPM {
                notes.append(String(format: L("%@: counted samples occur in the %.0f–%.0f rpm bin, above the entered %.0f rpm limit. Verify the rpm channel and limit."), label, highBin.rpmMin, highBin.rpmMax, s.motorMaxRPM))
            }
        }
        return notes
    }

    static func optimize(settings: FormulaStudentSettings) -> [FormulaStudentOptimizationPoint] {
        let count = min(81, max(3, settings.optimizationSamples))
        let lo = min(settings.optimizationStart, settings.optimizationEnd)
        let hi = max(settings.optimizationStart, settings.optimizationEnd)
        guard lo.isFinite, hi.isFinite, hi > lo else { return [] }
        return (0..<count).map { index in
            let value = lo + (hi - lo) * Double(index) / Double(count - 1)
            let candidate = sanitized(settings.setting(settings.optimizationParameter, to: value))
            let result = simulate(settings: candidate)
            return FormulaStudentOptimizationPoint(parameterValue: value, elapsedSeconds: result.elapsedSeconds, result: result)
        }
    }

    /// Sweep the same parameter across Acceleration, Skidpad, Autocross and Endurance.
    static func optimizeAllEvents(settings: FormulaStudentSettings) -> FormulaStudentMultiEventOptimization {
        let sweeps = FormulaStudentEvent.allCases.map { event -> FormulaStudentEventSweep in
            var copy = settings
            copy.event = event
            return FormulaStudentEventSweep(event: event, points: optimize(settings: copy))
        }
        return FormulaStudentMultiEventOptimization(
            parameter: settings.optimizationParameter,
            sweeps: sweeps
        )
    }

    static func optimizeSlipAndRatio(settings: FormulaStudentSettings) -> [FormulaStudentSlipRatioPoint] {
        let ratioCount = min(41, max(3, settings.ratioSweepSamples))
        let slipCount = min(31, max(3, settings.slipSweepSamples))
        let ratioLo = min(settings.ratioSweepStart, settings.ratioSweepEnd)
        let ratioHi = max(settings.ratioSweepStart, settings.ratioSweepEnd)
        let slipLo = min(settings.slipSweepStartPercent, settings.slipSweepEndPercent)
        let slipHi = max(settings.slipSweepEndPercent, settings.slipSweepStartPercent)
        guard ratioLo.isFinite, ratioHi.isFinite, ratioLo > 0, ratioHi > ratioLo,
              slipLo.isFinite, slipHi.isFinite, slipLo >= 0, slipHi > slipLo else { return [] }
        return (0..<slipCount).flatMap { slipIndex in
            let slip = slipLo + (slipHi - slipLo) * Double(slipIndex) / Double(slipCount - 1)
            return (0..<ratioCount).map { ratioIndex in
                let ratio = ratioLo + (ratioHi - ratioLo) * Double(ratioIndex) / Double(ratioCount - 1)
                var candidate = settings
                candidate.gearRatio = ratio
                candidate.allowedDriveSlipPercent = slip
                let result = simulate(settings: candidate)
                return FormulaStudentSlipRatioPoint(gearRatio: ratio, slipPercent: slip, elapsedSeconds: result.elapsedSeconds)
            }
        }
    }

    /// 2026 FSG skidpad: circle center separation 18.25 m; inner/outer diameters
    /// 15.25 / 21.25 m. The timed radius is the middle of the 3 m lane.
    static func skidpadCenterlineRadiusMetres() -> Double { (15.25 + 21.25) / 4 }

    /// Centre-to-centre spacing of the two skidpad circles [m] (FSG).
    static let skidpadCenterSeparationMetres = 18.25

    /// Plan-view centreline: Start (south) → waist → 2× right CW → 2× left CCW → Stop (north).
    /// Circles touch at the origin; the orange timekeeping line sits on that waist.
    static func skidpadPlanPath(samplesPerCircle: Int = 72) -> [(x: Double, y: Double, distance: Double)] {
        let r = skidpadCenterlineRadiusMetres()
        let sep = skidpadCenterSeparationMetres
        let rightCX = sep / 2
        let leftCX = -sep / 2
        var path: [(Double, Double, Double)] = []
        var distance = 0.0

        func append(_ x: Double, _ y: Double) {
            if let last = path.last {
                distance += hypot(x - last.0, y - last.1)
            }
            path.append((x, y, distance))
        }

        let boxGap = 12.0
        // Start box south → drive north to the waist (timekeeping).
        append(0, -r - boxGap)
        append(0, -r - 2)
        append(0, 0)

        // Right circle: enter at the west pole (origin), 2 full CW laps.
        let n = max(24, samplesPerCircle)
        for lap in 0..<2 {
            for i in 0...n {
                let t = Double(i) / Double(n)
                // Angle π at the waist; CW ⇒ decreasing angle.
                let ang = .pi - t * 2 * .pi - Double(lap) * 2 * .pi
                append(rightCX + r * cos(ang), r * sin(ang))
            }
        }

        // Left circle: enter at the east pole (origin), 2 full CCW laps.
        for lap in 0..<2 {
            for i in 0...n {
                let t = Double(i) / Double(n)
                let ang = 0 + t * 2 * .pi + Double(lap) * 2 * .pi
                append(leftCX + r * cos(ang), r * sin(ang))
            }
        }

        // Exit north through timekeeping waist → Stop box.
        append(0, 0)
        append(0, r + 2)
        append(0, r + boxGap)
        return path.map { ($0.0, $0.1, $0.2) }
    }

    /// Axis-aligned Start (south) and Stop (north) boxes [m].
    static func skidpadBoxRectangles() -> (start: (minX: Double, maxX: Double, minY: Double, maxY: Double), end: (minX: Double, maxX: Double, minY: Double, maxY: Double)) {
        let r = skidpadCenterlineRadiusMetres()
        let start = (-2.5, 2.5, -r - 14, -r - 1)
        let stop = (-2.5, 2.5, r + 1, r + 14)
        return (start, stop)
    }

    /// Horizontal timekeeping chord through the waist (circle contact point).
    static func skidpadTimekeepingSegment() -> (x1: Double, y1: Double, x2: Double, y2: Double) {
        (-3.5, 0, 3.5, 0)
    }

    /// Hand-drawn FSG-style course with plan coordinates (see `FormulaStudentTrackBuilder`).
    static func generatedFSGStyleTrack() -> [FormulaStudentTrackSample] {
        FormulaStudentTrackBuilder.defaultGeneratedTrack()
    }

    static func generatedFSGStyleLayout() -> FormulaStudentTrackLayout {
        FormulaStudentTrackBuilder.defaultLayout()
    }

    static func builtInLayout(for settings: FormulaStudentSettings) -> FormulaStudentTrackLayout {
        FormulaStudentTrackBuilder.layout(for: settings.builtInTrack)
    }

    private static func simulateAcceleration(_ s: FormulaStudentSettings) -> FormulaStudentSimulationResult {
        let distance = 75.0
        let ds = 0.25
        let steps = Int(distance / ds)
        var speed = 0.0
        var elapsed = 0.0
        var energyJ = 0.0
        var nonAcceleratingMetres = 0.0
        var limitingCounts = ["tire grip": 0, "battery power": 0, "motor torque / speed": 0]
        var launchGripSteps = 0
        var launchTorqueSteps = 0
        var timeTo20m: Double?
        var trace: [FormulaStudentTracePoint] = [.init(timeSeconds: 0, distanceMetres: 0, speedMetresPerSecond: 0, accelerationMetresPerSecondSquared: 0, batteryPowerKW: 0)]
        for i in 0..<steps {
            let x = Double(i) * ds
            let acceleration = availableAcceleration(settings: s, speed: speed, curvature: 0)
            let nextSpeedSquared = speed * speed + 2 * acceleration * ds
            guard (speed > 0 || acceleration > 0), nextSpeedSquared >= 0 else {
                return failedResult(event: .acceleration, note: L("Vehicle stops before the 75 m finish with the current torque curve and gear ratio."))
            }
            if acceleration > 0 {
                let limiter = accelerationLimiter(settings: s, speed: speed, acceleration: acceleration)
                limitingCounts[limiter, default: 0] += 1
                if x < 20 {
                    if limiter == "tire grip" { launchGripSteps += 1 }
                    if limiter == "motor torque / speed" { launchTorqueSteps += 1 }
                }
            } else {
                nonAcceleratingMetres += ds
            }
            let nextSpeed = sqrt(nextSpeedSquared)
            let dt = 2 * ds / (speed + nextSpeed)
            let power = batteryPowerDrawKW(settings: s, speed: 0.5 * (speed + nextSpeed), acceleration: acceleration, curvature: 0)
            elapsed += dt
            energyJ += max(power, 0) * 1_000 * dt
            speed = nextSpeed
            let xNext = x + ds
            if timeTo20m == nil, xNext >= 20 { timeTo20m = elapsed }
            let drivetrain = drivetrainTelemetry(settings: s, speed: speed, curvature: 0, longitudinalAcceleration: acceleration)
            trace.append(.init(
                timeSeconds: elapsed, distanceMetres: xNext, speedMetresPerSecond: speed,
                accelerationMetresPerSecondSquared: acceleration, batteryPowerKW: power,
                motorRPM: drivetrain.motorRPM,
                wheelRPMFrontLeft: drivetrain.wheelRPMFrontLeft,
                wheelRPMFrontRight: drivetrain.wheelRPMFrontRight,
                wheelRPMRearLeft: drivetrain.wheelRPMRearLeft,
                wheelRPMRearRight: drivetrain.wheelRPMRearRight,
                wheelTorqueNm: drivetrain.wheelTorqueNm,
                yawMomentNm: drivetrain.yawMomentNm,
                estimatedDriveSlipPercent: drivetrain.estimatedDriveSlipPercent
            ))
        }
        let energy = energyJ / 3_600_000
        let dominant = limitingCounts.max { $0.value < $1.value }?.key ?? "unknown"
        var notes = [L("Dominant acceleration limit: \(Self.localizedLimiter(dominant)) (\(Int((Double(limitingCounts[dominant] ?? 0) / Double(steps) * 100).rounded()))% of distance steps).")]
        if let t20 = timeTo20m {
            let launchSteps = max(1, Int((20.0 / ds).rounded()))
            notes.append(String(
                format: L("0–20 m: %.3f s (grip-limited %d / torque-limited %d of %d steps). Transient launch overshoot is not modeled."),
                t20, launchGripSteps, launchTorqueSteps, launchSteps
            ))
        }
        notes.append(String(
            format: L("Motor RPM cap at this gear ≈ %.1f m/s. Driver APPS 100%%; VCU controls: %@."),
            motorRPMVehicleSpeed(s),
            s.vcuControlsEnabled
                ? String(format: L("ON · %@ (TV→TC→power · slip target %.1f%% / peak %.1f%%)"), s.controllerVariant.title, s.allowedDriveSlipPercent, s.peakDriveSlipPercent)
                : L("OFF (open-loop · kinetic grip while spinning)")
        ))
        if nonAcceleratingMetres > 0 {
            notes.append(String(format: L("Coasting / non-accelerating distance: %.1f m. The motor torque curve may reach zero before the entered maximum RPM."), nonAcceleratingMetres))
        }
        if energy > s.batteryCapacityKWh { notes.append(L("Estimated energy exceeds the entered battery capacity.")) }
        if let peakMotorRPM = trace.map(\.motorRPM).max(), let peakWheelTorque = trace.map(\.wheelTorqueNm).max() {
            notes.append(String(format: L("Drivetrain estimate: peak motor %.0f rpm; peak commanded per-driven-wheel torque %.0f Nm; ratio-limited vehicle speed %.1f m/s. Wheel RPM uses algebraic force-implied drive slip; rolling inertia affects energy, but wheelspin transients are not solved."), peakMotorRPM, peakWheelTorque, motorRPMVehicleSpeed(s)))
        }
        notes.append(L("Idealized 75 m run; driver reaction, launch control calibration and event penalties are omitted."))
        notes.append(String(format: L("Rolling wheel inertias: front %.4f and rear %.4f kg·m² per wheel; longitudinal effective mass %.1f kg (vehicle mass %.1f kg). Wheel spin transients remain unsolved."), s.frontWheelInertiaKgM2, s.rearWheelInertiaKgM2, longitudinalEffectiveMass(s), s.massKg))
        return .init(event: .acceleration, elapsedSeconds: elapsed, peakSpeedMetresPerSecond: trace.map(\.speedMetresPerSecond).max() ?? speed, energyUsedKWh: energy, trace: trace, notes: notes)
    }

    /// Limiter names are internal keys; translate them only for display.
    private static func localizedLimiter(_ key: String) -> String {
        switch key {
        case "tire grip": return L("tire grip")
        case "battery power": return L("battery power")
        case "motor torque / speed": return L("motor torque / speed")
        default: return L("unknown")
        }
    }

    private static func accelerationLimiter(settings s: FormulaStudentSettings, speed: Double, acceleration: Double) -> String {
        let downforce = 0.5 * airDensity * s.clA(at: speed) * speed * speed
        let batteryFactor = s.event == .endurance ? s.batteryThermalFactor(s.startingBatteryTemperatureC) : 1
        let power = s.eventBatteryPowerLimit(for: s.event) * batteryFactor * 1_000 * s.drivetrainEfficiency / max(speed, 0.5)
        let motorFactor = s.event == .autocross ? s.motorThermalFactor(s.startingMotorTemperatureC) : 1
        let motor = motorWheelForce(settings: s, speed: speed) * motorFactor
        let peakGrip = driveAxleGripLimit(settings: s, speed: speed, downforce: downforce, acceleration: acceleration)
        let envelope = tireCapacity(settings: s, speed: speed, downforce: downforce, lateralForceNewtons: 0)
        let cmd = FormulaStudentVCUControls.applyDrivePipeline(
            motorForceNewtons: motor,
            batteryPowerForceNewtons: power,
            peakGripForceNewtons: peakGrip,
            tireEnvelopeForceNewtons: envelope,
            speedMPS: speed,
            curvaturePerMetre: 0,
            wheelbaseMetres: s.wheelbaseMetres,
            allowedSlipPercent: s.allowedDriveSlipPercent,
            peakSlipPercent: s.peakDriveSlipPercent,
            controlsEnabled: s.vcuControlsEnabled,
            variant: s.controllerVariant
        )
        return FormulaStudentVCUControls.limiterDisplayName(cmd.limiter)
    }

    private static func simulateSkidpad(_ s: FormulaStudentSettings) -> FormulaStudentSimulationResult {
        let radius = skidpadCenterlineRadiusMetres()
        let speedLimit = speedLimitForCorner(settings: s, radius: radius)
        guard speedLimit > 0.1 else {
            return failedResult(event: .skidpad, note: L("The current tire, aero and geometry inputs do not support a stable skidpad speed."))
        }
        let circleLength = 2 * .pi * radius
        let circleTime = circleLength / speedLimit
        // Plan path covers start box + 2 right + 2 left + end box; reported time is
        // still the FSG one-circle average used for scoring.
        let plan = skidpadPlanPath(samplesPerCircle: 60)
        let totalLength = plan.last?.distance ?? (4 * circleLength)
        let driveTime = totalLength / speedLimit
        let trace: [FormulaStudentTracePoint] = plan.map { sample in
            let power = batteryPowerDrawKW(settings: s, speed: speedLimit, acceleration: 0, curvature: 1 / radius)
            return .init(
                timeSeconds: driveTime * (sample.distance / max(totalLength, 1e-6)),
                distanceMetres: sample.distance,
                speedMetresPerSecond: speedLimit,
                accelerationMetresPerSecondSquared: speedLimit * speedLimit / radius,
                batteryPowerKW: power
            )
        }
        let energy = max(0, batteryPowerDrawKW(settings: s, speed: speedLimit, acceleration: 0, curvature: 1 / radius)) * circleTime / 3_600
        return .init(
            event: .skidpad,
            elapsedSeconds: circleTime,
            peakSpeedMetresPerSecond: speedLimit,
            energyUsedKWh: energy,
            trace: trace,
            notes: [
                L("FSG skidpad: Start (south) → timekeeping → 2 right CW → 2 left CCW → Stop (north). Centreline R = \(String(format: "%.2f", radius)) m."),
                L("Reported time is the one-circle average used for scoring. Cone penalties and driver variation are omitted.")
            ]
        )
    }

    private static func simulateTrack(_ s: FormulaStudentSettings, track: [FormulaStudentTrackSample]) -> FormulaStudentSimulationResult {
        guard track.count > 2 else {
            return failedResult(event: s.event, note: L("No usable track samples. Import a GPX/CSV route or use the generated 1 km course."))
        }
        let points = normalizedTrack(track)
        let n = points.count
        let spacing = (1..<n).map { points[$0].distanceMetres - points[$0 - 1].distanceMetres }.filter { $0 > 0 }.sorted()
        let wrapSpacing = spacing.isEmpty ? 1 : spacing[spacing.count / 2]
        let ds = (0..<n).map { i in
            i == n - 1 ? wrapSpacing : max(0.1, points[i + 1].distanceMetres - points[i].distanceMetres)
        }
        // Autocross is a standing start (FSG); endurance stays a flying closed lap.
        // Standing start makes low gear ratios torque-starved off the line so the
        // ratio sweep develops a real left-hand rise instead of a flat plateau.
        let standingStart = (s.event == .autocross)
        let speedCap = motorRPMVehicleSpeed(s)
        func plannedSpeed(regenPowerKW: Double) -> [Double] {
            var speed = points.map { speedLimitForCorner(settings: s, curvature: abs($0.curvaturePerMetre)) }
            for i in 0..<n { speed[i] = min(speed[i], speedCap) }
            if standingStart {
                speed[0] = 0
                for _ in 0..<6 {
                    for i in 0..<(n - 1) {
                        let accel = availableAcceleration(settings: s, speed: speed[i], curvature: abs(points[i].curvaturePerMetre))
                        let reachable = sqrt(max(0, speed[i] * speed[i] + 2 * max(0, accel) * ds[i]))
                        speed[i + 1] = min(speed[i + 1], reachable, speedCap)
                    }
                    for i in stride(from: n - 2, through: 0, by: -1) {
                        let decel = availableBrakingAcceleration(settings: s, speed: speed[i + 1], curvature: abs(points[i + 1].curvaturePerMetre), regenPowerKW: regenPowerKW)
                        let reachable = sqrt(max(0, speed[i + 1] * speed[i + 1] + 2 * decel * ds[i]))
                        if i == 0 { speed[0] = 0 }
                        else { speed[i] = min(speed[i], reachable, speedCap) }
                    }
                }
            } else {
                for _ in 0..<5 {
                    for i in 0..<n {
                        let j = (i + 1) % n
                        let accel = availableAcceleration(settings: s, speed: speed[i], curvature: abs(points[i].curvaturePerMetre))
                        let reachable = sqrt(max(0, speed[i] * speed[i] + 2 * max(0, accel) * ds[i]))
                        speed[j] = min(speed[j], reachable, speedCap)
                    }
                    for i in stride(from: n - 1, through: 0, by: -1) {
                        let j = (i + 1) % n
                        let decel = availableBrakingAcceleration(settings: s, speed: speed[j], curvature: abs(points[j].curvaturePerMetre), regenPowerKW: regenPowerKW)
                        let reachable = sqrt(max(0, speed[j] * speed[j] + 2 * decel * ds[i]))
                        speed[i] = min(speed[i], reachable, speedCap)
                    }
                }
            }
            return speed
        }

        let lapCount = s.event == .endurance ? 22 : 1
        let segmentCount = standingStart ? (n - 1) : n
        var elapsed = 0.0
        var trace: [FormulaStudentTracePoint] = []
        trace.reserveCapacity(n + 1)
        var lapTimes: [Double] = []
        lapTimes.reserveCapacity(lapCount)
        var finishSOC = min(100, max(0, s.enduranceStartingSOCPercent))
        var totalDrawKWh = 0.0
        var totalRecoveredKWh = 0.0
        var vPeak = 0.0

        for lap in 0..<lapCount {
            // Re-plan every endurance lap from its starting SOC: the SOC-dependent
            // regen power changes the braking envelope, and therefore corner entry speed.
            let regenPower = s.event == .endurance ? s.regenLimitAtSOC(finishSOC) : s.maxRegenPowerKW
            let speed = plannedSpeed(regenPowerKW: regenPower)
            vPeak = max(vPeak, speed.max() ?? 0)
            var lapElapsed = 0.0

            for i in 0..<segmentCount {
                let j = standingStart ? (i + 1) : ((i + 1) % n)
                let step = ds[i]
                let v0 = speed[i], v1 = speed[j]
                let dt = 2 * step / max(v0 + v1, 0.2)
                let acceleration = (v1 * v1 - v0 * v0) / (2 * step)
                let power = batteryPowerDrawKW(
                    settings: s,
                    speed: (v0 + v1) * 0.5,
                    acceleration: acceleration,
                    curvature: abs(points[i].curvaturePerMetre),
                    socPercent: s.event == .endurance ? finishSOC : nil
                )
                lapElapsed += dt
                if power >= 0 {
                    let energyKWh = power * dt / 3_600
                    totalDrawKWh += energyKWh
                    if s.event == .endurance {
                        finishSOC = max(0, finishSOC - energyKWh / max(s.batteryCapacityKWh, 0.01) * 100)
                    }
                } else {
                    let acceptedRegen = s.event == .endurance
                        ? min(-power, s.regenLimitAtSOC(finishSOC))
                        : -power
                    let energyKWh = acceptedRegen * dt / 3_600
                    totalRecoveredKWh += energyKWh
                    if s.event == .endurance {
                        finishSOC = min(100, finishSOC + energyKWh / max(s.batteryCapacityKWh, 0.01) * 100)
                    }
                }

                // The detailed trace is for the first lap; per-lap times below capture
                // how SOC-dependent regen changes the later lap plans.
                if lap == 0 {
                    let drivetrain = drivetrainTelemetry(settings: s, speed: v0, curvature: points[i].curvaturePerMetre, longitudinalAcceleration: acceleration)
                    trace.append(.init(
                        timeSeconds: elapsed + lapElapsed - dt, distanceMetres: points[i].distanceMetres,
                        speedMetresPerSecond: v0, accelerationMetresPerSecondSquared: acceleration,
                        batteryPowerKW: power, motorRPM: drivetrain.motorRPM,
                        wheelRPMFrontLeft: drivetrain.wheelRPMFrontLeft,
                        wheelRPMFrontRight: drivetrain.wheelRPMFrontRight,
                        wheelRPMRearLeft: drivetrain.wheelRPMRearLeft,
                        wheelRPMRearRight: drivetrain.wheelRPMRearRight,
                        wheelTorqueNm: drivetrain.wheelTorqueNm,
                        yawMomentNm: drivetrain.yawMomentNm,
                        estimatedDriveSlipPercent: drivetrain.estimatedDriveSlipPercent
                    ))
                }
            }

            if lap == 0 {
                if standingStart, let last = points.last {
                    trace.append(.init(timeSeconds: lapElapsed, distanceMetres: last.distanceMetres, speedMetresPerSecond: speed[n - 1], accelerationMetresPerSecondSquared: 0, batteryPowerKW: 0))
                } else if let first = trace.first {
                    trace.append(.init(timeSeconds: lapElapsed, distanceMetres: (points.last?.distanceMetres ?? 0) + wrapSpacing, speedMetresPerSecond: first.speedMetresPerSecond, accelerationMetresPerSecondSquared: 0, batteryPowerKW: 0))
                }
            }
            elapsed += lapElapsed
            lapTimes.append(lapElapsed)
        }
        let grossEnergy = max(0, totalDrawKWh - totalRecoveredKWh)
        let courseLength = standingStart
            ? (points.last?.distanceMetres ?? 0)
            : ((points.last?.distanceMetres ?? 0) + wrapSpacing) * Double(lapCount)
        var notes = [s.useCustomTrack
            ? L("Imported GPS centerline converted to a curvature profile; GPS accuracy and track width are not modeled.")
            : (s.builtInTrack == .fsgDriveMap
               ? L("FSG Drive map centreline (Optimum Lap from Track.xcf), scaled to ~1 km — representative, not survey-grade.")
               : L("Generated FSG-style 1 km track is a representative approximation, not an official FSG map."))]
        if standingStart {
            notes.append(L("Autocross uses a standing start; low final-drive ratios are torque-limited off the line, high ratios hit the motor RPM cap earlier."))
        }
        let vMotorCap = motorRPMVehicleSpeed(s)
        notes.append(String(
            format: L("Peak %.1f m/s (motor RPM cap at this gear ≈ %.1f m/s). Lower i raises top speed; higher i raises wheel torque / slip risk."),
            vPeak, vMotorCap
        ))
        if let peakRPM = trace.map(\.motorRPM).max() {
            let peakYaw = trace.map({ abs($0.yawMomentNm) }).max() ?? 0
            let yawDetail = s.vcuControlsEnabled && s.controllerVariant == .ruleBasedLUT
                ? String(format: L("peak TV yaw-moment command %.0f Nm"), peakYaw)
                : L("yaw-moment response not solved for the selected controller")
            notes.append(String(format: L("Drivetrain estimate: peak motor %.0f rpm; peak commanded per-driven-wheel torque %.0f Nm; %@. Wheel RPM uses force-implied drive slip and kinematic inside/outside speeds, not a wheel-state solution."), peakRPM, trace.map(\.wheelTorqueNm).max() ?? 0, yawDetail))
        }
        if s.event == .endurance && grossEnergy > s.batteryCapacityKWh {
            notes.append(L("Energy demand exceeds the entered battery capacity; the lap time is therefore not energy-feasible."))
        }
        if s.event == .endurance {
            notes.append(String(format: L("Braking uses a %.2f g mechanical-brake ceiling plus SOC-limited regenerative braking; total braking is capped by the lateral/longitudinal tire-force envelope. The speed profile is recalculated at each lap's starting SOC."), s.mechanicalBrakeMaxDecelerationG))
            notes.append(String(format: L("Endurance: %.0f kW battery limit; regen ramps linearly from 0 kW at 100%% SOC to the regen ceiling at ≤80%% SOC. Estimated finish SOC %.1f%%."), s.enduranceBatteryPowerLimitKW, finishSOC))
            notes.append(L("The SOC regen ramp is a generic protection model; cell voltage and cell temperature limits are not simulated."))
            notes.append(String(format: L("Battery power derating starts at %.1f°C and reaches zero at %.1f°C. This run applies the derate-start factor; lap-by-lap thermal rise is not yet fed back into the speed calculation."), s.enduranceBatteryTemperatureDerateStartC, s.enduranceBatteryTemperatureLimitC))
        }
        if s.event == .autocross {
            notes.append(String(format: L("AutoX braking: %@; regen ceiling %.0f kW. Aero inputs are the configured vehicle values and should be replaced with measured AutoX data."), s.mechanicalBrakesAreEnabled(for: .autocross) ? L("mechanical brakes enabled") : L("regen only (mechanical brakes disabled)"), s.maxRegenPowerKW))
            notes.append(String(format: L("Motor derating starts at %.1f°C; configured limit %.1f°C. Starting temperature applies %.0f%% available motor torque. Temperature rise during the lap is not yet resolved dynamically."), s.autocrossMotorDerateStartC, s.autocrossMotorTemperatureLimitC, 100 * s.motorThermalFactor(s.startingMotorTemperatureC)))
        }
        notes.append(String(format: L("Rolling wheel inertias: front %.4f and rear %.4f kg·m² per wheel; longitudinal effective mass %.1f kg. Wheel spin transients remain unsolved."), s.frontWheelInertiaKgM2, s.rearWheelInertiaKgM2, longitudinalEffectiveMass(s)))
        if courseLength < 1 { notes.append(L("Track length could not be determined.")) }
        return .init(
            event: s.event,
            elapsedSeconds: elapsed,
            peakSpeedMetresPerSecond: vPeak,
            energyUsedKWh: grossEnergy,
            trace: trace,
            notes: notes,
            lapTimesSeconds: s.event == .endurance ? lapTimes : []
        )
    }

    private static func availableAcceleration(settings s: FormulaStudentSettings, speed: Double, curvature: Double) -> Double {
        let m = longitudinalEffectiveMass(s)
        let downforce = 0.5 * airDensity * s.clA(at: speed) * speed * speed
        let drag = 0.5 * airDensity * s.cdA(at: speed) * speed * speed
        let lateral = s.massKg * speed * speed * abs(curvature)
        let batteryFactor = s.event == .endurance ? s.batteryThermalFactor(s.startingBatteryTemperatureC) : 1
        let power = s.eventBatteryPowerLimit(for: s.event) * batteryFactor * 1_000 * s.drivetrainEfficiency / max(speed, 0.5)
        let motorFactor = s.event == .autocross ? s.motorThermalFactor(s.startingMotorTemperatureC) : 1
        let motor = motorWheelForce(settings: s, speed: speed) * motorFactor
        var acceleration = 0.0
        for _ in 0..<4 {
            let peakGrip = driveAxleGripLimit(settings: s, speed: speed, downforce: downforce, acceleration: acceleration)
            let envelope = tireCapacity(settings: s, speed: speed, downforce: downforce, lateralForceNewtons: lateral)
            let cmd = FormulaStudentVCUControls.applyDrivePipeline(
                motorForceNewtons: motor,
                batteryPowerForceNewtons: power,
                peakGripForceNewtons: peakGrip,
                tireEnvelopeForceNewtons: envelope,
                speedMPS: speed,
                curvaturePerMetre: curvature,
                wheelbaseMetres: s.wheelbaseMetres,
                allowedSlipPercent: s.allowedDriveSlipPercent,
                peakSlipPercent: s.peakDriveSlipPercent,
                controlsEnabled: s.vcuControlsEnabled,
                variant: s.controllerVariant
            )
            acceleration = (cmd.forceNewtons - drag) / m
        }
        return acceleration
    }

    private static func availableBrakingAcceleration(
        settings s: FormulaStudentSettings,
        speed: Double,
        curvature: Double,
        regenPowerKW: Double? = nil
    ) -> Double {
        let downforce = 0.5 * airDensity * s.clA(at: speed) * speed * speed
        let drag = 0.5 * airDensity * s.cdA(at: speed) * speed * speed
        let lateral = s.massKg * speed * speed * abs(curvature)
        let tireForce = tireCapacity(settings: s, speed: speed, downforce: downforce, lateralForceNewtons: lateral)
        let regenCapKW = max(0, regenPowerKW ?? (s.event == .endurance ? s.regenLimitAtSOC(s.enduranceStartingSOCPercent) : s.maxRegenPowerKW))
        // Battery/inverter limit is electrical; shaft force is P/(η·v), matching drive.
        let regenForce = min(tireForce, regenCapKW * 1_000 / (max(speed, 0.5) * max(s.drivetrainEfficiency, 0.1)))
        let mechanicalEnabled = s.mechanicalBrakesAreEnabled(for: s.event)
        let mechanicalForce = mechanicalEnabled
            ? min(tireForce, max(0, s.mechanicalBrakeMaxDecelerationG) * gravity * s.massKg)
            : 0
        let effectiveMass = longitudinalEffectiveMass(s)
        guard mechanicalEnabled else { return (regenForce + drag) / effectiveMass }
        let frontShare = s.brakeBalanceFront
        let rearShare = 1 - frontShare
        var decel = 0.0
        var axleLimited = tireForce
        for _ in 0..<4 {
            let sprungMass = max(0, s.massKg - 4 * s.unsprungMassPerCornerKg)
            let transfer = sprungMass * decel * s.cgHeightMetres / s.wheelbaseMetres
            let frontLoad = s.massKg * gravity * s.frontWeightDistribution + downforce * s.frontAeroBalance(at: speed) + transfer
            let rearLoad = s.massKg * gravity * (1 - s.frontWeightDistribution) + downforce * (1 - s.frontAeroBalance(at: speed)) - transfer
            axleLimited = min(
                tireForce,
                s.tireFriction * max(frontLoad, 0) / max(frontShare, 0.05),
                s.tireFriction * max(rearLoad, 0) / max(rearShare, 0.05)
            )
            decel = axleLimited / effectiveMass
        }
        // With blended regen the hydraulic system fills any torque shortfall; without
        // blend, the brake controller is modeled as regen-only whenever regen is active.
        let mechanical = min(axleLimited, mechanicalForce)
        let regenerative = min(axleLimited, regenForce)
        let combined = s.blendMechanicalWithRegen
            ? min(axleLimited, mechanical + regenerative)
            : max(mechanical, regenerative)
        return (combined + drag) / effectiveMass
    }

    private static func driveAxleGripLimit(settings s: FormulaStudentSettings, speed: Double, downforce: Double, acceleration: Double) -> Double {
        let loads = FormulaStudentVCUControls.axleNormalLoads(
            massKg: s.massKg,
            unsprungPerCornerKg: s.unsprungMassPerCornerKg,
            gravity: gravity,
            frontWeightDistribution: s.frontWeightDistribution,
            aeroDownforceNewtons: downforce,
            frontAeroBalance: s.frontAeroBalance(at: speed),
            longitudinalAcceleration: acceleration,
            wheelbaseMetres: s.wheelbaseMetres,
            cgHeightMetres: s.cgHeightMetres
        )
        switch s.drive {
        case .rearWheelDrive: return s.tireFriction * loads.rear
        // AWD can use both axles — previously `2*min` was overly conservative and
        // made Accel sweeps look flat (always grip-limited).
        case .allWheelDrive: return s.tireFriction * (loads.front + loads.rear)
        }
    }

    private static func driveSlipGripFactor(_ s: FormulaStudentSettings) -> Double {
        FormulaStudentVCUControls.tractionControlGripFactor(
            allowedSlipPercent: s.allowedDriveSlipPercent,
            peakSlipPercent: s.peakDriveSlipPercent
        )
    }

    private static func speedLimitForCorner(settings s: FormulaStudentSettings, radius: Double) -> Double {
        speedLimitForCorner(settings: s, curvature: 1 / max(radius, 1e-6))
    }

    private static func speedLimitForCorner(settings s: FormulaStudentSettings, curvature: Double) -> Double {
        guard curvature > 1e-9 else { return motorRPMVehicleSpeed(s) }
        let maxV = motorRPMVehicleSpeed(s)
        func feasible(_ v: Double) -> Bool {
            let downforce = 0.5 * airDensity * s.clA(at: v) * v * v
            let lateral = s.massKg * v * v * curvature
            let drag = 0.5 * airDensity * s.cdA(at: v) * v * v
            // tireCapacity returns the remaining longitudinal capacity after
            // subtracting lateral demand. For corner speed, compare the raw
            // available tire force against the combined lateral demand and drag.
            let grip = tireCapacity(settings: s, speed: v, downforce: downforce, lateralForceNewtons: 0)
            guard hypot(lateral, drag) <= grip else { return false }
            let batteryFactor = s.event == .endurance ? s.batteryThermalFactor(s.startingBatteryTemperatureC) : 1
            let motorFactor = s.event == .autocross ? s.motorThermalFactor(s.startingMotorTemperatureC) : 1
            let drive = min(motorWheelForce(settings: s, speed: v) * motorFactor, s.eventBatteryPowerLimit(for: s.event) * batteryFactor * 1_000 * s.drivetrainEfficiency / max(v, 0.5))
            return drive + 1e-6 >= drag
        }
        var lo = 0.0, hi = maxV
        for _ in 0..<48 {
            let mid = 0.5 * (lo + hi)
            if feasible(mid) { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// Longitudinal tire force left after the friction circle spends
    /// `lateralForceNewtons` (= m·v²·|κ|). Soft demerit for lateral load transfer
    /// uses a_y = F_y/m on the sprung mass.
    private static func tireCapacity(settings s: FormulaStudentSettings, speed: Double, downforce: Double, lateralForceNewtons: Double) -> Double {
        let totalNormal = s.massKg * gravity + downforce
        let sprungMass = max(0, s.massKg - 4 * s.unsprungMassPerCornerKg)
        let latTransfer = max(0, lateralForceNewtons) * (sprungMass / max(s.massKg, 1e-9))
            * s.cgHeightMetres / s.trackWidthMetres
        let springSum = s.frontSpringRateNPerMM + s.rearSpringRateNPerMM
        let rollFront = s.suspensionEnabled && springSum > 0 ? s.frontSpringRateNPerMM / springSum : 0.5
        let frontNormal = s.massKg * gravity * s.frontWeightDistribution + downforce * s.frontAeroBalance(at: speed)
        let rearNormal = totalNormal - frontNormal
        let frontAxleTransfer = latTransfer * rollFront
        let rearAxleTransfer = latTransfer * (1 - rollFront)
        let frontGrip = s.tireFriction * max(0, frontNormal) * max(0.65, 1 - 0.08 * frontAxleTransfer / max(frontNormal, 1))
        let rearGrip = s.tireFriction * max(0, rearNormal) * max(0.65, 1 - 0.08 * rearAxleTransfer / max(rearNormal, 1))
        let raw = frontGrip + rearGrip
        return sqrt(max(0, raw * raw - lateralForceNewtons * lateralForceNewtons))
    }

    private static func motorWheelForce(settings s: FormulaStudentSettings, speed: Double) -> Double {
        let radius = max(0.05, s.wheelDiameterInches * inchToMetre / 2)
        let wheelRPM = max(0, speed / radius * 60 / (2 * .pi))
        let motorRPM = wheelRPM * s.gearRatio
        guard motorRPM <= s.motorMaxRPM else { return 0 }
        let torque = motorTorque(at: motorRPM, curve: s.torqueCurve)
        return torque * s.gearRatio * s.drivetrainEfficiency * Double(s.drive.drivenMotors) / radius
    }

    private static func drivetrainTelemetry(
        settings s: FormulaStudentSettings,
        speed: Double,
        curvature: Double,
        longitudinalAcceleration: Double
    ) -> FormulaStudentDrivetrainTelemetry {
        let radius = max(0.05, s.wheelDiameterInches * inchToMetre / 2)
        let yawRate = speed * curvature
        let leftGroundSpeed = max(0, speed - yawRate * s.trackWidthMetres * 0.5)
        let rightGroundSpeed = max(0, speed + yawRate * s.trackWidthMetres * 0.5)
        let drag = 0.5 * airDensity * s.cdA(at: speed) * speed * speed
        let deliveredDriveForce = max(0, longitudinalEffectiveMass(s) * longitudinalAcceleration + drag)
        let peakGrip = driveAxleGripLimit(settings: s, speed: speed, downforce: 0.5 * airDensity * s.clA(at: speed) * speed * speed, acceleration: longitudinalAcceleration)
        let driveSlip = s.vcuControlsEnabled
            ? min(s.allowedDriveSlipPercent, FormulaStudentVCUControls.risingBranchSlipPercent(
                forceNewtons: deliveredDriveForce,
                peakGripNewtons: peakGrip,
                peakSlipPercent: s.peakDriveSlipPercent
              ))
            : 0
        let slipScale = 1 + driveSlip / 100
        let leftNoSlipRPM = leftGroundSpeed / radius * 60 / (2 * .pi)
        let rightNoSlipRPM = rightGroundSpeed / radius * 60 / (2 * .pi)
        let leftRPM = leftNoSlipRPM * (s.drive == .allWheelDrive ? slipScale : 1)
        let rightRPM = rightNoSlipRPM * slipScale
        let motorRPM = speed / radius * 60 / (2 * .pi) * s.gearRatio
        let motorTorque = motorTorque(at: motorRPM, curve: s.torqueCurve)
        let perWheelTorque = motorTorque * s.gearRatio * s.drivetrainEfficiency
        let frontDriveCount = s.drive == .allWheelDrive ? 2.0 : 0.0
        let rearDriveCount = 2.0
        var leftTorque = perWheelTorque * (frontDriveCount + rearDriveCount) * 0.5
        var rightTorque = leftTorque
        if s.vcuControlsEnabled, s.controllerVariant == .ruleBasedLUT, abs(curvature) > 1e-9 {
            let steer = FormulaStudentVCUControls.steeringFromCurvature(curvaturePerMetre: curvature, wheelbaseMetres: s.wheelbaseMetres)
            let alpha = FormulaStudentVCUControls.torqueVectoringAlpha(steeringRadians: steer, speedMPS: speed)
            if alpha > 0 { leftTorque *= 1 - alpha }
            else if alpha < 0 { rightTorque *= 1 + alpha }
        }
        let yawMoment = (rightTorque - leftTorque) / radius * s.trackWidthMetres * 0.5
        let drivenCount = Double(s.drive.drivenMotors)
        let totalDrivenTorque = leftTorque + rightTorque
        let averageDrivenWheelTorque = totalDrivenTorque / max(drivenCount, 1)
        return FormulaStudentDrivetrainTelemetry(
            motorRPM: motorRPM,
            wheelRPMFrontLeft: s.drive == .allWheelDrive ? leftRPM : leftNoSlipRPM,
            wheelRPMFrontRight: s.drive == .allWheelDrive ? rightRPM : rightNoSlipRPM,
            wheelRPMRearLeft: leftRPM,
            wheelRPMRearRight: rightRPM,
            wheelTorqueNm: averageDrivenWheelTorque,
            yawMomentNm: yawMoment,
            estimatedDriveSlipPercent: driveSlip
        )
    }

    private static func motorTorque(at rpm: Double, curve: [FormulaStudentTorquePoint]) -> Double {
        let sorted = curve.filter { $0.rpm.isFinite && $0.torqueNm.isFinite }.sorted { $0.rpm < $1.rpm }
        guard let first = sorted.first, let last = sorted.last else { return 0 }
        if rpm <= first.rpm { return max(0, first.torqueNm) }
        if rpm >= last.rpm { return max(0, last.torqueNm) }
        guard let upperIndex = sorted.firstIndex(where: { $0.rpm >= rpm }), upperIndex > 0 else { return 0 }
        let a = sorted[upperIndex - 1], b = sorted[upperIndex]
        let t = (rpm - a.rpm) / max(b.rpm - a.rpm, 1e-6)
        return max(0, a.torqueNm + t * (b.torqueNm - a.torqueNm))
    }

    private static func motorRPMVehicleSpeed(_ s: FormulaStudentSettings) -> Double {
        let r = s.wheelDiameterInches * inchToMetre / 2
        return s.motorMaxRPM / s.gearRatio * 2 * .pi / 60 * r
    }

    private static func batteryPowerDrawKW(settings s: FormulaStudentSettings, speed: Double, acceleration: Double, curvature: Double, socPercent: Double? = nil) -> Double {
        let longitudinalForce = longitudinalEffectiveMass(s) * acceleration + 0.5 * airDensity * s.cdA(at: speed) * speed * speed
        if longitudinalForce >= 0 {
            let wheelPower = longitudinalForce * speed
            let cap = s.eventBatteryPowerLimit(for: s.event)
            let thermal = s.event == .endurance ? s.batteryThermalFactor(s.startingBatteryTemperatureC) : 1
            return min(cap * thermal, wheelPower / max(s.drivetrainEfficiency, 0.1) / 1_000)
        }
        let regenLimit = socPercent.map(s.regenLimitAtSOC) ?? s.maxRegenPowerKW
        let regenW = min(-longitudinalForce * speed * s.drivetrainEfficiency, regenLimit * 1_000)
        _ = curvature
        return -regenW / 1_000
    }

    private static func normalizedTrack(_ track: [FormulaStudentTrackSample]) -> [FormulaStudentTrackSample] {
        let sorted = track.filter { $0.distanceMetres.isFinite && $0.curvaturePerMetre.isFinite }.sorted { $0.distanceMetres < $1.distanceMetres }
        guard let origin = sorted.first?.distanceMetres else { return [] }
        var result: [FormulaStudentTrackSample] = []
        for point in sorted {
            if let last = result.last, point.distanceMetres - last.distanceMetres < 0.05 { continue }
            result.append(.init(
                distanceMetres: point.distanceMetres - origin,
                curvaturePerMetre: point.curvaturePerMetre,
                xMetres: point.xMetres,
                yMetres: point.yMetres
            ))
        }
        return result
    }

    private static func sanitized(_ input: FormulaStudentSettings) -> FormulaStudentSettings {
        var s = input
        s.massKg = max(1, s.massKg)
        s.cdA = max(0, s.cdA)
        s.clA = max(0, s.clA)
        s.frontAeroBalance = min(0.95, max(0.05, s.frontAeroBalance))
        s.maxBatteryPowerKW = max(0, s.maxBatteryPowerKW)
        s.maxRegenPowerKW = max(0, s.maxRegenPowerKW)
        s.wheelbaseMetres = max(0.5, s.wheelbaseMetres)
        s.trackWidthMetres = max(0.5, s.trackWidthMetres)
        s.wheelDiameterInches = max(1, s.wheelDiameterInches)
        s.frontWheelInertiaKgM2 = max(0, s.frontWheelInertiaKgM2.isFinite ? s.frontWheelInertiaKgM2 : 0)
        s.rearWheelInertiaKgM2 = max(0, s.rearWheelInertiaKgM2.isFinite ? s.rearWheelInertiaKgM2 : 0)
        s.frontTireWidthInches = max(1, s.frontTireWidthInches)
        s.rearTireWidthInches = max(1, s.rearTireWidthInches)
        s.gearRatio = max(0.1, s.gearRatio)
        s.motorMaxRPM = max(1, s.motorMaxRPM)
        s.drivetrainEfficiency = min(1, max(0.1, s.drivetrainEfficiency))
        s.tireFriction = max(0.1, s.tireFriction)
        s.allowedDriveSlipPercent = min(50, max(0, s.allowedDriveSlipPercent))
        s.peakDriveSlipPercent = min(50, max(0.1, s.peakDriveSlipPercent))
        s.frontWeightDistribution = min(0.95, max(0.05, s.frontWeightDistribution))
        s.cgHeightMetres = max(0.01, s.cgHeightMetres)
        s.unsprungMassPerCornerKg = min(s.massKg / 4, max(0, s.unsprungMassPerCornerKg))
        s.brakeBalanceFront = min(0.95, max(0.05, s.brakeBalanceFront))
        s.frontBrakePistonCount = min(16, max(1, s.frontBrakePistonCount))
        s.rearBrakePistonCount = min(16, max(1, s.rearBrakePistonCount))
        s.frontBrakeDiscDiameterMillimetres = max(1, s.frontBrakeDiscDiameterMillimetres)
        s.rearBrakeDiscDiameterMillimetres = max(1, s.rearBrakeDiscDiameterMillimetres)
        s.frontSpringRateNPerMM = max(0, s.frontSpringRateNPerMM)
        s.rearSpringRateNPerMM = max(0, s.rearSpringRateNPerMM)
        return s
    }

    private static func failedResult(event: FormulaStudentEvent, note: String) -> FormulaStudentSimulationResult {
        .init(event: event, elapsedSeconds: .infinity, peakSpeedMetresPerSecond: 0, energyUsedKWh: .infinity, trace: [], notes: [note])
    }
}
