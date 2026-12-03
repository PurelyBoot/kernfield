import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ThermalNetworkSolverTests: XCTestCase {
    private func settings(_ bodies: [ThermalBody], links: [ThermalCoupling] = []) -> ThermalAnalysisSettings {
        ThermalAnalysisSettings(mode: .steadyLumped, ambientCelsius: 20, bodies: bodies,
                                couplings: links, durationSeconds: 10, timeStepSeconds: 1)
    }

    func testSteadyDefaultsReachAmbientIndependentlyOfInitialTemperature() throws {
        let input = ThermalAnalysisSettings.standard
        let result = try ThermalNetworkSolver.solveSteady(settings: input)
        for temperature in result.temperaturesCelsius.values {
            XCTAssertEqual(temperature, input.ambientCelsius, accuracy: 1e-9)
        }
    }

    func testHeatedBodyMatchesAnalyticalHeatBalance() throws {
        let body = ThermalBody(heatInputWatts: 100, ambientConductanceWK: 5)
        let result = try ThermalNetworkSolver.solveSteady(settings: settings([body]))
        XCTAssertEqual(try XCTUnwrap(result.temperaturesCelsius[body.id]), 40, accuracy: 1e-9)
    }

    func testFixedTemperatureAndHeatSourceBalanceAcrossCoupling() throws {
        let sink = ThermalBody(ambientConductanceWK: 0, fixedTemperatureCelsius: 10)
        let source = ThermalBody(heatInputWatts: 100, ambientConductanceWK: 0)
        let link = ThermalCoupling(fromBodyID: sink.id, toBodyID: source.id, conductanceWK: 5)
        let result = try ThermalNetworkSolver.solveSteady(settings: settings([sink, source], links: [link]))
        XCTAssertEqual(try XCTUnwrap(result.temperaturesCelsius[sink.id]), 10, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(result.temperaturesCelsius[source.id]), 30, accuracy: 1e-9)
    }

    func testFloatingSteadyComponentIsRejected() {
        let a = ThermalBody(ambientConductanceWK: 0)
        let b = ThermalBody(ambientConductanceWK: 0)
        let link = ThermalCoupling(fromBodyID: a.id, toBodyID: b.id, conductanceWK: 2)
        XCTAssertThrowsError(try ThermalNetworkSolver.solveSteady(settings: settings([a, b], links: [link])))
    }

    func testTransientCoolingConvergesToAnalyticalSolutionUnderTimeRefinement() throws {
        let body = ThermalBody(temperatureCelsius: 80, thermalCapacityJK: 10, ambientConductanceWK: 2)
        var input = settings([body])
        let expected = 20 + 60 * exp(-2.0 / 10 * input.durationSeconds)
        let coarse = try XCTUnwrap(ThermalNetworkSolver.solveTransient(settings: input).temperaturesCelsius[body.id])
        input.timeStepSeconds = 0.05
        let fine = try XCTUnwrap(ThermalNetworkSolver.solveTransient(settings: input).temperaturesCelsius[body.id])
        XCTAssertLessThan(abs(fine - expected), abs(coarse - expected) / 10)
        XCTAssertEqual(fine, expected, accuracy: 0.1)
    }

    func testTransientClosedNetworkConservesThermalEnergy() throws {
        let hot = ThermalBody(temperatureCelsius: 80, thermalCapacityJK: 2, ambientConductanceWK: 0)
        let cold = ThermalBody(temperatureCelsius: 20, thermalCapacityJK: 5, ambientConductanceWK: 0)
        let link = ThermalCoupling(fromBodyID: hot.id, toBodyID: cold.id, conductanceWK: 100)
        let result = try ThermalNetworkSolver.solveTransient(settings: settings([hot, cold], links: [link]))
        let a = try XCTUnwrap(result.temperaturesCelsius[hot.id])
        let b = try XCTUnwrap(result.temperaturesCelsius[cold.id])
        XCTAssertEqual(2 * a + 5 * b, 2 * 80 + 5 * 20, accuracy: 1e-8)
        XCTAssertTrue((20...80).contains(a))
        XCTAssertTrue((20...80).contains(b))
    }

    func testTransientShortensLastStepAndDoesNotAdvanceZeroDuration() throws {
        let body = ThermalBody(temperatureCelsius: 80, thermalCapacityJK: 10, ambientConductanceWK: 2)
        var input = settings([body])
        input.durationSeconds = 1.5
        let result = try ThermalNetworkSolver.solveTransient(settings: input)
        let expected = 20 + 60 / (1 + 2.0 / 10) / (1 + 0.5 * 2 / 10)
        XCTAssertEqual(try XCTUnwrap(result.temperaturesCelsius[body.id]), expected, accuracy: 1e-9)
        input.durationSeconds = 0
        let initial = try ThermalNetworkSolver.solveTransient(settings: input)
        XCTAssertEqual(initial.temperaturesCelsius[body.id], 80)
    }

    func testCHTDoesNotReturnSubstituteResults() {
        var input = ThermalAnalysisSettings.standard
        input.mode = .conjugateCFD
        XCTAssertThrowsError(try ThermalNetworkSolver.run(settings: input))
    }

    func testInvalidInputsAndExcessiveStepCountAreRejected() {
        var input = ThermalAnalysisSettings.standard
        input.timeStepSeconds = .nan
        XCTAssertThrowsError(try ThermalNetworkSolver.solveTransient(settings: input))
        input.timeStepSeconds = 0.00001
        XCTAssertThrowsError(try ThermalNetworkSolver.solveTransient(settings: input))
        input = .standard
        input.couplings[0].conductanceWK = -1
        XCTAssertThrowsError(try ThermalNetworkSolver.solveSteady(settings: input))
        input = .standard
        input.bodies.append(input.bodies[0])
        XCTAssertThrowsError(try ThermalNetworkSolver.solveSteady(settings: input))
    }

    func testLegacyBodyDecodesWithExplicitAmbientDefault() throws {
        let json = """
        {"id":"11111111-1111-1111-1111-111111111111","name":"Legacy","medium":"solid","temperatureCelsius":80,"thermalCapacityJK":10}
        """
        let body = try JSONDecoder().decode(ThermalBody.self, from: Data(json.utf8))
        XCTAssertEqual(body.ambientConductanceWK, 0.5)
        XCTAssertEqual(body.heatInputWatts, 0)
        XCTAssertNil(body.fixedTemperatureCelsius)
    }

    func testSurfaceHeatFluxUsesReconstructedAreaInSquareMetres() throws {
        let body = ThermalBody(ambientConductanceWK: 5)
        let surface = ThermalSurfaceCondition(
            bodyID: body.id, region: face(area: 200_000), kind: .heatFlux,
            heatFluxWattsPerSquareMetre: 500
        )
        var input = settings([body])
        input.surfaceConditions = [surface]
        let result = try ThermalNetworkSolver.solveSteady(settings: input)
        // 0.2 m² × 500 W/m² = 100 W, so ΔT = 100 / 5 K.
        XCTAssertEqual(try XCTUnwrap(result.temperaturesCelsius[body.id]), 40, accuracy: 1e-9)
    }

    func testSurfaceConvectionCreatesPhysicalAmbientConductance() throws {
        let body = ThermalBody(heatInputWatts: 100, ambientConductanceWK: 0)
        let surface = ThermalSurfaceCondition(
            bodyID: body.id, region: face(area: 1_000_000), kind: .convection,
            filmCoefficientWattsPerSquareMetreKelvin: 10, ambientTemperatureCelsius: 30
        )
        var input = settings([body])
        input.surfaceConditions = [surface]
        let result = try ThermalNetworkSolver.solveSteady(settings: input)
        XCTAssertEqual(try XCTUnwrap(result.temperaturesCelsius[body.id]), 40, accuracy: 1e-9)
    }

    func testSurfaceFixedTemperatureIsAConstraintAndConflictsAreRejected() throws {
        let body = ThermalBody(ambientConductanceWK: 0)
        var input = settings([body])
        input.surfaceConditions = [ThermalSurfaceCondition(
            bodyID: body.id, region: face(area: 100), kind: .fixedTemperature, fixedTemperatureCelsius: 55
        )]
        XCTAssertEqual(try XCTUnwrap(ThermalNetworkSolver.solveSteady(settings: input).temperaturesCelsius[body.id]), 55, accuracy: 1e-9)
        input.surfaceConditions.append(ThermalSurfaceCondition(
            bodyID: body.id, region: face(area: 100), kind: .fixedTemperature, fixedTemperatureCelsius: 56
        ))
        XCTAssertThrowsError(try ThermalNetworkSolver.solveSteady(settings: input))
    }

    private func face(area: Double) -> FEMFaceRegion {
        FEMFaceRegion(triangleIndices: [0], normalX: 0, normalY: 0, normalZ: 1,
                      centroidX: 0, centroidY: 0, centroidZ: 0, area: area)
    }
}
