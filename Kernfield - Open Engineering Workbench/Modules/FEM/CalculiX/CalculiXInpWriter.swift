//
//  CalculiXInpWriter.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

struct CalculiXMeshData: Equatable, Sendable {
    struct Node: Equatable, Sendable {
        var id: Int
        var x: Double
        var y: Double
        var z: Double
    }

    struct Element: Equatable, Sendable {
        var id: Int
        var nodeIDs: [Int]
        /// Part number in an assembly (1-based).
        var body = 1
    }

    var nodes: [Node]
    var elements: [Element]
    /// CalculiX element type, e.g. C3D4 or C3D10.
    var elementType: String

    /// Touching parts share the mesh of their common faces, so the two sides fit
    /// exactly. Each part gets its own nodes there; contact needs two surfaces.
    func separatingBodies() -> CalculiXMeshData {
        var owner: [Int: Int] = [:]
        var shared: [Int: Set<Int>] = [:]
        for element in elements {
            for id in element.nodeIDs {
                let first = owner[id] ?? element.body
                owner[id] = min(first, element.body)
                if first != element.body { shared[id, default: [first]].insert(element.body) }
            }
        }
        guard !shared.isEmpty else { return self }
        struct Copy: Hashable { var node: Int, body: Int }
        var copies: [Copy: Int] = [:]
        var result = self
        var next = (nodes.map(\.id).max() ?? 0) + 1
        for node in nodes {
            guard let bodies = shared[node.id]?.sorted() else { continue }
            for body in bodies.dropFirst() {
                copies[Copy(node: node.id, body: body)] = next
                result.nodes.append(.init(id: next, x: node.x, y: node.y, z: node.z))
                next += 1
            }
        }
        for index in result.elements.indices {
            let body = result.elements[index].body
            result.elements[index].nodeIDs = result.elements[index].nodeIDs.map { copies[Copy(node: $0, body: body)] ?? $0 }
        }
        return result
    }
}

enum CalculiXInpWriterError: LocalizedError {
    case meshMissing(String)
    case unsupportedElementType(Int)
    case emptyMesh
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .meshMissing(let path):
            return L("Mesh file not found at \(path).")
        case .unsupportedElementType(let type):
            return L("Unsupported gmsh element type \(type) (expected tet 4/11 or hex 5).")
        case .emptyMesh:
            return L("Mesh contains no volume elements.")
        case .writeFailed(let detail):
            return L("Could not write CalculiX input: \(detail)")
        }
    }
}

/// Parses gmsh MSH2 and writes a CalculiX deck (elasticity, gravity, supports, surface loads).
struct CalculiXInpWriter {
    // SPOOLES factorization can exhaust a 24 GiB VM on a ~450k-node voxel mesh.
    // CalculiX's diagonal-scaled iterative solver avoids the direct factorization.
    // Calibration: 750,000 equations (250k nodes) were the safe limit on a
    // 24 GiB VM; the limit scales linearly with the VM's memory.
    static let defaultDirectSolverEquationLimit = 750_000
    static let calibrationMemoryGiB = 24.0

    /// Largest system the direct solver may factorize in the VM's memory.
    static func directSolverEquationLimit(memoryGiB: Double?) -> Int {
        guard let memoryGiB, memoryGiB > 0 else { return defaultDirectSolverEquationLimit }
        return Int((memoryGiB / calibrationMemoryGiB * Double(defaultDirectSolverEquationLimit)).rounded())
    }

    /// Meshes of single print lines are thin and full of gaps. Diagonal scaling hardly
    /// converges there (2.3 million equations: far from done after 8,200 iterations),
    /// Cholesky needed 2,492 iterations and 4.2 GB.
    static func staticStepKeyword(nodeCount: Int, equations: Int? = nil, memoryGiB: Double? = nil, resolvesPrintLines: Bool = false) -> String {
        guard (equations ?? 3 * nodeCount) >= directSolverEquationLimit(memoryGiB: memoryGiB) else { return "*STATIC" }
        return resolvesPrintLines ? "*STATIC, SOLVER=ITERATIVE CHOLESKY" : "*STATIC, SOLVER=ITERATIVE SCALING"
    }

    /// Fully integrated 8-node bricks lock in bending: a cantilever two voxels
    /// thick deflects 12 % too little (C3D8I: 0.6 %, real ccx run). C3D8I adds
    /// nine incompatible-mode DOFs per element (3N + 9E equations), so it is
    /// used only while that system still fits the direct solver.
    static func solveElementType(for mesh: CalculiXMeshData, memoryGiB: Double?, incompatibleModes: Bool = true) -> String {
        guard incompatibleModes, mesh.elementType == "C3D8" else { return mesh.elementType }
        return equationCount(elementType: "C3D8I", mesh: mesh) < directSolverEquationLimit(memoryGiB: memoryGiB)
            ? "C3D8I" : "C3D8"
    }

    static func equationCount(elementType: String, mesh: CalculiXMeshData) -> Int {
        3 * mesh.nodes.count + (elementType == "C3D8I" ? 9 * mesh.elements.count : 0)
    }

    /// Memory of the compute environment (GiB); nil uses the 24 GiB calibration.
    var solverMemoryGiB: Double?
    /// false keeps plain C3D8 (e.g. to compare with a full-integration reference).
    var usesIncompatibleModes = true
    /// Fraction of model height used as min-Z clamp / surface-node tolerance.
    var baseToleranceFraction: Double = 0.01
    /// Materials of single parts of an assembly (part number → material).
    var bodyMaterials: [Int: EngineeringMaterial] = [:]

    func writeJob(
        casePath: String,
        material: EngineeringMaterial,
        settings: FEMAnalysisSettings,
        stlPath: String?,
        meshFileName: String = "mesh.msh",
        jobFileName: String = "job.inp",
        onProgress: @escaping @Sendable (String, Double) -> Void = { _, _ in }
    ) throws -> URL {
        let caseURL = URL(fileURLWithPath: casePath)
        let mshURL = caseURL.appendingPathComponent(meshFileName)
        guard FileManager.default.fileExists(atPath: mshURL.path) else {
            throw CalculiXInpWriterError.meshMissing(mshURL.path)
        }
        onProgress(L("Reading volume mesh…"), 0.05)
        let mesh = FEMTet10.straightenFolded(try Self.parseMSH2(at: mshURL)).mesh
        onProgress(L("Volume mesh read (\(mesh.nodes.count) nodes, \(mesh.elements.count) elements)."), 0.22)
        let stlMesh: STLMesh?
        if let stlPath, FileManager.default.fileExists(atPath: stlPath) {
            stlMesh = try? STLAnalyzer().parseSTL(at: stlPath)
        } else {
            let geometry = caseURL.appendingPathComponent(CalculiXCaseBuilder.geometryFileName)
            stlMesh = try? STLAnalyzer().parseSTL(at: geometry.path)
        }
        onProgress(L("Preparing supports and loads…"), 0.28)
        return try writeJob(
            casePath: casePath,
            mesh: mesh,
            material: material,
            settings: settings,
            stlMesh: stlMesh,
            jobFileName: jobFileName,
            onProgress: onProgress
        )
    }

    func writeJob(
        casePath: String,
        mesh: CalculiXMeshData,
        material: EngineeringMaterial,
        settings: FEMAnalysisSettings,
        stlMesh: STLMesh?,
        jobFileName: String = "job.inp",
        onProgress: @escaping @Sendable (String, Double) -> Void = { _, _ in }
    ) throws -> URL {
        guard !mesh.nodes.isEmpty, !mesh.elements.isEmpty else {
            throw CalculiXInpWriterError.emptyMesh
        }

        let tolerances = Self.regionTolerances(mesh: mesh, elementSizeMillimetres: settings.elementSizeMillimetres)
        let tol = tolerances.base
        let looseRegionTol = tolerances.loose
        // Tetrahedra follow the CAD faces, so picks map to element faces.
        let surface: FEMConformingSurface? = settings.usesConformingMesh && mesh.elementType.hasPrefix("C3D") && mesh.elementType != "C3D8"
            ? FEMConformingSurface(mesh: mesh) : nil
        if surface == nil, !settings.bolts.isEmpty || !settings.bearings.isEmpty {
            throw CalculiXInpWriterError.writeFailed(L("Bolts and bearings need the conforming tetrahedral mesh. Choose it on the Mesh page and mesh again."))
        }
        // Load cases usually share their faces; each face is mapped once.
        var mappedRegions: [(region: FEMFaceRegion, nodes: [Int])] = []
        func regionNodes(_ region: FEMFaceRegion, stlMesh: STLMesh, exteriorNodes: Set<Int>?, progress: ((Double) -> Void)?) -> [Int] {
            var key = region
            key.id = Self.anyID
            if let known = mappedRegions.first(where: { $0.region == key }) { return known.nodes }
            var nodes: [Int] = []
            if let surface { nodes = Set(surface.faces(on: region, stlMesh: stlMesh).flatMap(\.nodes)).sorted() }
            if nodes.isEmpty {
                nodes = Self.regionNodeIDs(mesh: mesh, region: region, stlMesh: stlMesh, exteriorNodes: exteriorNodes,
                                           tolerances: tolerances, progress: progress)
            }
            mappedRegions.append((key, nodes))
            return nodes
        }

        let solvedCases = settings.solvedLoadCases
        var nextFreeNodeID = (mesh.nodes.map(\.id).max() ?? 0) + 1
        var knownExterior: Set<Int>?
        /// Supports and nodal loads of one load case. `prefix` keeps set names apart.
        func boundary(_ settings: FEMAnalysisSettings, prefix: String) throws -> CaseBoundary {
            let isModal = settings.analysisKind == .modal
            var fixedSets: [(name: String, nodeIDs: [Int], restraint: FEMSupportRestraint)] = []
            // Faces held only along their normal (conforming mesh).
            var slidingNormals: [Int: [SIMD3<Double>]] = [:]
            if settings.autoFixMinZ {
                // Pin the lowest band of EVERY connected FE island. Otherwise a jib that is
                // disconnected from the mast flies away and the solve goes singular.
                // Parts in contact support each other: only the lowest level is held.
                let islands = surface != nil && settings.contact.isEnabled ? [mesh.nodes] : Self.connectedNodeIslands(mesh: mesh)
                let band = surface == nil ? tol : settings.elementSizeMillimetres * 1e-4
                for (islandIndex, island) in islands.enumerated() {
                    guard let islandMinZ = island.map(\.z).min() else { continue }
                    let ids = island.filter { $0.z <= islandMinZ + band }.map(\.id).sorted()
                    guard !ids.isEmpty else { continue }
                    let name = prefix + (islandIndex == 0 ? "NfixedBase" : "NfixedIsland\(islandIndex + 1)")
                    fixedSets.append((name: name, nodeIDs: ids, restraint: .fixed))
                }
            }
            onProgress(L("Connected parts identified."), 0.36)

            let needsExterior = (stlMesh != nil && (!settings.surfaceSupports.isEmpty
                || !settings.surfaceLoads.isEmpty || !settings.surfaceMoments.isEmpty))
                || !settings.surfaceLoads.isEmpty
            let exteriorNodes: Set<Int>? = needsExterior ? knownExterior ?? FEMRegionNodeMapper.exteriorNodeIDs(in: mesh) : nil
            knownExterior = exteriorNodes ?? knownExterior
            onProgress(L("Exterior surface identified."), 0.43)

            if let stlMesh {
                for (index, support) in settings.surfaceSupports.enumerated() {
                    let ids = regionNodes(support.region, stlMesh: stlMesh, exteriorNodes: exteriorNodes) { fraction in
                        onProgress(L("Mapping support \(index + 1)/\(settings.surfaceSupports.count)…"),
                                   0.44 + (Double(index) + fraction) / Double(settings.surfaceSupports.count) * 0.08)
                    }
                    guard !ids.isEmpty else {
                        throw CalculiXInpWriterError.writeFailed(
                            L("Support “\(support.name)” matched no mesh nodes — remesh or pick again.")
                        )
                    }
                    if let surface, support.restraint == .fixedNormal {
                        for (node, normal) in FEMConformingSurface.nodalNormals(surface.faces(on: support.region, stlMesh: stlMesh)) {
                            slidingNormals[node, default: []].append(normal)
                        }
                        continue
                    }
                    fixedSets.append((name: "\(prefix)Nsupport\(index + 1)", nodeIDs: ids, restraint: support.restraint))
                }
            } else {
                for (index, support) in settings.surfaceSupports.enumerated() {
                    let ids = FEMRegionNodeMapper.nodeIDsNearRegionPlane(
                        mesh: mesh,
                        region: support.region,
                        toleranceMetres: looseRegionTol
                    )
                    guard !ids.isEmpty else {
                        throw CalculiXInpWriterError.writeFailed(
                            L("Support “\(support.name)” matched no mesh nodes — remesh or pick again.")
                        )
                    }
                    fixedSets.append((name: "\(prefix)Nsupport\(index + 1)", nodeIDs: ids, restraint: support.restraint))
                }
            }

            if let problem = settings.nonlinear.problem(material: material, kind: settings.analysisKind) {
                throw CalculiXInpWriterError.writeFailed(problem)
            }
            if let problem = settings.temperature.problem(material: material) {
                throw CalculiXInpWriterError.writeFailed(problem)
            }
            guard !fixedSets.isEmpty || !slidingNormals.isEmpty || !settings.bearings.isEmpty || isModal else {
                throw CalculiXInpWriterError.writeFailed(
                    L("No supports defined. Enable auto min-Z fix or pick a support face.")
                )
            }
            onProgress(L("Supports mapped; mapping loads…"), 0.53)

            var loadSets: [(name: String, nodeIDs: [Int], forcePerNode: (Double, Double, Double))] = []
            // Per-node forces of local-system loads and distributed moments.
            var distributedForces: [Int: SIMD3<Double>] = [:]
            var notes: [String] = []
            var rigidBodies: [RigidBodyCoupling] = []
            for (index, load) in settings.surfaceLoads.enumerated() where !isModal {
                let ids: [Int]
                if let radius = load.applicationRadiusMillimetres {
                    ids = FEMRegionNodeMapper.nodeIDsNearPoint(
                        mesh: mesh, region: load.region,
                        radiusMillimetres: radius, exteriorNodes: exteriorNodes
                    )
                } else if let stlMesh {
                    ids = regionNodes(load.region, stlMesh: stlMesh, exteriorNodes: exteriorNodes) { fraction in
                        onProgress(L("Mapping load \(index + 1)/\(settings.surfaceLoads.count)…"),
                                   0.54 + (Double(index) + fraction) / Double(settings.surfaceLoads.count) * 0.16)
                    }
                } else {
                    ids = FEMRegionNodeMapper.refineSurfaceLoadNodes(
                        FEMRegionNodeMapper.nodeIDsNearRegionPlane(
                            mesh: mesh,
                            region: load.region,
                            toleranceMetres: looseRegionTol
                        ),
                        mesh: mesh,
                        region: load.region,
                        toleranceMetres: looseRegionTol,
                        exteriorNodes: exteriorNodes
                    )
                }
                guard !ids.isEmpty else {
                    throw CalculiXInpWriterError.writeFailed(
                        L("Load “\(load.name)” matched no mesh nodes — remesh or pick again.")
                    )
                }
                if load.direction == .localSystem {
                    guard let system = settings.coordinateSystems.first(where: { $0.id == load.coordinateSystemID }) else {
                        throw CalculiXInpWriterError.writeFailed(L("Load “\(load.name)” refers to a coordinate system that no longer exists."))
                    }
                    let forces = FEMNodalLoadDistribution.localSystemForces(load: load, system: system, mesh: mesh, nodeIDs: ids)
                    distributedForces.merge(forces, uniquingKeysWith: +)
                    notes += Self.loadNote(load: load, system: system, forces: forces, mesh: mesh)
                    continue
                }
                // A curved face or several faces have no single normal: push each
                // node along its own surface normal instead of the averaged one.
                if load.region.isCurved || load.region.cadFaceCount > 1,
                   let forces = FEMNodalLoadDistribution.normalForces(load: load, mesh: mesh, nodeIDs: ids) {
                    distributedForces.merge(forces, uniquingKeysWith: +)
                    notes += Self.normalLoadNote(load: load, forces: forces, mesh: mesh)
                    continue
                }
                let total = load.forceVectorNewtons()
                if surface != nil {
                    // Quadratic faces carry a uniform load at their mid-side nodes.
                    let vector = SIMD3(total.0, total.1, total.2)
                    let shares = FEMNodalLoadDistribution.weights(mesh: mesh, nodeIDs: ids).weights
                    distributedForces.merge(shares.mapValues { vector * $0 }, uniquingKeysWith: +)
                    continue
                }
                let count = Double(ids.count)
                loadSets.append((
                    name: "\(prefix)Nload\(index + 1)",
                    nodeIDs: ids,
                    forcePerNode: (total.0 / count, total.1 / count, total.2 / count)
                ))
            }

            // Solid continuum elements have no rotational DOFs — approximate moments as force couples.
            for (index, moment) in settings.surfaceMoments.enumerated() where !isModal {
                let ids: [Int]
                if let stlMesh {
                    ids = regionNodes(moment.region, stlMesh: stlMesh, exteriorNodes: exteriorNodes) { fraction in
                        onProgress(L("Mapping moment \(index + 1)/\(settings.surfaceMoments.count)…"),
                                   0.70 + (Double(index) + fraction) / Double(settings.surfaceMoments.count) * 0.06)
                    }
                } else {
                    ids = FEMRegionNodeMapper.nodeIDsNearRegionPlane(
                        mesh: mesh,
                        region: moment.region,
                        toleranceMetres: looseRegionTol
                    )
                }
                guard ids.count >= 2 else {
                    throw CalculiXInpWriterError.writeFailed(
                        L("Moment “\(moment.name)” needs ≥2 mesh nodes — remesh or pick a larger face.")
                    )
                }
                if let application = moment.application {
                    guard let resolved = moment.resolvedAxis(in: settings.coordinateSystems) else {
                        throw CalculiXInpWriterError.writeFailed(L("Moment “\(moment.name)” has no valid axis or its coordinate system no longer exists."))
                    }
                    let originMetres = resolved.origin.map { $0 * FEMRegionNodeMapper.stlToMetres }
                    switch application {
                    case .distributed:
                        let forces = FEMNodalLoadDistribution.distributedMomentForces(
                            mesh: mesh, nodeIDs: ids, axis: resolved.axis,
                            originMetres: originMetres, magnitudeNewtonMetres: moment.magnitudeNewtonMetres)
                        guard !forces.isEmpty else {
                            throw CalculiXInpWriterError.writeFailed(L("Moment “\(moment.name)”: all picked nodes lie on its axis."))
                        }
                        distributedForces.merge(forces, uniquingKeysWith: +)
                        notes += Self.momentNote(moment: moment, axis: resolved.axis, originMetres: originMetres, forces: forces, mesh: mesh)
                    case .rigidCoupling:
                        let positions = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
                        let centre = FEMNodalLoadDistribution.centroid(of: ids, positions: positions)
                        // Reference node on the axis, level with the face.
                        let reference = originMetres.map { $0 + simd_dot(centre - $0, resolved.axis) * resolved.axis } ?? centre
                        let coupling = RigidBodyCoupling(name: "\(prefix)Nrigid\(index + 1)", nodeIDs: ids,
                                                         referenceNode: .init(id: nextFreeNodeID, x: reference.x, y: reference.y, z: reference.z),
                                                         rotationNode: .init(id: nextFreeNodeID + 1, x: reference.x, y: reference.y, z: reference.z),
                                                         moment: resolved.axis * moment.magnitudeNewtonMetres)
                        nextFreeNodeID += 2
                        rigidBodies.append(coupling)
                        let m = coupling.moment
                        notes.append(String(format: "** Moment “%@”: *RIGID BODY on %d nodes, REF NODE %d at (%.6g, %.6g, %.6g) m, ROT NODE %d, M = (%.6g, %.6g, %.6g) N·m",
                                            moment.name, ids.count, coupling.referenceNode.id, reference.x, reference.y, reference.z,
                                            coupling.rotationNode.id, m.x, m.y, m.z))
                    }
                    continue
                }
                let couples = Self.forceCouplePerNode(
                    mesh: mesh,
                    nodeIDs: ids,
                    axisX: moment.axisX,
                    axisY: moment.axisY,
                    axisZ: moment.axisZ,
                    magnitudeNewtonMetres: moment.magnitudeNewtonMetres
                )
                for (nodeOffset, force) in couples.enumerated() {
                    let nodeID = ids[nodeOffset]
                    guard abs(force.0) + abs(force.1) + abs(force.2) > 1e-18 else { continue }
                    loadSets.append((
                        name: "\(prefix)Nmoment\(index + 1)_\(nodeID)",
                        nodeIDs: [nodeID],
                        forcePerNode: force
                    ))
                }
            }

            return CaseBoundary(fixedSets: fixedSets, slidingNormals: slidingNormals, loadSets: loadSets,
                                distributedForces: distributedForces, rigidBodies: rigidBodies, notes: notes)
        }

        // The first case is the first step; every further one replaces the loads.
        let original = settings
        let settings = solvedCases.count > 1 ? settings.applying(solvedCases[0]) : settings.settingsOfSingleCase
        let isModal = settings.analysisKind == .modal
        let first = try boundary(settings, prefix: "")
        let fixedSets = first.fixedSets, slidingNormals = first.slidingNormals, loadSets = first.loadSets
        let distributedForces = first.distributedForces
        var notes = first.notes, rigidBodies = first.rigidBodies
        var nodalForces: [Int: SIMD3<Double>] = [:]
        var couplingNote: String?
        if let coupling = settings.cfdPressureLoad, !isModal {
            onProgress(L("Mapping CFD wall pressure…"), 0.74)
            let field: CFDWallPressureField
            do { field = try CFDPressureLoadMapper.readField(coupling) } catch {
                throw CalculiXInpWriterError.writeFailed(error.localizedDescription)
            }
            let mapped = CFDPressureLoadMapper.map(field, onto: mesh, maxDistanceMetres: coupling.maxDistanceMillimetres / 1000)
            guard mapped.mappedFaces > 0 else {
                throw CalculiXInpWriterError.writeFailed(L("No FEM surface face lies within \(coupling.maxDistanceMillimetres.formatted()) mm of the CFD wall. Check that both use the same geometry and units."))
            }
            nodalForces = mapped.nodalForces
            couplingNote = String(format: "** CFD wall pressure: %d faces mapped, %d skipped, resultant (%.6g, %.6g, %.6g) N",
                                  mapped.mappedFaces, mapped.skippedFaces, mapped.totalForce.x, mapped.totalForce.y, mapped.totalForce.z)
        }

        let sharedForces = nodalForces
        nodalForces.merge(distributedForces, uniquingKeysWith: +)
        var furtherSteps: [CaseStep] = []
        for (offset, loadCase) in solvedCases.dropFirst().enumerated() {
            let own = original.applying(loadCase)
            let conditions = try boundary(own, prefix: "C\(offset + 2)")
            var step = CaseStep(name: loadCase.name, gravityMagnitude: own.gravityMagnitude, loadSets: conditions.loadSets,
                                nodalForces: sharedForces.merging(conditions.distributedForces, uniquingKeysWith: +))
            // Holds of the model stay unless this case has its own.
            if !loadCase.hasSameSupports(as: solvedCases[0]) { step.fixedSets = conditions.fixedSets }
            if let rotation = own.rotation, rotation.revolutionsPerMinute != 0 {
                step.centrifugal = try FEMDeckAssemblyBuilder.centrifugalLine(rotation, systems: own.coordinateSystems)
            }
            for body in conditions.rigidBodies {
                // One rigid face can carry the moments of several cases.
                if let known = rigidBodies.first(where: { $0.nodeIDs == body.nodeIDs }) {
                    step.moments.append((known.rotationNode.id, body.moment))
                } else {
                    var idle = body
                    idle.moment = .zero
                    rigidBodies.append(idle)
                    step.moments.append((body.rotationNode.id, body.moment))
                }
            }
            notes += ["** Load case \(offset + 2): \(loadCase.name)"] + conditions.notes
            furtherSteps.append(step)
        }
        if let overlapping = rigidBodies.indices.first(where: { i in rigidBodies[..<i].contains { !Set($0.nodeIDs).isDisjoint(with: rigidBodies[i].nodeIDs) } }), !furtherSteps.isEmpty {
            throw CalculiXInpWriterError.writeFailed(L("Two rigidly coupled moment faces of different load cases overlap (\(rigidBodies[overlapping].name)). Distribute the moment instead, or solve the cases one by one."))
        }
        // A node cannot be both clamped and a dependent node of a rigid body.
        let clamped = Set(fixedSets.flatMap(\.nodeIDs) + furtherSteps.flatMap { ($0.fixedSets ?? []).flatMap(\.nodeIDs) })
        for index in rigidBodies.indices {
            rigidBodies[index].nodeIDs.removeAll(where: clamped.contains)
            guard !rigidBodies[index].nodeIDs.isEmpty else {
                throw CalculiXInpWriterError.writeFailed(L("A rigidly coupled moment face lies entirely on a support."))
            }
        }
        var assembly = FEMDeckAssembly()
        if let surface {
            var builder = FEMDeckAssemblyBuilder(mesh: mesh, surface: surface, settings: settings, material: material,
                                                 bodyMaterials: bodyMaterials, stlMesh: stlMesh, clamped: clamped, nextNode: nextFreeNodeID)
            assembly = try builder.build()
            let sliding = FEMDeckAssemblyBuilder.normalConstraints(slidingNormals, excluding: clamped.union(rigidBodies.flatMap(\.nodeIDs)))
            assembly.fixedDOFs += sliding.fixed
            assembly.equations += sliding.equations
        } else {
            assembly.bodyMaterials = bodyMaterials
            if settings.temperature.isEnabled, settings.analysisKind == .staticLinear { assembly.temperature = settings.temperature }
            if !isModal, let rotation = settings.rotation, rotation.revolutionsPerMinute != 0 {
                assembly.centrifugal = try FEMDeckAssemblyBuilder.centrifugalLine(rotation, systems: settings.coordinateSystems)
            }
        }
        notes += assembly.notes
        // Modal and buckling analyses use the stiffness at operating temperature.
        let deckMaterial = settings.analysisKind == .staticLinear ? material : settings.temperature.effectiveMaterial(material)
        if settings.analysisKind != .staticLinear {
            assembly.bodyMaterials = assembly.bodyMaterials.mapValues { settings.temperature.effectiveMaterial($0, usesTable: false) }
        }
        onProgress(L("Writing CalculiX nodes and elements…"), 0.76)

        let step: Step = isModal
            // A lower bound on *FREQUENCY only filters what CalculiX has solved,
            // so the six rigid-body modes are requested on top and left out when reading.
            ? .frequency(modes: max(1, settings.modalModeCount) + (fixedSets.isEmpty && settings.modalExcludeRigidBodyModes ? 6 : 0))
            : settings.analysisKind == .buckling ? .buckling(modes: max(1, settings.nonlinear.bucklingModeCount))
            : settings.nonlinear.isNonlinear ? .staticNonlinear : .staticLinear
        var text = Self.inpContents(
            mesh: mesh,
            material: deckMaterial,
            gravityMagnitude: isModal ? 0 : settings.gravityMagnitude,
            fixedSets: fixedSets,
            loadSets: loadSets,
            nodalForces: nodalForces,
            rigidBodies: rigidBodies,
            step: step,
            nonlinear: settings.nonlinear,
            memoryGiB: solverMemoryGiB,
            incompatibleModes: usesIncompatibleModes,
            resolvesPrintLines: settings.resolvesPrintLines,
            assembly: assembly,
            furtherSteps: furtherSteps,
            onProgress: { fraction in
                onProgress(L("Writing CalculiX nodes and elements…"), 0.76 + fraction * 0.17)
            }
        )
        if let couplingNote { notes.insert(couplingNote, at: 0) }
        if !notes.isEmpty { text = notes.joined(separator: "\n") + "\n" + text }
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(jobFileName)
        do {
            onProgress(L("Saving job.inp…"), 0.94)
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FEMSolvedCases.write(solvedCases, casePath: casePath)
            let record = URL(fileURLWithPath: casePath).appendingPathComponent(FEMCouplingRecord.fileName)
            if assembly.record == .init() {
                try? FileManager.default.removeItem(at: record)
            } else {
                try JSONEncoder().encode(assembly.record).write(to: record, options: .atomic)
            }
        } catch {
            throw CalculiXInpWriterError.writeFailed(error.localizedDescription)
        }
        onProgress(L("CalculiX job.inp ready."), 1)
        return url
    }

    static let anyID = UUID(uuid: UUID_NULL)

    typealias FixedSet = (name: String, nodeIDs: [Int], restraint: FEMSupportRestraint)
    typealias LoadSet = (name: String, nodeIDs: [Int], forcePerNode: (Double, Double, Double))

    struct CaseBoundary {
        var fixedSets: [FixedSet]
        var slidingNormals: [Int: [SIMD3<Double>]]
        var loadSets: [LoadSet]
        var distributedForces: [Int: SIMD3<Double>]
        var rigidBodies: [RigidBodyCoupling]
        var notes: [String]
    }

    /// A second or later load case of a linear static deck.
    struct CaseStep {
        var name: String
        var gravityMagnitude: Double
        var loadSets: [LoadSet]
        var nodalForces: [Int: SIMD3<Double>]
        var moments: [(node: Int, value: SIMD3<Double>)] = []
        var centrifugal: String?
        /// Nil keeps the supports of the model.
        var fixedSets: [FixedSet]?
    }

    struct RegionTolerances: Sendable {
        /// Min-Z clamp band.
        var base: Double
        /// Face-pick band (just under one voxel cell on hex meshes).
        var tight: Double
        /// Fallback band for tet meshes and picks that find too few nodes.
        var loose: Double
    }

    static func regionTolerances(mesh: CalculiXMeshData, elementSizeMillimetres: Double) -> RegionTolerances {
        let zs = mesh.nodes.map(\.z)
        let height = max((zs.max() ?? 0) - (zs.min() ?? 0), 1e-9)
        // Voxel meshes need a looser band than CAD face picks (element-sized stair-steps).
        // Pin at least ~3–4 voxel layers so the keel is actually constrained.
        let elementBand = max(elementSizeMillimetres, STLMeshPrep.minCellMillimetres) / 1000.0 * 3.0
        let base = max(height * 0.035, elementBand, 1e-5)
        // Voxel skins lie within about half a cell of the picked CAD face, so a band
        // just under one cell catches the face without reaching along the side
        // walls (a wide band clamps or loads a thick slice of the part).
        let loose = max(base * 2.5, 0.004)
        guard let cell = voxelCellMetres(mesh) else { return RegionTolerances(base: base, tight: loose, loose: loose) }
        // Cells as small as a print line: faces were picked on the averaged part,
        // whose surface lies up to half of its own cell beside the lines.
        let picked = min(elementSizeMillimetres, 1.5) / 1000 * 0.6
        return RegionTolerances(base: base, tight: cell < 0.7 * elementSizeMillimetres / 1000 ? max(cell * 0.95, picked) : cell * 0.95, loose: loose)
    }

    /// Mesh nodes of a picked face: tight band first, loose band when it finds fewer than four.
    static func regionNodeIDs(mesh: CalculiXMeshData, region: FEMFaceRegion, stlMesh: STLMesh, exteriorNodes: Set<Int>?,
                              tolerances: RegionTolerances, progress: ((Double) -> Void)? = nil) -> [Int] {
        let tight = FEMRegionNodeMapper.nodeIDs(mesh: mesh, region: region, stlMesh: stlMesh, toleranceMetres: tolerances.tight,
                                                exteriorNodes: exteriorNodes, onTriangleProgress: progress)
        guard tight.count < 4, tolerances.tight < tolerances.loose else { return tight }
        return FEMRegionNodeMapper.nodeIDs(mesh: mesh, region: region, stlMesh: stlMesh, toleranceMetres: tolerances.loose,
                                           exteriorNodes: exteriorNodes, onTriangleProgress: nil)
    }

    /// Edge length of a voxel hex mesh (largest of the three cell edges), nil for other meshes.
    static func voxelCellMetres(_ mesh: CalculiXMeshData) -> Double? {
        guard mesh.elementType == "C3D8", let first = mesh.elements.first, first.nodeIDs.count == 8 else { return nil }
        let ids = Set(first.nodeIDs)
        var positions: [Int: SIMD3<Double>] = [:]
        for node in mesh.nodes where ids.contains(node.id) { positions[node.id] = SIMD3(node.x, node.y, node.z) }
        guard let p0 = positions[first.nodeIDs[0]], let p1 = positions[first.nodeIDs[1]],
              let p3 = positions[first.nodeIDs[3]], let p4 = positions[first.nodeIDs[4]] else { return nil }
        let edge = max(simd_distance(p0, p1), simd_distance(p0, p3), simd_distance(p0, p4))
        return edge > 0 ? edge : nil
    }

    /// Distribute a surface moment as nodal forces on continuum solids (no rotational DOFs).
    /// F_i = (M / Σ|r_⊥|²) · (â × r_⊥) so Σ(r × F) ≈ M â.
    static func forceCouplePerNode(
        mesh: CalculiXMeshData,
        nodeIDs: [Int],
        axisX: Double,
        axisY: Double,
        axisZ: Double,
        magnitudeNewtonMetres: Double
    ) -> [(Double, Double, Double)] {
        let axisLen = sqrt(axisX * axisX + axisY * axisY + axisZ * axisZ)
        guard axisLen > 1e-12, abs(magnitudeNewtonMetres) > 1e-18 else {
            return Array(repeating: (0, 0, 0), count: nodeIDs.count)
        }
        let ax = axisX / axisLen
        let ay = axisY / axisLen
        let az = axisZ / axisLen

        let nodeByID = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, $0) })
        var positions: [(Double, Double, Double)] = []
        positions.reserveCapacity(nodeIDs.count)
        for id in nodeIDs {
            guard let n = nodeByID[id] else {
                positions.append((0, 0, 0))
                continue
            }
            positions.append((n.x, n.y, n.z))
        }
        let cx = positions.map(\.0).reduce(0, +) / Double(max(positions.count, 1))
        let cy = positions.map(\.1).reduce(0, +) / Double(max(positions.count, 1))
        let cz = positions.map(\.2).reduce(0, +) / Double(max(positions.count, 1))

        var rPerp: [(Double, Double, Double)] = []
        rPerp.reserveCapacity(positions.count)
        var sumR2 = 0.0
        for p in positions {
            let rx = p.0 - cx
            let ry = p.1 - cy
            let rz = p.2 - cz
            let along = rx * ax + ry * ay + rz * az
            let px = rx - along * ax
            let py = ry - along * ay
            let pz = rz - along * az
            rPerp.append((px, py, pz))
            sumR2 += px * px + py * py + pz * pz
        }
        guard sumR2 > 1e-18 else {
            return Array(repeating: (0, 0, 0), count: nodeIDs.count)
        }
        let scale = magnitudeNewtonMetres / sumR2
        return rPerp.map { r in
            let fx = scale * (ay * r.2 - az * r.1)
            let fy = scale * (az * r.0 - ax * r.2)
            let fz = scale * (ax * r.1 - ay * r.0)
            return (fx, fy, fz)
        }
    }

    /// `*RIGID BODY` for a moment: the face nodes follow the reference node;
    /// the rotation node's DOFs 1–3 carry the moment.
    struct RigidBodyCoupling: Equatable, Sendable {
        var name: String
        var nodeIDs: [Int]
        var referenceNode: CalculiXMeshData.Node
        var rotationNode: CalculiXMeshData.Node
        /// Moment vector [N·m], global axes.
        var moment: SIMD3<Double>
    }

    /// Comment lines that state what a local-system load became, checked
    /// against the nodal forces actually written.
    static func loadNote(load: FEMSurfaceLoad, system: FEMCoordinateSystem, forces: [Int: SIMD3<Double>],
                         mesh: CalculiXMeshData) -> [String] {
        let o = system.origin * FEMRegionNodeMapper.stlToMetres
        let z = system.basis.z
        let result = FEMNodalLoadDistribution.resultant(forces, mesh: mesh, about: o)
        let c = load.localDirection
        let names = system.kind.axisNames
        return [
            String(format: "** Load “%@”: %@ system “%@”, origin (%.6g, %.6g, %.6g) m, axis (%.6f, %.6f, %.6f)",
                   load.name, system.kind.rawValue, system.name, o.x, o.y, o.z, z.x, z.y, z.z),
            String(format: "**   direction %@=%.4g %@=%.4g %@=%.4g, |F| = %.6g N on %d nodes; resultant F = (%.6g, %.6g, %.6g) N, moment about the system axis = %.6g N·m",
                   names[0], c.x, names[1], c.y, names[2], c.z, load.totalForceNewtons, forces.count,
                   result.force.x, result.force.y, result.force.z, simd_dot(result.moment, z))
        ]
    }

    static func normalLoadNote(load: FEMSurfaceLoad, forces: [Int: SIMD3<Double>], mesh: CalculiXMeshData) -> [String] {
        let result = FEMNodalLoadDistribution.resultant(forces, mesh: mesh, about: .zero)
        let sum = forces.values.reduce(0) { $0 + simd_length($1) }
        return [String(format: "** Load “%@”: %@ along the local surface normal of each node (%d nodes), Σ|F| = %.6g N, resultant F = (%.6g, %.6g, %.6g) N",
                       load.name, load.magnitudeKind == .pressurePascals ? "pressure" : "force", forces.count, sum,
                       result.force.x, result.force.y, result.force.z)]
    }

    static func momentNote(moment: FEMSurfaceMoment, axis: SIMD3<Double>, originMetres: SIMD3<Double>?,
                           forces: [Int: SIMD3<Double>], mesh: CalculiXMeshData) -> [String] {
        let positions = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        let o = originMetres ?? FEMNodalLoadDistribution.centroid(of: Array(forces.keys), positions: positions)
        let result = FEMNodalLoadDistribution.resultant(forces, mesh: mesh, about: o)
        return [String(format: "** Moment “%@”: distributed traction on %d nodes about axis (%.6f, %.6f, %.6f) through (%.6g, %.6g, %.6g) m; M_axis = %.6g N·m (requested %.6g), resultant F = (%.3g, %.3g, %.3g) N",
                       moment.name, forces.count, axis.x, axis.y, axis.z, o.x, o.y, o.z,
                       simd_dot(result.moment, axis), moment.magnitudeNewtonMetres,
                       result.force.x, result.force.y, result.force.z)]
    }

    enum Step: Equatable, Sendable {
        case staticLinear
        /// The lowest eigenfrequencies.
        case frequency(modes: Int)
        /// Load ramped in increments with equilibrium iterations.
        case staticNonlinear
        /// Factors by which the loads must grow until the part buckles.
        case buckling(modes: Int)
    }

    /// Modes below this are treated as rigid-body motion of an unsupported part.
    static let rigidBodyCutoffHz = 1.0

    static func inpContents(
        mesh: CalculiXMeshData,
        material: EngineeringMaterial,
        gravityMagnitude: Double,
        fixedSets: [(name: String, nodeIDs: [Int], restraint: FEMSupportRestraint)],
        loadSets: [(name: String, nodeIDs: [Int], forcePerNode: (Double, Double, Double))] = [],
        nodalForces: [Int: SIMD3<Double>] = [:],
        rigidBodies: [RigidBodyCoupling] = [],
        step: Step = .staticLinear,
        nonlinear: FEMNonlinearSettings = .init(),
        memoryGiB: Double? = nil,
        incompatibleModes: Bool = true,
        resolvesPrintLines: Bool = false,
        assembly: FEMDeckAssembly = .init(),
        furtherSteps: [CaseStep] = [],
        onProgress: (Double) -> Void = { _ in }
    ) -> String {
        var lines: [String] = []
        lines.reserveCapacity(mesh.nodes.count + mesh.elements.count + 256)
        lines.append("** Kernfield CalculiX input (generated)")
        lines.append("** Material: \(material.name)")
        lines.append("** Units: m, N, Pa, kg, s")
        lines.append("*HEADING")
        lines.append("Kernfield FEM — \(material.name)")
        lines.append(assembly.temperature == nil ? "*NODE" : "*NODE, NSET=Nall")
        let sortedNodes = mesh.nodes.indices.dropFirst().allSatisfy { mesh.nodes[$0 - 1].id <= mesh.nodes[$0].id }
            ? mesh.nodes : mesh.nodes.sorted(by: { $0.id < $1.id })
        for (index, node) in sortedNodes.enumerated() {
            lines.append(String(format: "%d, %.8g, %.8g, %.8g", node.id, node.x, node.y, node.z))
            if index.isMultiple(of: 8192) {
                onProgress(Double(index) / Double(max(mesh.nodes.count, 1)) * 0.5)
            }
        }
        // Reference and rotation nodes of rigid couplings belong to no element.
        for body in rigidBodies {
            for node in [body.referenceNode, body.rotationNode] {
                lines.append(String(format: "%d, %.8g, %.8g, %.8g", node.id, node.x, node.y, node.z))
            }
        }
        if !assembly.auxiliaryNodes.isEmpty {
            lines.append("*NODE, NSET=Nauxiliary")
            for node in assembly.auxiliaryNodes { lines.append(String(format: "%d, %.8g, %.8g, %.8g", node.id, node.x, node.y, node.z)) }
        }
        let solveElementType = Self.solveElementType(for: mesh, memoryGiB: memoryGiB, incompatibleModes: incompatibleModes)
        let bodies = Set(mesh.elements.map(\.body)).sorted()
        let hasBodies = bodies.count > 1
        if !hasBodies { lines.append("*ELEMENT, TYPE=\(solveElementType), ELSET=Eall") }
        let sortedElements = mesh.elements.indices.dropFirst().allSatisfy { mesh.elements[$0 - 1].id <= mesh.elements[$0].id }
            ? mesh.elements : mesh.elements.sorted(by: { $0.id < $1.id })
        var openBody: Int?
        for (index, element) in sortedElements.enumerated() {
            if hasBodies, element.body != openBody {
                lines.append("*ELEMENT, TYPE=\(solveElementType), ELSET=Epart\(element.body)")
                openBody = element.body
            }
            let ids = element.nodeIDs.map(String.init).joined(separator: ", ")
            lines.append("\(element.id), \(ids)")
            if index.isMultiple(of: 8192) {
                onProgress(0.5 + Double(index) / Double(max(mesh.elements.count, 1)) * 0.5)
            }
        }
        if hasBodies {
            lines.append("*ELSET, ELSET=Eall")
            lines += bodies.map { "Epart\($0)" }
        }
        onProgress(1)

        for set in fixedSets {
            lines.append("*NSET, NSET=\(set.name)")
            lines.append(contentsOf: chunkedCSV(set.nodeIDs, perLine: 16))
        }
        for set in loadSets + furtherSteps.flatMap(\.loadSets) {
            lines.append("*NSET, NSET=\(set.name)")
            lines.append(contentsOf: chunkedCSV(set.nodeIDs, perLine: 16))
        }
        for set in furtherSteps.flatMap({ $0.fixedSets ?? [] }) {
            lines.append("*NSET, NSET=\(set.name)")
            lines.append(contentsOf: chunkedCSV(set.nodeIDs, perLine: 16))
        }
        for body in rigidBodies {
            lines.append("*NSET, NSET=\(body.name)")
            lines.append(contentsOf: chunkedCSV(body.nodeIDs.sorted(), perLine: 16))
        }

        // Modal and buckling analyses linearise about the elastic state.
        let isPlastic = step == .staticNonlinear && nonlinear.plasticity
        if hasBodies {
            for (index, body) in bodies.enumerated() {
                let own = assembly.bodyMaterials[body]
                lines += FEMMaterialCards.lines(material: own ?? material, settings: nonlinear, plastic: isPlastic, temperature: assembly.temperature,
                                                usesTable: own == nil, elementSet: "Epart\(body)", number: index + 1)
            }
        } else {
            lines += FEMMaterialCards.lines(material: material, settings: nonlinear, plastic: isPlastic, temperature: assembly.temperature)
        }
        lines += assembly.modelLines(firstElement: (sortedElements.last?.id ?? 0) + 1)
        for body in rigidBodies {
            lines.append("*RIGID BODY, NSET=\(body.name), REF NODE=\(body.referenceNode.id), ROT NODE=\(body.rotationNode.id)")
        }

        if !fixedSets.isEmpty || !assembly.fixedDOFs.isEmpty { lines.append("*BOUNDARY") }
        for item in assembly.fixedDOFs { lines.append("\(item.node), \(item.dof), \(item.dof)") }
        for set in fixedSets {
            switch set.restraint {
            case .fixed:
                lines.append("\(set.name), 1, 3")
            case .fixedNormal:
                // Approximate: fix all DOF for v0 when only normal was requested on coarse STL patches.
                lines.append("\(set.name), 1, 3")
            }
        }

        lines += assembly.initialTemperatureLines
        let staticKeyword = Self.staticStepKeyword(
            nodeCount: mesh.nodes.count,
            equations: Self.equationCount(elementType: solveElementType, mesh: mesh),
            memoryGiB: memoryGiB,
            resolvesPrintLines: resolvesPrintLines
        )
        let isStatic = step == .staticLinear || step == .staticNonlinear
        let isIncremental = isStatic && (step == .staticNonlinear || assembly.isIncremental)
        if isStatic { lines += assembly.preloadStepLines(staticKeyword: staticKeyword) }
        // A fixed bolt length only acts in a geometrically nonlinear step.
        let isLarge = step == .staticNonlinear || (isStatic && !assembly.preloads.isEmpty)
        lines.append(isLarge ? "*STEP, NLGEOM, INC=500" : isIncremental ? "*STEP, INC=500" : "*STEP")
        if case .frequency(let modes) = step {
            lines.append("*FREQUENCY")
            lines.append("\(modes)")
            lines.append("*NODE FILE")
            lines.append("U")
            lines.append("*END STEP")
            lines.append("")
            return lines.joined(separator: "\n")
        }
        if case .buckling(let modes) = step {
            lines.append("*BUCKLE")
            lines.append("\(modes)")
        } else {
            lines.append(staticKeyword)
            // First increment, full load, smallest and largest increment.
            if step == .staticNonlinear { lines.append("0.1, 1., 1e-6, 0.25") }
            else if isIncremental { lines.append("1., 1., 1e-6, 1.") }
            lines += assembly.lockPreloadLines
            lines += assembly.temperatureLines(operating: true)
        }
        if let centrifugal = assembly.centrifugal { lines += ["*DLOAD", centrifugal] }
        if abs(gravityMagnitude) > 1e-12 {
            lines.append("*DLOAD")
            lines.append(String(format: "Eall, GRAV, %.8g, 0., 0., -1.", abs(gravityMagnitude)))
        }
        if !rigidBodies.isEmpty {
            // DOFs 1–3 of a rotation node are the rigid body's rotations: a
            // force there is a moment [N·m] about the global x, y, z axes.
            lines.append("*CLOAD")
            for body in rigidBodies {
                for (dof, value) in [(1, body.moment.x), (2, body.moment.y), (3, body.moment.z)] where abs(value) > 1e-18 {
                    lines.append(String(format: "%d, %d, %.8g", body.rotationNode.id, dof, value))
                }
            }
        }
        if !nodalForces.isEmpty {
            // Node by node: mapped CFD wall pressure, loads in local
            // coordinate systems and distributed moments.
            lines.append("*CLOAD")
            for (node, force) in nodalForces.sorted(by: { $0.key < $1.key }) {
                for (dof, value) in [(1, force.x), (2, force.y), (3, force.z)] where abs(value) > 1e-18 {
                    lines.append(String(format: "%d, %d, %.8g", node, dof, value))
                }
            }
        }
        if !loadSets.isEmpty {
            lines.append("*CLOAD")
            for set in loadSets {
                let f = set.forcePerNode
                if abs(f.0) > 1e-18 {
                    lines.append(String(format: "%@, 1, %.8g", set.name, f.0))
                }
                if abs(f.1) > 1e-18 {
                    lines.append(String(format: "%@, 2, %.8g", set.name, f.1))
                }
                if abs(f.2) > 1e-18 {
                    lines.append(String(format: "%@, 3, %.8g", set.name, f.2))
                }
            }
        }
        lines.append("*NODE FILE")
        lines.append("U")
        if case .buckling = step {} else {
            lines.append("*EL FILE")
            lines.append(isPlastic ? "S, E, PEEQ" : "S, E")
            if assembly.hasOpenContact { lines += ["*CONTACT FILE", "CDIS, CSTR"] }
            if !assembly.springs.isEmpty { lines += ["*NODE PRINT, NSET=Kfaux", "U"] }
        }
        lines.append("*END STEP")
        var hasOwnSupports = false
        for further in furtherSteps {
            lines += Self.stepLines(further, staticKeyword: staticKeyword, modelSupports: fixedSets, modelDOFs: assembly.fixedDOFs,
                                    restoresSupports: hasOwnSupports)
            hasOwnSupports = further.fixedSets != nil
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// One further load case. OP=NEW drops every load of the step before; in a linear
    /// analysis the result is then exactly that of the case alone.
    static func stepLines(_ step: CaseStep, staticKeyword: String, modelSupports: [FixedSet], modelDOFs: [(node: Int, dof: Int)],
                          restoresSupports: Bool) -> [String] {
        var lines = ["** \(step.name)", "*STEP", staticKeyword]
        if step.fixedSets != nil || restoresSupports {
            lines.append("*BOUNDARY, OP=NEW")
            lines += modelDOFs.map { "\($0.node), \($0.dof), \($0.dof)" }
            lines += (step.fixedSets ?? modelSupports).map { "\($0.name), 1, 3" }
        }
        lines.append("*DLOAD, OP=NEW")
        lines.append(String(format: "Eall, GRAV, %.8g, 0., 0., -1.", abs(step.gravityMagnitude)))
        if let centrifugal = step.centrifugal { lines += ["*DLOAD", centrifugal] }
        lines.append("*CLOAD, OP=NEW")
        let empty = lines.count
        func add(_ target: String, _ force: SIMD3<Double>) {
            for dof in 0..<3 where abs(force[dof]) > 1e-18 { lines.append(String(format: "%@, %d, %.8g", target, dof + 1, force[dof])) }
        }
        for moment in step.moments { add("\(moment.node)", moment.value) }
        for (node, force) in step.nodalForces.sorted(by: { $0.key < $1.key }) { add("\(node)", force) }
        for set in step.loadSets { add(set.name, SIMD3(set.forcePerNode.0, set.forcePerNode.1, set.forcePerNode.2)) }
        // Without a load the card still needs a line to clear the old ones.
        if lines.count == empty, let node = modelSupports.first?.nodeIDs.first ?? modelDOFs.first?.node { lines.append("\(node), 1, 0.") }
        return lines + ["*NODE FILE", "U", "*EL FILE", "S, E", "*END STEP"]
    }

    /// Backward-compatible helper used by older unit tests.
    static func inpContents(
        mesh: CalculiXMeshData,
        material: EngineeringMaterial,
        gravityMagnitude: Double,
        fixedNodeIDs: [Int]
    ) -> String {
        inpContents(
            mesh: mesh,
            material: material,
            gravityMagnitude: gravityMagnitude,
            fixedSets: [(name: "Nfixed", nodeIDs: fixedNodeIDs, restraint: .fixed)],
            loadSets: []
        )
    }

    static func parseMSH2(at url: URL) throws -> CalculiXMeshData {
        let text = try String(contentsOf: url, encoding: .utf8)
        return try parseMSH2(text)
    }

    static func parseMSH2(_ text: String) throws -> CalculiXMeshData {
        let lines = text.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }
        var index = 0

        func advance() { index += 1 }
        func current() -> String? { index < lines.count ? lines[index] : nil }

        var nodes: [CalculiXMeshData.Node] = []
        var elements: [CalculiXMeshData.Element] = []
        var elementTypeName = "C3D4"

        while let line = current() {
            if line == "$Nodes" {
                advance()
                guard let countLine = current(), let count = Int(countLine) else {
                    throw CalculiXInpWriterError.writeFailed(L("Invalid $Nodes block."))
                }
                advance()
                for _ in 0..<count {
                    guard let row = current() else { break }
                    let parts = row.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                    guard parts.count >= 4,
                          let id = Int(parts[0]),
                          let x = Double(parts[1]),
                          let y = Double(parts[2]),
                          let z = Double(parts[3]) else {
                        throw CalculiXInpWriterError.writeFailed(L("Invalid node line: \(row)"))
                    }
                    nodes.append(.init(id: id, x: x, y: y, z: z))
                    advance()
                }
                if current() == "$EndNodes" { advance() }
                continue
            }

            if line == "$Elements" {
                advance()
                guard let countLine = current(), let count = Int(countLine) else {
                    throw CalculiXInpWriterError.writeFailed(L("Invalid $Elements block."))
                }
                advance()
                for _ in 0..<count {
                    guard let row = current() else { break }
                    let parts = row.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                    guard parts.count >= 3,
                          let id = Int(parts[0]),
                          let type = Int(parts[1]),
                          let tagCount = Int(parts[2]) else {
                        throw CalculiXInpWriterError.writeFailed(L("Invalid element line: \(row)"))
                    }
                    let nodeStart = 3 + tagCount
                    // First tag: physical group, the part number of a tetrahedral mesh.
                    let body = tagCount > 0 && parts.count > 3 ? max(Int(parts[3]) ?? 1, 1) : 1
                    let nodeIDs = parts.dropFirst(nodeStart).compactMap(Int.init)
                    if type == 4 {
                        guard nodeIDs.count >= 4 else {
                            throw CalculiXInpWriterError.writeFailed(L("Tet4 missing nodes: \(row)"))
                        }
                        elementTypeName = "C3D4"
                        elements.append(.init(id: id, nodeIDs: Array(nodeIDs.prefix(4)), body: body))
                    } else if type == 5 {
                        guard nodeIDs.count >= 8 else {
                            throw CalculiXInpWriterError.writeFailed(L("Hex8 missing nodes: \(row)"))
                        }
                        elementTypeName = "C3D8"
                        elements.append(.init(id: id, nodeIDs: Array(nodeIDs.prefix(8)), body: body))
                    } else if type == 11 {
                        guard nodeIDs.count >= 10 else {
                            throw CalculiXInpWriterError.writeFailed(L("Tet10 missing nodes: \(row)"))
                        }
                        elementTypeName = "C3D10"
                        // Gmsh orders the last two mid-side nodes (3-4, 2-4)
                        // the other way round than CalculiX (2-4, 3-4); Gmsh's
                        // own INP export swaps them the same way.
                        var ordered = Array(nodeIDs.prefix(10))
                        ordered.swapAt(8, 9)
                        elements.append(.init(id: id, nodeIDs: ordered, body: body))
                    }
                    advance()
                }
                if current() == "$EndElements" { advance() }
                continue
            }

            advance()
        }

        guard !elements.isEmpty else { throw CalculiXInpWriterError.emptyMesh }
        let mesh = CalculiXMeshData(nodes: nodes, elements: elements, elementType: elementTypeName)
        // The cells of a printed part differ in density but are one piece.
        return elementTypeName == "C3D8" ? mesh : mesh.separatingBodies()
    }

    private static func chunkedCSV(_ values: [Int], perLine: Int) -> [String] {
        stride(from: 0, to: values.count, by: perLine).map { start in
            let slice = values[start..<min(start + perLine, values.count)]
            return slice.map(String.init).joined(separator: ", ")
        }
    }

    /// Node islands connected through shared elements (floating FE parts).
    private static func connectedNodeIslands(mesh: CalculiXMeshData) -> [[CalculiXMeshData.Node]] {
        // Union each element's nodes with its first node. A full neighbor graph
        // stores up to 28 edges per hex and dominates memory on large voxel meshes.
        let indices = Dictionary(uniqueKeysWithValues: mesh.nodes.enumerated().map { ($0.element.id, $0.offset) })
        var parent = Array(mesh.nodes.indices)
        var size = Array(repeating: 1, count: mesh.nodes.count)
        func root(_ index: Int) -> Int {
            var current = index
            while parent[current] != current {
                parent[current] = parent[parent[current]]
                current = parent[current]
            }
            return current
        }
        for element in mesh.elements {
            guard let firstID = element.nodeIDs.first, let first = indices[firstID] else { continue }
            for id in element.nodeIDs.dropFirst() {
                guard let other = indices[id] else { continue }
                var a = root(first)
                var b = root(other)
                if a == b { continue }
                if size[a] < size[b] { swap(&a, &b) }
                parent[b] = a
                size[a] += size[b]
            }
        }
        var groups: [Int: [CalculiXMeshData.Node]] = [:]
        for (index, node) in mesh.nodes.enumerated() {
            groups[root(index), default: []].append(node)
        }
        // Largest first so NfixedBase is the main body.
        return groups.values.sorted { $0.count > $1.count }
    }
}
