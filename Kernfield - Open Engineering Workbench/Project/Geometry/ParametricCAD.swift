import Foundation

/// The persistent, kernel-independent description of a parametric part.
///
/// A document intentionally describes *design intent*, rather than triangles.
/// This lets the Geometry workspace start with a lightweight in-app editor and
/// later evaluate the same feature history with OpenCASCADE, an implicit kernel,
/// or a remote CAD service without changing project files.
struct CADPartDocument: Codable, Equatable, Sendable {
    /// Kept explicit so future readers can migrate persisted CAD data safely.
    var schemaVersion: Int
    var name: String
    var backend: CADBackendChoice
    var unitSystem: CADUnitSystem
    var features: [CADFeature]
    /// A sketch is an independently addressable, constrained 2D model. Legacy
    /// feature-sketches still decode and remain usable while they are migrated.
    var sketches: [CADSketch]
    var toolDrafts: [CADToolDraft] = []
    var hiddenFeatureIDs: Set<UUID> = []
    var relations: [CADSketchRelationRecord] = []
    var bodies: [CADBody]
    /// User parameter table; feature values and dimensions may refer to it.
    var parameters: [CADParameter] = []
    /// Components and joints of an assembly (bodies placed in the part space).
    var components: [CADComponent] = []
    var joints: [CADJoint] = []

    static let standard = CADPartDocument(
        schemaVersion: 2,
        name: L("Parametric part"),
        backend: .schematic,
        unitSystem: .millimetres,
        features: [],
        sketches: [],
        bodies: [.standard]
    )

    init(schemaVersion: Int = 2, name: String, backend: CADBackendChoice, unitSystem: CADUnitSystem, features: [CADFeature], sketches: [CADSketch] = [], bodies: [CADBody] = [.standard]) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.backend = backend
        self.unitSystem = unitSystem
        self.features = features
        self.sketches = sketches
        self.bodies = bodies
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, name, backend, unitSystem, features, sketches, bodies, relations, hiddenFeatureIDs, toolDrafts, parameters, components, joints }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Parametric part"
        backend = try c.decodeIfPresent(CADBackendChoice.self, forKey: .backend) ?? .schematic
        unitSystem = try c.decodeIfPresent(CADUnitSystem.self, forKey: .unitSystem) ?? .millimetres
        features = try c.decodeIfPresent([CADFeature].self, forKey: .features) ?? []
        sketches = try c.decodeIfPresent([CADSketch].self, forKey: .sketches) ?? []
        toolDrafts = try c.decodeIfPresent([CADToolDraft].self, forKey: .toolDrafts) ?? []
        hiddenFeatureIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .hiddenFeatureIDs) ?? []
        relations = try c.decodeIfPresent([CADSketchRelationRecord].self, forKey: .relations) ?? []
        bodies = try c.decodeIfPresent([CADBody].self, forKey: .bodies) ?? [.standard]
        parameters = try c.decodeIfPresent([CADParameter].self, forKey: .parameters) ?? []
        components = try c.decodeIfPresent([CADComponent].self, forKey: .components) ?? []
        joints = try c.decodeIfPresent([CADJoint].self, forKey: .joints) ?? []
    }
}

struct CADBody: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var isVisible: Bool
    static let standard = CADBody(id: UUID(), name: L("Body 1"), isVisible: true)
}

enum CADBackendChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The immediately available document and feature-history editor.
    case schematic
    /// A future B-rep implementation, intended to use an OCCT bridge.
    case openCascade
    /// A future signed-distance/field geometry implementation.
    case implicit

    var id: String { rawValue }

    var title: String {
        switch self {
        case .schematic: return L("Feature document")
        case .openCascade: return L("OpenCASCADE B-rep")
        case .implicit: return L("Implicit field")
        }
    }

    var availability: String {
        switch self {
        case .schematic: return "available"
        case .openCascade: return L("planned bridge")
        case .implicit: return L("planned backend")
        }
    }
}

enum CADUnitSystem: String, Codable, CaseIterable, Identifiable, Sendable {
    case millimetres
    case metres

    var id: String { rawValue }
    var title: String { self == .millimetres ? L("Millimetres") : L("Metres") }
}

enum CADFeatureKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case box
    case cylinder
    case sphere
    case cone
    case sketchRectangle
    case sketchCircle
    case sketchLine
    case sketchExtrude
    case revolve
    case sweep
    case loft
    case pocket
    case fillet
    case chamfer
    case shell
    case mirror
    case pattern
    case boolean
    case sketchArc
    case sketchSpline
    case sketchNACA
    /// A body read from a STEP file (Fusion exchange, Topo-Opt result).
    case importedBody

    var id: String { rawValue }

    /// Kinds that are sketch geometry rather than solid features.
    static let sketchKinds: Set<CADFeatureKind> = [.sketchLine, .sketchRectangle, .sketchCircle, .sketchArc, .sketchSpline, .sketchNACA]
    var isSketch: Bool { Self.sketchKinds.contains(self) }

    var title: String {
        switch self {
        case .box: return L("Box")
        case .cylinder: return L("Cylinder")
        case .sphere: return L("Sphere")
        case .cone: return L("Cone")
        case .sketchRectangle: return L("Sketch rectangle")
        case .sketchCircle: return L("Sketch circle")
        case .sketchLine: return L("Sketch line")
        case .sketchExtrude: return L("Extrude")
        case .revolve: return L("Revolve")
        case .sweep: return L("Sweep")
        case .loft: return L("Loft")
        case .pocket: return L("Pocket")
        case .fillet: return L("Fillet")
        case .chamfer: return L("Chamfer")
        case .shell: return L("Shell")
        case .mirror: return L("Mirror")
        case .pattern: return L("Pattern")
        case .boolean: return L("Boolean")
        case .sketchArc: return L("Sketch arc")
        case .sketchSpline: return L("Sketch spline")
        case .sketchNACA: return L("NACA profile")
        case .importedBody: return L("Imported body")
        }
    }

    var implementationNote: String {
        switch self {
        case .box, .cylinder, .sphere, .cone: return L("Parametric primitive")
        case .sketchRectangle, .sketchCircle, .sketchLine, .sketchArc, .sketchSpline, .sketchNACA: return L("Sketch geometry on the selected plane or face")
        case .importedBody: return L("Exact B-rep read from a STEP file")
        case .sketchExtrude: return L("Extrudes the selected closed sketch profile")
        case .revolve: return L("Revolves a profile around a selected axis")
        case .sweep: return L("Sweeps a profile along a path")
        case .loft: return L("Blends selected sketch profiles")
        case .pocket: return L("Removes a profile volume from a body")
        case .fillet, .boolean: return L("Prepared for B-rep evaluation")
        case .chamfer, .shell, .mirror, .pattern: return L("Recorded for B-rep evaluation")
        }
    }
}

enum CADSketchPlane: String, Codable, CaseIterable, Identifiable, Sendable {
    case xy, xz, yz
    var id: String { rawValue }
    var title: String { rawValue.uppercased() + " plane" }
}

/// Coordinates are stored in the document unit system. Geometry has stable IDs
/// so dimensions and constraints survive editing, reordering and feature use.
struct CADSketch: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var plane: CADSketchPlane
    var supportFeatureID: UUID?
    var entities: [CADSketchEntity]
    var constraints: [CADSketchConstraint]

    var isFullyConstrained: Bool {
        !entities.isEmpty && constraints.contains(where: { $0.kind == .fix })
    }

    init(id: UUID = UUID(), name: String, plane: CADSketchPlane, supportFeatureID: UUID? = nil, entities: [CADSketchEntity] = [], constraints: [CADSketchConstraint] = []) {
        self.id = id
        self.name = name
        self.plane = plane
        self.supportFeatureID = supportFeatureID
        self.entities = entities
        self.constraints = constraints
    }
}

enum CADSketchEntityKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case line, circle, arc, rectangle, spline, constructionLine
    var id: String { rawValue }
}

struct CADSketchEntity: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var kind: CADSketchEntityKind
    /// Generic, named coordinates: a line has x1/y1/x2/y2; a circle x/y/r.
    /// It keeps persistence forwards-compatible while a geometric kernel evolves.
    var values: [String: Double]
    var isConstruction: Bool

    init(id: UUID = UUID(), kind: CADSketchEntityKind, values: [String: Double], isConstruction: Bool = false) {
        self.id = id
        self.kind = kind
        self.values = values
        self.isConstruction = isConstruction
    }
}

enum CADSketchConstraintKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case coincident, horizontal, vertical, parallel, perpendicular, tangent
    case concentric, equal, midpoint, symmetry, fix
    case distance, horizontalDistance, verticalDistance, angle, radius, diameter
    var id: String { rawValue }
    var requiresValue: Bool {
        switch self {
        case .distance, .horizontalDistance, .verticalDistance, .angle, .radius, .diameter: return true
        default: return false
        }
    }
}

struct CADSketchConstraint: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var kind: CADSketchConstraintKind
    var firstEntityID: UUID?
    var secondEntityID: UUID?
    /// Point indices allow constraints such as coincident endpoints. Nil means
    /// the complete entity (for example, parallel lines).
    var firstPointIndex: Int?
    var secondPointIndex: Int?
    var value: Double?
    var isDriving: Bool

    init(id: UUID = UUID(), kind: CADSketchConstraintKind, firstEntityID: UUID? = nil, secondEntityID: UUID? = nil, firstPointIndex: Int? = nil, secondPointIndex: Int? = nil, value: Double? = nil, isDriving: Bool = true) {
        self.id = id
        self.kind = kind
        self.firstEntityID = firstEntityID
        self.secondEntityID = secondEntityID
        self.firstPointIndex = firstPointIndex
        self.secondPointIndex = secondPointIndex
        self.value = value
        self.isDriving = isDriving
    }
}

struct CADFeature: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var kind: CADFeatureKind
    var isEnabled: Bool
    /// SI-free values in the document's `unitSystem`, keyed to keep this document
    /// forwards-compatible while individual feature types evolve.
    var parameters: [String: Double]
    /// A sketch can be attached to a standard plane or to a selected solid face.
    var sketchPlane: CADSketchPlane?
    var supportFeatureID: UUID?
    /// Extrusions keep their source profile explicit instead of relying on history order.
    var profileFeatureID: UUID?
    /// Source solid for history operations such as Mirror and Linear Pattern.
    /// It remains separate from `supportFeatureID`, which belongs to sketches.
    var sourceFeatureID: UUID?
    /// Optional second body/profile reference for two-input operations such as
    /// Boolean and Loft. Keeping references as UUIDs makes feature history
    /// stable even when the user renames or reorders rows in the browser.
    var secondaryFeatureID: UUID?
    var sketchID: UUID?
    var bodyID: UUID?
    /// Region-based extrusions reference closed sketch regions by one interior
    /// point each; the region is re-detected from the sketch on every rebuild.
    var profileSeeds: [CADPoint2D]?
    /// Edges picked on the evaluated body for Fillet and Chamfer.
    var edgeReferences: [CADEdgeReference]?
    /// Faces picked on the evaluated body (press/pull extrude, shell).
    var faceReferences: [CADFaceReference]?
    /// Project-relative path of the STEP file of an imported body.
    var sourcePath: String?
    /// Formulas for parameter values (key → expression over the parameter table).
    var expressions: [String: String]?
    /// Distance of the sketch workplane from the origin plane along its normal
    /// (sketches on body faces). Nil is the origin plane itself.
    var sketchOffset: Double?

    init(id: UUID = UUID(), name: String, kind: CADFeatureKind, isEnabled: Bool = true, parameters: [String: Double], sketchPlane: CADSketchPlane? = nil, supportFeatureID: UUID? = nil, profileFeatureID: UUID? = nil, sourceFeatureID: UUID? = nil, secondaryFeatureID: UUID? = nil, sketchID: UUID? = nil, bodyID: UUID? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isEnabled = isEnabled
        self.parameters = parameters
        self.sketchPlane = sketchPlane
        self.supportFeatureID = supportFeatureID
        self.profileFeatureID = profileFeatureID
        self.sourceFeatureID = sourceFeatureID
        self.secondaryFeatureID = secondaryFeatureID
        self.sketchID = sketchID
        self.bodyID = bodyID
    }

    static func primitive(_ kind: CADFeatureKind) -> CADFeature {
        switch kind {
        case .box:
            return CADFeature(name: L("Base box"), kind: .box, parameters: ["length": 100, "width": 50, "height": 20, "x": 0, "y": 0, "z": 0])
        case .cylinder:
            return CADFeature(name: L("Cylinder"), kind: .cylinder, parameters: ["diameter": 30, "height": 50, "x": 0, "y": 0, "z": 0])
        case .sphere:
            return CADFeature(name: L("Sphere"), kind: .sphere, parameters: ["diameter": 50, "x": 0, "y": 0, "z": 0])
        case .cone:
            return CADFeature(name: L("Cone"), kind: .cone, parameters: ["baseDiameter": 50, "topDiameter": 20, "height": 60, "x": 0, "y": 0, "z": 0])
        case .sketchRectangle:
            return CADFeature(name: L("Rectangle sketch"), kind: .sketchRectangle, parameters: ["width": 80, "height": 45])
        case .sketchCircle:
            return CADFeature(name: L("Circle sketch"), kind: .sketchCircle, parameters: ["diameter": 50])
        case .sketchLine:
            return CADFeature(name: L("Sketch line"), kind: .sketchLine, parameters: ["x1": -30, "y1": 0, "x2": 30, "y2": 0])
        case .sketchExtrude:
            return CADFeature(name: L("Sketch extrusion"), kind: .sketchExtrude, parameters: ["length": 50])
        case .revolve:
            return CADFeature(name: L("Revolve"), kind: .revolve, parameters: ["angle": 360])
        case .sweep:
            return CADFeature(name: L("Sweep"), kind: .sweep, parameters: [:])
        case .loft:
            return CADFeature(name: L("Loft"), kind: .loft, parameters: [:])
        case .pocket:
            return CADFeature(name: L("Pocket"), kind: .pocket, parameters: ["depth": 20])
        case .fillet:
            return CADFeature(name: L("Fillet"), kind: .fillet, parameters: ["radius": 2])
        case .chamfer:
            return CADFeature(name: L("Chamfer"), kind: .chamfer, parameters: ["distance": 2])
        case .shell:
            return CADFeature(name: L("Shell"), kind: .shell, parameters: ["thickness": 2])
        case .mirror:
            return CADFeature(name: L("Mirror"), kind: .mirror, parameters: [:])
        case .pattern:
            return CADFeature(name: L("Pattern"), kind: .pattern, parameters: ["count": 2, "spacing": 20])
        case .boolean:
            return CADFeature(name: L("Boolean"), kind: .boolean, parameters: [:])
        case .sketchArc:
            return CADFeature(name: L("Sketch arc"), kind: .sketchArc, parameters: ["x": 0, "y": 0, "r": 20, "a0": 0, "a1": 90])
        case .sketchSpline:
            return CADFeature(name: L("Sketch spline"), kind: .sketchSpline, parameters: ["count": 0, "closed": 0])
        case .sketchNACA:
            return CADFeature(name: L("NACA profile"), kind: .sketchNACA, parameters: ["code": 2412, "chord": 100, "points": 60, "x": 0, "y": 0, "angle": 0, "closedTE": 1])
        case .importedBody:
            return CADFeature(name: L("Imported body"), kind: .importedBody, parameters: [:])
        }
    }
}

/// A B-rep edge identified by its geometry rather than by a kernel tag, so the
/// reference survives re-evaluation of the feature history.
struct CADEdgeReference: Codable, Equatable, Hashable, Sendable {
    /// minX, minY, minZ, maxX, maxY, maxZ of the edge in model coordinates.
    var boundingBox: [Double]
    /// A point on the edge, used for highlighting and as a tie-breaker.
    var midpoint: [Double]

    var size: Double {
        guard boundingBox.count == 6 else { return 0 }
        return sqrt(pow(boundingBox[3] - boundingBox[0], 2) + pow(boundingBox[4] - boundingBox[1], 2) + pow(boundingBox[5] - boundingBox[2], 2))
    }
}

/// Chamfer definition like Fusion: equal distance, two distances, or a
/// distance with an angle. Stored as parameters `chamferMode`, `distance`,
/// `distance2`, `angle` (degrees) and `flip` (swap the reference face).
enum CADChamferMode: Int, CaseIterable, Identifiable, Sendable {
    case equalDistance = 0, twoDistances = 1, distanceAngle = 2
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .equalDistance: return L("Equal distance")
        case .twoDistances: return L("Two distances")
        case .distanceAngle: return L("Distance and angle")
        }
    }
}

enum CADChamferGeometry {
    enum Failure: LocalizedError {
        case invalid
        var errorDescription: String? { L("Chamfer distances must be positive and the angle between 0° and 90°.") }
    }

    /// Distances on the reference face and on the other face.
    static func distances(_ parameters: [String: Double]) throws -> (first: Double, second: Double) {
        let mode = CADChamferMode(rawValue: Int(parameters["chamferMode"] ?? 0)) ?? .equalDistance
        let d1 = parameters["distance"] ?? 0
        let d2: Double
        switch mode {
        case .equalDistance: d2 = d1
        case .twoDistances: d2 = parameters["distance2"] ?? d1
        case .distanceAngle:
            let angle = parameters["angle"] ?? 45
            guard angle > 0, angle < 90 else { throw Failure.invalid }
            d2 = d1 * tan(angle * .pi / 180)
        }
        guard d1 > 0, d2 > 0, d1.isFinite, d2.isFinite else { throw Failure.invalid }
        return (parameters["flip"] == 1) ? (d2, d1) : (d1, d2)
    }
}

/// A B-rep face identified by geometry, like `CADEdgeReference`.
struct CADFaceReference: Codable, Equatable, Hashable, Sendable {
    var boundingBox: [Double]
    /// Outward unit normal (planar faces) and a point on the face.
    var normal: [Double]
    var point: [Double]
    var isPlanar: Bool

    var size: Double {
        guard boundingBox.count == 6 else { return 0 }
        return sqrt(pow(boundingBox[3] - boundingBox[0], 2) + pow(boundingBox[4] - boundingBox[1], 2) + pow(boundingBox[5] - boundingBox[2], 2))
    }

    /// The origin plane this face is parallel to and its offset, when the face
    /// is planar and axis-aligned (sketches on faces use these workplanes).
    var workplane: (plane: CADSketchPlane, offset: Double)? {
        guard isPlanar, normal.count == 3, point.count == 3 else { return nil }
        if abs(abs(normal[2]) - 1) < 1e-6 { return (.xy, point[2]) }
        if abs(abs(normal[1]) - 1) < 1e-6 { return (.xz, -point[1]) }
        if abs(abs(normal[0]) - 1) < 1e-6 { return (.yz, point[0]) }
        return nil
    }
}

extension CADSketchPlane {
    /// World direction of the sketch normal (local +Z of the sketch).
    var normal: SIMD3<Double> {
        switch self {
        case .xy: return SIMD3(0, 0, 1)
        case .xz: return SIMD3(0, -1, 0)
        case .yz: return SIMD3(1, 0, 0)
        }
    }
}

extension CADFeature {
    /// Workplane offset of a sketch feature (0 for the origin plane).
    var workplaneOffset: Double { sketchOffset ?? 0 }
    func isOnWorkplane(_ plane: CADSketchPlane, offset: Double) -> Bool {
        (sketchPlane ?? .xy) == plane && abs(workplaneOffset - offset) < 1e-6
    }
}

/// Extrusion options for region-based Extrude features (stored as parameters).
enum CADExtrudeOperation: Int, CaseIterable, Identifiable, Sendable {
    case newBody = 0, join = 1, cut = 2
    /// Cuts where the new solid overlaps a body, otherwise adds a new body.
    case automatic = 3
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .automatic: return L("Automatic")
        case .newBody: return L("New body")
        case .join: return L("Join")
        case .cut: return L("Cut")
        }
    }
}

enum CADExtrudeDirection: Int, CaseIterable, Identifiable, Sendable {
    case oneSide = 1, flipped = -1, symmetric = 0
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .oneSide: return L("One side")
        case .flipped: return L("Flipped")
        case .symmetric: return L("Symmetric")
        }
    }
}

struct CADBackendCapabilities: Equatable, Sendable {
    var canCreatePrimitives: Bool
    var canSolveSketchConstraints: Bool
    var canCreateBRep: Bool
    var canExportSTEP: Bool
}

/// Geometry-kernel seam. UI and project storage depend on this protocol, not a
/// specific native CAD library. Implementations can live in a Swift package, a
/// local helper process, or a remote compute environment.
protocol GeometryBackend: Sendable {
    var choice: CADBackendChoice { get }
    var capabilities: CADBackendCapabilities { get }
    func validate(document: CADPartDocument) -> [String]
}

struct SchematicGeometryBackend: GeometryBackend {
    let choice: CADBackendChoice = .schematic
    let capabilities = CADBackendCapabilities(
        canCreatePrimitives: true,
        canSolveSketchConstraints: false,
        canCreateBRep: false,
        canExportSTEP: false
    )

    func validate(document: CADPartDocument) -> [String] {
        var messages: [String] = []
        if document.features.isEmpty { messages.append(L("Add a primitive to start a feature history.")) }
        if document.features.contains(where: { [.fillet, .boolean, .chamfer, .shell, .mirror, .pattern, .revolve, .sweep, .loft, .pocket].contains($0.kind) }) {
            messages.append(L("Some recorded features require the next B-rep evaluator pass before they produce a solid."))
        }
        for sketch in document.sketches {
            for constraint in sketch.constraints where constraint.kind.requiresValue && constraint.value == nil {
                messages.append(L("A \(constraint.kind.rawValue) constraint in \(sketch.name) needs a driving value."))
            }
        }
        return messages
    }
}
