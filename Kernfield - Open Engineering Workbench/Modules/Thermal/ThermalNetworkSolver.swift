import Foundation

struct ThermalNetworkResult: Equatable, Sendable {
    /// Body id → equilibrium or final temperature [°C].
    var temperaturesCelsius: [UUID: Double]
    var notes: String
    /// Transient runs: temperatures over time (at most ~400 samples).
    var history: [ThermalHistorySample] = []
}

struct ThermalHistorySample: Equatable, Sendable {
    var timeSeconds: Double
    var temperaturesCelsius: [UUID: Double]
}

enum ThermalNetworkError: LocalizedError {
    case invalidInput(String)
    case unanchoredNetwork
    case unsupportedMode

    var errorDescription: String? {
        switch self {
        case .invalidInput(let message): return message
        case .unanchoredNetwork:
            return L("Each steady thermal component needs an ambient coupling or a fixed temperature.")
        case .unsupportedMode:
            return L("Conjugate heat transfer is not implemented. Choose a lumped network mode.")
        }
    }
}

/// Conductance network: G T = Q (steady), C dT/dt + G T = Q (transient).
/// Each body has one uniform temperature; this is not a spatial continuum solver.
enum ThermalNetworkSolver {
    static func solveSteady(settings: ThermalAnalysisSettings) throws -> ThermalNetworkResult {
        let network = try assemble(settings)
        let temperatures = try Factorization(network.matrix).solve(network.rhs)
        return result(settings, temperatures, notes: L("Steady lumped network · direct conductance solve · uniform temperature per body."))
    }

    static func solveTransient(settings: ThermalAnalysisSettings) throws -> ThermalNetworkResult {
        let network = try assemble(settings)
        let dt = settings.timeStepSeconds
        let duration = settings.durationSeconds
        guard dt.isFinite, dt > 0, duration.isFinite, duration >= 0 else {
            throw ThermalNetworkError.invalidInput(L("Time step must be positive and duration nonnegative; both must be finite."))
        }
        let count = ceil(duration / dt)
        guard count.isFinite, count <= 50_000 else {
            throw ThermalNetworkError.invalidInput(L("Transient solve exceeds 50,000 steps. Increase the time step or shorten the duration."))
        }
        var temperatures = settings.bodies.enumerated().map { network.fixedTemperatures[$0.offset] ?? $0.element.temperatureCelsius }
        if duration == 0 {
            return result(settings, temperatures, notes: L("Initial thermal state · elapsed time 0 s."))
        }
        // Backward Euler is stable for positive capacities and conductances. Reuse the
        // factorization, but shorten the final step to finish at the requested time.
        func factor(step: Double) throws -> Factorization {
            var matrix = network.matrix
            for (i, body) in settings.bodies.enumerated() where network.fixedTemperatures[i] == nil {
                matrix[i][i] += body.thermalCapacityJK / step
            }
            return try Factorization(matrix)
        }
        let fullStep = min(dt, duration)
        let fullFactor = try factor(step: fullStep)
        let ids = settings.bodies.map(\.id)
        func sample(_ time: Double) -> ThermalHistorySample {
            ThermalHistorySample(timeSeconds: time, temperaturesCelsius: Dictionary(uniqueKeysWithValues: zip(ids, temperatures)))
        }
        let every = max(1, Int(count) / 400)
        var history = [sample(0)]
        for k in 0..<Int(count) {
            let step = min(dt, duration - Double(k) * dt)
            guard step > 0 else { break }
            var rhs = network.rhs
            for (i, body) in settings.bodies.enumerated() where network.fixedTemperatures[i] == nil {
                rhs[i] += body.thermalCapacityJK / step * temperatures[i]
            }
            if step == fullStep {
                temperatures = try fullFactor.solve(rhs)
            } else {
                temperatures = try factor(step: step).solve(rhs)
            }
            if (k + 1) % every == 0 || k + 1 == Int(count) {
                history.append(sample(min(Double(k + 1) * dt, duration)))
            }
        }
        var output = result(settings, temperatures, notes: String(
            format: L("Transient lumped network · backward Euler · Δt ≤ %.3g s · elapsed %.3g s · uniform temperature per body."), dt, duration
        ))
        output.history = history
        return output
    }

    static func run(settings: ThermalAnalysisSettings) throws -> ThermalNetworkResult {
        switch settings.mode {
        case .steadyLumped: return try solveSteady(settings: settings)
        case .transientLumped: return try solveTransient(settings: settings)
        case .conjugateCFD, .steadyField, .transientField: throw ThermalNetworkError.unsupportedMode
        }
    }

    private static func result(_ settings: ThermalAnalysisSettings, _ values: [Double], notes: String) -> ThermalNetworkResult {
        ThermalNetworkResult(temperaturesCelsius: Dictionary(uniqueKeysWithValues:
            zip(settings.bodies.map(\.id), values)), notes: notes)
    }

    private static func assemble(_ settings: ThermalAnalysisSettings) throws -> (matrix: [[Double]], rhs: [Double], fixedTemperatures: [Double?]) {
        let bodies = settings.bodies
        guard !bodies.isEmpty, bodies.count <= 128, settings.ambientCelsius.isFinite else {
            throw ThermalNetworkError.invalidInput(L("Define 1–128 thermal bodies and a finite ambient temperature."))
        }
        guard Set(bodies.map(\.id)).count == bodies.count else {
            throw ThermalNetworkError.invalidInput(L("Thermal body IDs must be unique."))
        }
        let indices = Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($0.element.id, $0.offset) })
        var matrix = Array(repeating: Array(repeating: 0.0, count: bodies.count), count: bodies.count)
        var rhs = Array(repeating: 0.0, count: bodies.count)
        for (i, body) in bodies.enumerated() {
            guard body.temperatureCelsius.isFinite, body.thermalCapacityJK.isFinite, body.thermalCapacityJK > 0,
                  body.heatInputWatts.isFinite, body.ambientConductanceWK.isFinite, body.ambientConductanceWK >= 0,
                  body.fixedTemperatureCelsius?.isFinite != false else {
                throw ThermalNetworkError.invalidInput(L("Body \(body.name): use finite values, positive heat capacity and nonnegative ambient conductance."))
            }
            matrix[i][i] = body.ambientConductanceWK
            rhs[i] = body.heatInputWatts + body.ambientConductanceWK * settings.ambientCelsius
        }
        for coupling in settings.couplings {
            guard let a = indices[coupling.fromBodyID], let b = indices[coupling.toBodyID], a != b,
                  coupling.conductanceWK.isFinite, coupling.conductanceWK >= 0 else {
                throw ThermalNetworkError.invalidInput(L("Couplings must join two different existing bodies with finite, nonnegative conductance."))
            }
            let g = coupling.conductanceWK
            matrix[a][a] += g
            matrix[b][b] += g
            matrix[a][b] -= g
            matrix[b][a] -= g
        }
        var fixedTemperatures = bodies.map(\.fixedTemperatureCelsius)
        for condition in settings.surfaceConditions {
            guard let index = indices[condition.bodyID],
                  condition.region.area.isFinite, condition.areaSquareMetres > 0 else {
                throw ThermalNetworkError.invalidInput(L("Each surface condition needs an existing body and a reconstructed surface with positive finite area."))
            }
            switch condition.kind {
            case .heatFlux:
                guard condition.heatFluxWattsPerSquareMetre.isFinite else {
                    throw ThermalNetworkError.invalidInput(L("Surface heat flux must be finite."))
                }
                rhs[index] += condition.heatFluxWattsPerSquareMetre * condition.areaSquareMetres
            case .convection:
                guard condition.filmCoefficientWattsPerSquareMetreKelvin.isFinite,
                      condition.filmCoefficientWattsPerSquareMetreKelvin >= 0,
                      condition.ambientTemperatureCelsius.isFinite else {
                    throw ThermalNetworkError.invalidInput(L("Surface convection needs a finite ambient temperature and nonnegative film coefficient."))
                }
                let conductance = condition.filmCoefficientWattsPerSquareMetreKelvin * condition.areaSquareMetres
                matrix[index][index] += conductance
                rhs[index] += conductance * condition.ambientTemperatureCelsius
            case .fixedTemperature:
                guard condition.fixedTemperatureCelsius.isFinite else {
                    throw ThermalNetworkError.invalidInput(L("Surface fixed temperature must be finite."))
                }
                if let existing = fixedTemperatures[index], abs(existing - condition.fixedTemperatureCelsius) > 1e-9 {
                    throw ThermalNetworkError.invalidInput(L("Body \(bodies[index].name) has conflicting fixed temperatures."))
                }
                fixedTemperatures[index] = condition.fixedTemperatureCelsius
            case .clamped:
                continue
            }
        }
        for (i, fixed) in fixedTemperatures.enumerated() {
            if let fixed {
                matrix[i] = Array(repeating: 0, count: bodies.count)
                matrix[i][i] = 1
                rhs[i] = fixed
            }
        }
        return (matrix, rhs, fixedTemperatures)
    }

    /// LU with scaled partial pivoting; cached for constant transient time steps.
    private struct Factorization {
        let lu: [[Double]]
        let permutation: [Int]

        init(_ matrix: [[Double]]) throws {
            var a = matrix
            let n = a.count
            var order = Array(0..<n)
            var scales = a.map { $0.map(abs).max() ?? 0 }
            guard scales.allSatisfy({ $0.isFinite && $0 > 0 }) else { throw ThermalNetworkError.unanchoredNetwork }
            for k in 0..<n {
                let pivot = (k..<n).max { abs(a[$0][k]) / scales[$0] < abs(a[$1][k]) / scales[$1] }!
                guard abs(a[pivot][k]) / scales[pivot] > 1e-14 else { throw ThermalNetworkError.unanchoredNetwork }
                if pivot != k {
                    a.swapAt(k, pivot)
                    order.swapAt(k, pivot)
                    scales.swapAt(k, pivot)
                }
                for i in (k + 1)..<n {
                    a[i][k] /= a[k][k]
                    for j in (k + 1)..<n { a[i][j] -= a[i][k] * a[k][j] }
                }
            }
            lu = a
            permutation = order
        }

        func solve(_ rhs: [Double]) throws -> [Double] {
            let n = lu.count
            var x = permutation.map { rhs[$0] }
            for i in 0..<n {
                for j in 0..<i { x[i] -= lu[i][j] * x[j] }
            }
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in (i + 1)..<n { x[i] -= lu[i][j] * x[j] }
                x[i] /= lu[i][i]
            }
            guard x.allSatisfy(\.isFinite) else {
                throw ThermalNetworkError.invalidInput(L("Thermal solve produced non-finite values; check the input magnitudes."))
            }
            return x
        }
    }
}
