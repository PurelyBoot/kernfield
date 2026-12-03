//
//  CompanionController.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import Observation

/// Owns the phone companion: server lifecycle, request routing, the event
/// monitor and notifications. Everything touching the workbench runs here on
/// the main actor, through the same WorkbenchModel methods as the Mac UI.
@MainActor @Observable
final class CompanionController {
    static let shared = CompanionController()

    enum ServerStatus: Equatable {
        case off
        case starting
        case running
        case failed(String)
    }

    let settings: CompanionSettings
    private(set) var status: ServerStatus = .off
    private(set) var binding = CompanionBinding()
    private(set) var readyAddresses: Set<String> = []
    private(set) var listenerErrors: [String: String] = [:]
    private(set) var lastClient: String?
    private(set) var lastRequestAt: Date?
    var notificationStatus = ""
    private(set) var isCreatingReport = false
    private(set) var isExportingRocketVideo = false

    /// Whether a real HTTP request to the Tailscale address gets an answer.
    enum TailnetCheck: Equatable {
        case notChecked
        case checking
        case reachable(Date)
        case unreachable(String)
    }
    private(set) var tailnetCheck: TailnetCheck = .notChecked
    private(set) var magicDNSName: String?
    @ObservationIgnored private var rocketImageCache: [String: Data] = [:]

    @ObservationIgnored private(set) weak var model: WorkbenchModel?
    /// What the timeline watcher saw last (see CompanionController+Timeline).
    @ObservationIgnored var timelineWatch = TimelineWatch()
    @ObservationIgnored private var busToken: UUID?
    @ObservationIgnored private var server: CompanionHTTPServer?
    @ObservationIgnored private var runningPort: UInt16 = 0
    @ObservationIgnored private var bindRetries = 0
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var detector = CompanionEventDetector()
    @ObservationIgnored private var lastSample: CompanionRunSample?
    @ObservationIgnored let eventLog = CompanionEventLog()
    @ObservationIgnored private let authLimiter = CompanionRateLimiter(limit: 10, window: 300)
    @ObservationIgnored private let actionLimiter = CompanionRateLimiter(limit: 6, window: 60)
    @ObservationIgnored private let heavyLimiter = CompanionRateLimiter(limit: 60, window: 60)

    /// Where to listen; replaceable so tests can bind to loopback only.
    @ObservationIgnored var bindingProvider: () -> CompanionBinding = { TailscaleAddressSelector.current() }

    init(settings: CompanionSettings = CompanionSettings()) {
        self.settings = settings
    }

    func attach(_ model: WorkbenchModel) {
        self.model = model
        HomeHubAdapter.shared.apply(companion: self)
        // The watcher feeds the project timeline and ntfy pushes even while
        // the web page itself is switched off.
        if monitorTask == nil { startMonitor() }
        if busToken == nil {
            busToken = ComputeEventBus.shared.subscribe { [weak self] event in self?.handle(computeEvent: event) }
        }
        apply()
    }

    /// Starts or stops the server to match the settings.
    func apply() {
        if settings.isEnabled {
            start()
        } else {
            stop()
        }
    }

    func restart() {
        stop()
        apply()
    }

    private func start() {
        let current = bindingProvider()
        if server != nil, current == binding, runningPort == settings.port { return }
        server?.stop()
        binding = current
        readyAddresses = []
        listenerErrors = [:]
        status = .starting
        runningPort = settings.port
        let server = CompanionHTTPServer(
            handler: { [weak self] request, remote in
                guard let self else { return .error(503, "Companion stopped") }
                return await self.handle(request, remote: remote)
            },
            onListenerEvent: { [weak self] event in
                guard let controller = self else { return }
                Task { @MainActor in controller.listenerEvent(event) }
            }
        )
        self.server = server
        server.start(addresses: current.listenAddresses, port: settings.port)
        tailnetCheck = .notChecked
        if monitorTask == nil { startMonitor() }
        Task { [weak self] in
            let name = await TailscaleCLI.magicDNSName()
            self?.magicDNSName = name
        }
    }

    func stop() {
        server?.stop()
        server = nil
        runningPort = 0
        readyAddresses = []
        listenerErrors = [:]
        status = .off
        tailnetCheck = .notChecked
    }

    private func listenerEvent(_ event: CompanionHTTPServer.ListenerEvent) {
        guard server != nil else { return }
        switch event {
        case .ready(let address):
            readyAddresses.insert(address)
            listenerErrors[address] = nil
        case .failed(let address, let message):
            readyAddresses.remove(address)
            listenerErrors[address] = message
            // A listener from a restart may still hold the port for a moment.
            if bindRetries < 3, message.contains("48") || message.localizedCaseInsensitiveContains("in use") {
                bindRetries += 1
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, self.settings.isEnabled, self.server != nil else { return }
                    self.server?.stop()
                    self.server = nil
                    self.start()
                }
                return
            }
        }
        if !readyAddresses.isEmpty { bindRetries = 0 }
        if case .ready(let address) = event, address == binding.tailscaleIPv4 ?? binding.tailscaleIPv6 {
            checkTailnetReachability()
        }
        if !readyAddresses.isEmpty {
            status = .running
        } else if !listenerErrors.isEmpty {
            status = .failed(listenerErrors.values.sorted().joined(separator: "; "))
        }
    }

    var isListeningOnTailscale: Bool {
        [binding.tailscaleIPv4, binding.tailscaleIPv6].compactMap { $0 }.contains { readyAddresses.contains($0) }
    }

    /// The page address without credentials (shown in Settings, used as ntfy click target).
    var pageURL: String? {
        let host = isListeningOnTailscale ? binding.preferredRemoteHost : (readyAddresses.contains("127.0.0.1") ? "127.0.0.1" : nil)
        return host.map { "http://\($0):\(settings.port)/" }
    }

    /// The same page under the Mac's MagicDNS name (needs MagicDNS on the phone).
    var magicDNSURL: String? {
        guard isListeningOnTailscale, let magicDNSName else { return nil }
        return "http://\(magicDNSName):\(settings.port)/"
    }

    /// Sends a real request to the Tailscale address (from this Mac). It catches
    /// a listener that accepts but never answers and a blocked port; it cannot
    /// see the phone's side of the tailnet.
    func checkTailnetReachability() {
        guard let host = binding.preferredRemoteHost, isListeningOnTailscale,
              let url = URL(string: "http://\(host):\(settings.port)/app.css") else {
            tailnetCheck = .unreachable(L("No Tailscale address to test."))
            return
        }
        tailnetCheck = .checking
        Task { [weak self] in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 4
            configuration.timeoutIntervalForResource = 6
            let session = URLSession(configuration: configuration)
            defer { session.finishTasksAndInvalidate() }
            let result: TailnetCheck
            do {
                let (_, response) = try await session.data(from: url)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                result = code == 200 ? .reachable(Date()) : .unreachable(L("HTTP status \(code)"))
            } catch {
                result = .unreachable(error.localizedDescription)
            }
            guard let self, self.server != nil else { return }
            self.tailnetCheck = result
        }
    }

    /// The address with the token for the QR code (the page swaps it for a cookie).
    var pairingURL: String? {
        pageURL.map { "\($0)?t=\(settings.token)" }
    }

    var localPairingURL: String {
        "http://127.0.0.1:\(settings.port)/?t=\(settings.token)"
    }

    func regenerateToken() {
        settings.regenerateToken()
        authLimiter.reset()
        eventLog.append(.warning, .status, L("Access token regenerated; phones must scan the new QR code."))
    }

    // MARK: - Monitor and notifications

    private func startMonitor() {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                self?.sampleModel()
                tick += 1
                if tick % 30 == 0 { self?.refreshBindingIfNeeded() }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func refreshBindingIfNeeded() {
        guard settings.isEnabled, server != nil else { return }
        if bindingProvider() != binding {
            eventLog.append(.info, .status, L("Network addresses changed; the companion is listening again."))
            start()
        } else if case .unreachable = tailnetCheck {
            checkTailnetReachability()
        }
    }

    private func sampleModel() {
        guard let model else { return }
        let sample = CompanionRunSample(
            statusMessage: model.statusMessage,
            computeDetail: model.computeDetail,
            isCFDSolverRunning: model.isSimulationRunning,
            isFEMSolverRunning: model.isFEMSimulationRunning,
            cfdAnalysisStatus: model.activeAnalysis(moduleID: "cfd.openfoam")?.status,
            femAnalysisStatus: model.activeAnalysis(moduleID: "fem.calculix")?.status,
            cfdCaseName: model.openFOAMCaseName,
            femCaseName: model.calculiXCaseName,
            cd: model.forceCoefficients?.cd,
            cl: model.forceCoefficients?.cl,
            isRocketJetRunning: model.isRocketJetRunning,
            rocketStatus: model.rocketJetStatusText,
            rocketResultKey: Self.rocketResultKey(model.rocketJetResult)
        )
        defer { lastSample = sample }
        guard let previous = lastSample else { return }
        for detected in detector.events(previous: previous, current: sample) {
            let event = eventLog.append(detected.level, detected.kind, detected.message)
            recordOutcome(detected, event: event, model: model)
        }
        watchTimeline(model)
    }

    func sendTestNotification() {
        guard let topic = settings.ntfyURL else {
            notificationStatus = L("Enter a valid ntfy topic URL first.")
            return
        }
        notificationStatus = L("Sending…")
        let click = pageURL
        Task {
            do {
                try await CompanionNtfy.send(
                    topicURL: topic, title: "Kernfield", message: L("Test notification from Kernfield."),
                    priority: 3, tags: ["bell"], clickURL: click
                )
                notificationStatus = L("Test notification sent.")
            } catch {
                notificationStatus = L("Notification failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - State

    func actionContext(for model: WorkbenchModel) -> CompanionActionContext {
        let registry = CompanionPreviewRegistry.shared
        return CompanionActionContext(
            hasGeometry: !model.importedGeometryPath.isEmpty,
            hasSavedProject: model.projectBundleURL != nil,
            hasCFDCase: !model.openFOAMCasePath.isEmpty,
            hasCFDMesh: CompanionActionContext.caseHasMesh(model.openFOAMCasePath),
            isCFDSolved: model.activeAnalysis(moduleID: "cfd.openfoam")?.status == .completed || model.forceCoefficients != nil,
            hasFEMCase: !model.calculiXCasePath.isEmpty,
            isBusy: model.isComputeBusy,
            isCFDSolverRunning: model.isSimulationRunning,
            isFEMSolverRunning: model.isFEMSimulationRunning,
            viewerHasTimeSeries: registry.active?.exportTimeVideo != nil,
            isExportingVideo: registry.isExportingVideo,
            isCreatingReport: isCreatingReport,
            hasRocketSizing: model.rocketPerformance != nil,
            hasRocketJetResult: model.rocketJetResult != nil,
            isRocketJetRunning: model.isRocketJetRunning,
            isExportingRocketVideo: isExportingRocketVideo
        )
    }

    func makeState(for model: WorkbenchModel) -> CompanionState {
        let moduleTitle: String
        switch model.selection {
        case .project: moduleTitle = L("Project overview")
        case .geometry: moduleTitle = L("Geometry")
        case .materials: moduleTitle = L("Materials")
        case .module: moduleTitle = model.selectedModule?.title ?? ""
        }
        let preview = CompanionPreviewRegistry.shared.active
        let exportsRoot = model.projectBundleURL?.appendingPathComponent(ProjectExportNaming.exportsFolderName, isDirectory: true)
        return CompanionState(
            generatedAt: Date(),
            statusMessage: model.statusMessage,
            project: .init(
                name: model.project.name,
                isSaved: model.projectBundleURL != nil,
                moduleID: model.selectedModule?.id,
                moduleTitle: moduleTitle,
                geometry: model.activeGeometryReference?.displayName
            ),
            compute: .init(
                backend: model.computeBackend.displayName,
                status: CompanionStateEncoding.statusCode(model.computeBackend.status),
                statusText: CompanionStateEncoding.statusText(model.computeBackend.status),
                isBusy: model.isComputeBusy,
                isCFDSolverRunning: model.isSimulationRunning,
                isFEMSolverRunning: model.isFEMSimulationRunning,
                progress: model.computeProgress.isFinite ? min(1, max(0, model.computeProgress)) : 0,
                detail: model.computeDetail
            ),
            cfd: .init(
                caseName: model.openFOAMCasePath.isEmpty ? nil : model.openFOAMCaseName,
                solver: model.cfdSettings.solver.rawValue,
                step: model.cfdStep.title,
                analysisStatus: model.activeAnalysis(moduleID: "cfd.openfoam")?.status.rawValue,
                meshStatus: model.meshStatusText,
                previewMode: model.cfdPreviewMode.title,
                previewStatus: model.cfdPreviewStatusText,
                forces: model.forceCoefficients.map(CompanionStateEncoding.forces)
            ),
            fem: .init(
                caseName: model.calculiXCasePath.isEmpty ? nil : model.calculiXCaseName,
                analysisStatus: model.activeAnalysis(moduleID: "fem.calculix")?.status.rawValue,
                solveStatus: model.femSolveStatusText
            ),
            rocket: .init(
                step: model.rocketStep.title,
                isRunning: model.isRocketJetRunning,
                progress: model.rocketJetProgress.isFinite ? min(1, max(0, model.rocketJetProgress)) : 0,
                statusText: model.rocketJetStatusText,
                sizingText: model.rocketStatusText,
                thrustNewton: model.rocketPerformance?.thrustNewtons,
                ispSeaLevelSeconds: model.rocketPerformance?.ispSeaLevelSeconds,
                ispVacuumSeconds: model.rocketPerformance?.ispVacuumSeconds,
                massFlowKgPerSecond: model.rocketPerformance?.massFlowKgS,
                exitMach: model.rocketPerformance?.exitMach,
                resultKey: Self.rocketResultKey(model.rocketJetResult),
                videos: rocketVideos(exportsRoot: exportsRoot)
            ),
            preview: .init(
                isAvailable: preview != nil,
                label: preview?.label ?? "",
                hasTimeSeries: preview?.exportTimeVideo != nil
            ),
            events: eventLog.events,
            actions: actionContext(for: model).infos(),
            files: (exportsRoot.map { CompanionFiles.list(root: $0) } ?? []).map { file in
                var file = file
                file.signature = CompanionFiles.signature(token: settings.token, path: file.path)
                return file
            }
        )
    }

    // MARK: - Actions

    /// `module` is the tab chosen on the phone (cfd, fem, rocket); it decides
    /// which exports folder a report goes to.
    func perform(_ action: CompanionActionID, module: String? = nil) -> (accepted: Bool, message: String) {
        guard let model else { return (false, L("Kernfield is not ready.")) }
        let availability = actionContext(for: model).availability(action)
        guard availability.enabled else { return (false, availability.reason ?? L("Not available.")) }
        eventLog.append(.info, .action, L("Phone: \(action.title)"))
        switch action {
        case .createCFDCase:
            Task { await model.createOpenFOAMCase() }
        case .meshCFD:
            Task { await model.runOpenFOAMMesh() }
        case .startCFDSolver:
            Task { await model.runOpenFOAMSolver() }
        case .cancelCFDSolver:
            Task { await model.cancelOpenFOAMSolver() }
        case .prepareSurfaceView, .prepareStreamlinesView, .prepareVortexView:
            let mode: CFDPreviewMode = action == .prepareSurfaceView ? .surface : (action == .prepareStreamlinesView ? .streamlines : .vortices)
            // Show the CFD results on the Mac so the phone can snapshot the viewer.
            model.selection = .module("cfd.openfoam")
            model.cfdStep = .export
            model.selectCFDPreviewMode(mode)
        case .exportTimeVideo:
            Task {
                if let url = await CompanionPreviewRegistry.shared.exportActiveTimeVideo() {
                    eventLog.append(.success, .action, L("Time video saved: \(url.lastPathComponent)"))
                } else {
                    eventLog.append(.warning, .action, L("Time video was not exported."))
                }
            }
        case .startFEMSolver:
            Task { await model.runCalculiXSolver() }
        case .cancelFEMSolver:
            Task { await model.cancelCalculiXSolver() }
        case .runRocketSizing:
            model.runRocketSizing(advanceToResults: false)
        case .startRocketJet:
            model.runRocketJetSimulation()
        case .cancelRocketJet:
            model.cancelRocketJetSimulation()
        case .exportRocketVideo:
            isExportingRocketVideo = true
            Task { await exportAllRocketJetVideos() }
        case .createReport:
            isCreatingReport = true
            Task { await createReport(module: module) }
        case .createPDFReport:
            isCreatingReport = true
            Task {
                defer { isCreatingReport = false }
                do {
                    let url = try await ProjectReportExporter.export(model: model, options: ReportSettings.shared.options)
                    eventLog.append(.success, .report, L("Report saved: \(url.lastPathComponent)"))
                } catch {
                    eventLog.append(.error, .report, L("Report failed: \(error.localizedDescription)"))
                }
            }
        }
        return (true, L("\(action.title): started on the Mac."))
    }

    /// One MP4 per display mode into exports/Rocket/, without revealing each
    /// file in the Finder on the Mac. Progress goes to the jet status line.
    func exportAllRocketJetVideos() async {
        isExportingRocketVideo = true
        defer { isExportingRocketVideo = false }
        guard let model, model.rocketJetResult != nil else { return }
        // Same export as the Mac's "Export all views", without opening the Finder.
        let outcome = await model.exportAllRocketJetMP4s(
            framesPerSecond: RocketJetPlaybackView.framesPerSecond(speed: 1), revealInFinder: false
        )
        outcome.failures.forEach { eventLog.append(.error, .action, $0) }
        eventLog.append(outcome.written.isEmpty ? .warning : .success, .action, model.rocketJetStatusText)
    }

    @discardableResult
    func createReport(module: String? = nil) async -> URL? {
        isCreatingReport = true
        defer { isCreatingReport = false }
        guard let model, model.projectBundleURL != nil else { return nil }
        let selected: String?
        switch module {
        case "rocket": selected = "propulsion.liquidRocket"
        case "fem": selected = model.calculiXCasePath.isEmpty ? model.selectedModule?.id : "fem.calculix"
        case "cfd": selected = model.openFOAMCasePath.isEmpty ? model.selectedModule?.id : "cfd.openfoam"
        default: selected = model.selectedModule?.id
        }
        let directory: URL?
        if selected == "propulsion.liquidRocket" || (model.openFOAMCasePath.isEmpty && model.calculiXCasePath.isEmpty) {
            directory = model.exportsDirectoryURL(for: .rocket)
        } else if selected == "fem.calculix" || model.openFOAMCasePath.isEmpty {
            directory = model.femExportsDirectoryURL
        } else {
            directory = model.cfdExportsDirectoryURL
        }
        guard let directory else { return nil }
        var warnings: [String] = []
        if let forces = model.forceCoefficients, !forces.assessment.isReliable {
            warnings.append(forces.assessment.message)
        }
        if let warning = model.resultInputWarning(moduleID: "cfd.openfoam"), !model.openFOAMCasePath.isEmpty { warnings.append(warning) }
        if let warning = model.resultInputWarning(moduleID: "fem.calculix"), !model.calculiXCasePath.isEmpty { warnings.append(warning) }
        if let warning = model.femDisplacementWarning { warnings.append(warning) }
        warnings += eventLog.events.filter { $0.level == .error && $0.kind != .status }.suffix(5).map(\.message)

        let box = model.geometryBoundingBox
        let input = CompanionReportInput(
            projectName: model.project.name,
            createdAt: Date(),
            geometryName: model.activeGeometryReference?.displayName,
            geometrySummary: model.geometryAnalysisText,
            boundingBoxText: box.map { String(format: L("%.4g × %.4g × %.4g (STL units)"), $0.length, $0.width, $0.height) },
            triangleCount: model.geometryTriangleCount,
            cfdCaseName: model.openFOAMCasePath.isEmpty ? nil : model.openFOAMCaseName,
            cfdCasePath: model.openFOAMCasePath.isEmpty ? nil : model.openFOAMCasePath,
            cfdSettingsJSON: try? JSONEncoder().encode(model.cfdSettings),
            cfdMeshStatus: model.meshStatusText,
            forces: model.forceCoefficients.map(CompanionStateEncoding.forces),
            averagingStart: model.forceCoefficients?.averagingStartTime,
            femCaseName: model.calculiXCasePath.isEmpty ? nil : model.calculiXCaseName,
            femCasePath: model.calculiXCasePath.isEmpty ? nil : model.calculiXCasePath,
            femMeshStatus: model.femMeshStatusText,
            femSolveStatus: model.femSolveStatusText,
            warnings: warnings,
            events: eventLog.events.filter { $0.kind != .status },
            liveSnapshotPNG: CompanionPreviewRegistry.shared.snapshotPNG(),
            liveSnapshotLabel: CompanionPreviewRegistry.shared.active?.label,
            imageFiles: CompanionFiles.images(in: directory, limit: 6),
            rocketRows: rocketReportRows(model),
            rocketJetPNG: rocketImagePNG(),
            timeline: timeline(limit: 120)
        )
        let html = await Task.detached(priority: .userInitiated) { CompanionReportBuilder.html(input) }.value
        let url = ProjectExportNaming.nextVersionedURL(directory: directory, stem: "kernfield-report", ext: "html")
        do {
            try Data(html.utf8).write(to: url, options: .atomic)
            eventLog.append(.success, .report, L("Report saved: \(url.lastPathComponent)"))
            return url
        } catch {
            eventLog.append(.error, .report, L("Report failed: \(error.localizedDescription)"))
            return nil
        }
    }

    // MARK: - Routing

    func handle(_ request: CompanionHTTPRequest, remote: String) async -> CompanionHTTPResponse {
        guard settings.isEnabled else { return .error(503, "Companion disabled") }
        let isGet = request.method == "GET" || request.method == "HEAD"

        // The page shell, script and stylesheet carry no data (labels only), so
        // every browser can load them and then authenticate itself: the code
        // scanner's in-app browser, Safari and home-screen web apps each keep
        // their own cookies.
        if isGet, request.path == "/app.css" {
            return CompanionHTTPResponse(status: 200, headers: [("Content-Type", "text/css; charset=utf-8")], body: Data(CompanionWebPage.css.utf8))
        }
        if isGet, let icon = CompanionIcon.route(request.path) {
            return icon
        }
        if isGet, request.path == "/app.js" {
            return .text(CompanionWebPage.script(), status: 200, contentType: "text/javascript; charset=utf-8")
        }
        // Signed file links work without the cookie (video player, downloads).
        if isGet, request.path.hasPrefix("/files/"), let signature = request.queryItems["s"] {
            let relative = String(request.path.dropFirst("/files/".count))
            if authLimiter.isBlocked(key: "auth:\(remote)") { return .error(429, "Too many failed attempts") }
            guard CompanionToken.constantTimeEquals(signature, CompanionFiles.signature(token: settings.token, path: relative)) else {
                authLimiter.record(key: "auth:\(remote)")
                return .error(401, "Unauthorized")
            }
            guard let model else { return .error(503, "Kernfield is not ready") }
            lastClient = remote
            lastRequestAt = Date()
            return await fileResponse(request, model: model)
        }
        let credential = CompanionAuth.credential(for: request)
        if isGet, request.path == "/", case .none = credential {
            return .text(CompanionWebPage.html(), status: 200, contentType: "text/html; charset=utf-8")
        }

        let decision = CompanionAuth.decide(
            credential: credential,
            expectedToken: settings.token,
            remoteHost: remote,
            limiter: authLimiter
        )
        switch decision {
        case .throttled:
            return .error(429, "Too many failed attempts")
        case .denied:
            if request.path == "/" && isGet {
                // The script shows the locked hint.
                return .text(CompanionWebPage.html(), status: 200, contentType: "text/html; charset=utf-8")
            }
            return .error(401, "Unauthorized")
        case .allowedSetCookie:
            lastClient = remote
            lastRequestAt = Date()
            // The token moves from the query (sent to the server) to the
            // fragment (never sent), so "Open in Safari" and "Add to Home
            // Screen" carry it along and the page can start its own session.
            return CompanionHTTPResponse(status: 303, headers: [
                ("Location", "/#t=\(settings.token)"),
                ("Set-Cookie", sessionCookie),
            ])
        case .allowed:
            lastClient = remote
            lastRequestAt = Date()
        }

        if request.method == "POST", request.path == "/api/session" {
            // Exchanges the fragment token (sent as a bearer header) for the cookie.
            guard request.header("x-kernfield-request") == "1" else { return .error(403, "Missing request header") }
            return CompanionHTTPResponse(status: 204, headers: [("Set-Cookie", sessionCookie)])
        }
        if request.method == "POST", request.path.hasPrefix("/api/actions/") {
            return handleAction(request)
        }
        guard isGet else { return .error(405, "Method not allowed") }
        guard let model else { return .error(503, "Kernfield is not ready") }

        switch request.path {
        case "/":
            return .text(CompanionWebPage.html(), status: 200, contentType: "text/html; charset=utf-8")
        case "/api/state":
            return .json(makeState(for: model))
        case "/api/forces.svg":
            let history = model.forceCoefficients.map { CompanionStateEncoding.downsample($0.history, limit: 600) } ?? []
            let svg = CompanionForceChart.svg(history: history, averagingStart: model.forceCoefficients?.averagingStartTime)
            return .text(svg, status: 200, contentType: "image/svg+xml; charset=utf-8")
        case "/api/timeline":
            return .json(timeline(limit: 400).map { entry in
                TimelineAPIEntry(entry: entry, kindTitle: entry.kindTitle,
                                 signature: entry.exportPath.map { CompanionFiles.signature(token: settings.token, path: $0) })
            })
        case "/api/rocket.png":
            guard heavyLimiter.allow(key: "snapshot") else { return .error(429, "Too many requests") }
            let mode = request.queryItems["mode"].flatMap(RocketJetDisplayMode.init(rawValue:)) ?? .visual
            guard let png = rocketImagePNG(mode: mode) else { return .error(404, "No jet result") }
            return CompanionHTTPResponse(status: 200, headers: [("Content-Type", "image/png")], body: png)
        case "/api/snapshot.png":
            guard heavyLimiter.allow(key: "snapshot") else { return .error(429, "Too many requests") }
            guard let png = CompanionPreviewRegistry.shared.snapshotPNG() else { return .error(404, "No view open") }
            return CompanionHTTPResponse(status: 200, headers: [("Content-Type", "image/png")], body: png)
        default:
            if request.path.hasPrefix("/files/") {
                return await fileResponse(request, model: model)
            }
            return .error(404, "Not found")
        }
    }

    /// New jet results get new frame storage, so its address tells two runs
    /// with identical settings apart.
    static func rocketResultKey(_ result: RocketJetResult?) -> String? {
        guard let result else { return nil }
        let address = result.frames.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        return "\(result.frames.count)-\(address)"
    }

    /// Last frame of the jet result in one display mode, cached per result and mode.
    func rocketImagePNG(mode: RocketJetDisplayMode = .visual) -> Data? {
        guard let model, let result = model.rocketJetResult, let frame = result.frames.last,
              let resultKey = Self.rocketResultKey(result) else { return nil }
        let key = resultKey + "-" + mode.rawValue
        if let cached = rocketImageCache[key] { return cached }
        guard let image = RocketJetVideo.image(frame: frame, result: result, mode: mode),
              let png = CompanionPreviewRegistry.pngData(image, maxDimension: 1400) else { return nil }
        if rocketImageCache.count > 10 { rocketImageCache = [:] }
        rocketImageCache[key] = png
        return png
    }

    /// Every exported jet video (newest per mode), with signed links.
    private func rocketVideos(exportsRoot: URL?) -> [RocketVideo] {
        guard let exportsRoot else { return [] }
        let folder = ExportCategory.rocket.rawValue
        let files = CompanionFiles.list(root: exportsRoot.appendingPathComponent(folder, isDirectory: true), limit: 2000)
            .map { file -> CompanionFileInfo in
                var file = file
                file.path = folder + "/" + file.path
                file.signature = CompanionFiles.signature(token: settings.token, path: file.path)
                return file
            }
        let order = RocketJetDisplayMode.allCases.map(\.rawValue)
        return CompanionFiles.latestRocketVideos(files, modeOrder: order).map { entry in
            RocketVideo(mode: entry.mode, title: RocketJetDisplayMode(rawValue: entry.mode)?.title ?? entry.mode, file: entry.file)
        }
    }

    private func rocketReportRows(_ model: WorkbenchModel) -> [(String, String)] {
        guard let performance = model.rocketPerformance else { return [] }
        var rows: [(String, String)] = [
            (L("Thrust"), String(format: "%.0f N", performance.thrustNewtons)),
            ("Isp (SL)", String(format: "%.0f s", performance.ispSeaLevelSeconds)),
            ("Isp (vac)", String(format: "%.0f s", performance.ispVacuumSeconds)),
            (L("Mass flow"), String(format: "%.3f kg/s", performance.massFlowKgS)),
            (L("Expansion ratio"), String(format: "%.2f", performance.expansionRatio)),
            (L("Exit Mach number"), String(format: "%.2f", performance.exitMach)),
        ]
        if !model.rocketJetStatusText.isEmpty {
            rows.append((L("Jet simulation"), model.rocketJetStatusText))
        }
        return rows
    }

    private var sessionCookie: String {
        "\(CompanionAuth.cookieName)=\(settings.token); Path=/; HttpOnly; SameSite=Strict; Max-Age=2592000"
    }

    private func handleAction(_ request: CompanionHTTPRequest) -> CompanionHTTPResponse {
        // A custom header forces a CORS preflight that this server never
        // answers, so other origins cannot trigger actions.
        guard request.header("x-kernfield-request") == "1" else { return .error(403, "Missing request header") }
        guard request.header("content-type")?.lowercased().hasPrefix("application/json") == true else {
            return .error(415, "JSON required")
        }
        if let origin = request.header("origin"), let host = request.header("host"), origin != "http://\(host)" {
            return .error(403, "Cross-origin request")
        }
        struct Body: Decodable { var confirmed: Bool; var module: String? }
        guard let body = try? JSONDecoder().decode(Body.self, from: request.body), body.confirmed else {
            return .error(400, "Confirmation required")
        }
        let id = String(request.path.dropFirst("/api/actions/".count))
        guard let action = CompanionActionID(rawValue: id) else { return .error(404, "Unknown action") }
        guard actionLimiter.allow(key: "actions") else { return .error(429, L("Too many actions; wait a minute.")) }
        let module = body.module.flatMap { ["cfd", "fem", "rocket"].contains($0) ? $0 : nil }
        let result = perform(action, module: module)
        return result.accepted ? .json(["message": result.message], status: 202) : .error(409, result.message)
    }

    private func fileResponse(_ request: CompanionHTTPRequest, model: WorkbenchModel) async -> CompanionHTTPResponse {
        guard let bundle = model.projectBundleURL else { return .error(404, "No project") }
        let root = bundle.appendingPathComponent(ProjectExportNaming.exportsFolderName, isDirectory: true)
        let relative = String(request.path.dropFirst("/files/".count))
        guard let url = CompanionFiles.resolve(root: root, relativePath: relative) else { return .error(404, "Not found") }
        let rangeHeader = request.header("range")
        let disposition = request.queryItems["download"] == "1" ? "attachment" : "inline"
        return await Task.detached(priority: .userInitiated) { () -> CompanionHTTPResponse in
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .error(404, "Not found") }
            var headers: [(String, String)] = [
                ("Content-Type", CompanionMIME.type(forExtension: url.pathExtension)),
                ("Accept-Ranges", "bytes"),
                ("Content-Disposition", CompanionMIME.contentDisposition(disposition, filename: url.lastPathComponent)),
            ]
            // Files open in the page's own viewer (an iframe on this origin);
            // reports are self-contained: no scripts, no external loads.
            headers.append(("X-Frame-Options", "SAMEORIGIN"))
            headers.append(("Content-Security-Policy", "default-src 'none'; img-src 'self' data:; media-src 'self'; style-src 'unsafe-inline'; frame-ancestors 'self'; sandbox"))
            if rangeHeader != nil {
                guard let range = CompanionHTTPParser.byteRange(rangeHeader, length: data.count) else {
                    return CompanionHTTPResponse(status: 416, headers: [("Content-Range", "bytes */\(data.count)")])
                }
                headers.append(("Content-Range", "bytes \(range.lowerBound)-\(range.upperBound)/\(data.count)"))
                return CompanionHTTPResponse(status: 206, headers: headers, body: data.subdata(in: range.lowerBound..<(range.upperBound + 1)))
            }
            return CompanionHTTPResponse(status: 200, headers: headers, body: data)
        }.value
    }
}
