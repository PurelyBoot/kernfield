import Foundation

enum FEMParameterKind: String, Codable, CaseIterable, Sendable { case gravity, loadScale, elementSize }

struct FEMParameterStudy: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var name: String
    var parameter: FEMParameterKind
    var start: Double
    var end: Double
    var sampleCount: Int

    func samples() -> [Double] {
        guard sampleCount > 1 else { return [start] }
        return (0..<sampleCount).map { start + (end - start) * Double($0) / Double(sampleCount - 1) }
    }
}
