//
//  CFDEvaluationBlendTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDEvaluationBlendTests: XCTestCase {
    private func estimate(
        _ method: CFDEvaluationMethod, _ value: Double,
        quantity: CFDEvaluationQuantity = .cd, unit: String = "1", reference: String = "A"
    ) -> CFDEvaluationEstimate {
        CFDEvaluationEstimate(method: method, quantity: quantity, unit: unit, reference: reference, value: value, sampleCount: 1)
    }

    private func result(history: [ForceCoefficientSample], averagingStart: Double? = nil) -> ForceCoefficientsResult {
        ForceCoefficientsResult(
            cd: history.last?.cd ?? 0, cl: history.last?.cl ?? 0, dragForce: 1, liftForce: 0.1,
            timeDirectory: "0", sourceFile: "coefficient.dat",
            assessment: ForceCoefficientsAssessment(isReliable: true, sampleCount: history.count, trailingRelativeVariation: 0, message: "ok"),
            dragDirection: "(1 0 0)", liftDirection: "(0 0 1)",
            history: history, referenceArea: 0.1, averagingStartTime: averagingStart
        )
    }

    func testWeightsAreNormalisedAndRawValuesKept() throws {
        let raw = [estimate(.latest, 0.30), estimate(.windowMean, 0.40), estimate(.trailingMean, 0.50)]
        let blend = try CFDEvaluationBlender.blend(raw, weights: [.latest: 1, .windowMean: 3, .trailingMean: 0]).get()
        XCTAssertEqual(blend.value, 0.25 * 0.30 + 0.75 * 0.40, accuracy: 1e-12)
        XCTAssertEqual(blend.contributions.map(\.weight), [0.25, 0.75, 0])
        XCTAssertEqual(blend.contributions.map(\.estimate), raw, "Raw estimates must be unchanged")
        XCTAssertEqual(blend.spread, 0.10, accuracy: 1e-12, "Spread only over weighted methods")
    }

    func testIncompatibleEstimatesAreRejected() {
        let mixedQuantity = [estimate(.latest, 0.3), estimate(.windowMean, 0.1, quantity: .cl)]
        XCTAssertEqual(CFDEvaluationBlender.blend(mixedQuantity, weights: [.latest: 1, .windowMean: 1]).failure, .mixedQuantities)
        let mixedUnit = [estimate(.latest, 0.3), estimate(.windowMean, 0.3, unit: "N")]
        XCTAssertEqual(CFDEvaluationBlender.blend(mixedUnit, weights: [.latest: 1, .windowMean: 1]).failure, .mixedUnits)
        let mixedReference = [estimate(.latest, 0.3), estimate(.windowMean, 0.3, reference: "B")]
        XCTAssertEqual(CFDEvaluationBlender.blend(mixedReference, weights: [.latest: 1, .windowMean: 1]).failure, .mixedReferences)
    }

    func testInvalidWeightsAreRejected() {
        let raw = [estimate(.latest, 0.3), estimate(.windowMean, 0.4)]
        XCTAssertEqual(CFDEvaluationBlender.blend(raw, weights: [:]).failure, .zeroWeights)
        if case .invalidWeight = CFDEvaluationBlender.blend(raw, weights: [.latest: -1, .windowMean: 1]).failure {} else {
            XCTFail("Negative weight must be rejected")
        }
        XCTAssertEqual(CFDEvaluationBlender.blend([], weights: [.latest: 1]).failure, .noEstimates)
    }

    func testEstimatesFromSteadyHistory() {
        let history = (1...40).map { ForceCoefficientSample(time: Double($0), cd: Double($0), cl: -Double($0)) }
        let estimates = result(history: history).evaluationEstimates(for: .cd)
        XCTAssertEqual(estimates.map(\.method), [.latest, .windowMean, .trailingMean])
        XCTAssertEqual(estimates[0].value, 40)
        // Trailing 10 % with a minimum of 10 samples: 31…40.
        XCTAssertEqual(estimates[2].value, 35.5, accuracy: 1e-12)
        XCTAssertEqual(estimates[2].sampleCount, 10)
        // Steady: second half 21…40, right-Riemann Δt weights → mean of 22…40.
        XCTAssertEqual(estimates[1].value, 31, accuracy: 1e-12)
        XCTAssertEqual(Set(estimates.map(\.reference)).count, 1)
        XCTAssertTrue(estimates[0].reference.contains("Aref 0.1"))
        let cl = result(history: history).evaluationEstimates(for: .cl)
        XCTAssertEqual(cl[0].value, -40)
    }

    func testTransientUsesAveragingWindow() {
        let history = (0..<20).map { ForceCoefficientSample(time: Double($0), cd: $0 < 10 ? 5 : 1, cl: 0) }
        let estimates = result(history: history, averagingStart: 10).evaluationEstimates(for: .cd)
        XCTAssertEqual(estimates[1].value, 1, accuracy: 1e-12)
        XCTAssertEqual(estimates[1].sampleCount, 10)
    }

    // MARK: - Limits

    func testSingleWeightedMethodReturnsItsRawValueExactly() throws {
        let raw = [estimate(.latest, 0.3), estimate(.windowMean, 0.123456789), estimate(.trailingMean, 0.9)]
        let blend = try CFDEvaluationBlender.blend(raw, weights: [.windowMean: 7]).get()
        XCTAssertEqual(blend.value, 0.123456789)
        XCTAssertEqual(blend.spread, 0)
        XCTAssertEqual(blend.contributions.map(\.weight), [0, 1, 0])
    }

    func testEqualEstimatesGiveSameValueForAnyWeights() throws {
        let raw = [estimate(.latest, 0.1), estimate(.windowMean, 0.1), estimate(.trailingMean, 0.1)]
        for weights in [[CFDEvaluationMethod.latest: 1e-300, .windowMean: 1, .trailingMean: 1e300],
                        [.latest: 0.3, .windowMean: 0.3, .trailingMean: 0.3]] {
            XCTAssertEqual(try CFDEvaluationBlender.blend(raw, weights: weights).get().value, 0.1)
        }
    }

    func testBlendStaysWithinWeightedRangeAndWeightsSumToOne() throws {
        var generator = BlendTestRNG(seed: 42)
        for _ in 0..<500 {
            let values = (0..<3).map { _ in Double.random(in: -5...5, using: &generator) }
            let weights = Dictionary(uniqueKeysWithValues: CFDEvaluationMethod.allCases.map {
                ($0, Double.random(in: 0...1e6, using: &generator))
            })
            let raw = zip(CFDEvaluationMethod.allCases, values).map { estimate($0, $1) }
            let blend = try CFDEvaluationBlender.blend(raw, weights: weights).get()
            XCTAssertGreaterThanOrEqual(blend.value, values.min()!)
            XCTAssertLessThanOrEqual(blend.value, values.max()!)
            XCTAssertEqual(blend.contributions.map(\.weight).reduce(0, +), 1, accuracy: 1e-12)
        }
    }

    func testHugeFiniteWeightsDoNotOverflow() throws {
        let raw = [estimate(.latest, 1), estimate(.windowMean, 3)]
        let blend = try CFDEvaluationBlender.blend(raw, weights: [.latest: .greatestFiniteMagnitude, .windowMean: .greatestFiniteMagnitude]).get()
        XCTAssertEqual(blend.value, 2, accuracy: 1e-12)
    }

    func testTinyWeightsStillWork() throws {
        let raw = [estimate(.latest, 1), estimate(.windowMean, 3)]
        let blend = try CFDEvaluationBlender.blend(raw, weights: [.latest: .leastNonzeroMagnitude, .windowMean: .leastNonzeroMagnitude]).get()
        XCTAssertEqual(blend.value, 2, accuracy: 1e-12)
    }

    func testNonFiniteWeightsAreRejected() {
        let raw = [estimate(.latest, 0.3), estimate(.windowMean, 0.4)]
        for bad in [Double.nan, .infinity, -.infinity, -0.0001] {
            guard case .invalidWeight = CFDEvaluationBlender.blend(raw, weights: [.latest: bad, .windowMean: 1]).failure else {
                return XCTFail("Weight \(bad) must be rejected")
            }
        }
    }

    // MARK: - Missing data

    func testNonFiniteValueWithZeroWeightIsIgnored() throws {
        let raw = [estimate(.latest, .nan), estimate(.windowMean, 0.4), estimate(.trailingMean, .infinity)]
        let blend = try CFDEvaluationBlender.blend(raw, weights: [.latest: 0, .windowMean: 1]).get()
        XCTAssertEqual(blend.value, 0.4)
        XCTAssertEqual(blend.spread, 0)
        XCTAssertTrue(blend.contributions.allSatisfy { $0.contribution.isFinite })
    }

    func testNonFiniteValueWithWeightIsRejected() {
        let raw = [estimate(.latest, .nan), estimate(.windowMean, 0.4)]
        guard case .nonFiniteValue = CFDEvaluationBlender.blend(raw, weights: [.latest: 1, .windowMean: 1]).failure else {
            return XCTFail("Weighted NaN must be rejected")
        }
    }

    func testMissingMethodRenormalisesRemainingWeights() throws {
        let raw = [estimate(.latest, 1), estimate(.trailingMean, 4)]
        let blend = try CFDEvaluationBlender.blend(raw, weights: [.latest: 1, .windowMean: 10, .trailingMean: 1]).get()
        XCTAssertEqual(blend.value, 2.5, accuracy: 1e-12)
        XCTAssertEqual(blend.contributions.map(\.weight), [0.5, 0.5])
    }

    func testOnlyUnweightedMethodsAvailableFails() {
        XCTAssertEqual(CFDEvaluationBlender.blend([estimate(.latest, 1)], weights: [.windowMean: 1]).failure, .zeroWeights)
    }

    func testDuplicateMethodIsRejected() {
        let raw = [estimate(.windowMean, 1), estimate(.windowMean, 2)]
        guard case .duplicateMethod = CFDEvaluationBlender.blend(raw, weights: [.windowMean: 1]).failure else {
            return XCTFail("Duplicate method must be rejected")
        }
    }

    func testEmptyHistoryFallsBackToLatestOnly() {
        let estimates = result(history: []).evaluationEstimates(for: .cd)
        XCTAssertEqual(estimates.map(\.method), [.latest])
    }

    func testAveragingStartAfterLastSampleOmitsWindowMean() throws {
        let history = (0..<5).map { ForceCoefficientSample(time: Double($0), cd: 2, cl: 0) }
        let estimates = result(history: history, averagingStart: 99).evaluationEstimates(for: .cd)
        XCTAssertEqual(estimates.map(\.method), [.latest, .trailingMean], "No fabricated 0 for an empty window")
        let blend = try CFDEvaluationBlender.blend(estimates, weights: CFDEvaluationBlendSettings().weights).get()
        XCTAssertEqual(blend.value, 2)
    }

    func testShortHistoryUsesAllSamplesForTrailingMean() {
        let history = (1...3).map { ForceCoefficientSample(time: Double($0), cd: Double($0), cl: 0) }
        let estimates = result(history: history).evaluationEstimates(for: .cd)
        XCTAssertEqual(estimates[2].sampleCount, 3)
        XCTAssertEqual(estimates[2].value, 2, accuracy: 1e-12)
        XCTAssertEqual(estimates[1].sampleCount, 1, "Window = last half, at least one sample")
        XCTAssertEqual(estimates[1].value, 3)
    }

    // MARK: - Reproducibility

    func testResultIsIndependentOfInputOrderAndBitIdentical() throws {
        let raw = [estimate(.latest, 0.1), estimate(.windowMean, 0.2), estimate(.trailingMean, 0.7)]
        let weights: [CFDEvaluationMethod: Double] = [.latest: 0.1, .windowMean: 0.2, .trailingMean: 0.3]
        let reference = try CFDEvaluationBlender.blend(raw, weights: weights).get()
        for permutation in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            let blend = try CFDEvaluationBlender.blend(permutation.map { raw[$0] }, weights: weights).get()
            XCTAssertEqual(blend.value.bitPattern, reference.value.bitPattern)
            XCTAssertEqual(blend, reference)
        }
    }

    func testEstimatesFromSameHistoryAreReproducible() {
        let history = (0..<200).map { ForceCoefficientSample(time: Double($0) * 0.01, cd: 0.3 + 0.05 * sin(Double($0)), cl: cos(Double($0))) }
        let a = result(history: history, averagingStart: 1).evaluationEstimates(for: .cl)
        let b = result(history: history, averagingStart: 1).evaluationEstimates(for: .cl)
        XCTAssertEqual(a, b)
    }

    func testSettingsRoundTripThroughJSON() throws {
        var settings = CFDEvaluationBlendSettings()
        settings.isEnabled = true
        settings.weights = [.latest: 0.25, .windowMean: 2, .trailingMean: 0]
        let decoded = try JSONDecoder().decode(CFDEvaluationBlendSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
    }

    func testMethodHintsAndBlendSummaryValues() throws {
        for method in CFDEvaluationMethod.allCases {
            XCTAssertFalse(method.shortHint.isEmpty, method.rawValue)
        }
        let history = (0..<40).map { ForceCoefficientSample(time: Double($0), cd: 0.4, cl: -0.1) }
        let forces = result(history: history, averagingStart: 20)
        var settings = CFDEvaluationBlendSettings()
        settings.isEnabled = true
        settings.weights = [.latest: 1, .windowMean: 1, .trailingMean: 0]
        let cd = try CFDEvaluationBlender.blend(forces.evaluationEstimates(for: .cd), weights: settings.weights).get()
        let cl = try CFDEvaluationBlender.blend(forces.evaluationEstimates(for: .cl), weights: settings.weights).get()
        XCTAssertEqual(cd.value, 0.4, accuracy: 1e-12)
        XCTAssertEqual(cl.value, -0.1, accuracy: 1e-12)
        XCTAssertEqual(cd.spread, 0, accuracy: 1e-12)
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

/// Deterministic generator so the range test is reproducible.
private struct BlendTestRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
