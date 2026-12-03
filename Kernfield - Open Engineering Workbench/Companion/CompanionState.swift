//
//  CompanionState.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// JSON snapshot served at `/api/state`. Plain values only, so the encoding
/// is stable and testable without a running workbench.
struct CompanionState: Codable, Equatable {
    struct Project: Codable, Equatable {
        var name: String
        var isSaved: Bool
        var moduleID: String?
        var moduleTitle: String
        var geometry: String?
    }

    struct Compute: Codable, Equatable {
        var backend: String
        /// unknown, unavailable, stopped, starting, running, stopping, error
        var status: String
        var statusText: String
        var isBusy: Bool
        var isCFDSolverRunning: Bool
        var isFEMSolverRunning: Bool
        /// 0…1
        var progress: Double
        /// Same text as the workbench progress line (step N / total, %, ETA).
        var detail: String
    }

    struct Forces: Codable, Equatable {
        var cd: Double
        var cl: Double
        var dragNewton: Double
        var liftNewton: Double
        var referenceAreaSquareMetres: Double
        var isReliable: Bool
        var isTimeAveraged: Bool
        var assessment: String
        var timeDirectory: String
        /// [time, cd, cl], downsampled for the phone chart.
        var history: [[Double]]
    }

    struct CFD: Codable, Equatable {
        var caseName: String?
        var solver: String
        var step: String
        var analysisStatus: String?
        var meshStatus: String
        var previewMode: String
        var previewStatus: String
        var forces: Forces?
    }

    struct FEM: Codable, Equatable {
        var caseName: String?
        var analysisStatus: String?
        var solveStatus: String
    }

    struct Rocket: Codable, Equatable {
        var step: String
        var isRunning: Bool
        /// 0…1 of the transient jet run.
        var progress: Double
        /// Same text as the jet panel (T+, %, time left, convergence).
        var statusText: String
        var sizingText: String
        var thrustNewton: Double?
        var ispSeaLevelSeconds: Double?
        var ispVacuumSeconds: Double?
        var massFlowKgPerSecond: Double?
        var exitMach: Double?
        /// Changes whenever a new jet result exists; nil without a result.
        var resultKey: String?
        /// Newest exported jet video per display mode, in display order.
        var videos: [RocketVideo] = []
    }

    struct Preview: Codable, Equatable {
        var isAvailable: Bool
        var label: String
        var hasTimeSeries: Bool
    }

    var generatedAt: Date
    var statusMessage: String
    var project: Project
    var compute: Compute
    var cfd: CFD
    var fem: FEM
    var rocket: Rocket
    var preview: Preview
    var events: [CompanionEvent]
    var actions: [CompanionActionInfo]
    var files: [CompanionFileInfo]
}

/// A timeline entry as the phone needs it: localized kind, signed export link.
struct TimelineAPIEntry: Codable, Equatable {
    var entry: TimelineEntry
    var kindTitle: String
    var signature: String?
}

struct RocketVideo: Codable, Equatable {
    /// RocketJetDisplayMode raw value: visual, temperature, velocity, pressure, schlieren.
    var mode: String
    var title: String
    var file: CompanionFileInfo
}

struct CompanionEvent: Codable, Equatable, Identifiable {
    enum Level: String, Codable { case info, success, warning, error }
    enum Kind: String, Codable { case status, finished, failed, diverged, cancelled, action, report, convergence, queue, timeline }

    var id: Int
    var date: Date
    var level: Level
    var kind: Kind
    var message: String
}

struct CompanionActionInfo: Codable, Equatable {
    var id: String
    /// cfd, fem, rocket or general (shown in every module).
    var module: String
    var title: String
    var confirmation: String
    var isEnabled: Bool
    var reason: String?
    var isDestructive: Bool
}

struct CompanionFileInfo: Codable, Equatable {
    /// Path relative to the project's `exports/` folder; also the download id.
    var path: String
    var name: String
    var kind: String
    var sizeBytes: Int64
    var modifiedAt: Date
    /// Grants access to this one file without the session cookie (query `s`):
    /// iOS loads videos and downloads outside the page, without its cookies.
    var signature: String = ""
}

enum CompanionStateEncoding {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func statusCode(_ status: ComputeBackendStatus) -> String {
        switch status {
        case .unknown: return "unknown"
        case .unavailable: return "unavailable"
        case .stopped: return "stopped"
        case .starting: return "starting"
        case .running: return "running"
        case .stopping: return "stopping"
        case .error: return "error"
        }
    }

    static func statusText(_ status: ComputeBackendStatus) -> String {
        switch status {
        case .unknown: return L("Unknown")
        case .unavailable(let reason): return reason.isEmpty ? L("Unavailable") : reason
        case .stopped: return L("Stopped")
        case .starting: return L("Starting…")
        case .running: return L("Running")
        case .stopping: return L("Stopping…")
        case .error(let message): return message
        }
    }

    /// Evenly thins a history to at most `limit` points, keeping the last one.
    static func downsample(_ samples: [ForceCoefficientSample], limit: Int = 400) -> [[Double]] {
        guard limit > 1 else { return [] }
        let finite = samples.filter { $0.time.isFinite && $0.cd.isFinite && $0.cl.isFinite }
        guard finite.count > limit else { return finite.map { [$0.time, $0.cd, $0.cl] } }
        let stride = Double(finite.count - 1) / Double(limit - 1)
        return (0..<limit).map { index in
            let sample = finite[min(finite.count - 1, Int((Double(index) * stride).rounded()))]
            return [sample.time, sample.cd, sample.cl]
        }
    }

    static func forces(_ result: ForceCoefficientsResult) -> CompanionState.Forces {
        func finite(_ value: Double) -> Double { value.isFinite ? value : 0 }
        return CompanionState.Forces(
            cd: finite(result.cd),
            cl: finite(result.cl),
            dragNewton: finite(result.dragForce),
            liftNewton: finite(result.liftForce),
            referenceAreaSquareMetres: finite(result.referenceArea),
            isReliable: result.assessment.isReliable,
            isTimeAveraged: result.isTimeAveraged,
            assessment: result.assessment.message,
            timeDirectory: result.timeDirectory,
            history: downsample(result.history)
        )
    }
}
