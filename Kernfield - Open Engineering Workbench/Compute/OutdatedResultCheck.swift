//
//  OutdatedResultCheck.swift
//  Kernfield - Open Engineering Workbench
//
//  Results calculated up to 1.10.10 that a later fix changes. Cases carry the
//  app version since 1.11; a case without one is older.
//

import Foundation

enum OutdatedResultCheck {
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    /// The solver version decides: the same case may be solved again later.
    static func femNotes(casePath: String, isARM: Bool = hostIsARM) -> [String] {
        guard isARM, let solve = ComputeTimingStore.load(casePath: casePath).last(where: { $0.stage == "CalculiX solver" }),
              solve.succeeded, solve.appVersion == nil else { return [] }
        return [L("This result was calculated with Kernfield 1.10.10 or older. On Apple silicon the equation solver could return wrong values on several cores without a message. Run the case again.")]
    }

    /// Tunnel and mesh are fixed when the case is created, so its version decides.
    static func cfdNotes(casePath: String, box: STLBoundingBox?, flowDirection: CFDFlowDirection, automaticTunnel: Bool) -> [String] {
        guard let metadata = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: casePath), metadata.appVersion == nil else { return [] }
        var notes: [String] = []
        if automaticTunnel, let box, CFDBodyResolution.isThin(box, flowDirection: flowDirection) {
            notes.append(L("This case was created with Kernfield 1.10.10 or older. The automatic wind tunnel was too low for thin bodies, so the lift is too high. Create the case again."))
        }
        let stepSource = URL(fileURLWithPath: casePath).appendingPathComponent(CaseBuilder.stepSourceFileName).path
        let angleSlug = WorkbenchModel.studySlug(CFDStudyParameter.angleOfAttack.title)
        if FileManager.default.fileExists(atPath: stepSource), !angleSlug.isEmpty,
           URL(fileURLWithPath: casePath).lastPathComponent.contains(angleSlug) {
            notes.append(L("This angle-of-attack case was created with Kernfield 1.10.10 or older. With STEP geometry the angle was lost during meshing. Run the study again."))
        }
        return notes
    }

    static var hostIsARM: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }
}
