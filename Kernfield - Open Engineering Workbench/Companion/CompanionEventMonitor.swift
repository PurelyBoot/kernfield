//
//  CompanionEventMonitor.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Facts sampled from the workbench once per second.
struct CompanionRunSample: Equatable {
    var statusMessage: String
    var computeDetail: String
    var isCFDSolverRunning: Bool
    var isFEMSolverRunning: Bool
    var cfdAnalysisStatus: AnalysisStatus?
    var femAnalysisStatus: AnalysisStatus?
    var cfdCaseName: String
    var femCaseName: String
    var cd: Double?
    var cl: Double?
    var isRocketJetRunning = false
    var rocketStatus = ""
    /// Identifies the latest jet result; nil without one.
    var rocketResultKey: String? = nil
}

struct DetectedEvent: Equatable {
    var level: CompanionEvent.Level
    var kind: CompanionEvent.Kind
    var message: String
    /// cfd, fem or rocket; nil for plain status messages.
    var module: String? = nil
}

/// Turns consecutive samples into events: run finished, failed, diverged or
/// cancelled, plus a log of status messages. Pure, so it is unit-testable.
struct CompanionEventDetector {
    private(set) var divergenceReported = false
    private var rocketKeyAtStart: String?

    static func mentionsDivergence(_ text: String) -> Bool {
        // English "diverged", German "divergiert"/"Divergenz".
        text.range(of: "diverg", options: .caseInsensitive) != nil
    }

    static func mentionsCancel(_ text: String) -> Bool {
        ["cancel", "abgebrochen", "abbrechen"].contains { text.range(of: $0, options: .caseInsensitive) != nil }
    }

    mutating func events(previous: CompanionRunSample, current: CompanionRunSample) -> [DetectedEvent] {
        var result: [DetectedEvent] = []
        if !previous.isCFDSolverRunning && current.isCFDSolverRunning {
            divergenceReported = false
        }
        if current.isCFDSolverRunning, !divergenceReported, Self.mentionsDivergence(current.computeDetail) {
            divergenceReported = true
            result.append(DetectedEvent(level: .error, kind: .diverged, message: L("CFD \(current.cfdCaseName): solution diverged (NaN), stopping the solver."), module: "cfd"))
        }
        if previous.isCFDSolverRunning && !current.isCFDSolverRunning {
            result.append(Self.outcome(
                module: "CFD", tab: "cfd", caseName: current.cfdCaseName, status: current.cfdAnalysisStatus,
                message: current.statusMessage, alreadyReportedDivergence: divergenceReported,
                resultText: current.cd.map { cd in String(format: "Cd %.4f · Cl %.4f", cd, current.cl ?? 0) }
            ))
        }
        if !previous.isRocketJetRunning && current.isRocketJetRunning {
            rocketKeyAtStart = previous.rocketResultKey
        }
        if previous.isRocketJetRunning && !current.isRocketJetRunning {
            let name = L("Rocket jet")
            if Self.mentionsCancel(current.rocketStatus) {
                result.append(DetectedEvent(level: .warning, kind: .cancelled, message: L("\(name) cancelled."), module: "rocket"))
            } else if let key = current.rocketResultKey, key != rocketKeyAtStart {
                result.append(DetectedEvent(level: .success, kind: .finished, message: L("\(name) finished · \(current.rocketStatus)."), module: "rocket"))
            } else {
                result.append(DetectedEvent(level: .error, kind: .failed, message: L("\(name) failed: \(Self.firstLine(current.rocketStatus))"), module: "rocket"))
            }
        }
        if previous.isFEMSolverRunning && !current.isFEMSolverRunning {
            result.append(Self.outcome(
                module: "FEM", tab: "fem", caseName: current.femCaseName, status: current.femAnalysisStatus,
                message: current.statusMessage, alreadyReportedDivergence: false, resultText: nil
            ))
        }
        // Progress lines (status == progress detail) would flood the log.
        if current.statusMessage != previous.statusMessage, !current.statusMessage.isEmpty,
           current.statusMessage != current.computeDetail, result.isEmpty {
            result.append(DetectedEvent(level: .info, kind: .status, message: current.statusMessage))
        }
        return result
    }

    private static func outcome(
        module: String, tab: String, caseName: String, status: AnalysisStatus?, message: String,
        alreadyReportedDivergence: Bool, resultText: String?
    ) -> DetectedEvent {
        let name = caseName.isEmpty ? module : "\(module) \(caseName)"
        if status == .completed {
            let tail = resultText.map { " · \($0)" } ?? ""
            return DetectedEvent(level: .success, kind: .finished, message: L("\(name) finished\(tail)."), module: tab)
        }
        if alreadyReportedDivergence || mentionsDivergence(message) {
            return DetectedEvent(level: .error, kind: .diverged, message: L("\(name) diverged: \(firstLine(message))"), module: tab)
        }
        if mentionsCancel(message) {
            return DetectedEvent(level: .warning, kind: .cancelled, message: L("\(name) cancelled."), module: tab)
        }
        return DetectedEvent(level: .error, kind: .failed, message: L("\(name) failed: \(firstLine(message))"), module: tab)
    }

    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 240 ? String(line.prefix(240)) + "…" : line
    }
}

@MainActor
final class CompanionEventLog {
    private(set) var events: [CompanionEvent] = []
    private var nextID = 1
    let capacity: Int

    init(capacity: Int = 60) {
        self.capacity = capacity
    }

    @discardableResult
    func append(_ level: CompanionEvent.Level, _ kind: CompanionEvent.Kind, _ message: String, date: Date = Date()) -> CompanionEvent {
        let event = CompanionEvent(id: nextID, date: date, level: level, kind: kind, message: message)
        nextID += 1
        events.append(event)
        if events.count > capacity {
            events.removeFirst(events.count - capacity)
        }
        return event
    }
}

/// Sends run notifications to an ntfy topic (https://ntfy.sh or self-hosted).
enum CompanionNtfy {
    static func request(topicURL: URL, title: String, message: String, priority: Int, tags: [String], clickURL: String?) -> URLRequest {
        var request = URLRequest(url: topicURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.httpBody = Data(message.utf8)
        request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        // HTTP headers must be ASCII; ntfy decodes RFC 2047 encoded words.
        request.setValue(encodedHeader(title), forHTTPHeaderField: "Title")
        request.setValue(String(min(5, max(1, priority))), forHTTPHeaderField: "Priority")
        if !tags.isEmpty { request.setValue(tags.joined(separator: ","), forHTTPHeaderField: "Tags") }
        if let clickURL { request.setValue(clickURL, forHTTPHeaderField: "Click") }
        return request
    }

    static func encodedHeader(_ text: String) -> String {
        if text.allSatisfy({ $0.isASCII }) { return text }
        return "=?UTF-8?B?\(Data(text.utf8).base64EncodedString())?="
    }

    /// With an image: ntfy's attachment upload (PUT, file as body, text in the
    /// Message header). Without: a plain text POST.
    static func request(topicURL: URL, title: String, message: String, priority: Int, tags: [String], clickURL: String?, image: Data?) -> URLRequest {
        var request = request(topicURL: topicURL, title: title, message: message, priority: priority, tags: tags, clickURL: clickURL)
        guard let image else { return request }
        request.httpMethod = "PUT"
        request.httpBody = image
        request.timeoutInterval = 30
        request.setValue("image/png", forHTTPHeaderField: "Content-Type")
        request.setValue("kernfield-preview.png", forHTTPHeaderField: "Filename")
        request.setValue(encodedHeader(message.replacingOccurrences(of: "\n", with: " ")), forHTTPHeaderField: "Message")
        return request
    }

    static func send(topicURL: URL, title: String, message: String, priority: Int, tags: [String], clickURL: String?, image: Data? = nil) async throws {
        let request = request(topicURL: topicURL, title: title, message: message, priority: priority, tags: tags, clickURL: clickURL, image: image)
        let (_, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
    }
}
