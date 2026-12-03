import Foundation
import simd

/// Writes a closed triangle mesh as a STEP AP214 FACETED_BREP: one planar face
/// per triangle with a poly loop. Unlike a tessellated STEP this is a regular
/// B-rep solid, so OpenCASCADE (and CAD systems such as Fusion) can use it for
/// booleans, extrusions and sketches on its faces.
enum FacetedBRepSTEPWriter {
    enum Failure: LocalizedError {
        case emptyMesh
        var errorDescription: String? { L("Cannot write a STEP solid from an empty mesh.") }
    }

    static func write(mesh: STLMesh, to url: URL, name: String = "KernfieldBody") throws {
        guard mesh.triangleCount > 0, mesh.vertices.count >= 9 else { throw Failure.emptyMesh }
        var lines: [String] = []
        var next = 1
        func add(_ entity: String) -> Int {
            let id = next
            lines.append("#\(id)=\(entity);")
            next += 1
            return id
        }
        func real(_ v: Double) -> String {
            let text = String(format: "%.9g", v)
            return text.contains(".") || text.contains("E") || text.contains("e") ? text.uppercased() : text + "."
        }
        let safeName = name.replacingOccurrences(of: "'", with: "")

        let vertexCount = mesh.vertices.count / 3
        var pointIDs = [Int](repeating: 0, count: vertexCount)
        for i in 0..<vertexCount {
            pointIDs[i] = add("CARTESIAN_POINT('',(\(real(Double(mesh.vertices[i * 3]))),\(real(Double(mesh.vertices[i * 3 + 1]))),\(real(Double(mesh.vertices[i * 3 + 2])))))")
        }
        var faceIDs: [Int] = []
        faceIDs.reserveCapacity(mesh.triangleCount)
        for t in 0..<mesh.triangleCount {
            let ids = (0..<3).map { Int(mesh.indices[t * 3 + $0]) }
            let p = ids.map { SIMD3<Double>(Double(mesh.vertices[$0 * 3]), Double(mesh.vertices[$0 * 3 + 1]), Double(mesh.vertices[$0 * 3 + 2])) }
            let n = simd_cross(p[1] - p[0], p[2] - p[0])
            guard simd_length(n) > 1e-12 else { continue }
            let normal = simd_normalize(n)
            let reference = simd_normalize(p[1] - p[0])
            let location = add("CARTESIAN_POINT('',(\(real(p[0].x)),\(real(p[0].y)),\(real(p[0].z))))")
            let axis = add("DIRECTION('',(\(real(normal.x)),\(real(normal.y)),\(real(normal.z))))")
            let refDirection = add("DIRECTION('',(\(real(reference.x)),\(real(reference.y)),\(real(reference.z))))")
            let placement = add("AXIS2_PLACEMENT_3D('',#\(location),#\(axis),#\(refDirection))")
            let plane = add("PLANE('',#\(placement))")
            let loop = add("POLY_LOOP('',(#\(pointIDs[ids[0]]),#\(pointIDs[ids[1]]),#\(pointIDs[ids[2]])))")
            let bound = add("FACE_OUTER_BOUND('',#\(loop),.T.)")
            faceIDs.append(add("FACE_SURFACE('',(#\(bound)),#\(plane),.T.)"))
        }
        let shell = add("CLOSED_SHELL('',(\(faceIDs.map { "#\($0)" }.joined(separator: ","))))")
        let brep = add("FACETED_BREP('\(safeName)',#\(shell))")
        let lengthUnit = add("(LENGTH_UNIT()NAMED_UNIT(*)SI_UNIT(.MILLI.,.METRE.))")
        let angleUnit = add("(NAMED_UNIT(*)PLANE_ANGLE_UNIT()SI_UNIT($,.RADIAN.))")
        let solidAngle = add("(NAMED_UNIT(*)SI_UNIT($,.STERADIAN.)SOLID_ANGLE_UNIT())")
        let uncertainty = add("UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-06),#\(lengthUnit),'distance_accuracy_value','')")
        let context = add("(GEOMETRIC_REPRESENTATION_CONTEXT(3)GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#\(uncertainty)))GLOBAL_UNIT_ASSIGNED_CONTEXT((#\(lengthUnit),#\(angleUnit),#\(solidAngle)))REPRESENTATION_CONTEXT('',''))")
        let origin = add("CARTESIAN_POINT('',(0.,0.,0.))")
        let zAxis = add("DIRECTION('',(0.,0.,1.))")
        let xAxis = add("DIRECTION('',(1.,0.,0.))")
        let worldPlacement = add("AXIS2_PLACEMENT_3D('',#\(origin),#\(zAxis),#\(xAxis))")
        let representation = add("FACETED_BREP_SHAPE_REPRESENTATION('\(safeName)',(#\(worldPlacement),#\(brep)),#\(context))")
        let applicationContext = add("APPLICATION_CONTEXT('automotive_design')")
        _ = add("APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,#\(applicationContext))")
        let productContext = add("PRODUCT_CONTEXT('',#\(applicationContext),'mechanical')")
        let product = add("PRODUCT('\(safeName)','\(safeName)','',(#\(productContext)))")
        let formation = add("PRODUCT_DEFINITION_FORMATION('','',#\(product))")
        let definitionContext = add("PRODUCT_DEFINITION_CONTEXT('part definition',#\(applicationContext),'design')")
        let definition = add("PRODUCT_DEFINITION('design','',#\(formation),#\(definitionContext))")
        let shape = add("PRODUCT_DEFINITION_SHAPE('','',#\(definition))")
        _ = add("SHAPE_DEFINITION_REPRESENTATION(#\(shape),#\(representation))")

        let stamp = ISO8601DateFormatter().string(from: Date())
        let header = [
            "ISO-10303-21;",
            "HEADER;",
            "FILE_DESCRIPTION(('Kernfield faceted B-rep'),'2;1');",
            "FILE_NAME('\(safeName).step','\(stamp)',(''),(''),'Kernfield','Kernfield','');",
            "FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));",
            "ENDSEC;",
            "DATA;"
        ]
        let text = (header + lines + ["ENDSEC;", "END-ISO-10303-21;", ""]).joined(separator: "\n")
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}
