import Foundation

/// One Topo-Opt run kept for side-by-side comparison. A proposal sent to FEM
/// is linked to its geometry, so the verification solve fills in the real
/// stress and safety factor of the modified shape.
struct TopologyRunRecord: Identifiable, Sendable {
    var id = UUID()
    var number: Int
    var date = Date()
    var settings: TopologyOptimizationSettings
    var loadCases: [FEMLoadCase] = []
    var result: TopologyOptimizationResult
    /// Parts of the same search or comparison share it.
    var groupID: UUID?
    /// Mass of the kept material when a material density is known.
    var keptMassKilograms: Double?
    var originalMassKilograms: Double?
    /// Project-relative STL written by "Send to FEM".
    var sentGeometryRelativePath: String?
    var verifiedPeakVonMisesPa: Double?
    var verifiedSafetyFactor: Double?

    var title: String { L("Run \(number)") }
    var volumeRemovedFraction: Double { 1 - result.volumeFractionAchieved }

    var settingsSummary: String {
        if settings.geometryStyle == .bionic {
            var text = String(format: L("%@ · target %.0f %% · SF %.2f"), settings.bionicStructure.title, (settings.goal == .volume ? settings.bionicVolumeFraction : result.bionic?.volumeTarget ?? 0) * 100, settings.safetyFactor)
            if !loadCases.isEmpty { text += " · " + loadCases.map(\.name).joined(separator: ", ") }
            if settings.goal == .lightest { text = L("Lightest") + " · " + text }
            if let print = settings.limits.print { text += String(format: L(" · print, %.0f %% infill"), print.infillPercent) }
            if settings.bionicSymmetry != .none { text += " · " + L("symmetric") }
            return text
        }
        return String(format: L("%@ · SF %.2f · strut %.1f mm"), settings.geometryStyle.title, settings.safetyFactor, settings.latticeStrutMillimetres)
    }

    /// Verified SF ÷ target SF; nil until the proposal was re-solved in FEM.
    var verificationRatio: Double? { verifiedSafetyFactor.map { $0 / max(settings.safetyFactor, 0.1) } }
}

enum TopologyRunHistory {
    static let limit = 24

    static func append(_ record: TopologyRunRecord, to history: inout [TopologyRunRecord]) {
        history.append(record)
        if history.count > limit { history.removeFirst(history.count - limit) }
    }

    /// Links a finished FEM solve on `geometryRelativePath` to the run that produced it.
    @discardableResult
    static func recordVerification(geometryRelativePath: String, peakVonMisesPa: Double, yieldStrengthPa: Double?, in history: inout [TopologyRunRecord]) -> Bool {
        guard peakVonMisesPa > 0, let index = history.lastIndex(where: { $0.sentGeometryRelativePath == geometryRelativePath }) else { return false }
        history[index].verifiedPeakVonMisesPa = peakVonMisesPa
        history[index].verifiedSafetyFactor = yieldStrengthPa.map { $0 / peakVonMisesPa }
        return true
    }

    /// The lightest run whose verification meets its safety target, else nil.
    static func bestVerified(_ history: [TopologyRunRecord]) -> TopologyRunRecord? {
        history.filter { ($0.verificationRatio ?? 0) >= 1 }.max { $0.volumeRemovedFraction < $1.volumeRemovedFraction }
    }
}
