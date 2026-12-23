//
//  FEMCouplingResults.swift
//  Kernfield - Open Engineering Workbench
//
//  Bolt forces, bearing reactions and contact pressures of a solved case.
//

import Foundation
import simd

struct FEMBoltResult: Equatable, Sendable, Identifiable {
    var id: UUID
    /// After tightening and under the working load [N].
    var assemblyForce: Double
    var workingForce: Double
    var additionalForce: Double { workingForce - assemblyForce }
    /// Tensile stress in the thread under load [MPa].
    func stress(_ bolt: FEMBolt) -> Double { workingForce / bolt.thread.stressArea }
    /// Yield safety without the torsion that remains from tightening.
    func safetyFactor(_ bolt: FEMBolt) -> Double {
        let proof = bolt.boltClass.proofStress(diameter: bolt.thread.diameter)
        return stress(bolt) > 0 ? proof / stress(bolt) : .infinity
    }
}

struct FEMBearingResult: Equatable, Sendable, Identifiable {
    var id: UUID
    /// Force of the part on the bearing [N], two radial directions and axial.
    var radial: SIMD2<Double>
    var axial: Double
    /// [N·m]
    var tilt: SIMD2<Double>
    var torque: Double
    var radialForce: Double { simd_length(radial) }
}

struct FEMContactResult: Equatable, Sendable, Identifiable {
    var id: String { "\(bodyA)-\(bodyB)" }
    var bodyA: Int
    var bodyB: Int
    /// [Pa]
    var maximumPressure: Double
    /// Over the area that touches [Pa].
    var meanPressure: Double
    /// Sum of pressure × area [N].
    var normalForce: Double
    /// Share of the contact surface that touches.
    var closedShare: Double
}

struct FEMCouplingResults: Equatable, Sendable {
    var bolts: [FEMBoltResult] = []
    var bearings: [FEMBearingResult] = []
    var contacts: [FEMContactResult] = []
    var isEmpty: Bool { bolts.isEmpty && bearings.isEmpty && contacts.isEmpty }

    static func load(casePath: String, results: FEMNodalResults) -> FEMCouplingResults? {
        let folder = URL(fileURLWithPath: casePath)
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(FEMCouplingRecord.fileName)),
              let record = try? JSONDecoder().decode(FEMCouplingRecord.self, from: data) else { return nil }
        let dat = (try? String(contentsOf: folder.appendingPathComponent("\(CalculiXCaseBuilder.jobName).dat"), encoding: .utf8)) ?? ""
        return FEMCouplingResults(record: record, dat: dat, results: results)
    }

    init(record: FEMCouplingRecord, dat: String, results: FEMNodalResults) {
        let tables = Self.displacementTables(dat)
        let last = tables.last?.values ?? [:]
        let tightened = tables.last { $0.time <= 1.000_001 }?.values ?? [:]
        for item in record.items {
            func force(_ role: String, _ values: [Int: Double]) -> Double {
                item.springs.first { $0.role == role }.flatMap { s in values[s.node].map { $0 * s.stiffness } } ?? 0
            }
            if item.springs.contains(where: { $0.role == "bolt" }) {
                guard !last.isEmpty else { continue }
                bolts.append(FEMBoltResult(id: item.id, assemblyForce: force("bolt", tightened), workingForce: force("bolt", last)))
            } else if !last.isEmpty {
                bearings.append(FEMBearingResult(id: item.id, radial: SIMD2(force("radial1", last), force("radial2", last)), axial: force("axial", last),
                                                 tilt: SIMD2(force("tilt1", last), force("tilt2", last)), torque: force("rotation", last)))
            }
        }
        guard record.contacts.contains(where: { !$0.areas.isEmpty }) else { return }
        // CalculiX extrapolates its contact pressure to the nodes with single
        // outliers; the normal stress of the part is balanced and smooth.
        var stresses: [Int: FEMStress] = [:]
        for node in results.nodes { stresses[node.id] = node.stress }
        for contact in record.contacts where !contact.areas.isEmpty {
            var force = 0.0, closed = 0.0, total = 0.0, top = 0.0
            for (node, vector) in contact.areas where vector.count == 3 {
                let a = SIMD3(vector[0], vector[1], vector[2]), area = simd_length(a)
                guard area > 0, let s = stresses[node] else { continue }
                let n = a / area
                total += area
                let normal: Double = s.xx * n.x * n.x + s.yy * n.y * n.y + s.zz * n.z * n.z
                let shear: Double = s.xy * n.x * n.y + s.yz * n.y * n.z + s.zx * n.z * n.x
                let p: Double = -(normal + 2 * shear)
                force += p * area
                top = max(top, p)
                if p > 0 { closed += area }
            }
            contacts.append(FEMContactResult(bodyA: contact.bodyA, bodyB: contact.bodyB, maximumPressure: top,
                                             meanPressure: closed > 0 ? force / closed : 0, normalForce: force, closedShare: total > 0 ? closed / total : 0))
        }
    }

    init() {}

    /// First displacement component per node of every KFAUX table in job.dat.
    static func displacementTables(_ dat: String) -> [(time: Double, values: [Int: Double])] {
        var tables: [(time: Double, values: [Int: Double])] = []
        var isOpen = false
        for line in dat.split(whereSeparator: \.isNewline) {
            if line.contains("displacements"), line.uppercased().contains("KFAUX") {
                tables.append((line.split(separator: " ").last.flatMap { Double($0) } ?? 0, [:]))
                isOpen = true
                continue
            }
            guard isOpen else { continue }
            let parts = line.split(separator: " ")
            guard parts.count == 4, let node = Int(parts[0]), let u = Double(parts[1]) else {
                if !parts.isEmpty { isOpen = false }
                continue
            }
            tables[tables.count - 1].values[node] = u
        }
        return tables.filter { !$0.values.isEmpty }
    }
}
