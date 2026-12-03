import Foundation

enum AssemblyContactKind: String, Codable, CaseIterable, Sendable { case bonded, bolted, sliding, thermalInterface }

struct AssemblyComponent: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var geometryID: UUID
    var name: String
    /// Rigid placement in the assembly coordinate system, millimetres and degrees.
    var translationMillimetres: SIMD3<Double> = .zero
    var rotationDegrees: SIMD3<Double> = .zero
}

struct AssemblyContact: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var name: String
    var fromComponentID: UUID
    var toComponentID: UUID
    var kind: AssemblyContactKind
    /// Used for `thermalInterface`; ignored by the structural contact placeholders.
    var thermalConductanceWK: Double = 0
}

struct EngineeringAssembly: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var name: String
    var components: [AssemblyComponent]
    var contacts: [AssemblyContact]
}
