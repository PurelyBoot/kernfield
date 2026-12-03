import AppKit
import SwiftUI
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

/// The companion over a real loopback socket, against a demo workbench with a
/// mock compute backend (never the Colima VM).
@MainActor
final class CompanionServerTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("companion-server-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeDemoModel() throws -> WorkbenchModel {
        let model = WorkbenchModel(
            computeSettings: ComputeSettings(defaults: makeTemporaryDefaults("companion-compute")),
            computeBackend: MockComputeBackend(displayName: "Colima (Demo)", status: .running)
        )
        model.project = EngineeringProject.blank(named: "Flügel-Demo")
        let bundle = root.appendingPathComponent("Flügel-Demo.kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        model.projectBundleURL = bundle

        let caseURL = root.appendingPathComponent("cases/demo_case", isDirectory: true)
        try FileManager.default.createDirectory(at: caseURL.appendingPathComponent("constant/polyMesh"), withIntermediateDirectories: true)
        try Data().write(to: caseURL.appendingPathComponent("constant/polyMesh/owner"))
        try Data("    cells:            182340\n    Max skewness = 2.1 OK.\nMesh OK.\n".utf8)
            .write(to: caseURL.appendingPathComponent("log.checkMesh"))
        ComputeTimingStore.record(casePath: caseURL.path, stage: "snappyHexMesh", startedAt: Date().addingTimeInterval(-312), succeeded: true)
        model.openFOAMCasePath = caseURL.path
        model.openFOAMCaseName = "demo_case"

        let history = (1...300).map { step -> ForceCoefficientSample in
            let t = Double(step)
            return ForceCoefficientSample(time: t, cd: 0.31 + 0.4 * exp(-t / 40) * cos(t / 7), cl: -0.02 + 0.1 * exp(-t / 50))
        }
        model.forceCoefficients = ForceCoefficientsResult(
            cd: 0.3104, cl: -0.0199, dragForce: 12.48, liftForce: -0.80, timeDirectory: "300", sourceFile: "coefficient.dat",
            assessment: ForceCoefficientsAssessment(isReliable: true, sampleCount: 300, trailingRelativeVariation: 0.002, message: "Trailing variation 0.2 %"),
            dragDirection: "(1 0 0)", liftDirection: "(0 0 1)", history: history, referenceArea: 0.12
        )
        model.isComputeBusy = true
        model.isSimulationRunning = true
        model.computeProgress = 0.42
        model.computeDetail = "simpleFoam · step 420 / 1000 · 42 % · ETA 3 min"
        model.statusMessage = model.computeDetail

        let exports = bundle.appendingPathComponent("exports/CFD/demo_case", isDirectory: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        let image = NSImage(size: NSSize(width: 64, height: 40), flipped: false) { rect in
            NSColor.systemTeal.setFill(); rect.fill(); return true
        }
        try XCTUnwrap(CompanionPreviewRegistry.pngData(image, maxDimension: 64))
            .write(to: exports.appendingPathComponent("cfd-demo_case_v001.png"))
        try Data("secret".utf8).write(to: bundle.appendingPathComponent("project.json"))
        // Jet videos: an older series and a newer one in a subfolder.
        let rocket = bundle.appendingPathComponent("exports/Rocket", isDirectory: true)
        let newer = rocket.appendingPathComponent("neue Aufnahmen", isDirectory: true)
        try FileManager.default.createDirectory(at: newer, withIntermediateDirectories: true)
        for mode in RocketJetDisplayMode.allCases {
            let old = rocket.appendingPathComponent("Flügel-Demo-rocket-jet-\(mode.rawValue)_v001.mp4")
            try Data("old".utf8).write(to: old)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3_600)], ofItemAtPath: old.path)
        }
        try Data("new".utf8).write(to: newer.appendingPathComponent("Flügel-Demo-rocket-jet-schlieren_v002.mp4"))
        return model
    }

    private func startController(model: WorkbenchModel, port: UInt16, loopbackOnly: Bool) async throws -> CompanionController {
        let settings = CompanionSettings(defaults: makeTemporaryDefaults("companion"))
        settings.port = port
        settings.isEnabled = true
        let controller = CompanionController(settings: settings)
        if loopbackOnly { controller.bindingProvider = { CompanionBinding() } }
        controller.attach(model)
        for _ in 0..<100 where controller.status != .running {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        return controller
    }

    func testServerEnforcesTokenAndServesStateOverLoopback() async throws {
        let model = try makeDemoModel()
        var port = UInt16.random(in: 30_000...48_000)
        var controller = try await startController(model: model, port: port, loopbackOnly: true)
        for _ in 0..<3 where controller.status != .running {
            // A random port can be taken; try another one.
            controller.stop()
            port = UInt16.random(in: 30_000...48_000)
            controller = try await startController(model: model, port: port, loopbackOnly: true)
        }
        defer { controller.stop() }
        XCTAssertEqual(controller.status, .running)
        XCTAssertNil(controller.binding.tailscaleIPv4)
        let token = controller.settings.token
        let base = "http://127.0.0.1:\(port)"
        let session = URLSession(configuration: .ephemeral)
        func status(_ request: URLRequest) async throws -> (Int, Data, HTTPURLResponse) {
            let (data, response) = try await session.data(for: request)
            let http = try XCTUnwrap(response as? HTTPURLResponse)
            return (http.statusCode, data, http)
        }
        func expect(_ request: URLRequest, _ code: Int, _ message: String = "", line: UInt = #line) async throws {
            let actual = try await status(request).0
            XCTAssertEqual(actual, code, message, line: line)
        }
        func get(_ path: String, bearer: String? = nil) -> URLRequest {
            var request = URLRequest(url: URL(string: base + path)!)
            if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
            return request
        }

        // No or wrong token.
        try await expect(get("/api/state"), 401)
        try await expect(get("/api/state", bearer: "wrong"), 401)
        // The page shell is public (labels only) so any browser can start a session.
        let shell = try await status(get("/"))
        XCTAssertEqual(shell.0, 200)
        XCTAssertNil(shell.2.value(forHTTPHeaderField: "Access-Control-Allow-Origin"))
        XCTAssertFalse(String(decoding: shell.1, as: UTF8.self).contains("Flügel-Demo"), "No project data without the token")
        try await expect(get("/api/snapshot.png"), 401)
        // The logo and manifest load before a session exists.
        let icon = try await status(get("/apple-touch-icon.png"))
        XCTAssertEqual(icon.0, 200)
        XCTAssertEqual(icon.2.value(forHTTPHeaderField: "Content-Type"), "image/png")
        XCTAssertEqual(NSBitmapImageRep(data: icon.1)?.pixelsWide, 180)
        try await expect(get("/manifest.webmanifest"), 200)
        try await expect(get("/api/rocket.png"), 401)
        try await expect(get("/files/CFD/demo_case/cfd-demo_case_v001.png"), 401)

        // State with the token.
        let state = try await status(get("/api/state", bearer: token))
        XCTAssertEqual(state.0, 200)
        let decoded = try CompanionStateEncoding.decoder().decode(CompanionState.self, from: state.1)
        XCTAssertEqual(decoded.project.name, "Flügel-Demo")
        XCTAssertEqual(decoded.compute.detail, "simpleFoam · step 420 / 1000 · 42 % · ETA 3 min")
        XCTAssertEqual(decoded.compute.status, "running")
        XCTAssertEqual(decoded.cfd.forces?.cd ?? 0, 0.3104, accuracy: 1e-9)
        XCTAssertEqual(decoded.files.filter { $0.path.hasPrefix("CFD/") }.map(\.path), ["CFD/demo_case/cfd-demo_case_v001.png"])
        // Every jet view is offered, newest file per view, with a working signed link.
        XCTAssertEqual(decoded.rocket.videos.map(\.mode), RocketJetDisplayMode.allCases.map(\.rawValue))
        let schlieren = try XCTUnwrap(decoded.rocket.videos.first { $0.mode == "schlieren" })
        XCTAssertEqual(schlieren.file.path, "Rocket/neue Aufnahmen/Flügel-Demo-rocket-jet-schlieren_v002.mp4")
        XCTAssertEqual(schlieren.file.signature, CompanionFiles.signature(token: token, path: schlieren.file.path))
        let encodedPath = schlieren.file.path.split(separator: "/").map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)! }.joined(separator: "/")
        let (videoData, videoResponse) = try await URLSession(configuration: .ephemeral)
            .data(from: URL(string: base + "/files/" + encodedPath + "?s=" + schlieren.file.signature + "&download=1")!)
        XCTAssertEqual((videoResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(decoding: videoData, as: UTF8.self), "new")
        XCTAssertTrue((videoResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.hasPrefix("attachment") == true)
        XCTAssertTrue(decoded.actions.first { $0.id == "cfd.cancel" }?.isEnabled == true)
        XCTAssertTrue(decoded.actions.first { $0.id == "cfd.solve" }?.isEnabled == false)

        // QR link: token in the query becomes an HttpOnly cookie and moves to the
        // fragment, so "Open in Safari" keeps it.
        let noRedirect = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        let (_, redirectResponse) = try await noRedirect.data(for: get("/?t=\(token)"))
        let redirect = try XCTUnwrap(redirectResponse as? HTTPURLResponse)
        XCTAssertEqual(redirect.statusCode, 303)
        XCTAssertEqual(redirect.value(forHTTPHeaderField: "Location"), "/#t=\(token)")
        XCTAssertTrue(redirect.value(forHTTPHeaderField: "Set-Cookie")?.contains("HttpOnly; SameSite=Strict") == true)
        let page = try await status(get("/?t=\(token)"))
        XCTAssertEqual(page.0, 200)
        XCTAssertTrue(String(decoding: page.1, as: UTF8.self).contains("/app.js"))
        let cookie = session.configuration.httpCookieStorage?.cookies?.first { $0.name == CompanionAuth.cookieName }
        XCTAssertEqual(cookie?.isHTTPOnly, true)
        try await expect(get("/api/state"), 200, "The cookie authenticates follow-up requests")

        // A second browser (Safari after the code scanner) starts its own session
        // from the fragment token via a bearer header.
        let safari = URLSession(configuration: .ephemeral)
        let (_, before) = try await safari.data(for: get("/api/state"))
        XCTAssertEqual((before as? HTTPURLResponse)?.statusCode, 401)
        var sessionRequest = get("/api/session", bearer: token)
        sessionRequest.httpMethod = "POST"
        let (_, withoutHeader) = try await safari.data(for: sessionRequest)
        XCTAssertEqual((withoutHeader as? HTTPURLResponse)?.statusCode, 403)
        sessionRequest.setValue("1", forHTTPHeaderField: "X-Kernfield-Request")
        let (_, started) = try await safari.data(for: sessionRequest)
        XCTAssertEqual((started as? HTTPURLResponse)?.statusCode, 204)
        let (_, after) = try await safari.data(for: get("/api/state"))
        XCTAssertEqual((after as? HTTPURLResponse)?.statusCode, 200)
        var wrongSession = get("/api/session", bearer: "wrong")
        wrongSession.httpMethod = "POST"
        wrongSession.setValue("1", forHTTPHeaderField: "X-Kernfield-Request")
        let (_, rejected) = try await URLSession(configuration: .ephemeral).data(for: wrongSession)
        XCTAssertEqual((rejected as? HTTPURLResponse)?.statusCode, 401)

        // Files: downloads inside exports only.
        try await expect(get("/files/CFD/demo_case/cfd-demo_case_v001.png", bearer: token), 200)
        try await expect(get("/files/..%2Fproject.json", bearer: token), 404)
        var ranged = get("/files/CFD/demo_case/cfd-demo_case_v001.png", bearer: token)
        ranged.setValue("bytes=0-9", forHTTPHeaderField: "Range")
        // Signed links work without any cookie (iOS video player, downloads),
        // for exactly the signed file.
        let signature = CompanionFiles.signature(token: token, path: "CFD/demo_case/cfd-demo_case_v001.png")
        XCTAssertEqual(decoded.files.first { $0.path == "CFD/demo_case/cfd-demo_case_v001.png" }?.signature, signature)
        let cookieless = URLSession(configuration: .ephemeral)
        func cookielessStatus(_ path: String) async throws -> HTTPURLResponse {
            let (_, response) = try await cookieless.data(from: URL(string: base + path)!)
            return try XCTUnwrap(response as? HTTPURLResponse)
        }
        let signed = try await cookielessStatus("/files/CFD/demo_case/cfd-demo_case_v001.png?s=\(signature)")
        XCTAssertEqual(signed.statusCode, 200)
        XCTAssertTrue(signed.value(forHTTPHeaderField: "Content-Disposition")?.hasPrefix("inline") == true)
        let download = try await cookielessStatus("/files/CFD/demo_case/cfd-demo_case_v001.png?s=\(signature)&download=1")
        XCTAssertTrue(download.value(forHTTPHeaderField: "Content-Disposition")?.hasPrefix("attachment") == true)
        let wrongSignature = try await cookielessStatus("/files/CFD/demo_case/cfd-demo_case_v001.png?s=wrong")
        XCTAssertEqual(wrongSignature.statusCode, 401)
        let otherPath = try await cookielessStatus("/files/..%2Fproject.json?s=\(signature)")
        XCTAssertEqual(otherPath.statusCode, 401, "A signature is bound to its path")
        let framed = try await status(get("/files/CFD/demo_case/cfd-demo_case_v001.png", bearer: token))
        XCTAssertEqual(framed.2.value(forHTTPHeaderField: "X-Frame-Options"), "SAMEORIGIN", "Files open in the page's viewer")
        let partial = try await status(ranged)
        XCTAssertEqual(partial.0, 206)
        XCTAssertEqual(partial.1.count, 10)

        // Actions need the custom header and a confirmation.
        var action = get("/api/actions/report.create", bearer: token)
        action.httpMethod = "POST"
        action.httpBody = Data(#"{"confirmed":true,"module":"cfd"}"#.utf8)
        action.setValue("application/json", forHTTPHeaderField: "Content-Type")
        try await expect(action, 403)
        action.setValue("1", forHTTPHeaderField: "X-Kernfield-Request")
        action.setValue("http://evil.example", forHTTPHeaderField: "Origin")
        try await expect(action, 403)
        action.setValue(nil, forHTTPHeaderField: "Origin")
        var unconfirmed = action
        unconfirmed.httpBody = Data(#"{"confirmed":false}"#.utf8)
        try await expect(unconfirmed, 400)
        var unavailable = action
        unavailable.url = URL(string: base + "/api/actions/cfd.solve")
        try await expect(unavailable, 409, "Solver already running")
        try await expect(action, 202)

        // The phone's chosen module decides the folder: CFD here.
        let reports = model.cfdExportsDirectoryURL!
        var report: URL?
        for _ in 0..<100 where report == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            report = try FileManager.default.contentsOfDirectory(at: reports, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix("kernfield-report_v") }
        }
        let html = try String(contentsOf: try XCTUnwrap(report), encoding: .utf8)
        XCTAssertTrue(html.contains("182340"), "checkMesh summary")
        XCTAssertTrue(html.contains("snappyHexMesh"), "Solver timing")
        XCTAssertTrue(html.contains("<svg"), "Force history chart")
        XCTAssertTrue(html.contains("data:image/png;base64"), "Exported view image")

        // Rate limit: six actions per minute (one used above).
        var codes: [Int] = []
        for _ in 0..<6 { codes.append(try await status(unavailable).0) }
        XCTAssertEqual(codes.last, 429)
    }

    /// Regression: an NWListener on the Tailscale (utun) address accepted
    /// connections and failed them with ENOTCONN, so phones never got a reply.
    func testServerAnswersOnTheTailscaleAddress() async throws {
        let binding = TailscaleAddressSelector.current()
        guard let address = binding.tailscaleIPv4 ?? binding.tailscaleIPv6 else {
            throw XCTSkip("Tailscale is not running on this Mac.")
        }
        let model = try makeDemoModel()
        var port = UInt16.random(in: 30_000...48_000)
        var controller = try await startController(model: model, port: port, loopbackOnly: false)
        for _ in 0..<3 where controller.status != .running {
            controller.stop()
            port = UInt16.random(in: 30_000...48_000)
            controller = try await startController(model: model, port: port, loopbackOnly: false)
        }
        defer { controller.stop() }
        XCTAssertTrue(controller.isListeningOnTailscale)
        XCTAssertFalse(controller.binding.listenAddresses.contains { $0.hasPrefix("192.168.") || $0.hasPrefix("10.") })

        let host = address.contains(":") ? "[\(address)]" : address
        let session = URLSession(configuration: .ephemeral)
        var request = URLRequest(url: URL(string: "http://\(host):\(port)/api/state")!)
        request.timeoutInterval = 5
        request.setValue("Bearer \(controller.settings.token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(try CompanionStateEncoding.decoder().decode(CompanionState.self, from: data).project.name, "Flügel-Demo")

        // The built-in self-test reaches the same verdict.
        for _ in 0..<100 {
            if case .reachable = controller.tailnetCheck { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard case .reachable = controller.tailnetCheck else {
            return XCTFail("Self-test: \(controller.tailnetCheck)")
        }
        XCTAssertTrue(controller.pageURL?.hasPrefix("http://\(binding.preferredRemoteHost ?? "")") == true, "Settings show the Tailscale address")
    }

    /// Manual check: serves the demo page on the Mac's Tailscale address and
    /// localhost for KERNFIELD_COMPANION_HARNESS seconds (via TEST_RUNNER_ env).
    func testServeDemoPageForManualCheck() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let seconds = environment["KERNFIELD_COMPANION_HARNESS"].flatMap(Double.init) else {
            throw XCTSkip("Set TEST_RUNNER_KERNFIELD_COMPANION_HARNESS=<seconds> to serve the demo page.")
        }
        let model = try makeDemoModel()
        // A short jet run (as in RocketJetSolverTests) so the phone flow finishes in seconds.
        var jet = RocketJetSimulationSettings()
        jet.resolution = .coarse
        jet.automaticDomain = false
        jet.simulatesEngineInterior = false
        jet.runUntilConverged = false
        jet.domainLengthExitDiameters = 6
        jet.domainRadiusExitDiameters = 2
        jet.frameCount = 40
        let performance = RocketIdealPerformance.evaluate(settings: model.rocketSettings)
        let plan = RocketJetSimulation.plan(settings: jet, performance: performance, gamma: model.rocketSettings.propellant.gamma)
        let flowThrough = Double(plan.nx) * plan.cellSize / performance.exitVelocityMPS
        jet.automaticTiming = false
        jet.igniterMilliseconds = 0.5 * flowThrough * 1000
        jet.rampStartMilliseconds = 0.3 * flowThrough * 1000
        jet.rampMilliseconds = 0.6 * flowThrough * 1000
        jet.durationMilliseconds = 3 * flowThrough * 1000
        model.rocketJetSettings = jet
        let controller = try await startController(model: model, port: 8797, loopbackOnly: false)
        defer { controller.stop() }

        // A live viewer with time steps, so snapshot and time video are exercised.
        let mesh = Self.demoMesh(phase: 0)
        let series = ResultsTimeSeries(times: [0.1, 0.2, 0.3, 0.4]) { index in
            var frame = Self.demoMesh(phase: Float(index))
            frame.claySurface = false
            return frame
        }
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 720, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ResultsPreviewView(
            mesh: mesh, deformationScale: .constant(0), showDeformationSlider: false,
            exportBaseName: "cfd-demo_case", exportDirectoryURL: model.cfdExportsDirectoryURL, timeSeries: series
        ).padding())
        window.orderFront(nil)
        defer { window.close() }

        let lines = [controller.pairingURL ?? "-", controller.localPairingURL]
        if let out = environment["KERNFIELD_COMPANION_HARNESS_OUT"] {
            try lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
        let end = Date().addingTimeInterval(seconds)
        var diverged = false
        while Date() < end {
            try await Task.sleep(nanoseconds: 500_000_000)
            if !diverged, Date() > end.addingTimeInterval(-seconds / 2) {
                // Let the phone see a divergence event and the toast.
                diverged = true
                model.computeDetail = "simpleFoam · solution diverged (NaN) · stopping…"
                try await Task.sleep(nanoseconds: 1_500_000_000)
                model.statusMessage = "simpleFoam diverged at time step 431: the solution became NaN and the run was stopped."
                model.isSimulationRunning = false
                model.isComputeBusy = false
                model.computeProgress = 0
            }
        }
    }

    nonisolated private static func demoMesh(phase: Float) -> ResultsMeshData {
        var vertices: [SIMD3<Float>] = []
        var scalars: [Float] = []
        var indices: [UInt32] = []
        let n = 24
        for i in 0...n {
            for j in 0...n {
                let u = Float(i) / Float(n) * .pi, v = Float(j) / Float(n) * 2 * .pi
                vertices.append(SIMD3(2 * sin(u) * cos(v), 0.6 * sin(u) * sin(v), 0.6 * cos(u)))
                scalars.append(sin(u * 3 + phase) * cos(v))
            }
        }
        for i in 0..<n {
            for j in 0..<n {
                let a = UInt32(i * (n + 1) + j), b = a + UInt32(n + 1)
                indices += [a, b, a + 1, a + 1, b, b + 1]
            }
        }
        return ResultsMeshData(vertices: vertices, displacements: nil, scalars: scalars, indices: indices,
                               scalarLabel: "Cp", scalarUnit: "", minScalar: -1, maxScalar: 1)
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    // The async variant of this delegate method crashes the Swift 6.4 compiler (SILGen thunk).
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
