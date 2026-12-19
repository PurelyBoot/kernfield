//
//  CFDSymmetryPlaneControl.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Setup page, computational domain: half model with a symmetry plane at the
/// body's mid-plane, plus a quick check that the body is mirror-symmetric.
struct CFDSymmetryPlaneControl: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var assessment: CFDSymmetryAssessment?

    var body: some View {
        @Bindable var model = model
        let settings = model.cfdSettings
        let plane = planeName(settings.flowDirection, up: settings.effectiveUpDirection)
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $model.cfdSettings.usesSymmetryPlane) {
                Text("Symmetry plane (half model)")
            }
            .help(L("Cuts the wind tunnel at the body's mid-plane and solves one half. Roughly halves cells and run time."))
            .accessibilityIdentifier("cfd.symmetryPlane.toggle")

            Text("For mirror-symmetric bodies in straight flow (cars, wings without yaw): the \(plane) plane through the body centre becomes a symmetry boundary and only one half is meshed and solved. Cd, Cl and the forces are reported for the full body. Side force and yaw are zero by construction, and a transient run cannot shed vortices across the plane.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if settings.usesSymmetryPlane {
                if settings.meshTopology != .cartesian {
                    Label(L("The symmetry plane needs the Cartesian background mesh. Switch the mesh topology to Cartesian or use the full domain."),
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let assessment {
                    Label(assessment.message, systemImage: assessment.isSymmetric ? "checkmark.seal" : "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(assessment.isSymmetric ? Color.green : Color.orange)
                        .accessibilityIdentifier("cfd.symmetryPlane.check")
                }
            }
        }
        .task(id: checkKey) { await check() }
    }

    private var checkKey: String {
        "\(model.cfdSettings.usesSymmetryPlane)|\(model.importedGeometryPath)|\(model.cfdSettings.flowDirection.rawValue)|\(model.cfdSettings.effectiveUpDirection.rawValue)"
    }

    private func planeName(_ flow: CFDFlowDirection, up: CFDUpDirection) -> String {
        let axes = CFDPressureSection.Axes(flowDirection: flow, upDirection: up)
        let names = ["X", "Y", "Z"]
        return names[axes.flow] + names[axes.vertical]
    }

    private func check() async {
        guard model.cfdSettings.usesSymmetryPlane, !model.importedGeometryPath.isEmpty else {
            assessment = nil
            return
        }
        let flow = model.cfdSettings.flowDirection
        let up = model.cfdSettings.effectiveUpDirection
        let cached = model.cachedImportedSTLMesh
        let path = model.importedGeometryPath
        let result = await Task.detached(priority: .utility) { () -> (CFDSymmetryAssessment?, STLMesh?) in
            guard let mesh = cached ?? (try? STLAnalyzer().parseSTL(at: path)) else { return (nil, nil) }
            return (CFDSymmetryAssessment.evaluate(mesh: mesh, flowDirection: flow, upDirection: up), mesh)
        }.value
        guard !Task.isCancelled else { return }
        if cached == nil, let mesh = result.1, model.importedGeometryPath == path {
            model.cachedImportedSTLMesh = mesh
        }
        assessment = result.0
    }
}
