import Foundation
import simd

/// Creates actual OpenCASCADE B-rep solids through Gmsh's OCC API. Gmsh is used
/// as a small, stable local bridge: it writes a STEP master and a tessellated STL
/// work mesh from the same CAD feature document.
enum OpenCASCADEBRepService {
    struct Output: Sendable {
        let stepURL: URL
        let stlURL: URL
        let boundingBox: STLBoundingBox
        let triangleCount: Int
    }

    enum Error: LocalizedError {
        case gmshUnavailable
        case noSolidFeature
        case evaluationFailed(String)

        var errorDescription: String? {
            switch self {
            case .gmshUnavailable:
                return L("The local Gmsh/OpenCASCADE bridge is unavailable. Install Gmsh to build native CAD solids.")
            case .noSolidFeature:
                return L("Create a primitive or extrude a sketch before building a B-rep solid.")
            case .evaluationFailed(let detail):
                return detail.isEmpty ? L("OpenCASCADE could not build the CAD solid.") : detail
            }
        }
    }

    /// STEP application protocol written into the file header. The entities
    /// OpenCASCADE writes are the geometric subset both protocols share.
    enum STEPSchema: String, CaseIterable, Identifiable, Sendable {
        case ap214, ap242
        var id: String { rawValue }
        var title: String { self == .ap214 ? "AP214" : "AP242" }
        var identifier: String {
            self == .ap214 ? "AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }" : "AP242_MANAGED_MODEL_BASED_3D_ENGINEERING_MIM_LF { 1 0 10303 442 1 1 4 }"
        }
    }

    /// Gmsh leaves the STEP schema empty; exchange partners such as Fusion
    /// expect the application protocol in the header.
    static func stampSchema(_ schema: STEPSchema, at url: URL) throws {
        var text = try String(contentsOf: url, encoding: .utf8)
        if let range = text.range(of: "FILE_SCHEMA((''));") {
            text.replaceSubrange(range, with: "FILE_SCHEMA(('\(schema.identifier)'));")
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Writes the evaluated part as STEP for exchange (Fusion, other CAD).
    static func exportSTEP(document: CADPartDocument, projectBundleURL: URL?, to url: URL, schema: STEPSchema, cancellation: STEPImportCancellation? = nil) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-step-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stl = directory.appendingPathComponent("part.stl")
        try? FileManager.default.removeItem(at: url)
        let statements = try geoStatements(for: document, mode: .export(stepURL: url, stlURL: stl), bundle: projectBundleURL)
        _ = try runGmsh(statements, arguments: ["-0"], cancellation: cancellation)
        guard FileManager.default.fileExists(atPath: url.path) else { throw Error.evaluationFailed("") }
        try stampSchema(schema, at: url)
    }

    /// Overlapping volume of every pair of bodies after assembly placement.
    static func interferences(document: CADPartDocument, projectBundleURL: URL? = nil) throws -> [CADInterference] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-interference-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let mshURL = directory.appendingPathComponent("overlap.msh")
        let mapURL = directory.appendingPathComponent("pairs.txt")
        let statements = try geoStatements(for: document, mode: .interference(mshURL: mshURL, mapURL: mapURL), bundle: projectBundleURL)
        _ = try runGmsh(statements, arguments: ["-2", "-o", mshURL.path])
        var pairs: [Int: (UUID, UUID)] = [:]
        for line in ((try? String(contentsOf: mapURL, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ")
            guard parts.count == 3, let tag = Double(parts[0]), let a = UUID(uuidString: String(parts[1])), let b = UUID(uuidString: String(parts[2])) else { continue }
            pairs[Int(tag)] = (a, b)
        }
        guard !pairs.isEmpty, FileManager.default.fileExists(atPath: mshURL.path) else { return [] }
        let mesh = try CADBRepPreviewReader.read(mshText: String(contentsOf: mshURL, encoding: .utf8), bodyMap: "")
        var volumes: [String: CADInterference] = [:]
        for body in mesh.bodies {
            guard let pair = pairs[body.volumeTag] else { continue }
            var volume = 0.0
            for i in stride(from: 0, to: body.positions.count, by: 3) {
                let a = SIMD3<Double>(body.positions[i]), b = SIMD3<Double>(body.positions[i + 1]), c = SIMD3<Double>(body.positions[i + 2])
                volume += simd_dot(a, simd_cross(b, c)) / 6
            }
            let key = "\(pair.0)-\(pair.1)"
            volumes[key, default: CADInterference(firstFeatureID: pair.0, secondFeatureID: pair.1, volume: 0)].volume += abs(volume)
        }
        return volumes.values.filter { $0.volume > 1e-6 }.sorted { $0.volume > $1.volume }
    }

    static func evaluate(document: CADPartDocument, projectBundleURL: URL) throws -> Output {
        let directory = projectBundleURL.appendingPathComponent("Geometry/CAD", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stem = sanitizedStem(document.name.isEmpty ? "ParametricPart" : document.name)
        let stepURL = directory.appendingPathComponent("\(stem).step")
        let stlURL = directory.appendingPathComponent("\(stem).stl")
        try? FileManager.default.removeItem(at: stepURL)
        try? FileManager.default.removeItem(at: stlURL)
        let statements = try geoStatements(for: document, mode: .export(stepURL: stepURL, stlURL: stlURL), bundle: projectBundleURL)
        _ = try runGmsh(statements, arguments: ["-2", "-format", "stl", "-o", stlURL.path])
        guard FileManager.default.fileExists(atPath: stepURL.path), FileManager.default.fileExists(atPath: stlURL.path) else {
            throw Error.evaluationFailed("")
        }
        try? stampSchema(.ap214, at: stepURL)
        let mesh = try STLAnalyzer().parseSTL(at: stlURL.path)
        return Output(stepURL: stepURL, stlURL: stlURL, boundingBox: mesh.boundingBox, triangleCount: mesh.triangleCount)
    }

    /// Evaluates the feature history into a display mesh with body and edge
    /// identities. The CAD viewport shows this exact B-rep result, so fillets,
    /// chamfers, cuts and booleans appear as they will be exported.
    static func evaluatePreview(document: CADPartDocument, projectBundleURL: URL? = nil) throws -> CADBRepPreview {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-cad-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let mshURL = directory.appendingPathComponent("preview.msh")
        let bodyMapURL = directory.appendingPathComponent("bodies.txt")
        let statements = try geoStatements(for: document, mode: .preview(mshURL: mshURL, bodyMapURL: bodyMapURL), bundle: projectBundleURL)
        _ = try runGmsh(statements, arguments: ["-2", "-o", mshURL.path, "-nt", String(previewThreads)])
        let bodyMap = (try? String(contentsOf: bodyMapURL, encoding: .utf8)) ?? ""
        return try CADBRepPreviewReader.read(mshText: String(contentsOf: mshURL, encoding: .utf8), bodyMap: bodyMap)
    }

    /// Whether the document contains anything the B-rep evaluator turns into a solid.
    static func hasSolidFeature(_ document: CADPartDocument) -> Bool {
        document.features.contains { $0.isEnabled && solidKinds.contains($0.kind) }
    }

    static let solidKinds: Set<CADFeatureKind> = [.box, .cylinder, .sphere, .cone, .sketchExtrude, .revolve, .boolean, .mirror, .pattern, .fillet, .chamfer, .shell, .pocket, .sweep, .loft, .importedBody]

    private enum ScriptMode {
        case export(stepURL: URL, stlURL: URL)
        case preview(mshURL: URL, bodyMapURL: URL)
        case interference(mshURL: URL, mapURL: URL)
    }

    private static var previewThreads: Int { min(8, max(1, ProcessInfo.processInfo.activeProcessorCount - 2)) }

    /// OpenCASCADE's own format next to the STEP: it reads about ten times
    /// faster, and the CAD studio reads the file again on every edit.
    static func bodyCacheURL(for step: URL) -> URL { step.deletingPathExtension().appendingPathExtension("brep") }

    /// Writes the cache and returns the number of solids in the STEP file.
    static func cacheImportedBodies(stepURL: URL, cancellation: STEPImportCancellation? = nil) throws -> Int {
        let countURL = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-solids-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: countURL) }
        _ = try runGmsh([
            "SetFactory(\"OpenCASCADE\");",
            "kfAll[] = ShapeFromFile(\"\(escape(stepURL.path))\");",
            "kfSolids[] = Volume{:};",
            "Printf(\"%g\", #kfSolids[]) > \"\(escape(countURL.path))\";",
            "Save \"\(escape(bodyCacheURL(for: stepURL).path))\";"
        ], arguments: ["-0"], cancellation: cancellation)
        let text = try String(contentsOf: countURL, encoding: .utf8)
        return Int(Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
    }

    private static func runGmsh(_ statements: [String], arguments: [String], cancellation: STEPImportCancellation? = nil) throws -> String {
        let geoURL = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-occ-\(UUID().uuidString).geo")
        try statements.joined(separator: "\n").write(to: geoURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: geoURL) }
        let process = Process()
        process.executableURL = try gmshExecutable()
        process.arguments = [geoURL.path] + arguments + ["-v", "2"]
        let log = Pipe()
        process.standardOutput = log
        process.standardError = log
        try process.run()
        KernfieldManagedProcessRegistry.shared.register(process)
        cancellation?.attach(process)
        defer { cancellation?.detach() }
        let data = log.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        KernfieldManagedProcessRegistry.shared.unregister(process)
        try cancellation?.throwIfCancelled()
        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0, !output.contains("Error   :") else {
            throw Error.evaluationFailed(readableError(output))
        }
        return output
    }

    /// Turns the Gmsh log into the first meaningful error line.
    private static func readableError(_ output: String) -> String {
        if output.contains("KERNFIELD_FACES_MISSING") {
            return L("The faces selected for this feature no longer exist on the body. Select the faces again.")
        }
        if output.contains("KERNFIELD_EDGES_MISSING") {
            return L("The edges selected for a fillet or chamfer no longer exist on the body. Select the edges again.")
        }
        if output.contains("KERNFIELD_SOLID_MISSING") {
            return L("The STEP file has fewer bodies than the feature history expects. Import it again.")
        }
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if let error = lines.first(where: { $0.hasPrefix("Error") }) {
            return error.replacingOccurrences(of: "Error   : ", with: "")
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func geoStatements(for original: CADPartDocument, mode: ScriptMode, bundle: URL? = nil) throws -> [String] {
        // Formulas of the parameter table drive feature values and dimensions.
        var document = original
        do { try CADParameterResolver.apply(&document) } catch { throw Error.evaluationFailed(error.localizedDescription) }
        guard hasSolidFeature(document) else { throw Error.noSolidFeature }
        let placements = try CADAssembly.featurePlacements(document)

        var statements = ["SetFactory(\"OpenCASCADE\");"]
        var sourceVolumeTag: [UUID: String] = [:]
        // Bodies that still exist at the end of the history, in creation order.
        var alive: [(id: UUID, expression: String)] = []
        func produce(_ id: UUID, _ expression: String) {
            sourceVolumeTag[id] = expression
            alive.append((id, expression))
        }
        func consume(_ id: UUID?) {
            guard let id else { return }
            alive.removeAll { $0.id == id }
        }
        // Explicit tags stay clear of the auxiliary curves and faces OCC
        // creates for the previous feature.
        var tag = 1000
        var importedLists: [String: String] = [:]
        let hasImportedBody = document.features.contains { $0.isEnabled && $0.kind == .importedBody }
        /// Adds a region-based solid to the history with the chosen operation.
        /// Automatic cuts every body the new solid overlaps and otherwise keeps
        /// it as a new body.
        func combine(_ feature: CADFeature, solid: String) throws {
            let operation = CADExtrudeOperation(rawValue: Int(feature.parameters["operation"] ?? 0)) ?? .newBody
            switch operation {
            case .newBody:
                produce(feature.id, solid)
            case .join, .cut:
                guard let target = feature.sourceFeatureID.flatMap({ id in alive.first { $0.id == id } }) ?? alive.last else {
                    if operation == .cut { throw Error.evaluationFailed(L("Cut needs an existing body below the sketch.")) }
                    produce(feature.id, solid)
                    return
                }
                let out = "featureOp\(tag)"
                let call = operation == .join ? "BooleanUnion" : "BooleanDifference"
                statements.append("\(out)[] = \(call){ Volume{\(target.expression)}; Delete; }{ Volume{\(solid)}; Delete; };")
                consume(target.id)
                produce(feature.id, "\(out)[]")
                tag += 1000
            case .automatic:
                let bodies = alive
                let tool = "autoTool\(tag)"
                statements.append("\(tool)[] = \(list(solid));")
                statements.append("autoHit\(tag) = 0;")
                for (index, body) in bodies.enumerated() {
                    let probe = "autoProbe\(tag)_\(index)", result = "autoBody\(tag)_\(index)"
                    statements.append("\(probe)[] = BooleanIntersection{ Volume{\(tool)[]}; }{ Volume{\(body.expression)}; };")
                    statements.append("If (#\(probe)[] > 0)")
                    statements.append("  Recursive Delete { Volume{\(probe)[]}; }")
                    statements.append("  \(result)[] = BooleanDifference{ Volume{\(body.expression)}; Delete; }{ Volume{\(tool)[]}; };")
                    statements.append("  autoHit\(tag) = 1;")
                    statements.append("Else")
                    statements.append("  \(result)[] = \(list(body.expression));")
                    statements.append("EndIf")
                    consume(body.id)
                    produce(body.id, "\(result)[]")
                }
                let kept = "autoNew\(tag)"
                statements.append("If (autoHit\(tag) == 1)")
                statements.append("  Recursive Delete { Volume{\(tool)[]}; }")
                statements.append("  \(kept)[] = {};")
                statements.append("Else")
                statements.append("  \(kept)[] = \(tool)[];")
                statements.append("EndIf")
                produce(feature.id, "\(kept)[]")
                tag += 1000
            }
        }
        let lastSketch = document.features.last(where: { $0.isEnabled && ($0.kind == .sketchRectangle || $0.kind == .sketchCircle) })
        for feature in document.features where feature.isEnabled {
            switch feature.kind {
            case .box:
                let length = number(feature.parameters["length"] ?? 100)
                let width = number(feature.parameters["width"] ?? 50)
                let height = number(feature.parameters["height"] ?? 20)
                // x/y locate the box centre, z its base, matching the sketch projection.
                let x0 = (feature.parameters["x"] ?? 0) - (feature.parameters["length"] ?? 100) / 2
                let y0 = (feature.parameters["y"] ?? 0) - (feature.parameters["width"] ?? 50) / 2
                statements.append("Box(\(tag)) = {\(number(x0)), \(number(y0)), \(number(feature.parameters["z"] ?? 0)), \(length), \(width), \(height)};")
                produce(feature.id, String(tag)); tag += 1000
            case .cylinder:
                let radius = (feature.parameters["diameter"] ?? 30) / 2
                let height = number(feature.parameters["height"] ?? 50)
                statements.append("Cylinder(\(tag)) = {\(number(feature.parameters["x"] ?? 0)), \(number(feature.parameters["y"] ?? 0)), \(number(feature.parameters["z"] ?? 0)), 0, 0, \(height), \(number(radius))};")
                produce(feature.id, String(tag)); tag += 1000
            case .sphere:
                let radius = number((feature.parameters["diameter"] ?? 50) / 2)
                statements.append("Sphere(\(tag)) = {\(number(feature.parameters["x"] ?? 0)), \(number(feature.parameters["y"] ?? 0)), \(number(feature.parameters["z"] ?? 0)), \(radius)};")
                produce(feature.id, String(tag)); tag += 1000
            case .cone:
                let height = number(feature.parameters["height"] ?? 60)
                let base = number((feature.parameters["baseDiameter"] ?? 50) / 2)
                let top = number((feature.parameters["topDiameter"] ?? 20) / 2)
                statements.append("Cone(\(tag)) = {\(number(feature.parameters["x"] ?? 0)), \(number(feature.parameters["y"] ?? 0)), \(number(feature.parameters["z"] ?? 0)), 0, 0, \(height), \(base), \(top)};")
                produce(feature.id, String(tag)); tag += 1000
            case .sketchExtrude:
                if let references = feature.faceReferences, !references.isEmpty {
                    // Press/pull: extrude body faces outwards (join) or inwards (cut).
                    guard let sourceID = feature.sourceFeatureID, let sourceTag = sourceVolumeTag[sourceID] else {
                        throw Error.evaluationFailed(L("Extruding a face needs the body the face belongs to."))
                    }
                    let length = feature.parameters["length"] ?? 0
                    guard length > 0, length.isFinite else { throw Error.evaluationFailed(L("Extrude distance must be positive.")) }
                    let operation = CADExtrudeOperation(rawValue: Int(feature.parameters["operation"] ?? 1)) ?? .join
                    let inward: Double = operation == .cut ? -1 : 1
                    let faces = "pullFaces\(tag)"
                    statements.append("\(faces)[] = Abs(Boundary{ Volume{\(sourceTag)}; });")
                    var prisms: [String] = []
                    for (index, reference) in references.enumerated() {
                        let selected = "\(faces)Pick\(index)"
                        statements += faceSelection([reference], from: faces, into: selected)
                        let n = reference.normal.count == 3 ? reference.normal : [0, 0, 1]
                        let vector = n.map { $0 * length * inward }
                        let out = "pullPrism\(tag)_\(index)"
                        statements.append("\(out)[] = Extrude {\(vector.map(number).joined(separator: ","))} { Surface{\(selected)[]}; };")
                        prisms.append("\(out)[1]")
                    }
                    let prism = prisms.count == 1 ? prisms[0] : "pullPrisms\(tag)[]"
                    if prisms.count > 1 { statements.append("pullPrisms\(tag)[] = {\(prisms.joined(separator: ", "))};") }
                    tag += 1000
                    var combined = feature
                    combined.parameters["operation"] = Double(operation.rawValue)
                    try combine(combined, solid: prism)
                    continue
                }
                if let seeds = feature.profileSeeds, !seeds.isEmpty {
                    let result = try regionExtrusion(feature, document: document, tag: &tag)
                    statements += result.statements
                    try combine(feature, solid: result.expression)
                    continue
                }
                let length = number(feature.parameters["length"] ?? 50)
                let profile = feature.profileFeatureID.flatMap { id in document.features.first(where: { $0.id == id }) } ?? lastSketch
                if let sketch = profile, sketch.kind == .sketchCircle {
                    let radius = number((sketch.parameters["diameter"] ?? 50) / 2)
                    statements.append("Cylinder(\(tag)) = {0, 0, 0, 0, 0, \(length), \(radius)};")
                } else {
                    let width = number(profile?.parameters["width"] ?? 80)
                    let height = number(profile?.parameters["height"] ?? 45)
                    statements.append("Box(\(tag)) = {\(number(-(profile?.parameters["width"] ?? 80)/2)), \(number(-(profile?.parameters["height"] ?? 45)/2)), 0, \(width), \(height), \(length)};")
                }
                if let profile {
                    let angle = (profile.parameters["angle"] ?? 0) * .pi/180
                    statements.append("Rotate {{0,0,1},{0,0,0},\(number(angle))} { Volume{\(tag)}; }")
                    statements.append("Translate {\(number(profile.parameters["x"] ?? 0)),\(number(profile.parameters["y"] ?? 0)),0} { Volume{\(tag)}; }")
                    switch profile.sketchPlane ?? .xy {
                    case .xy: break
                    case .xz: statements.append("Rotate {{1,0,0},{0,0,0},Pi/2} { Volume{\(tag)}; }")
                    case .yz:
                        statements.append("Rotate {{1,0,0},{0,0,0},Pi/2} { Volume{\(tag)}; }")
                        statements.append("Rotate {{0,0,1},{0,0,0},Pi/2} { Volume{\(tag)}; }")
                    }
                }
                produce(feature.id, String(tag)); tag += 1000
            case .revolve:
                if let seeds = feature.profileSeeds, !seeds.isEmpty {
                    let result = try regionRevolution(feature, document: document, tag: &tag)
                    statements += result.statements
                    try combine(feature, solid: result.expression)
                    continue
                }
                let profile = feature.profileFeatureID.flatMap { id in document.features.first(where: { $0.id == id }) } ?? lastSketch
                guard let profile, [.sketchCircle, .sketchRectangle].contains(profile.kind) else {
                    throw Error.evaluationFailed(L("Revolve needs a closed circle or rectangle sketch."))
                }
                let degrees = feature.parameters["angle"] ?? 360
                guard degrees > 0, degrees <= 360, degrees.isFinite else {
                    throw Error.evaluationFailed(L("Revolve angle must be between 0° and 360°."))
                }
                let axis = feature.supportFeatureID.flatMap { id in document.features.first(where: { $0.id == id && $0.kind == .sketchLine }) }
                if axis == nil {
                    // Keep documents created before explicit axis references readable.
                    guard profile.kind == .sketchCircle, abs(degrees - 360) < 1e-8 else {
                        throw Error.evaluationFailed(L("Select a sketch line as the rotation axis."))
                    }
                    let majorRadius = hypot(profile.parameters["x"] ?? 0, profile.parameters["y"] ?? 0)
                    let minorRadius = (profile.parameters["diameter"] ?? 50) / 2
                    guard majorRadius > minorRadius, minorRadius > 0 else {
                        throw Error.evaluationFailed(L("Place the circle outside the Z rotation axis."))
                    }
                    statements.append("Torus(\(tag)) = {0, 0, 0, \(number(majorRadius)), \(number(minorRadius))};")
                    produce(feature.id, String(tag)); tag += 1000
                    continue
                }
                let x = profile.parameters["x"] ?? 0, y = profile.parameters["y"] ?? 0
                if profile.kind == .sketchCircle {
                    let radius = (profile.parameters["diameter"] ?? 50) / 2
                    guard radius > 0 else { throw Error.evaluationFailed(L("Circle diameter must be positive.")) }
                    statements.append("Disk(\(tag)) = {\(number(x)), \(number(y)), 0, \(number(radius)), \(number(radius))};")
                } else {
                    let width = profile.parameters["width"] ?? 80, height = profile.parameters["height"] ?? 45
                    guard width > 0, height > 0 else { throw Error.evaluationFailed(L("Rectangle dimensions must be positive.")) }
                    statements.append("Rectangle(\(tag)) = {\(number(x-width/2)), \(number(y-height/2)), 0, \(number(width)), \(number(height))};")
                }
                let rotation = (profile.parameters["angle"] ?? 0) * .pi / 180
                if abs(rotation) > 1e-10 {
                    statements.append("Rotate {{0,0,1},{\(number(x)),\(number(y)),0},\(number(rotation))} { Surface{\(tag)}; }")
                }
                let plane = profile.sketchPlane ?? .xy
                switch plane {
                case .xy: break
                case .xz: statements.append("Rotate {{1,0,0},{0,0,0},Pi/2} { Surface{\(tag)}; }")
                case .yz:
                    statements.append("Rotate {{1,0,0},{0,0,0},Pi/2} { Surface{\(tag)}; }")
                    statements.append("Rotate {{0,0,1},{0,0,0},Pi/2} { Surface{\(tag)}; }")
                }
                let axisPlane = axis!.sketchPlane ?? plane
                let p1 = sketchPoint(x: axis!.parameters["x1"] ?? 0, y: axis!.parameters["y1"] ?? 0, plane: axisPlane)
                let p2 = sketchPoint(x: axis!.parameters["x2"] ?? 0, y: axis!.parameters["y2"] ?? 0, plane: axisPlane)
                let direction = zip(p1, p2).map { $1 - $0 }
                guard sqrt(direction.reduce(0) { $0 + $1 * $1 }) > 1e-9 else {
                    throw Error.evaluationFailed(L("The rotation axis needs two distinct points."))
                }
                let out = "revolve\(tag)"
                statements.append("\(out)[] = Extrude {{\(direction.map(number).joined(separator: ","))},{\(p1.map(number).joined(separator: ","))},\(angleExpression(degrees))} { Surface{\(tag)}; };")
                produce(feature.id, "\(out)[1]")
                tag += 1000
            case .boolean:
                guard let source = feature.sourceFeatureID, let tool = feature.secondaryFeatureID,
                      let sourceTag = sourceVolumeTag[source], let toolTag = sourceVolumeTag[tool] else {
                    throw Error.evaluationFailed(L("Boolean needs two existing solid bodies from the feature history."))
                }
                let output = "boolean\(tag)"
                switch Int(feature.parameters["operation"] ?? 0) {
                case 1: statements.append("\(output)[] = BooleanDifference{ Volume{\(sourceTag)}; Delete; }{ Volume{\(toolTag)}; Delete; };")
                case 2: statements.append("\(output)[] = BooleanIntersection{ Volume{\(sourceTag)}; Delete; }{ Volume{\(toolTag)}; Delete; };")
                default: statements.append("\(output)[] = BooleanUnion{ Volume{\(sourceTag)}; Delete; }{ Volume{\(toolTag)}; Delete; };")
                }
                consume(source)
                consume(tool)
                produce(feature.id, "\(output)[]")
                tag += 1000
            case .mirror:
                if let source = feature.sourceFeatureID, let sourceTag = sourceVolumeTag[source] {
                    // 0 = mirror across the YZ plane (x → −x), 1 = XZ, 2 = XY.
                    let plane = ["1, 0, 0, 0", "0, 1, 0, 0", "0, 0, 1, 0"][min(2, max(0, Int(feature.parameters["mirrorPlane"] ?? 0)))]
                    statements.append("mirror\(tag)[] = Symmetry {\(plane)} { Duplicata{ Volume{\(sourceTag)}; } };")
                    produce(feature.id, "mirror\(tag)[]")
                    tag += 1000
                }
            case .pattern:
                if let source = feature.sourceFeatureID, let sourceTag = sourceVolumeTag[source] {
                    let count = min(12, max(2, Int(feature.parameters["count"] ?? 2)))
                    if feature.parameters["circular"] == 1 {
                        // A sketch line or an origin axis (parameter "axis": 1 = X, 2 = Y, 3 = Z).
                        guard let axis = revolveAxis(feature, document: document) else {
                            throw Error.evaluationFailed(L("Circular pattern needs a sketch line or an origin axis."))
                        }
                        let p1 = axis.point
                        let direction = axis.direction
                        guard sqrt(direction.reduce(0) { $0 + $1 * $1 }) > 1e-9 else {
                            throw Error.evaluationFailed(L("Circular pattern axis needs two distinct points."))
                        }
                        let sweep = feature.parameters["angle"] ?? 360
                        guard sweep > 0, sweep <= 360 else { throw Error.evaluationFailed(L("Pattern angle must be between 0° and 360°.")) }
                        statements.append("pattern\(tag)[] = {};")
                        for copyIndex in 1..<count {
                            let angle = sweep * .pi / 180 * Double(copyIndex) / Double(count)
                            statements.append("pattern\(tag)[] += Rotate {{\(direction.map(number).joined(separator: ","))},{\(p1.map(number).joined(separator: ","))},\(number(angle))} { Duplicata{ Volume{\(sourceTag)}; } };")
                        }
                    } else {
                        let spacing = feature.parameters["spacing"] ?? 20
                        // Linear direction: 1 = X (default), 2 = Y, 3 = Z.
                        let axis = min(3, max(1, Int(feature.parameters["direction"] ?? 1)))
                        statements.append("pattern\(tag)[] = {};")
                        for copyIndex in 1..<count {
                            var offset = [0.0, 0.0, 0.0]
                            offset[axis - 1] = Double(copyIndex) * spacing
                            statements.append("pattern\(tag)[] += Translate {\(offset.map(number).joined(separator: ", "))} { Duplicata{ Volume{\(sourceTag)}; } };")
                        }
                    }
                    produce(feature.id, "pattern\(tag)[]")
                    tag += 1000
                }
            case .fillet, .chamfer:
                guard let source = feature.sourceFeatureID, let sourceTag = sourceVolumeTag[source] else {
                    throw Error.evaluationFailed(L("\(feature.name) needs an existing source body."))
                }
                let size = feature.kind == .fillet ? (feature.parameters["radius"] ?? 0) : (feature.parameters["distance"] ?? 0)
                guard size > 0, size.isFinite else { throw Error.evaluationFailed(L("Edge treatment size must be positive.")) }
                let prefix = "edge\(tag)"
                statements.append("\(prefix)Faces[] = Boundary{ Volume{\(sourceTag)}; };")
                statements.append("\(prefix)Raw[] = Boundary{ Surface{\(prefix)Faces[]}; };")
                statements.append("\(prefix)All[] = Unique(Abs(\(prefix)Raw[]));")
                let edgeIndex = Int(feature.parameters["edgeIndex"] ?? 0)
                if let references = feature.edgeReferences, !references.isEmpty {
                    statements += edgeSelection(references, from: "\(prefix)All", into: "\(prefix)Selected")
                } else if edgeIndex > 0 {
                    statements.append("If (\(edgeIndex) > #\(prefix)All[]) Error(\"Selected edge number is outside the body topology.\"); EndIf")
                    statements.append("\(prefix)Selected[] = {\(prefix)All[\(edgeIndex - 1)]};")
                } else {
                    statements.append("\(prefix)Selected[] = \(prefix)All[];")
                }
                if feature.kind == .fillet {
                    statements.append("\(prefix)Result[] = Fillet{\(sourceTag)}{\(prefix)Selected[]}{\(number(size))};")
                } else {
                    statements.append("\(prefix)Adjacent[] = {};")
                    statements.append("For edgeI In {0:#\(prefix)Selected[]-1}")
                    statements.append("  edgeFace = -1;")
                    statements.append("  For faceI In {0:#\(prefix)Faces[]-1}")
                    statements.append("    edgeBoundary[] = Abs(Boundary{ Surface{\(prefix)Faces[faceI]}; });")
                    statements.append("    For boundaryI In {0:#edgeBoundary[]-1}")
                    statements.append("      If (edgeBoundary[boundaryI] == \(prefix)Selected[edgeI]) edgeFace = \(prefix)Faces[faceI]; EndIf")
                    statements.append("    EndFor")
                    statements.append("  EndFor")
                    statements.append("  \(prefix)Adjacent[] += {edgeFace};")
                    statements.append("EndFor")
                    // Two distances per edge; the first is measured on the reference face.
                    let distances = try CADChamferGeometry.distances(feature.parameters)
                    statements.append("\(prefix)Distances[] = {};")
                    statements.append("For edgeI In {0:#\(prefix)Selected[]-1}")
                    statements.append("  \(prefix)Distances[] += {\(number(distances.first)), \(number(distances.second))};")
                    statements.append("EndFor")
                    statements.append("\(prefix)Result[] = Chamfer{\(sourceTag)}{\(prefix)Selected[]}{\(prefix)Adjacent[]}{\(prefix)Distances[]};")
                }
                consume(source)
                produce(feature.id, "\(prefix)Result[0]")
                tag += 1000
            case .shell:
                guard let source = feature.sourceFeatureID, let sourceTag = sourceVolumeTag[source] else {
                    throw Error.evaluationFailed(L("Shell needs an existing source body."))
                }
                let thickness = feature.parameters["thickness"] ?? 0
                if let references = feature.faceReferences, !references.isEmpty {
                    guard thickness > 0, thickness.isFinite else { throw Error.evaluationFailed(L("Shell needs a positive thickness.")) }
                    let faces = "shellFaces\(tag)"
                    statements.append("\(faces)[] = Abs(Boundary{ Volume{\(sourceTag)}; });")
                    statements += faceSelection(references, from: faces, into: "\(faces)Open")
                    statements.append("ThickSolid(\(tag)) = {\(sourceTag), \(number(-thickness)), \(faces)Open[]};")
                    statements.append("Recursive Delete{ Volume{\(sourceTag)}; }")
                    consume(source)
                    produce(feature.id, String(tag))
                    tag += 1000
                    continue
                }
                let faceIndex = Int(feature.parameters["faceIndex"] ?? 1)
                guard thickness > 0, thickness.isFinite, faceIndex > 0 else {
                    throw Error.evaluationFailed(L("Shell needs a positive thickness and face number."))
                }
                let faces = "shellFaces\(tag)"
                statements.append("\(faces)[] = Boundary{ Volume{\(sourceTag)}; };")
                statements.append("If (\(faceIndex) > #\(faces)[]) Error(\"Selected face number is outside the body topology.\"); EndIf")
                statements.append("ThickSolid(\(tag)) = {\(sourceTag), \(number(thickness)), \(faces)[\(faceIndex - 1)]};")
                statements.append("Delete{ Volume{\(sourceTag)}; Surface{\(faces)[\(faceIndex - 1)]}; }")
                consume(source)
                produce(feature.id, String(tag))
                tag += 1000
            case .sweep:
                guard let profileID = feature.profileFeatureID,
                      let profile = document.features.first(where: { $0.id == profileID && [.sketchCircle, .sketchRectangle].contains($0.kind) }),
                      let pathID = feature.supportFeatureID,
                      let path = document.features.first(where: { $0.id == pathID && $0.kind == .sketchLine }) else {
                    throw Error.evaluationFailed(L("Sweep needs a closed profile and a sketch line path."))
                }
                statements += try sketchSurface(profile, tag: tag)
                let plane = path.sketchPlane ?? .xy
                let p1 = sketchPoint(x: path.parameters["x1"] ?? 0, y: path.parameters["y1"] ?? 0, plane: plane)
                let p2 = sketchPoint(x: path.parameters["x2"] ?? 0, y: path.parameters["y2"] ?? 0, plane: plane)
                guard zip(p1, p2).contains(where: { abs($0 - $1) > 1e-9 }) else {
                    throw Error.evaluationFailed(L("Sweep path needs two distinct points."))
                }
                statements.append("Point(\(tag + 1)) = {\(p1.map(number).joined(separator: ","))};")
                statements.append("Point(\(tag + 2)) = {\(p2.map(number).joined(separator: ","))};")
                statements.append("Line(\(tag + 3)) = {\(tag + 1), \(tag + 2)};")
                statements.append("Wire(\(tag + 4)) = {\(tag + 3)};")
                let out = "sweep\(tag)"
                statements.append("\(out)[] = Extrude { Surface{\(tag)}; } Using Wire {\(tag + 4)};")
                produce(feature.id, "\(out)[1]")
                tag += 1000
            case .loft where feature.profileFeatureID.flatMap({ id in document.features.first { $0.id == id }?.kind }) == .sketchNACA:
                let root = document.features.first { $0.id == feature.profileFeatureID }!
                let wing = try wingLoft(feature, root: root, tag: &tag)
                statements += wing.statements
                produce(feature.id, wing.volume)
            case .loft:
                guard let startID = feature.profileFeatureID, let endID = feature.secondaryFeatureID,
                      let start = document.features.first(where: { $0.id == startID && [.sketchCircle, .sketchRectangle].contains($0.kind) }),
                      let end = document.features.first(where: { $0.id == endID && [.sketchCircle, .sketchRectangle].contains($0.kind) }) else {
                    throw Error.evaluationFailed(L("Loft needs two closed sketch profiles."))
                }
                let offset = feature.parameters["offset"] ?? 20
                guard offset.isFinite, offset > 0 else { throw Error.evaluationFailed(L("Loft offset must be positive.")) }
                statements += try sketchSurface(start, tag: tag)
                statements += try sketchSurface(end, tag: tag + 1, normalOffset: offset)
                statements.append("loftStart\(tag)[] = Boundary{ Surface{\(tag)}; };")
                statements.append("loftEnd\(tag)[] = Boundary{ Surface{\(tag + 1)}; };")
                statements.append("Wire(\(tag + 2)) = {loftStart\(tag)[]};")
                statements.append("Wire(\(tag + 3)) = {loftEnd\(tag)[]};")
                statements.append("ThruSections(\(tag)) = {\(tag + 2), \(tag + 3)};")
                produce(feature.id, String(tag))
                tag += 1000
            case .pocket:
                guard let sourceID = feature.sourceFeatureID, let source = sourceVolumeTag[sourceID],
                      let profileID = feature.profileFeatureID,
                      let profile = document.features.first(where: { $0.id == profileID && [.sketchCircle, .sketchRectangle].contains($0.kind) }) else {
                    throw Error.evaluationFailed(L("Pocket needs a source body and a closed sketch profile."))
                }
                let depth = feature.parameters["depth"] ?? 0
                guard depth > 0, depth.isFinite else { throw Error.evaluationFailed(L("Pocket depth must be positive.")) }
                statements += try sketchSurface(profile, tag: tag)
                let plane = profile.sketchPlane ?? .xy
                let vector: [Double]
                switch plane {
                case .xy: vector = [0, 0, depth]
                case .xz: vector = [0, -depth, 0]
                case .yz: vector = [depth, 0, 0]
                }
                let cutter = "pocketCutter\(tag)"
                let out = "pocket\(tag)"
                statements.append("\(cutter)[] = Extrude {\(vector.map(number).joined(separator: ","))} { Surface{\(tag)}; };")
                statements.append("\(out)[] = BooleanDifference{ Volume{\(source)}; Delete; }{ Volume{\(cutter)[1]}; Delete; };")
                consume(sourceID)
                produce(feature.id, "\(out)[]")
                tag += 1000
            case .importedBody:
                guard let path = feature.sourcePath else { throw Error.evaluationFailed(L("\(feature.name) has no STEP file.")) }
                let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : (bundle?.appendingPathComponent(path) ?? URL(fileURLWithPath: path))
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw Error.evaluationFailed(L("The STEP file of \(feature.name) is missing: \(url.lastPathComponent)"))
                }
                // Bodies of one file are read together, once.
                let scale = feature.parameters["scale"] ?? 1
                let key = "\(url.path)|\(scale)"
                let solid = feature.parameters["solid"].map { Int($0) }
                if solid == nil || importedLists[key] == nil {
                    let all = "importedAll\(tag)"
                    let cache = bodyCacheURL(for: url)
                    let source = FileManager.default.fileExists(atPath: cache.path) ? cache : url
                    statements.append("Geometry.OCCScaling = \(number(scale));")
                    statements.append("\(all)[] = ShapeFromFile(\"\(escape(source.path))\");")
                    statements.append("Geometry.OCCScaling = 1;")
                    if solid != nil {
                        importedLists[key] = all
                        // Bodies whose feature was deleted or suppressed leave the model.
                        let wanted = document.features.filter {
                            $0.isEnabled && $0.kind == .importedBody && $0.sourcePath == feature.sourcePath && ($0.parameters["scale"] ?? 1) == scale
                        }.compactMap { $0.parameters["solid"].map { Int($0) } }
                        let condition = Set(wanted).sorted().map { "kfI != \($0)" }.joined(separator: " && ")
                        statements.append("For kfI In {0:#\(all)[]-1}")
                        statements.append("  If (\(condition)) Recursive Delete { Volume{\(all)[kfI]}; } EndIf")
                        statements.append("EndFor")
                    }
                }
                let out = "imported\(tag)"
                if let solid, let all = importedLists[key] {
                    statements.append("If (\(solid) >= #\(all)[]) Error(\"KERNFIELD_SOLID_MISSING\"); EndIf")
                    statements.append("\(out)[] = {\(all)[\(solid)]};")
                } else {
                    statements.append("\(out)[] = importedAll\(tag)[];")
                }
                produce(feature.id, "\(out)[]")
                tag += 1000
            case .sketchRectangle, .sketchCircle, .sketchLine, .sketchArc, .sketchSpline, .sketchNACA:
                break
            }
        }
        // Assembly placement: move every component's bodies by its motion.
        for body in alive {
            for step in placements[body.id] ?? [] {
                switch step {
                case .translate(let t):
                    statements.append("Translate {\(number(t.x)), \(number(t.y)), \(number(t.z))} { Volume{\(body.expression)}; }")
                case .rotate(let axis, let origin, let degrees):
                    statements.append("Rotate {{\(number(axis.x)), \(number(axis.y)), \(number(axis.z))}, {\(number(origin.x)), \(number(origin.y)), \(number(origin.z))}, \(angleExpression(degrees))} { Volume{\(body.expression)}; }")
                }
            }
        }
        if case .interference(_, let mapURL) = mode {
            // Pairwise overlaps; the bodies themselves are removed afterwards so
            // only the overlap volumes are meshed.
            let map = escape(mapURL.path)
            statements.append("Printf(\"KFBEGIN\") > \"\(map)\";")
            for i in alive.indices {
                for j in alive.indices where j > i {
                    let out = "overlap\(i)_\(j)"
                    statements.append("\(out)[] = BooleanIntersection{ Volume{\(alive[i].expression)}; }{ Volume{\(alive[j].expression)}; };")
                    statements.append("For kfI In {0:#\(out)[]-1}")
                    statements.append("  Printf(\"%g \(alive[i].id.uuidString) \(alive[j].id.uuidString)\", \(out)[kfI]) >> \"\(map)\";")
                    statements.append("EndFor")
                }
            }
            for body in alive { statements.append("Recursive Delete { Volume{\(body.expression)}; }") }
        }
        // Sketch faces that bound no solid (the profile of a full 360° revolve
        // stays behind inside the body) would be exported as stray triangles
        // with open edges. Only faces of volumes belong to the part.
        statements += [
            "kfVolumeFaces[] = Abs(Boundary{ Volume{:}; });",
            "kfStrayFaces[] = Surface{:};",
            "kfStrayFaces[] -= {kfVolumeFaces[]};",
            "For kfS In {0:#kfStrayFaces[]-1}",
            "  Recursive Delete { Surface{kfStrayFaces[kfS]}; }",
            "EndFor"
        ]
        switch mode {
        case .export(let stepURL, let stlURL):
            // STEP can represent a compound of solid volumes directly. Avoid an
            // empty BooleanFragments operand here: some Gmsh/OCC builds reject it
            // as a syntax error, even though the same construct is accepted by
            // other releases. A later boolean feature will explicitly request the
            // appropriate OCC operation instead of silently fusing every body.
            // Parts of an imported assembly stay separate solids, as in its STEP.
            if !hasImportedBody { statements.append("Coherence;") }
            statements += [
                "Mesh.MeshSizeMax = 2.0;",
                "Mesh.MeshSizeMin = 0.5;",
                "Save \"\(escape(stepURL.path))\";",
                "Mesh 2;",
                "Save \"\(escape(stlURL.path))\";"
            ]
        case .interference(let mshURL, _):
            if hasImportedBody { statements += smallestImportedMeshSize }
            statements += ["Mesh.MeshSizeFromCurvature = 12;", "Mesh 2;", "Save \"\(escape(mshURL.path))\";"]
        case .preview(let mshURL, let bodyMapURL):
            // No Coherence: volume tags must stay those of the history so every
            // displayed body and edge maps back to its feature.
            let map = escape(bodyMapURL.path)
            statements.append("Printf(\"KFBEGIN\") > \"\(map)\";")
            for body in alive {
                if body.expression.hasSuffix("[]") {
                    let list = String(body.expression.dropLast(2))
                    statements.append("For kfI In {0:#\(list)[]-1}")
                    statements.append("  Printf(\"%g \(body.id.uuidString)\", \(list)[kfI]) >> \"\(map)\";")
                    statements.append("EndFor")
                } else {
                    statements.append("Printf(\"%g \(body.id.uuidString)\", \(body.expression)) >> \"\(map)\";")
                }
            }
            // Imported parts have thousands of faces: a lighter display mesh
            // keeps every edit at seconds.
            statements += hasImportedBody
                ? smallestImportedMeshSize + ["Mesh.MeshSizeFromCurvature = 12;", "Mesh.MinimumCirclePoints = 12;"]
                : ["Mesh.MeshSizeFromCurvature = 24;", "Mesh.MinimumCirclePoints = 24;"]
            statements += [
                "Mesh 2;",
                "Save \"\(escape(mshURL.path))\";"
            ]
        }
        return statements
    }

    /// Curved imported faces can have almost sharp spots. Without a smallest
    /// size Gmsh would mesh those forever.
    private static let smallestImportedMeshSize = [
        "kfSizeOf[] = Volume{:}; kfLow[] = {1e30, 1e30, 1e30}; kfHigh[] = {-1e30, -1e30, -1e30};",
        "For kfI In {0:#kfSizeOf[]-1}",
        "  kfBox[] = BoundingBox Volume{kfSizeOf[kfI]};",
        "  For kfJ In {0:2}",
        "    kfLow[kfJ] = Min(kfLow[kfJ], kfBox[kfJ]); kfHigh[kfJ] = Max(kfHigh[kfJ], kfBox[kfJ + 3]);",
        "  EndFor",
        "EndFor",
        "If (#kfSizeOf[] > 0 && kfHigh[0] < 1e29)",
        "  Mesh.MeshSizeMin = Sqrt((kfHigh[0]-kfLow[0])^2 + (kfHigh[1]-kfLow[1])^2 + (kfHigh[2]-kfLow[2])^2) / 400;",
        "EndIf"
    ]

    /// Selects the curves of `all` that match the stored edge references. An
    /// exact bounding-box match wins; otherwise the nearest edge is accepted
    /// when it is close enough, so moderate parameter edits keep the fillet.
    private static func edgeSelection(_ references: [CADEdgeReference], from all: String, into selected: String) -> [String] {
        var lines = ["\(selected)[] = {};"]
        for reference in references where reference.boundingBox.count == 6 {
            let box = reference.boundingBox
            let tolerance = 0.05 + 0.3 * reference.size
            lines.append("kfBest = 1e30; kfPick = -1;")
            lines.append("For kfK In {0:#\(all)[]-1}")
            lines.append("  kfBB[] = BoundingBox Curve{\(all)[kfK]};")
            lines.append("  kfD = " + (0..<6).map { "Fabs(kfBB[\($0)] - (\(number(box[$0]))))" }.joined(separator: " + ") + ";")
            lines.append("  If (kfD < kfBest) kfBest = kfD; kfPick = \(all)[kfK]; EndIf")
            lines.append("EndFor")
            lines.append("If (kfPick >= 0 && kfBest <= \(number(tolerance))) \(selected)[] += {kfPick}; EndIf")
        }
        lines.append("\(selected)[] = Unique(\(selected)[]);")
        lines.append("If (#\(selected)[] == 0) Error(\"KERNFIELD_EDGES_MISSING\"); EndIf")
        return lines
    }

    /// Surfaces of `all` matching the stored face references (nearest bounding box).
    private static func faceSelection(_ references: [CADFaceReference], from all: String, into selected: String) -> [String] {
        var lines = ["\(selected)[] = {};"]
        for reference in references where reference.boundingBox.count == 6 {
            let box = reference.boundingBox
            let tolerance = 0.05 + 0.3 * reference.size
            lines.append("kfBest = 1e30; kfPick = -1;")
            lines.append("For kfK In {0:#\(all)[]-1}")
            lines.append("  kfBB[] = BoundingBox Surface{\(all)[kfK]};")
            lines.append("  kfD = " + (0..<6).map { "Fabs(kfBB[\($0)] - (\(number(box[$0]))))" }.joined(separator: " + ") + ";")
            lines.append("  If (kfD < kfBest) kfBest = kfD; kfPick = \(all)[kfK]; EndIf")
            lines.append("EndFor")
            lines.append("If (kfPick >= 0 && kfBest <= \(number(tolerance))) \(selected)[] += {kfPick}; EndIf")
        }
        lines.append("\(selected)[] = Unique(\(selected)[]);")
        lines.append("If (#\(selected)[] == 0) Error(\"KERNFIELD_FACES_MISSING\"); EndIf")
        return lines
    }

    /// Plane surfaces of the selected sketch regions, offset along the sketch normal.
    private static func regionFaces(_ feature: CADFeature, document: CADPartDocument, normalOffset: Double, tag: inout Int) throws -> (statements: [String], surfaces: [Int]) {
        let plane = feature.sketchPlane ?? .xy
        let regions = (feature.profileSeeds ?? []).compactMap { CADSketchProfiles.region(containing: $0, in: document, plane: plane, offset: feature.workplaneOffset) }
        guard !regions.isEmpty else {
            throw Error.evaluationFailed(L("\(feature.name): the selected sketch profile is no longer closed. Edit the sketch or select the profile again."))
        }
        let normal = sketchNormal(plane)
        let normalOffset = normalOffset + feature.workplaneOffset
        var statements: [String] = []
        var next = tag
        func newTag() -> Int { next += 1; return next }
        func point(_ p: SIMD2<Double>) -> Int {
            let world = zip(sketchPoint(x: p.x, y: p.y, plane: plane), normal).map { $0 + $1 * normalOffset }
            let id = newTag()
            statements.append("Point(\(id)) = {\(world.map(number).joined(separator: ","))};")
            return id
        }
        func loop(_ profileLoop: CADProfileLoop) -> Int {
            // Sketch intersections can split a straight boundary into several
            // collinear edges. OCC cannot revolve a face with an intermediate
            // vertex on the rotation axis (BRepSweep_Rotation::MakeEmptyVertex).
            var boundary = profileLoop.segments
            var didMerge = true
            while didMerge && boundary.count > 2 {
                didMerge = false
                for index in boundary.indices {
                    let next = (index + 1) % boundary.count
                    guard case .line(let start, let shared) = boundary[index],
                          case .line(let nextStart, let end) = boundary[next] else { continue }
                    let ax = shared.x - start.x, ay = shared.y - start.y
                    let bx = end.x - nextStart.x, by = end.y - nextStart.y
                    let lengths = hypot(ax, ay) * hypot(bx, by)
                    guard hypot(shared.x - nextStart.x, shared.y - nextStart.y) < 1e-8,
                          lengths > 0, ax * bx + ay * by > 0,
                          abs(ax * by - ay * bx) < 1e-10 * lengths else { continue }
                    boundary[index] = .line(start, end)
                    boundary.remove(at: next)
                    didMerge = true
                    break
                }
            }
            // Arcs above 90° are split so the three-point arc stays unambiguous.
            var pieces: [CADProfileSegment] = []
            for segment in boundary {
                if case .arc(let c, let r, let a0, let sweep) = segment, abs(sweep) > .pi / 2 + 1e-9 {
                    let count = Int((abs(sweep) / (.pi / 2)).rounded(.up))
                    for k in 0..<count { pieces.append(.arc(center: c, radius: r, startAngle: a0 + sweep * Double(k) / Double(count), sweep: sweep / Double(count))) }
                } else {
                    pieces.append(segment)
                }
            }
            // Pieces of one smooth curve (spline, NACA) become one OCC spline;
            // a sharp turn (trailing edge) starts a new one.
            enum Piece { case line(SIMD2<Double>, SIMD2<Double>), arc(CADProfileSegment), spline([SIMD2<Double>]) }
            func continuesSmoothly(_ previous: CADProfileSegment, _ next: CADProfileSegment) -> Bool {
                guard case .smooth(let a, let b, let g1) = previous, case .smooth(let c, let d, let g2) = next, g1 == g2 else { return false }
                let u = b - a, v = d - c
                let lengths = simd_length(u) * simd_length(v)
                return lengths > 0 && simd_dot(u, v) / lengths > cos(25 * Double.pi / 180)
            }
            if let start = pieces.indices.first(where: { !continuesSmoothly(pieces[($0 - 1 + pieces.count) % pieces.count], pieces[$0]) }), start > 0 {
                pieces = Array(pieces[start...] + pieces[..<start])
            }
            var items: [Piece] = []
            for (index, piece) in pieces.enumerated() {
                switch piece {
                case .line(let a, let b): items.append(.line(a, b))
                case .arc: items.append(.arc(piece))
                case .smooth(let a, let b, _):
                    if index > 0, case .spline(var points)? = items.last, continuesSmoothly(pieces[index - 1], piece) {
                        points.append(b)
                        items[items.count - 1] = .spline(points)
                    } else {
                        items.append(.spline([a, b]))
                    }
                }
            }
            // A spline that closes on itself would become periodic in OCC and
            // smooth away a sharp trailing edge: split it at its farthest point.
            if items.count == 1, case .spline(let points) = items[0], points.count > 3,
               simd_distance(points[0], points[points.count - 1]) < 1e-9 {
                let far = points.indices.max { simd_distance(points[$0], points[0]) < simd_distance(points[$1], points[0]) }!
                items = [.spline(Array(points[...far])), .spline(Array(points[far...]))]
            }
            func startPoint(_ item: Piece) -> SIMD2<Double> {
                switch item {
                case .line(let a, _): return a
                case .arc(let segment): return segment.start
                case .spline(let points): return points[0]
                }
            }
            func endPoint(_ item: Piece) -> SIMD2<Double> {
                switch item {
                case .line(_, let b): return b
                case .arc(let segment): return segment.end
                case .spline(let points): return points[points.count - 1]
                }
            }
            let first = point(startPoint(items[0]))
            var current = first
            var curves: [Int] = []
            for (index, item) in items.enumerated() {
                let end = index == items.count - 1 ? first : point(endPoint(item))
                let curve = newTag()
                switch item {
                case .line:
                    statements.append("Line(\(curve)) = {\(current), \(end)};")
                case .arc(let segment):
                    guard case .arc(let c, _, _, _) = segment else { continue }
                    let center = point(c)
                    statements.append("Circle(\(curve)) = {\(current), \(center), \(end)};")
                case .spline(let points):
                    let interior = points.dropFirst().dropLast().map { point($0) }
                    if interior.isEmpty {
                        statements.append("Line(\(curve)) = {\(current), \(end)};")
                    } else {
                        statements.append("Spline(\(curve)) = {\(([current] + interior + [end]).map(String.init).joined(separator: ", "))};")
                    }
                }
                curves.append(curve)
                current = end
            }
            let id = newTag()
            statements.append("Curve Loop(\(id)) = {\(curves.map(String.init).joined(separator: ", "))};")
            return id
        }
        // All explicitly tagged entities first: OCC numbers the entities an
        // extrusion creates after the highest existing tag.
        var surfaces: [Int] = []
        for region in regions {
            let loops = [loop(region.outer)] + region.holes.map(loop)
            let surface = newTag()
            statements.append("Plane Surface(\(surface)) = {\(loops.map(String.init).joined(separator: ", "))};")
            surfaces.append(surface)
        }
        tag = (next / 1000 + 2) * 1000
        return (statements, surfaces)
    }

    /// Wing panel: OCC splines through the root and tip airfoil outlines
    /// (upper and lower surface, plus the blunt trailing edge), joined by ThruSections.
    private static func wingLoft(_ feature: CADFeature, root: CADFeature, tag: inout Int) throws -> (statements: [String], volume: String) {
        let sections = try AirfoilWing.sections(root: root, loft: feature)
        let plane = root.sketchPlane ?? .xy
        let normal = sketchNormal(plane)
        var statements: [String] = []
        var next = tag
        func newTag() -> Int { next += 1; return next }
        func wire(_ section: AirfoilWing.Section) -> Int {
            let lift = root.workplaneOffset + section.normalOffset
            let ids = section.outline.map { p -> Int in
                let world = zip(sketchPoint(x: p.x, y: p.y, plane: plane), normal).map { $0 + $1 * lift }
                let id = newTag()
                statements.append("Point(\(id)) = {\(world.map(number).joined(separator: ","))};")
                return id
            }
            let le = section.leadingEdgeIndex
            let upper = newTag(), lower = newTag()
            statements.append("Spline(\(upper)) = {\(ids[0...le].map(String.init).joined(separator: ", "))};")
            let lowerIDs = Array(ids[le...]) + (section.sharp ? [ids[0]] : [])
            statements.append("Spline(\(lower)) = {\(lowerIDs.map(String.init).joined(separator: ", "))};")
            var curves = [upper, lower]
            if !section.sharp {
                let edge = newTag()
                statements.append("Line(\(edge)) = {\(ids[ids.count - 1]), \(ids[0])};")
                curves.append(edge)
            }
            let id = newTag()
            statements.append("Wire(\(id)) = {\(curves.map(String.init).joined(separator: ", "))};")
            return id
        }
        let rootWire = wire(sections.root), tipWire = wire(sections.tip)
        let volume = newTag()
        statements.append("ThruSections(\(volume)) = {\(rootWire), \(tipWire)};")
        tag = (next / 1000 + 2) * 1000
        return (statements, String(volume))
    }

    /// Several swept regions become one body.
    private static func unite(_ volumes: [String], statements: inout [String], tag: inout Int) -> String {
        if volumes.count == 1 { return volumes[0] }
        let union = "regionUnion\(tag)"
        statements.append("\(union)[] = BooleanUnion{ Volume{\(volumes[0])}; Delete; }{ Volume{\(volumes.dropFirst().joined(separator: ", "))}; Delete; };")
        tag += 1000
        return "\(union)[]"
    }

    /// Extrudes the selected sketch regions along the sketch normal.
    private static func regionExtrusion(_ feature: CADFeature, document: CADPartDocument, tag: inout Int) throws -> (statements: [String], expression: String) {
        let length = feature.parameters["length"] ?? 50
        guard length.isFinite, length > 0 else { throw Error.evaluationFailed(L("Extrude distance must be positive.")) }
        let direction = CADExtrudeDirection(rawValue: Int(feature.parameters["direction"] ?? 1)) ?? .oneSide
        let normal = sketchNormal(feature.sketchPlane ?? .xy)
        let sign: Double = direction == .flipped ? -1 : 1
        // The start may be offset from the sketch plane along its normal.
        let start = (feature.parameters["startOffset"] ?? 0) + (direction == .symmetric ? -length / 2 : 0)
        let faces = try regionFaces(feature, document: document, normalOffset: start, tag: &tag)
        var statements = faces.statements
        let vector = normal.map { $0 * length * (direction == .symmetric ? 1 : sign) }
        var volumes: [String] = []
        for surface in faces.surfaces {
            let out = "regionExtrude\(surface)"
            statements.append("\(out)[] = Extrude {\(vector.map(number).joined(separator: ","))} { Surface{\(surface)}; };")
            volumes.append("\(out)[1]")
        }
        let expression = unite(volumes, statements: &statements, tag: &tag)
        return (statements, expression)
    }

    /// The rotation axis of a region revolve: a sketch line or a world axis.
    static func revolveAxis(_ feature: CADFeature, document: CADPartDocument) -> (point: [Double], direction: [Double])? {
        if let id = feature.supportFeatureID, let line = document.features.first(where: { $0.id == id && $0.kind == .sketchLine }) {
            let plane = line.sketchPlane ?? .xy
            let lift = sketchNormal(plane).map { $0 * line.workplaneOffset }
            let p1 = zip(sketchPoint(x: line.parameters["x1"] ?? 0, y: line.parameters["y1"] ?? 0, plane: plane), lift).map(+)
            let p2 = zip(sketchPoint(x: line.parameters["x2"] ?? 0, y: line.parameters["y2"] ?? 0, plane: plane), lift).map(+)
            let direction = zip(p1, p2).map { $1 - $0 }
            guard sqrt(direction.reduce(0) { $0 + $1 * $1 }) > 1e-9 else { return nil }
            return (p1, direction)
        }
        switch Int(feature.parameters["axis"] ?? 0) {
        case 1: return ([0, 0, 0], [1, 0, 0])
        case 2: return ([0, 0, 0], [0, 1, 0])
        case 3: return ([0, 0, 0], [0, 0, 1])
        default: return nil
        }
    }

    /// Revolves the selected sketch regions around a sketch line or world axis.
    private static func regionRevolution(_ feature: CADFeature, document: CADPartDocument, tag: inout Int) throws -> (statements: [String], expression: String) {
        let degrees = feature.parameters["angle"] ?? 360
        guard degrees > 0, degrees <= 360, degrees.isFinite else {
            throw Error.evaluationFailed(L("Revolve angle must be between 0° and 360°."))
        }
        guard let axis = revolveAxis(feature, document: document) else {
            throw Error.evaluationFailed(L("Select a sketch line or an origin axis as the rotation axis."))
        }
        let faces = try regionFaces(feature, document: document, normalOffset: 0, tag: &tag)
        var statements = faces.statements
        var volumes: [String] = []
        for surface in faces.surfaces {
            let out = "regionRevolve\(surface)"
            statements.append("\(out)[] = Extrude {{\(axis.direction.map(number).joined(separator: ","))},{\(axis.point.map(number).joined(separator: ","))},\(angleExpression(degrees))} { Surface{\(surface)}; };")
            volumes.append("\(out)[1]")
        }
        let expression = unite(volumes, statements: &statements, tag: &tag)
        return (statements, expression)
    }

    /// A full turn must be exactly 2π; a rounded value leaves a seam gap that
    /// breaks later boolean operations.
    private static func angleExpression(_ degrees: Double) -> String {
        abs(degrees - 360) < 1e-9 ? "2*Pi" : String(format: "%.15g", degrees * .pi / 180)
    }

    private static func list(_ expression: String) -> String {
        expression.hasSuffix("[]") ? expression : "{\(expression)}"
    }

    private static func sketchNormal(_ plane: CADSketchPlane) -> [Double] {
        switch plane {
        case .xy: return [0, 0, 1]
        case .xz: return [0, -1, 0]
        case .yz: return [1, 0, 0]
        }
    }

    private static func gmshExecutable() throws -> URL {
        let paths = ["/opt/homebrew/bin/gmsh", "/usr/local/bin/gmsh", "/Applications/Gmsh.app/Contents/MacOS/gmsh"]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw Error.gmshUnavailable }
        return URL(fileURLWithPath: path)
    }

    private static func sanitizedStem(_ name: String) -> String {
        let stem = name.replacingOccurrences(of: "[^A-Za-z0-9_-]+", with: "_", options: .regularExpression)
        return stem.isEmpty ? "ParametricPart" : stem
    }
    /// 12 significant digits: OCC rejects circle arcs whose start and end are
    /// not equidistant from the centre, which 8 digits break for non-round coordinates.
    private static func number(_ value: Double) -> String { String(format: "%.12g", value) }
    private static func sketchPoint(x: Double, y: Double, plane: CADSketchPlane) -> [Double] {
        switch plane {
        case .xy: return [x, y, 0]
        case .xz: return [x, 0, y]
        case .yz: return [0, x, y]
        }
    }
    private static func sketchSurface(_ profile: CADFeature, tag: Int, normalOffset: Double = 0) throws -> [String] {
        let x = profile.parameters["x"] ?? 0
        let y = profile.parameters["y"] ?? 0
        var result: [String]
        if profile.kind == .sketchCircle {
            let radius = (profile.parameters["diameter"] ?? 0) / 2
            guard radius > 0 else { throw Error.evaluationFailed(L("Circle diameter must be positive.")) }
            result = ["Disk(\(tag)) = {\(number(x)), \(number(y)), 0, \(number(radius)), \(number(radius))};"]
        } else {
            let width = profile.parameters["width"] ?? 0
            let height = profile.parameters["height"] ?? 0
            guard width > 0, height > 0 else { throw Error.evaluationFailed(L("Rectangle dimensions must be positive.")) }
            result = ["Rectangle(\(tag)) = {\(number(x - width/2)), \(number(y - height/2)), 0, \(number(width)), \(number(height))};"]
        }
        let rotation = (profile.parameters["angle"] ?? 0) * .pi / 180
        if abs(rotation) > 1e-10 {
            result.append("Rotate {{0,0,1},{\(number(x)),\(number(y)),0},\(number(rotation))} { Surface{\(tag)}; }")
        }
        switch profile.sketchPlane ?? .xy {
        case .xy:
            if normalOffset != 0 { result.append("Translate {0,0,\(number(normalOffset))} { Surface{\(tag)}; }") }
        case .xz:
            result.append("Rotate {{1,0,0},{0,0,0},Pi/2} { Surface{\(tag)}; }")
            if normalOffset != 0 { result.append("Translate {0,\(number(-normalOffset)),0} { Surface{\(tag)}; }") }
        case .yz:
            result.append("Rotate {{1,0,0},{0,0,0},Pi/2} { Surface{\(tag)}; }")
            result.append("Rotate {{0,0,1},{0,0,0},Pi/2} { Surface{\(tag)}; }")
            if normalOffset != 0 { result.append("Translate {\(number(normalOffset)),0,0} { Surface{\(tag)}; }") }
        }
        return result
    }
    private static func escape(_ path: String) -> String { path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
}
