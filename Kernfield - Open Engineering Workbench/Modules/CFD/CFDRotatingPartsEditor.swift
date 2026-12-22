//
//  CFDRotatingPartsEditor.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI
import simd

/// Setup page, boundary conditions: the body or parts of it turn about an
/// axis while the wind tunnel stays still (rotor shaft, wheels).
struct CFDRotatingPartsEditor: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var assessments: [UUID: CFDRotationAssessment] = [:]

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Text("The wind tunnel stays still; the body or parts of it turn. Their surface gets the wall velocity ω × r about the axis (rotatingWallVelocity), and the results show torque and drive power per part. Exact for surfaces of revolution — shafts, discs, tyres. Blades and spokes would need a rotating zone (MRF), which is not offered yet.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach($model.cfdSettings.rotatingParts) { $part in
                partEditor($part, patch: patchName(of: part))
                Divider()
            }

            HStack {
                Button("Add rotating part", systemImage: "arrow.triangle.2.circlepath") {
                    var part = CFDRotatingPart()
                    part.name = L("Rotor \(model.cfdSettings.rotatingParts.count + 1)")
                    if !model.cfdSettings.rotatingParts.isEmpty { part.region = .cylinder }
                    model.cfdSettings.rotatingParts.append(part)
                }
                .accessibilityIdentifier("cfd.rotation.add")
                if let message = CFDRotatingPart.validationMessage(for: model.cfdSettings.rotatingParts) {
                    Label(message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
            if model.cfdSettings.usesSymmetryPlane, !model.cfdSettings.rotatingParts.isEmpty {
                Label(L("Rotating parts make the flow asymmetric. Use the full domain instead of the symmetry plane."),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .task(id: checkKey) { await check() }
    }

    private func patchName(of part: CFDRotatingPart) -> String {
        let parts = model.cfdSettings.rotatingParts
        guard let index = parts.firstIndex(where: { $0.id == part.id }) else { return "vehicle" }
        return CFDRotatingPart.patchNames(for: parts)[index]
    }

    @ViewBuilder
    private func partEditor(_ part: Binding<CFDRotatingPart>, patch: String) -> some View {
        let value = part.wrappedValue
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Name", text: part.name)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)
                Text(verbatim: patch).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Button(role: .destructive) {
                    model.cfdSettings.rotatingParts.removeAll { $0.id == value.id }
                } label: {
                    Image(systemName: "minus.circle")
                        .accessibilityLabel(L("Remove \(value.name)"))
                }
                .buttonStyle(.borderless)
            }
            HStack(spacing: 12) {
                Picker("Rotates", selection: part.region) {
                    ForEach(CFDRotatingPart.Region.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 260)
                Picker("Axis", selection: part.axis) {
                    ForEach(CFDFlowDirection.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(maxWidth: 120)
                .help(L("Direction of the rotation axis. The part turns counter-clockwise looking against the axis (right-hand rule); choose the opposite sign to reverse it."))
                number(L("Speed [rpm]"), part.rpm, width: 90)
            }
            HStack(spacing: 12) {
                Toggle("Axis through body centre", isOn: part.usesBodyCentre)
                if !value.usesBodyCentre {
                    number(L("Origin X [mm]"), part.originX)
                    number(L("Origin Y [mm]"), part.originY)
                    number(L("Origin Z [mm]"), part.originZ)
                }
            }
            if value.region == .cylinder {
                HStack(spacing: 12) {
                    number(L("Radius [mm]"), part.radiusMillimetres)
                    number(L("Length along axis [mm]"), part.lengthMillimetres)
                    Text("Body faces inside this cylinder (centred on the origin) turn; the rest stays still.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if value.region == .cylinder {
                Toggle("Bladed rotor: turn the air around it too (MRF)", isOn: part.rotatesSurroundingAir)
                    .help(L("For fans, propellers and spoked rims. The air in a slightly larger cylinder is solved in the rotating frame with the rotor frozen in place. Every wall inside that cylinder should belong to the rotor."))
            }
            if let box = model.geometryBoundingBox {
                let radius = maximumRadius(value, body: box)
                Text(String(format: L("ω = %.1f rad/s · surface speed up to %.1f m/s"), value.omega, value.omega * radius / 1000))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            if let assessment = assessments[value.id] {
                Label(value.usesRotatingZone && assessment.area > 0 ? L("Rotating zone: blades push the air. The flow is a snapshot for this rotor position.") : assessment.message, systemImage: assessment.isSurfaceOfRevolution || value.usesRotatingZone ? "checkmark.seal" : "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(assessment.isSurfaceOfRevolution || value.usesRotatingZone ? Color.green : Color.orange)
            }
        }
    }

    private func number(_ title: String, _ value: Binding<Double>, width: CGFloat = 80) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, value: value, format: .number.precision(.fractionLength(0...3)))
                .labelsHidden()
                .frame(width: width)
        }
    }

    /// Largest distance from the axis among the body box corners inside the part.
    private func maximumRadius(_ part: CFDRotatingPart, body: STLBoundingBox) -> Double {
        let origin = part.originMillimetres(body: body)
        let axis = part.axisVector
        var radius = 0.0
        for x in [body.minX, body.maxX] {
            for y in [body.minY, body.maxY] {
                for z in [body.minZ, body.maxZ] {
                    let r = SIMD3(x, y, z) - origin
                    radius = max(radius, simd_length(r - simd_dot(r, axis) * axis))
                }
            }
        }
        return part.region == .cylinder ? min(radius, part.radiusMillimetres) : radius
    }

    private var checkKey: String {
        let parts = (try? JSONEncoder().encode(model.cfdSettings.rotatingParts)).map { $0.base64EncodedString() } ?? ""
        return "\(model.importedGeometryPath)|\(parts)"
    }

    private func check() async {
        let parts = model.cfdSettings.rotatingParts
        guard !parts.isEmpty, !model.importedGeometryPath.isEmpty else {
            assessments = [:]
            return
        }
        // Wait for typing to pause before scanning the surface.
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        let cached = model.cachedImportedSTLMesh
        let path = model.importedGeometryPath
        let result = await Task.detached(priority: .utility) { () -> ([UUID: CFDRotationAssessment], STLMesh?) in
            guard let mesh = cached ?? (try? STLAnalyzer().parseSTL(at: path)) else { return ([:], nil) }
            var found: [UUID: CFDRotationAssessment] = [:]
            for part in parts { found[part.id] = CFDRotationAssessment.evaluate(mesh: mesh, part: part) }
            return (found, mesh)
        }.value
        guard !Task.isCancelled else { return }
        if cached == nil, let mesh = result.1, model.importedGeometryPath == path {
            model.cachedImportedSTLMesh = mesh
        }
        assessments = result.0
    }
}
