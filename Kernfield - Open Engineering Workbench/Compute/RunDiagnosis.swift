//
//  RunDiagnosis.swift
//  Kernfield - Open Engineering Workbench
//
//  One place that turns solver, mesher and toolchain messages into a cause
//  and concrete next steps. Used by failed runs and by the toolchain alert.
//

import Foundation

struct RunDiagnosis: Equatable, Sendable {
    enum Cause: String, CaseIterable, Sendable {
        case cancelled, diskFull, outOfMemory, environmentUnavailable, missingTool, permission
        case badElements, rigidBody, noConvergence, divergence, caseSetup, missingFile, unknown
    }

    let cause: Cause

    /// Checked in order; the first match wins, so specific causes come before
    /// the general "file not found".
    private static let patterns: [(Cause, [String])] = [
        (.diskFull, ["no space left", "no space", "disk quota", "speicherplatz"]),
        (.outOfMemory, ["out of memory", "bad_alloc", "cannot allocate", "oom-kill", "signal 9", "exit code 137", "killed"]),
        (.environmentUnavailable, ["cannot connect to the docker daemon", "connection refused", "instance is not running",
                                   "vm is not running", "timed out", "not mounted", "transport endpoint"]),
        (.missingTool, ["command not found", "not installed", "error while loading shared libraries"]),
        (.permission, ["permission denied", "operation not permitted"]),
        (.badElements, ["nonpositive jacobian", "non-positive jacobian", "negative jacobian", "negative cell volume",
                        "mesh checks", "zero or negative face area"]),
        (.rigidBody, ["singular", "zero pivot"]),
        (.noConvergence, ["too many cutbacks", "increment size smaller", "maximum number of iterations exceeded", "did not converge"]),
        (.divergence, ["diverg", "floating point exception", "nan/inf", "= nan", "= -nan"]),
        (.caseSetup, ["is undefined in dictionary", "cannot find patchfield entry", "unknown patchfield type",
                      "foam fatal io error", "*error reading", "*error in calinput"]),
        (.missingFile, ["no such file", "cannot open file", "cannot find file", "could not open"]),
        (.cancelled, ["cancelled", "canceled", "abgebrochen"])
    ]

    /// The message is judged first; the log only when the message says nothing
    /// specific. Only its end counts, because solver headers and scheme names
    /// ("trapping floating point exceptions", "divergence") are not failures.
    init(message: String, log: String = "") {
        let tail = log.split(whereSeparator: \.isNewline).suffix(80).filter {
            !$0.contains("sigFpe :") && !$0.contains("divSchemes")
        }.joined(separator: "\n")
        cause = Self.match(message) ?? Self.match(tail) ?? .unknown
    }

    private static func match(_ text: String) -> Cause? {
        let text = text.lowercased()
        guard !text.isEmpty else { return nil }
        return patterns.first { $0.1.contains { text.contains($0) } }?.0
    }

    var title: String {
        switch cause {
        case .cancelled: return L("Run cancelled")
        case .diskFull: return L("Storage full")
        case .outOfMemory: return L("Not enough memory")
        case .environmentUnavailable: return L("Compute environment not reachable")
        case .missingTool: return L("Solver or tool missing")
        case .permission: return L("No access to the case folder")
        case .badElements: return L("Distorted mesh cells")
        case .rigidBody: return L("Model can move freely")
        case .noConvergence: return L("Iteration did not converge")
        case .divergence: return L("Solution diverged")
        case .caseSetup: return L("Case files do not match the setup")
        case .missingFile: return L("File missing in the case")
        case .unknown: return L("Cause not recognised")
        }
    }

    var remedy: String {
        switch cause {
        case .cancelled: return L("Results up to the last written step remain in the case folder.")
        case .diskFull: return L("Free space on both the case volume and the VM. Increase the write interval.")
        case .outOfMemory: return L("Check VM memory usage. Reduce mesh density or allocate more RAM.")
        case .environmentUnavailable: return L("Start the compute environment in the sidebar, refresh its status (⇧⌘R) and run again.")
        case .missingTool: return L("Open Settings → Compute and complete the installation of the listed tools.")
        case .permission: return L("Allow access to the folder in System Settings → Privacy & Security, or choose another case location.")
        case .badElements: return L("Refine around small features, reduce the number of layers and mesh again.")
        case .rigidBody: return L("Check supports, disconnected parts and rigid-body modes.")
        case .noConvergence: return L("Apply the load in smaller increments and check contact, plasticity and supports.")
        case .divergence: return L("Check mesh quality first, then lower relaxation or the time step and review the boundary conditions.")
        case .caseSetup: return L("Create the case again from the current settings; edited dictionaries may reference old patch names.")
        case .missingFile: return L("Create the case and mesh again. If files were moved, choose the case folder anew.")
        case .unknown: return L("Check the last solver log, case mount and toolchain before rerunning.")
        }
    }

    var text: String { title + ": " + remedy }

    static func guidance(_ message: String, log: String = "") -> String {
        RunDiagnosis(message: message, log: log).text
    }
}
