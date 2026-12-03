import XCTest
@testable import Kernfield___Open_Engineering_Workbench

/// Phone companion: token auth, Tailscale address selection, HTTP parsing,
/// file access and the JSON state served to the phone.
final class CompanionTests: XCTestCase {
    // MARK: - Token and auth

    func testGeneratedTokensAreLongRandomAndURLSafe() {
        let a = CompanionToken.generate()
        let b = CompanionToken.generate()
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a.count, 43)
        XCTAssertTrue(CompanionToken.isWellFormed(a))
        XCTAssertFalse(a.contains("+") || a.contains("/") || a.contains("="))
        XCTAssertFalse(CompanionToken.isWellFormed("short"))
        XCTAssertFalse(CompanionToken.isWellFormed(String(repeating: "a", count: 40) + "<>"))
    }

    func testConstantTimeComparison() {
        let token = CompanionToken.generate()
        XCTAssertTrue(CompanionToken.constantTimeEquals(token, token))
        XCTAssertFalse(CompanionToken.constantTimeEquals(token + "x", token))
        XCTAssertFalse(CompanionToken.constantTimeEquals(String(token.dropLast()), token))
        XCTAssertFalse(CompanionToken.constantTimeEquals("", token))
        XCTAssertFalse(CompanionToken.constantTimeEquals("", ""), "An empty expected token must never match")
    }

    private func request(_ method: String = "GET", path: String = "/", query: [String: String] = [:], headers: [String: String] = [:]) -> CompanionHTTPRequest {
        CompanionHTTPRequest(method: method, path: path, queryItems: query, headers: headers, body: Data())
    }

    func testCredentialSources() {
        XCTAssertEqual(CompanionAuth.credential(for: request(headers: ["authorization": "Bearer abc"])), .bearer("abc"))
        XCTAssertEqual(CompanionAuth.credential(for: request(headers: ["cookie": "a=1; kf_session=xyz; b=2"])), .cookie("xyz"))
        XCTAssertEqual(CompanionAuth.credential(for: request(query: ["t": "q"])), .query("q"))
        XCTAssertEqual(CompanionAuth.credential(for: request("POST", query: ["t": "q"])), .none, "Query tokens only open the page")
        XCTAssertEqual(CompanionAuth.credential(for: request()), .none)
    }

    func testAuthDecisionsAndThrottling() {
        let token = CompanionToken.generate()
        let limiter = CompanionRateLimiter(limit: 3, window: 60)
        let now = Date()
        XCTAssertEqual(CompanionAuth.decide(credential: .cookie(token), expectedToken: token, remoteHost: "100.1.2.3", limiter: limiter, now: now), .allowed)
        XCTAssertEqual(CompanionAuth.decide(credential: .bearer(token), expectedToken: token, remoteHost: "100.1.2.3", limiter: limiter, now: now), .allowed)
        XCTAssertEqual(CompanionAuth.decide(credential: .query(token), expectedToken: token, remoteHost: "100.1.2.3", limiter: limiter, now: now), .allowedSetCookie)
        XCTAssertEqual(CompanionAuth.decide(credential: .none, expectedToken: token, remoteHost: "100.1.2.3", limiter: limiter, now: now), .denied)
        XCTAssertEqual(CompanionAuth.decide(credential: .cookie("wrong"), expectedToken: token, remoteHost: "100.1.2.3", limiter: limiter, now: now), .denied)
        XCTAssertEqual(CompanionAuth.decide(credential: .cookie("wrong"), expectedToken: token, remoteHost: "100.1.2.3", limiter: limiter, now: now), .denied)
        // Three failures: even the right token is throttled for this client …
        XCTAssertEqual(CompanionAuth.decide(credential: .cookie(token), expectedToken: token, remoteHost: "100.1.2.3", limiter: limiter, now: now), .throttled)
        // … but not for another client, and not after the window.
        XCTAssertEqual(CompanionAuth.decide(credential: .cookie(token), expectedToken: token, remoteHost: "100.9.9.9", limiter: limiter, now: now), .allowed)
        XCTAssertEqual(CompanionAuth.decide(credential: .cookie(token), expectedToken: token, remoteHost: "100.1.2.3", limiter: limiter, now: now.addingTimeInterval(61)), .allowed)
    }

    func testActionRateLimiter() {
        let limiter = CompanionRateLimiter(limit: 2, window: 10)
        let now = Date()
        XCTAssertTrue(limiter.allow(key: "a", now: now))
        XCTAssertTrue(limiter.allow(key: "a", now: now.addingTimeInterval(1)))
        XCTAssertFalse(limiter.allow(key: "a", now: now.addingTimeInterval(2)))
        XCTAssertTrue(limiter.allow(key: "a", now: now.addingTimeInterval(10.5)))
    }

    func testSettingsKeepTokenAndValidateNtfyURL() {
        let defaults = makeTemporaryDefaults("companion")
        let settings = CompanionSettings(defaults: defaults)
        XCTAssertFalse(settings.isEnabled, "The companion is opt-in")
        XCTAssertEqual(settings.port, CompanionSettings.defaultPort)
        XCTAssertTrue(CompanionToken.isWellFormed(settings.token))
        XCTAssertEqual(CompanionSettings(defaults: defaults).token, settings.token)
        let old = settings.token
        settings.regenerateToken()
        XCTAssertNotEqual(settings.token, old)
        XCTAssertEqual(CompanionSettings(defaults: defaults).token, settings.token)

        settings.ntfyTopicURL = "https://ntfy.sh/kernfield-abc"
        XCTAssertNotNil(settings.ntfyURL)
        for invalid in ["", "ntfy.sh/topic", "ftp://ntfy.sh/topic", "https://ntfy.sh/", "javascript:alert(1)"] {
            settings.ntfyTopicURL = invalid
            XCTAssertNil(settings.ntfyURL, invalid)
        }
    }

    @MainActor
    func testHomeHubManifestAndConnectorAuthentication() throws {
        let defaults = makeTemporaryDefaults("homehub")
        let settings = CompanionSettings(defaults: defaults)
        XCTAssertFalse(settings.homeHubEnabled)
        XCTAssertTrue(CompanionToken.isWellFormed(settings.homeHubToken))
        XCTAssertNotEqual(settings.homeHubToken, settings.token)
        XCTAssertEqual(CompanionSettings(defaults: defaults).homeHubToken, settings.homeHubToken)
        let data = try XCTUnwrap(HomeHubAdapter.shared.manifestData(token: settings.homeHubToken))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(manifest["id"] as? String, "kernfield")
        XCTAssertEqual(manifest["baseURL"] as? String, "http://127.0.0.1:8892")
        XCTAssertEqual((manifest["ui"] as? [String: String])?["path"], "/homehub/v1/ui/")
        XCTAssertEqual((manifest["routes"] as? [[String: String]])?.map { $0["permission"] }, ["read", "read"])
        XCTAssertFalse(HomeHubAdapter.authorizes(request(headers: [:]), token: settings.homeHubToken))
        XCTAssertFalse(HomeHubAdapter.authorizes(request(headers: ["authorization": "Bearer \(settings.token)"]), token: settings.homeHubToken))
        XCTAssertTrue(HomeHubAdapter.authorizes(request(headers: ["authorization": "Bearer \(settings.homeHubToken)"]), token: settings.homeHubToken))
        XCTAssertFalse(HomeHubWebPage.html.contains(settings.homeHubToken))
        XCTAssertFalse(HomeHubWebPage.js.contains(settings.homeHubToken))
    }

    // MARK: - Tailscale address selection

    func testTailscaleAddressRanges() {
        XCTAssertTrue(TailscaleAddressSelector.isTailscaleIPv4("100.64.0.1"))
        XCTAssertTrue(TailscaleAddressSelector.isTailscaleIPv4("100.100.10.10"))
        XCTAssertTrue(TailscaleAddressSelector.isTailscaleIPv4("100.127.255.254"))
        XCTAssertFalse(TailscaleAddressSelector.isTailscaleIPv4("100.63.255.255"))
        XCTAssertFalse(TailscaleAddressSelector.isTailscaleIPv4("100.128.0.1"))
        XCTAssertFalse(TailscaleAddressSelector.isTailscaleIPv4("192.0.2.111"))
        XCTAssertFalse(TailscaleAddressSelector.isTailscaleIPv4("100.64.0"))
        XCTAssertTrue(TailscaleAddressSelector.isTailscaleIPv6("fd7a:115c:a1e0::1"))
        XCTAssertTrue(TailscaleAddressSelector.isTailscaleIPv6("fd7a:115c:a1e0::abcd:ef01:2345:6789%utun4"))
        XCTAssertFalse(TailscaleAddressSelector.isTailscaleIPv6("fd7a:115c:a1e1::1"))
        XCTAssertFalse(TailscaleAddressSelector.isTailscaleIPv6("fe80::1"))
        XCTAssertFalse(TailscaleAddressSelector.isTailscaleIPv6("not-an-address"))
    }

    func testSelectsTailscaleInterfaceAndKeepsLoopback() {
        let addresses = [
            NetworkInterfaceAddress(interface: "lo0", address: "127.0.0.1", isIPv6: false),
            NetworkInterfaceAddress(interface: "en0", address: "192.0.2.111", isIPv6: false),
            // Carrier-grade NAT on Wi-Fi: same range, but not Tailscale.
            NetworkInterfaceAddress(interface: "en1", address: "100.100.20.20", isIPv6: false),
            NetworkInterfaceAddress(interface: "utun2", address: "fe80::1%utun2", isIPv6: true),
            NetworkInterfaceAddress(interface: "utun4", address: "100.100.10.10", isIPv6: false),
            NetworkInterfaceAddress(interface: "utun4", address: "fd7a:115c:a1e0::1234:5678", isIPv6: true),
        ]
        let binding = TailscaleAddressSelector.select(from: addresses)
        XCTAssertEqual(binding.tailscaleIPv4, "100.100.10.10")
        XCTAssertEqual(binding.tailscaleIPv6, "fd7a:115c:a1e0::1234:5678")
        XCTAssertEqual(binding.interface, "utun4")
        XCTAssertEqual(binding.listenAddresses, ["100.100.10.10", "fd7a:115c:a1e0::1234:5678", "127.0.0.1"])
        XCTAssertEqual(binding.preferredRemoteHost, "100.100.10.10")
        XCTAssertFalse(binding.listenAddresses.contains("192.0.2.111"))
        XCTAssertFalse(binding.listenAddresses.contains("0.0.0.0"))
    }

    func testIPv4OnlyTailscaleOnUtunAndFallbacks() {
        let ipv4Only = TailscaleAddressSelector.select(from: [
            NetworkInterfaceAddress(interface: "en1", address: "100.100.20.20", isIPv6: false),
            NetworkInterfaceAddress(interface: "utun4", address: "100.100.10.10", isIPv6: false),
        ])
        XCTAssertEqual(ipv4Only.tailscaleIPv4, "100.100.10.10")
        XCTAssertNil(ipv4Only.tailscaleIPv6)

        let down = TailscaleAddressSelector.select(from: [
            NetworkInterfaceAddress(interface: "utun4", address: "100.100.10.10", isIPv6: false, isUp: false),
        ])
        XCTAssertFalse(down.hasTailscale)

        let none = TailscaleAddressSelector.select(from: [
            NetworkInterfaceAddress(interface: "en0", address: "192.168.1.5", isIPv6: false),
            NetworkInterfaceAddress(interface: "en1", address: "100.100.20.20", isIPv6: false),
        ])
        XCTAssertFalse(none.hasTailscale)
        XCTAssertEqual(none.listenAddresses, ["127.0.0.1"], "Without Tailscale only loopback is bound")
        XCTAssertNil(none.preferredRemoteHost)

        let ipv6Only = TailscaleAddressSelector.select(from: [
            NetworkInterfaceAddress(interface: "utun3", address: "fd7a:115c:a1e0::9", isIPv6: true),
        ])
        XCTAssertEqual(ipv6Only.preferredRemoteHost, "[fd7a:115c:a1e0::9]")
    }

    func testRocketVideoNamesAndNewestPerView() {
        XCTAssertEqual(CompanionFiles.rocketVideoMode(fileName: "Test-17-rocket-jet-schlieren_v003.mp4")?.mode, "schlieren")
        XCTAssertEqual(CompanionFiles.rocketVideoMode(fileName: "Test-17-rocket-jet-schlieren_v003.mp4")?.version, 3)
        XCTAssertEqual(CompanionFiles.rocketVideoMode(fileName: "Flügel-rocket-jet-visual_v012.MP4")?.mode, "visual")
        XCTAssertNil(CompanionFiles.rocketVideoMode(fileName: "cfd-case-time_v001.mp4"))
        XCTAssertNil(CompanionFiles.rocketVideoMode(fileName: "x-rocket-jet-visual_v001.png"))
        XCTAssertNil(CompanionFiles.rocketVideoMode(fileName: "x-rocket-jet-_v001.mp4"))

        func file(_ path: String, _ minutes: Double) -> CompanionFileInfo {
            CompanionFileInfo(path: path, name: String(path.split(separator: "/").last!), kind: "video", sizeBytes: 1,
                              modifiedAt: Date(timeIntervalSince1970: minutes * 60))
        }
        let files = [
            file("Rocket/T-rocket-jet-visual_v001.mp4", 1),
            file("Rocket/T-rocket-jet-visual_v003.mp4", 5),
            file("Rocket/neue Aufnahmen/T-rocket-jet-visual_v004.mp4", 9),
            file("Rocket/T-rocket-jet-schlieren_v002.mp4", 4),
            file("Rocket/T-rocket-jet-pressure_v001.mp4", 4),
            file("Rocket/T-rocket-jet-mach_v001.mp4", 4),
            file("Rocket/notes.mp4", 10),
        ]
        let latest = CompanionFiles.latestRocketVideos(files, modeOrder: RocketJetDisplayMode.allCases.map(\.rawValue))
        XCTAssertEqual(latest.map(\.mode), ["visual", "pressure", "schlieren", "mach"], "Display order, unknown views last")
        XCTAssertEqual(latest.first?.file.path, "Rocket/neue Aufnahmen/T-rocket-jet-visual_v004.mp4", "Newest, also in subfolders")
    }

    func testPageNeverOpensNewTabsAndViewerCanAlwaysClose() {
        let html = CompanionWebPage.html()
        let script = CompanionWebPage.script()
        XCTAssertFalse(html.contains("_blank"), "New tabs had no way back")
        // The only new window: a PDF from the home-screen app, which has no back
        // button for in-place navigation and shows the overlay with Done.
        XCTAssertEqual(script.components(separatedBy: "_blank").count - 1, 1)
        XCTAssertTrue(script.contains("if (navigator.standalone) { event.preventDefault(); window.open(href, \"_blank\"); }"))
        XCTAssertTrue(html.contains("id=\"viewer-close\"") && html.contains("id=\"viewer-back\""))
        XCTAssertTrue(script.contains("popstate") && script.contains("Escape") && script.contains("touchend"))
        XCTAssertTrue(html.contains("id=\"jet-modes\""))
    }

    func testMagicDNSNameFromTailscaleStatus() {
        let json = #"{"Self":{"DNSName":"kepler.taila053fa.ts.net.","TailscaleIPs":["100.100.10.10"]},"MagicDNSSuffix":"taila053fa.ts.net"}"#
        XCTAssertEqual(TailscaleCLI.dnsName(fromStatusJSON: Data(json.utf8)), "kepler.taila053fa.ts.net")
        XCTAssertNil(TailscaleCLI.dnsName(fromStatusJSON: Data(#"{"Self":{"DNSName":""}}"#.utf8)))
        XCTAssertNil(TailscaleCLI.dnsName(fromStatusJSON: Data(#"{"Self":{"DNSName":"evil host/<x>."}}"#.utf8)))
        XCTAssertNil(TailscaleCLI.dnsName(fromStatusJSON: Data("not json".utf8)))
    }

    func testListeningSocketBindsOnlyTheGivenAddress() throws {
        let port = UInt16.random(in: 30_000...48_000)
        guard case .success(let fd) = CompanionHTTPServer.makeListeningSocket(address: "127.0.0.1", port: port) else {
            throw XCTSkip("Port \(port) is busy")
        }
        defer { close(fd) }
        var storage = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        XCTAssertEqual(storage.sin_addr.s_addr, inet_addr("127.0.0.1"), "Never the wildcard address")
        XCTAssertEqual(UInt16(bigEndian: storage.sin_port), port)
        guard case .failure(let message) = CompanionHTTPServer.makeListeningSocket(address: "127.0.0.1", port: port) else {
            return XCTFail("The second bind on the same port must fail")
        }
        XCTAssertTrue(message.localizedCaseInsensitiveContains("in use"), message)
        guard case .failure = CompanionHTTPServer.makeListeningSocket(address: "not-an-ip", port: port) else {
            return XCTFail("Invalid address")
        }
    }

    func testSystemAddressesIncludeLoopback() {
        XCTAssertTrue(TailscaleAddressSelector.systemAddresses().contains { $0.address == "127.0.0.1" })
    }

    // MARK: - HTTP

    func testParsesCompleteRequestWithBody() {
        let raw = "POST /api/actions/cfd.solve?x=1&t=a%20b HTTP/1.1\r\nHost: 100.100.10.10:8787\r\nContent-Type: application/json\r\nContent-Length: 18\r\n\r\n{\"confirmed\":true}"
        guard case .complete(let request) = CompanionHTTPParser.parse(Data(raw.utf8)) else {
            return XCTFail("Expected a complete request")
        }
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/api/actions/cfd.solve")
        XCTAssertEqual(request.queryItems["t"], "a b")
        XCTAssertEqual(request.header("Host"), "100.100.10.10:8787")
        XCTAssertEqual(String(decoding: request.body, as: UTF8.self), "{\"confirmed\":true}")
    }

    func testRejectsIncompleteInvalidAndOversizedRequests() {
        XCTAssertEqual(CompanionHTTPParser.parse(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)), .incomplete)
        XCTAssertEqual(CompanionHTTPParser.parse(Data("POST / HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc".utf8)), .incomplete)
        XCTAssertEqual(CompanionHTTPParser.parse(Data("GARBAGE\r\n\r\n".utf8)), .invalid)
        XCTAssertEqual(CompanionHTTPParser.parse(Data("GET http://evil/ HTTP/1.1\r\n\r\n".utf8)), .invalid)
        XCTAssertEqual(CompanionHTTPParser.parse(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)), .invalid)
        XCTAssertEqual(CompanionHTTPParser.parse(Data("POST / HTTP/1.1\r\nContent-Length: 999999\r\n\r\n".utf8)), .tooLarge)
        XCTAssertEqual(CompanionHTTPParser.parse(Data(repeating: 65, count: 20_000)), .tooLarge)
    }

    func testByteRanges() {
        XCTAssertEqual(CompanionHTTPParser.byteRange("bytes=0-99", length: 1000), 0...99)
        XCTAssertEqual(CompanionHTTPParser.byteRange("bytes=900-", length: 1000), 900...999)
        XCTAssertEqual(CompanionHTTPParser.byteRange("bytes=-100", length: 1000), 900...999)
        XCTAssertEqual(CompanionHTTPParser.byteRange("bytes=0-5000", length: 1000), 0...999)
        XCTAssertNil(CompanionHTTPParser.byteRange("bytes=1000-", length: 1000))
        XCTAssertNil(CompanionHTTPParser.byteRange("bytes=0-1,5-6", length: 1000))
        XCTAssertNil(CompanionHTTPParser.byteRange("items=0-1", length: 1000))
    }

    func testDownloadNamesKeepUmlauts() {
        XCTAssertEqual(
            CompanionMIME.contentDisposition("attachment", filename: "Flügel-jet.mp4"),
            "attachment; filename=\"Flugel-jet.mp4\"; filename*=UTF-8''Fl%C3%BCgel-jet.mp4"
        )
        XCTAssertEqual(CompanionMIME.contentDisposition("inline", filename: "a\"b.png"), "inline; filename=\"ab.png\"; filename*=UTF-8''a%22b.png")
    }

    func testResponsesCarrySecurityHeadersAndNoCORS() {
        let text = String(decoding: CompanionHTTPResponse.json(["a": 1]).serialized(), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(text.contains("Content-Security-Policy: default-src 'self'"))
        XCTAssertTrue(text.contains("X-Frame-Options: DENY"))
        XCTAssertTrue(text.contains("Cache-Control: no-store"))
        XCTAssertFalse(text.lowercased().contains("access-control-allow-origin"))
        let head = String(decoding: CompanionHTTPResponse.json(["a": 1]).serialized(headOnly: true), as: UTF8.self)
        XCTAssertTrue(head.hasSuffix("\r\n\r\n"))
    }

    // MARK: - Files

    func testFileResolutionStaysInsideExports() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("companion-\(UUID().uuidString)/exports")
        let run = root.appendingPathComponent("CFD/case_1")
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try Data("png".utf8).write(to: run.appendingPathComponent("view_v001.png"))
        try Data("secret".utf8).write(to: root.deletingLastPathComponent().appendingPathComponent("project.json"))
        try Data("x".utf8).write(to: run.appendingPathComponent("notes.txt"))
        try FileManager.default.createSymbolicLink(at: run.appendingPathComponent("escape.png"),
                                                   withDestinationURL: root.deletingLastPathComponent().appendingPathComponent("project.json"))

        XCTAssertNotNil(CompanionFiles.resolve(root: root, relativePath: "CFD/case_1/view_v001.png"))
        XCTAssertNil(CompanionFiles.resolve(root: root, relativePath: "../project.json"))
        XCTAssertNil(CompanionFiles.resolve(root: root, relativePath: "CFD/../../project.json"))
        XCTAssertNil(CompanionFiles.resolve(root: root, relativePath: "/etc/passwd"))
        XCTAssertNil(CompanionFiles.resolve(root: root, relativePath: "CFD/case_1/notes.txt"), "Only result file types")
        XCTAssertNil(CompanionFiles.resolve(root: root, relativePath: "CFD/case_1/escape.png"), "Symlinks out of exports")
        XCTAssertNil(CompanionFiles.resolve(root: root, relativePath: "CFD/case_1"))

        let listed = CompanionFiles.list(root: root)
        XCTAssertEqual(listed.map(\.path), ["CFD/case_1/view_v001.png"])
        XCTAssertEqual(listed.first?.kind, "image")
    }

    // MARK: - API state

    private func sampleState() -> CompanionState {
        CompanionState(
            generatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            statusMessage: "simpleFoam finished.",
            project: .init(name: "Wing", isSaved: true, moduleID: "cfd.openfoam", moduleTitle: "CFD", geometry: "wing.stl"),
            compute: .init(backend: "Colima", status: "running", statusText: "Running", isBusy: true,
                           isCFDSolverRunning: true, isFEMSolverRunning: false, progress: 0.42,
                           detail: "simpleFoam · step 420 / 1000 · 42 % · ETA 3 min"),
            cfd: .init(caseName: "Wing_wing", solver: "simpleFoam", step: "Run", analysisStatus: "running",
                       meshStatus: "Mesh finished", previewMode: "Surface", previewStatus: "",
                       forces: .init(cd: 0.31, cl: -0.02, dragNewton: 12.5, liftNewton: -0.8, referenceAreaSquareMetres: 0.12,
                                     isReliable: true, isTimeAveraged: false, assessment: "Stable", timeDirectory: "0",
                                     history: [[1, 0.5, 0.1], [2, 0.31, -0.02]])),
            fem: .init(caseName: nil, analysisStatus: nil, solveStatus: "No FEM solve yet."),
            rocket: .init(step: "Jet", isRunning: true, progress: 0.25, statusText: "T+ 1.20 ms · 25 % · 40 s left",
                          sizingText: "F≈1200 N", thrustNewton: 1200, ispSeaLevelSeconds: 250, ispVacuumSeconds: 290,
                          massFlowKgPerSecond: 0.49, exitMach: 3.1, resultKey: nil),
            preview: .init(isAvailable: false, label: "", hasTimeSeries: false),
            events: [CompanionEvent(id: 1, date: Date(timeIntervalSince1970: 1_800_000_000), level: .success, kind: .finished, message: "done")],
            actions: CompanionActionContext().infos(),
            files: [CompanionFileInfo(path: "CFD/Wing_wing/report_v001.html", name: "report_v001.html", kind: "report",
                                      sizeBytes: 2048, modifiedAt: Date(timeIntervalSince1970: 1_800_000_000))]
        )
    }

    func testStateEncodingIsStableAndRoundTrips() throws {
        let state = sampleState()
        let data = try CompanionStateEncoding.encoder().encode(state)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["generatedAt", "statusMessage", "project", "compute", "cfd", "fem", "rocket", "preview", "events", "actions", "files"])
        XCTAssertEqual(json["generatedAt"] as? String, "2027-01-15T08:00:00Z")
        let compute = try XCTUnwrap(json["compute"] as? [String: Any])
        XCTAssertEqual(compute["progress"] as? Double, 0.42)
        XCTAssertEqual(compute["detail"] as? String, "simpleFoam · step 420 / 1000 · 42 % · ETA 3 min")
        let forces = try XCTUnwrap((json["cfd"] as? [String: Any])?["forces"] as? [String: Any])
        XCTAssertEqual(forces["history"] as? [[Double]], [[1, 0.5, 0.1], [2, 0.31, -0.02]])
        let events = try XCTUnwrap(json["events"] as? [[String: Any]])
        XCTAssertEqual(events.first?["kind"] as? String, "finished")
        XCTAssertEqual(events.first?["level"] as? String, "success")
        let actions = try XCTUnwrap(json["actions"] as? [[String: Any]])
        XCTAssertEqual(actions.count, CompanionActionID.allCases.count)
        XCTAssertEqual(Set(actions.compactMap { $0["module"] as? String }), ["cfd", "fem", "rocket", "general"])
        let rocket = try XCTUnwrap(json["rocket"] as? [String: Any])
        XCTAssertEqual(rocket["progress"] as? Double, 0.25)
        XCTAssertEqual(rocket["statusText"] as? String, "T+ 1.20 ms · 25 % · 40 s left")
        XCTAssertNil(rocket["resultKey"], "No jet result yet")
        XCTAssertEqual(Set(actions.first?.keys.map { $0 } ?? []), ["id", "module", "title", "confirmation", "isEnabled", "reason", "isDestructive"])

        let decoded = try CompanionStateEncoding.decoder().decode(CompanionState.self, from: data)
        XCTAssertEqual(decoded, state)
        // Sorted keys: identical input gives byte-identical output.
        XCTAssertEqual(try CompanionStateEncoding.encoder().encode(decoded), data)
    }

    func testForcesEncodingDropsNonFiniteValuesAndDownsamples() throws {
        let history = (0..<1_000).map { ForceCoefficientSample(time: Double($0), cd: 0.3, cl: 0.01) }
            + [ForceCoefficientSample(time: 1_000, cd: .nan, cl: 0)]
        let result = ForceCoefficientsResult(
            cd: .infinity, cl: 0.01, dragForce: 1, liftForce: 0, timeDirectory: "1000", sourceFile: "coefficient.dat",
            assessment: ForceCoefficientsAssessment(isReliable: false, sampleCount: 1000, trailingRelativeVariation: 0.2, message: "Still changing"),
            dragDirection: nil, liftDirection: nil, history: history, referenceArea: 0.1
        )
        let forces = CompanionStateEncoding.forces(result)
        XCTAssertEqual(forces.cd, 0)
        XCTAssertEqual(forces.history.count, 400)
        XCTAssertEqual(forces.history.last, [999, 0.3, 0.01])
        XCTAssertFalse(forces.isReliable)
        XCTAssertNoThrow(try CompanionStateEncoding.encoder().encode(forces))
        XCTAssertEqual(CompanionStateEncoding.statusCode(.error(message: "x")), "error")
        XCTAssertEqual(CompanionStateEncoding.statusCode(.running), "running")
    }

    // MARK: - Actions and events

    func testActionAvailabilityFollowsTheWorkflow() {
        var context = CompanionActionContext()
        XCTAssertFalse(context.availability(.createCFDCase).enabled)
        context.hasGeometry = true
        XCTAssertTrue(context.availability(.createCFDCase).enabled)
        XCTAssertFalse(context.availability(.meshCFD).enabled)
        context.hasCFDCase = true
        XCTAssertTrue(context.availability(.meshCFD).enabled)
        XCTAssertFalse(context.availability(.startCFDSolver).enabled, "Needs a mesh")
        context.hasCFDMesh = true
        XCTAssertTrue(context.availability(.startCFDSolver).enabled)
        XCTAssertFalse(context.availability(.cancelCFDSolver).enabled)
        context.isCFDSolverRunning = true
        XCTAssertTrue(context.availability(.cancelCFDSolver).enabled)
        XCTAssertFalse(context.availability(.startCFDSolver).enabled)
        XCTAssertFalse(context.availability(.meshCFD).enabled)
        XCTAssertFalse(context.availability(.startFEMSolver).enabled)
        context.isCFDSolverRunning = false
        XCTAssertFalse(context.availability(.prepareVortexView).enabled)
        context.isCFDSolved = true
        XCTAssertTrue(context.availability(.prepareVortexView).enabled)
        XCTAssertFalse(context.availability(.createReport).enabled, "Needs a saved project")
        context.hasSavedProject = true
        XCTAssertTrue(context.availability(.createReport).enabled)
        XCTAssertFalse(context.availability(.exportTimeVideo).enabled)
        context.viewerHasTimeSeries = true
        XCTAssertTrue(context.availability(.exportTimeVideo).enabled)
        context.isBusy = true
        XCTAssertFalse(context.availability(.prepareSurfaceView).enabled)
        XCTAssertTrue(CompanionActionID.cancelCFDSolver.isDestructive)
        XCTAssertEqual(Set(CompanionActionID.allCases.map(\.rawValue)).count, CompanionActionID.allCases.count)
    }

    private func sample(running: Bool, status: AnalysisStatus? = nil, message: String = "", detail: String = "") -> CompanionRunSample {
        CompanionRunSample(statusMessage: message, computeDetail: detail, isCFDSolverRunning: running, isFEMSolverRunning: false,
                           cfdAnalysisStatus: status, femAnalysisStatus: nil, cfdCaseName: "case", femCaseName: "", cd: 0.3, cl: 0.01)
    }

    func testEventDetectorReportsRunOutcomes() {
        var detector = CompanionEventDetector()
        let idle = sample(running: false)
        let running = sample(running: true, status: .running, message: "step 1", detail: "step 1")
        XCTAssertTrue(detector.events(previous: idle, current: running).isEmpty, "Progress lines are not logged")

        let finished = detector.events(previous: running, current: sample(running: false, status: .completed, message: "simpleFoam finished.", detail: "step 1000"))
        XCTAssertEqual(finished.map(\.kind), [.finished])
        XCTAssertEqual(finished.first?.level, .success)

        let failed = detector.events(previous: running, current: sample(running: false, status: .failed, message: "Connection lost"))
        XCTAssertEqual(failed.map(\.kind), [.failed])

        let cancelled = detector.events(previous: running, current: sample(running: false, status: .failed, message: "simpleFoam cancel requested."))
        XCTAssertEqual(cancelled.map(\.kind), [.cancelled])
    }

    func testRocketActionsAndRunOutcomes() {
        var context = CompanionActionContext()
        XCTAssertTrue(context.availability(.startRocketJet).enabled, "The jet runs on the Mac, independent of CFD/FEM")
        XCTAssertFalse(context.availability(.cancelRocketJet).enabled)
        XCTAssertFalse(context.availability(.exportRocketVideo).enabled)
        context.isRocketJetRunning = true
        XCTAssertFalse(context.availability(.startRocketJet).enabled)
        XCTAssertTrue(context.availability(.cancelRocketJet).enabled)
        context.isRocketJetRunning = false
        context.hasRocketJetResult = true
        XCTAssertFalse(context.availability(.exportRocketVideo).enabled, "Without a project the export would open a save panel on the Mac")
        context.hasSavedProject = true
        XCTAssertTrue(context.availability(.exportRocketVideo).enabled)
        context.hasRocketSizing = true
        XCTAssertTrue(context.availability(.createReport).enabled)
        XCTAssertEqual(CompanionActionID.startRocketJet.module, "rocket")
        XCTAssertEqual(CompanionActionID.createReport.module, "general")

        var detector = CompanionEventDetector()
        func rocket(_ running: Bool, _ status: String, _ key: String?) -> CompanionRunSample {
            var sample = self.sample(running: false)
            sample.isRocketJetRunning = running
            sample.rocketStatus = status
            sample.rocketResultKey = key
            return sample
        }
        let idle = rocket(false, "", "old")
        let running = rocket(true, "T+ 0.50 ms · 40 %", "old")
        _ = detector.events(previous: idle, current: running)
        XCTAssertEqual(detector.events(previous: running, current: rocket(false, "120 frames · 2.00 ms simulated", "new")).map(\.kind), [.finished])
        _ = detector.events(previous: idle, current: running)
        XCTAssertEqual(detector.events(previous: running, current: rocket(false, "Strahlsimulation abgebrochen.", "old")).map(\.kind), [.cancelled])
        _ = detector.events(previous: idle, current: running)
        XCTAssertEqual(detector.events(previous: running, current: rocket(false, "Invalid nozzle", "old")).map(\.kind), [.failed])
    }

    func testEventDetectorReportsDivergenceOnce() {
        var detector = CompanionEventDetector()
        let start = sample(running: true, status: .running)
        _ = detector.events(previous: sample(running: false), current: start)
        let diverging = sample(running: true, status: .running, message: "x", detail: "simpleFoam · Lösung divergiert (NaN) · wird gestoppt …")
        XCTAssertEqual(detector.events(previous: start, current: diverging).map(\.kind), [.diverged])
        XCTAssertTrue(detector.events(previous: diverging, current: diverging).isEmpty)
        let ended = detector.events(previous: diverging, current: sample(running: false, status: .failed, message: "simpleFoam diverged at time step 12"))
        XCTAssertEqual(ended.map(\.kind), [.diverged])
    }

    // MARK: - Report, chart and notifications

    func testReportEscapesContentAndEmbedsChart() {
        let input = CompanionReportInput(
            projectName: "<script>alert(1)</script>", createdAt: Date(), geometryName: "wing.stl", geometrySummary: "ok",
            boundingBoxText: "1 × 2 × 3", triangleCount: 12, cfdCaseName: "case", cfdCasePath: nil,
            cfdSettingsJSON: try? JSONSerialization.data(withJSONObject: ["solver": "simpleFoam", "inlet": ["velocity": 20]]),
            cfdMeshStatus: "Mesh finished", forces: sampleState().cfd.forces, averagingStart: nil,
            femCaseName: nil, femCasePath: nil, femMeshStatus: "", femSolveStatus: "", warnings: ["Not converged"],
            events: [], liveSnapshotPNG: nil, liveSnapshotLabel: nil, imageFiles: []
        )
        let html = CompanionReportBuilder.html(input)
        XCTAssertFalse(html.contains("<script>alert(1)"))
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        XCTAssertTrue(html.contains("<svg"))
        XCTAssertTrue(html.contains("inlet.velocity"))
        XCTAssertTrue(html.contains("0.3100"))
        XCTAssertTrue(CompanionForceChart.svg(history: [[1, 1, 1]]).contains("<svg"))
        XCTAssertEqual(CompanionReportBuilder.checkMeshSummary("    cells:            1234\nfoo\nMesh OK."), ["cells:            1234", "Mesh OK."])
    }

    func testNtfyRequestEncodesNonASCIITitles() throws {
        let url = try XCTUnwrap(URL(string: "https://ntfy.sh/kernfield-test"))
        let request = CompanionNtfy.request(topicURL: url, title: "Kernfield · Flügel", message: "Fertig", priority: 9, tags: ["x"], clickURL: "http://100.100.10.10:8787/")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Priority"), "5")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Title")?.hasPrefix("=?UTF-8?B?") == true)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Click"), "http://100.100.10.10:8787/")
        XCTAssertFalse(request.value(forHTTPHeaderField: "Click")?.contains("t=") == true, "The token never leaves the tailnet")
    }
}
