//
//  WorkbenchModel+InternalFlow.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Outcome of the duct check for a set of openings.
struct CFDOpeningCheck: Equatable {
    var key: String
    var record: CFDInternalFlowCaseRecord?
    var errorMessage: String?
}

extension CFDInternalFlowBuilder {
    /// Background box of an internal-flow case: the body plus a margin that
    /// is no multiple of the cell size, so mesh planes do not fall on walls.
    static func backgroundBox(_ box: STLBoundingBox, cellSize: Double) -> ComputationalDomain {
        let m = max(cellSize, 0.001) * 1.37
        return ComputationalDomain(minX: box.minX - m, maxX: box.maxX + m, minY: box.minY - m,
                                   maxY: box.maxY + m, minZ: box.minZ - m, maxZ: box.maxZ + m)
    }
}

extension WorkbenchModel {
    /// Changes whenever the openings, their values or the geometry change.
    var cfdOpeningKey: String {
        let openings = cfdSettings.openings.map {
            "\($0.id)|\($0.name)|\($0.role.rawValue)|\($0.value)|\($0.region?.triangleIndices.count ?? 0)|\($0.region?.area ?? 0)"
        }
        return ([importedGeometryPath, cfdSettings.internalGeometry.rawValue, "\(cfdSettings.fluidDensity)"] + openings).joined(separator: ";")
    }

    /// Splits the body, closes open pipe ends and looks for leaks, off the main thread.
    func refreshCFDOpeningCheck() async {
        let key = cfdOpeningKey
        guard cfdSettings.caseKind == .internalFlow, !importedGeometryPath.isEmpty, cfdOpeningCheck?.key != key else { return }
        let path = importedGeometryPath
        let openings = cfdSettings.openings
        let kind = cfdSettings.internalGeometry
        let density = cfdSettings.fluidDensity
        let cached = cachedImportedSTLMesh
        let check = await Task.detached(priority: .userInitiated) { () -> CFDOpeningCheck in
            do {
                let mesh = try cached ?? STLAnalyzer().parseSTL(at: path)
                let output = try CFDInternalFlowBuilder.build(triangles: CFDInternalFlowBuilder.triangles(of: mesh),
                                                              openings: openings, geometry: kind, density: density)
                return CFDOpeningCheck(key: key, record: output.record, errorMessage: nil)
            } catch {
                return CFDOpeningCheck(key: key, record: nil, errorMessage: error.localizedDescription)
            }
        }.value
        guard cfdOpeningKey == key else { return }
        cfdOpeningCheck = check
    }

    /// Click on the model while an opening is being picked. Shift adds the
    /// face to the last opening instead of starting a new one.
    func pickCFDOpening(triangle: Int, extendsLast: Bool) {
        guard let role = cfdOpeningPickRole, !importedGeometryPath.isEmpty else { return }
        let path = importedGeometryPath
        let cached = cachedImportedSTLMesh
        Task {
            let picked = await Task.detached(priority: .userInitiated) { () -> (STLMesh, FEMFaceRegion)? in
                guard let mesh = cached ?? (try? STLAnalyzer().parseSTL(at: path)) else { return nil }
                let catalog = try? STEPFaceCatalog.load(forSTL: URL(fileURLWithPath: path))
                let region: FEMFaceRegion?
                if let face = catalog?.face(containing: triangle) {
                    region = STLFaceClusterer.region(from: mesh, triangleIndices: face.triangleIndices, cadFaceReference: face.reference)
                } else {
                    region = STLFaceClusterer.region(from: mesh, seedTriangleIndex: triangle, angleDegrees: 10, featureAngleDegrees: 10, selection: .planar)
                }
                return region.map { (mesh, $0) }
            }.value
            guard let (mesh, region) = picked, importedGeometryPath == path else {
                statusMessage = L("No face was found at this point.")
                return
            }
            cachedImportedSTLMesh = mesh
            if extendsLast, let last = cfdSettings.openings.indices.last {
                cfdSettings.openings[last].region = STLFaceClusterer.toggled(region, in: cfdSettings.openings[last].region, mesh: mesh)
                if cfdSettings.openings[last].region == nil { cfdSettings.openings.removeLast() }
                return
            }
            let number = cfdSettings.openings.filter { $0.role == role }.count + 1
            cfdSettings.openings.append(CFDOpeningPatch(name: "\(role.title) \(number)", role: role, region: region, value: role == .inlet ? 5 : 0))
        }
    }

    var cfdOpeningTriangles: [Int] { cfdSettings.openings.flatMap { $0.region?.triangleIndices ?? [] } }

    /// Setup errors and warnings of the internal-flow case.
    func cfdInternalFlowIssues(error: (String) -> Void, warning: (String) -> Void) {
        let s = cfdSettings
        if importedGeometryPath.isEmpty {
            error(L("Import geometry before creating a case."))
            return
        }
        if !(s.cellSizeMillimetres.isFinite && s.cellSizeMillimetres > 0) { error(L("Cell size must be greater than zero.")) }
        if !(s.fluidDensity.isFinite && s.fluidDensity > 0 && s.dynamicViscosity.isFinite && s.dynamicViscosity > 0) {
            error(L("Density and viscosity must be finite positive numbers."))
        }
        if !(s.endTimeOrIterations >= 1 && s.writeInterval >= 1) { error(L("Steps and write interval must be at least 1.")) }
        if let turbulence = CFDTurbulenceModel(rawValue: s.turbulenceModel), !s.solver.supports(turbulence) {
            error(L("icoFoam requires the Laminar turbulence setting."))
        }
        guard let check = cfdOpeningCheck, check.key == cfdOpeningKey else {
            if !s.openings.contains(where: { $0.role == .inlet }) { error(CFDInternalFlowError.missingInlet.localizedDescription) }
            if !s.openings.contains(where: { $0.role == .outlet }) { error(CFDInternalFlowError.missingOutlet.localizedDescription) }
            return
        }
        if let message = check.errorMessage { error(message) }
        guard let record = check.record else { return }
        if !record.allOpeningsConnected {
            warning(L("The coarse check found no continuous passage from the inlet to every opening. Very narrow passages can cause this; otherwise an opening belongs to another cavity."))
        }
        if let narrowest = record.openings.map(\.hydraulicDiameter).min(), s.cellSizeMillimetres > narrowest / 4 {
            warning(L("The cells are coarse for this duct: \(String(format: "%.3g", s.cellSizeMillimetres)) mm at a hydraulic diameter of \(String(format: "%.3g", narrowest)) mm. An eighth of the diameter is a good start."))
        }
        if let reynolds = cfdDuctReynoldsNumber {
            if reynolds < 2300, s.turbulenceModel != CFDTurbulenceModel.laminar.rawValue {
                warning(L("Re = \(String(format: "%.0f", reynolds)): duct flow is laminar below about 2300. Choose the Laminar model."))
            } else if reynolds > 2300, s.turbulenceModel == CFDTurbulenceModel.laminar.rawValue {
                warning(L("Laminar selected at Re > 2300."))
            }
        }
        if let estimate = meshCellEstimate, estimate.level == .red {
            warning(L("The estimated cell count exceeds this Mac's comfortable budget."))
        }
    }

    /// Reynolds number of the main inlet with its hydraulic diameter.
    var cfdDuctReynoldsNumber: Double? {
        guard let inlet = cfdOpeningCheck?.record?.mainInlet, cfdSettings.dynamicViscosity > 0 else { return nil }
        return cfdSettings.fluidDensity * inlet.value * inlet.hydraulicDiameter / 1000 / cfdSettings.dynamicViscosity
    }
}
