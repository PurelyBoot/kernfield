import Foundation
import Observation

/// Optional Home Hub v1 adapter. The old phone companion stays independent.
@MainActor @Observable
final class HomeHubAdapter {
    static let shared = HomeHubAdapter()
    static let port: UInt16 = 8892
    private(set) var isListening = false
    private(set) var error: String?
    @ObservationIgnored private var server: CompanionHTTPServer?
    @ObservationIgnored private weak var companion: CompanionController?
    @ObservationIgnored private var token: String = ""

    func apply(companion: CompanionController) {
        self.companion = companion
        guard companion.settings.homeHubEnabled else { stop(); return }
        let currentToken = companion.settings.homeHubToken
        if server != nil, token == currentToken { return }
        stop()
        token = currentToken
        error = nil
        let listener = CompanionHTTPServer(handler: { [weak self] request, remote in
            guard let self else { return .error(503, "Kernfield unavailable") }
            return await self.handle(request, remote: remote)
        }, onListenerEvent: { [weak self] event in
            guard let adapter = self else { return }
            Task { @MainActor in
                guard adapter.server != nil else { return }
                switch event {
                case .ready: adapter.isListening = true
                case .failed(_, let message): adapter.error = message
                }
            }
        })
        server = listener
        listener.start(addresses: ["127.0.0.1"], port: Self.port)
    }

    func stop() {
        server?.stop()
        server = nil
        isListening = false
    }

    private func handle(_ request: CompanionHTTPRequest, remote: String) -> CompanionHTTPResponse {
        guard remote == "127.0.0.1", companion?.settings.homeHubEnabled == true else {
            return .error(403, "Forbidden")
        }
        guard request.method == "GET" else { return .error(405, "Method not allowed") }
        guard Self.authorizes(request, token: token) else {
            return .error(401, "Unauthorized")
        }
        if request.path.hasPrefix("/homehub/v1/ui/") {
            guard request.header("x-home-hub-ui") == "1" else { return .error(403, "Forbidden") }
            switch request.path {
            case "/homehub/v1/ui/index.html": return .text(HomeHubWebPage.html, status: 200, contentType: "text/html; charset=utf-8")
            case "/homehub/v1/ui/app.css": return .text(HomeHubWebPage.css, status: 200, contentType: "text/css; charset=utf-8")
            case "/homehub/v1/ui/app.js": return .text(HomeHubWebPage.js, status: 200, contentType: "text/javascript; charset=utf-8")
            default: return .error(404, "Not found")
            }
        }
        guard request.header("x-home-hub-permission") == "read",
              request.header("x-home-hub-device")?.isEmpty == false else {
            return .error(403, "Read permission required")
        }
        guard let companion, let model = companion.model else { return .error(503, "Kernfield unavailable") }
        switch request.path {
        case "/homehub/v1/status":
            let forces = model.forceCoefficients
            let progress = model.computeProgress.isFinite ? min(1, max(0, model.computeProgress)) : 0
            let module: String
            switch model.selection {
            case .project: module = L("Project overview")
            case .geometry: module = L("Geometry")
            case .materials: module = L("Materials")
            case .module: module = model.selectedModule?.title ?? ""
            }
            return .json(HomeHubStatus(
                generatedAt: Date(),
                projectName: model.project.name,
                projectSaved: model.projectBundleURL != nil,
                module: module,
                computeStatus: CompanionStateEncoding.statusCode(model.computeBackend.status),
                computeText: CompanionStateEncoding.statusText(model.computeBackend.status),
                detail: model.computeDetail,
                progress: progress,
                cfdRunning: model.isSimulationRunning,
                femRunning: model.isFEMSimulationRunning,
                cfdCase: model.openFOAMCasePath.isEmpty ? nil : model.openFOAMCaseName,
                femCase: model.calculiXCasePath.isEmpty ? nil : model.calculiXCaseName,
                cd: forces?.cd.isFinite == true ? forces?.cd : nil,
                cl: forces?.cl.isFinite == true ? forces?.cl : nil,
                assessment: forces?.assessment.message,
                previewAvailable: CompanionPreviewRegistry.shared.active != nil,
                previewLabel: CompanionPreviewRegistry.shared.active?.label ?? "",
                events: companion.eventLog.events.suffix(12).map { HomeHubStatus.Event(date: $0.date, level: $0.level.rawValue, message: $0.message) }
            ))
        case "/homehub/v1/preview":
            guard let png = CompanionPreviewRegistry.shared.snapshotPNG(), png.count <= 5_000_000 else {
                return .error(404, "No compact preview available")
            }
            return CompanionHTTPResponse(status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "no-store")], body: png)
        default: return .error(404, "Not found")
        }
    }

    static func authorizes(_ request: CompanionHTTPRequest, token: String) -> Bool {
        guard let header = request.header("authorization"), header.hasPrefix("Bearer ") else { return false }
        return CompanionToken.constantTimeEquals(String(header.dropFirst(7)), token)
    }

    func manifestData(token: String) -> Data? {
        let manifest = HomeHubManifest(
            id: "kernfield", name: "Kernfield", baseURL: "http://127.0.0.1:\(Self.port)", enabled: false,
            connectorToken: token,
            ui: .init(path: "/homehub/v1/ui/"),
            routes: [
                .init(id: "status", name: "Status", method: "GET", path: "/homehub/v1/status", permission: "read"),
                .init(id: "preview", name: "Aktuelle Ansicht", method: "GET", path: "/homehub/v1/preview", permission: "read")
            ]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(manifest)
    }
}

private struct HomeHubManifest: Encodable {
    struct UI: Encodable { let path: String }
    struct Route: Encodable {
        let id: String; let name: String; let method: String; let path: String; let permission: String
    }
    let id: String; let name: String; let baseURL: String; let enabled: Bool
    let connectorToken: String; let ui: UI; let routes: [Route]
}

private struct HomeHubStatus: Encodable {
    struct Event: Encodable { let date: Date; let level: String; let message: String }
    let generatedAt: Date
    let projectName: String
    let projectSaved: Bool
    let module: String
    let computeStatus: String
    let computeText: String
    let detail: String
    let progress: Double
    let cfdRunning: Bool
    let femRunning: Bool
    let cfdCase: String?
    let femCase: String?
    let cd: Double?
    let cl: Double?
    let assessment: String?
    let previewAvailable: Bool
    let previewLabel: String
    let events: [Event]
}
