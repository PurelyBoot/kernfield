//
//  FacetedSTEPWriter.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum FacetedSTEPWriterError: LocalizedError {
    case emptyMesh

    var errorDescription: String? {
        switch self {
        case .emptyMesh: return L("Cannot write STEP from an empty mesh.")
        }
    }
}

/// Writes a faceted STEP AP242 tessellated solid from an STL triangle mesh.
/// No FreeCAD / OpenCascade — local file only. Coordinates in millimetres.
enum FacetedSTEPWriter {
    static func write(mesh: STLMesh, to url: URL, name: String = "KernfieldSolid") throws {
        guard mesh.triangleCount > 0, mesh.vertices.count >= 9 else {
            throw FacetedSTEPWriterError.emptyMesh
        }

        let vertexCount = mesh.vertices.count / 3
        let safeName = name
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\\", with: "")
        let stamp = ISO8601DateFormatter().string(from: Date())

        var coordParts: [String] = []
        coordParts.reserveCapacity(vertexCount)
        for i in 0..<vertexCount {
            let x = Double(mesh.vertices[i * 3])
            let y = Double(mesh.vertices[i * 3 + 1])
            let z = Double(mesh.vertices[i * 3 + 2])
            coordParts.append(String(format: "(%.8g,%.8g,%.8g)", x, y, z))
        }

        var triParts: [String] = []
        triParts.reserveCapacity(mesh.triangleCount)
        for t in 0..<mesh.triangleCount {
            let a = Int(mesh.indices[t * 3]) + 1
            let b = Int(mesh.indices[t * 3 + 1]) + 1
            let c = Int(mesh.indices[t * 3 + 2]) + 1
            if a == b || b == c || a == c { continue }
            triParts.append("(\(a),\(b),\(c))")
        }
        guard !triParts.isEmpty else { throw FacetedSTEPWriterError.emptyMesh }

        // OCCT-style complex instance: TESSELLATED_FACE + TRIANGULATED_FACE sharing COORDINATES_LIST.
        let body = """
        ISO-10303-21;
        HEADER;
        FILE_DESCRIPTION(('Kernfield faceted topology export'),'2;1');
        FILE_NAME('\(safeName).step','\(stamp)',('Kernfield'),('Kernfield'),'Kernfield Open Engineering Workbench','Kernfield','');
        FILE_SCHEMA(('AP242_MANAGED_MODEL_BASED_3D_ENGINEERING_MIM_LF { 1 0 10303 442 1 1 4 }'));
        ENDSEC;
        DATA;
        #1=APPLICATION_CONTEXT('core data for automotive mechanical design processes');
        #2=APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,#1);
        #3=PRODUCT_CONTEXT('',#1,'mechanical');
        #4=PRODUCT('\(safeName)','\(safeName)','',(#3));
        #5=PRODUCT_DEFINITION_CONTEXT('design',#1,'');
        #6=PRODUCT_DEFINITION_FORMATION('','',#4);
        #7=PRODUCT_DEFINITION('design','',#6,#5);
        #8=PRODUCT_DEFINITION_SHAPE('','',#7);
        #9=(LENGTH_UNIT()NAMED_UNIT(*)SI_UNIT(.MILLI.,.METRE.));
        #10=UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-02),#9,'distance_accuracy_value','confusion limit');
        #11=(GEOMETRIC_REPRESENTATION_CONTEXT(3)GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#10))GLOBAL_UNIT_ASSIGNED_CONTEXT((#9))REPRESENTATION_CONTEXT('Context','3D'));
        #12=COORDINATES_LIST('',3,(\(coordParts.joined(separator: ","))));
        #13=(TESSELLATED_FACE('','',.F.,#12)TRIANGULATED_FACE($,$,.F.,(\(triParts.joined(separator: ","))),$,$));
        #14=TESSELLATED_SHELL('',(#13),$);
        #15=TESSELLATED_SOLID('',(#14),$);
        #16=TESSELLATED_SHAPE_REPRESENTATION('',(#15),#11);
        #17=SHAPE_DEFINITION_REPRESENTATION(#8,#16);
        ENDSEC;
        END-ISO-10303-21;
        """

        try body.write(to: url, atomically: true, encoding: .utf8)
    }
}
