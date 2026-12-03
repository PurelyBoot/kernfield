//
//  AppUpdateFeedTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import CryptoKit
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class AppUpdateFeedTests: XCTestCase {
    private var privateKey: Curve25519.Signing.PrivateKey!
    private var publicKey: Curve25519.Signing.PublicKey!

    override func setUp() {
        super.setUp()
        privateKey = Curve25519.Signing.PrivateKey()
        publicKey = privateKey.publicKey
    }

    func testVersionComparisonMatchesModuleGalleryRules() {
        XCTAssertEqual(AppUpdateFeedCodec.compareVersions("1.10", "1.9"), .orderedDescending)
        XCTAssertEqual(AppUpdateFeedCodec.compareVersions("1.8", "1.8"), .orderedSame)
        XCTAssertTrue(AppUpdateFeedCodec.isNewer(
            candidateVersion: "1.8", candidateBuild: "2",
            installedVersion: "1.8", installedBuild: "1"
        ))
        XCTAssertFalse(AppUpdateFeedCodec.isNewer(
            candidateVersion: "1.7", candidateBuild: "9",
            installedVersion: "1.8", installedBuild: "1"
        ))
        XCTAssertFalse(AppUpdateFeedCodec.isNewer(
            candidateVersion: "1.8", candidateBuild: "1",
            installedVersion: "1.8", installedBuild: "1"
        ))
    }

    func testSignedFeedParsesAndFindsNewerRelease() throws {
        let unsigned: [String: Any] = [
            "schemaVersion": 1,
            "bundleID": AppUpdateTrust.expectedBundleID,
            "channel": "release",
            "releases": [[
                "version": "1.9",
                "build": "2",
                "url": "https://example.com/Kernfield-1.9.zip",
                "sha256": String(repeating: "ab", count: 32),
                "teamID": "ABCDE12345",
                "notes": "Fixes"
            ]]
        ]
        let data = try sign(unsigned)
        let feed = try AppUpdateFeedCodec.parse(data, publicKey: publicKey)
        XCTAssertEqual(feed.releases.count, 1)
        let newest = AppUpdateFeedCodec.newestEligible(
            in: feed, installedVersion: "1.8", installedBuild: "1"
        )
        XCTAssertEqual(newest?.version, "1.9")
        XCTAssertEqual(newest?.build, "2")
    }

    func testTamperedFeedRejected() throws {
        let unsigned: [String: Any] = [
            "schemaVersion": 1,
            "bundleID": AppUpdateTrust.expectedBundleID,
            "channel": "release",
            "releases": [[
                "version": "2.0",
                "build": "1",
                "url": "https://example.com/x.zip",
                "sha256": String(repeating: "cd", count: 32),
                "teamID": "ABCDE12345"
            ]]
        ]
        var json = try JSONSerialization.jsonObject(with: sign(unsigned)) as! [String: Any]
        var releases = json["releases"] as! [[String: Any]]
        releases[0]["url"] = "https://evil.example/x.zip"
        json["releases"] = releases
        let tampered = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try AppUpdateFeedCodec.parse(tampered, publicKey: publicKey)) { error in
            XCTAssertEqual(error as? AppUpdateError, .invalidSignature)
        }
    }

    func testMissingSignatureRejected() {
        let body: [String: Any] = [
            "schemaVersion": 1,
            "bundleID": AppUpdateTrust.expectedBundleID,
            "channel": "release",
            "releases": [[
                "version": "1.9",
                "build": "1",
                "url": "https://example.com/x.zip",
                "sha256": String(repeating: "11", count: 32),
                "teamID": "ABCDE12345"
            ]]
        ]
        let data = try! JSONSerialization.data(withJSONObject: body)
        XCTAssertThrowsError(try AppUpdateFeedCodec.parse(data, publicKey: publicKey)) { error in
            XCTAssertEqual(error as? AppUpdateError, .missingSignature)
        }
    }

    func testHTTPURLRejectedInRelease() throws {
        let unsigned: [String: Any] = [
            "schemaVersion": 1,
            "bundleID": AppUpdateTrust.expectedBundleID,
            "channel": "release",
            "releases": [[
                "version": "1.9",
                "build": "1",
                "url": "http://example.com/x.zip",
                "sha256": String(repeating: "22", count: 32),
                "teamID": "ABCDE12345"
            ]]
        ]
        let data = try sign(unsigned)
        XCTAssertThrowsError(try AppUpdateFeedCodec.parse(data, publicKey: publicKey)) { error in
            guard case .invalidRelease = error as? AppUpdateError else {
                return XCTFail("expected invalidRelease, got \(error)")
            }
        }
    }

    func testChecksumAndNoUpdatePath() async throws {
        let payload = Data("kernfield-update-bytes".utf8)
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        try AppUpdateService.verifyChecksum(payload, sha256: digest)
        XCTAssertThrowsError(try AppUpdateService.verifyChecksum(payload, sha256: String(repeating: "00", count: 32)))

        let unsigned: [String: Any] = [
            "schemaVersion": 1,
            "bundleID": AppUpdateTrust.expectedBundleID,
            "channel": "release",
            "releases": [[
                "version": "1.8",
                "build": "1",
                "url": "https://example.com/same.zip",
                "sha256": digest,
                "teamID": "ABCDE12345"
            ]]
        ]
        let feedData = try sign(unsigned)
        let fetch: AppUpdateService.Fetch = { _ in feedData }
        do {
            _ = try await AppUpdateService.checkForUpdate(
                feedURL: URL(string: "https://example.com/app-update.json")!,
                installed: .init(version: "1.8", build: "1", bundleURL: nil),
                publicKey: publicKey,
                fetch: fetch
            )
            XCTFail("expected noUpdate")
        } catch let error as AppUpdateError {
            XCTAssertEqual(error, .noUpdate)
        }
    }

    func testReleaseKeyMustBeConfigured() throws {
        // The shipped release key is embedded and decodes to a valid Ed25519 key.
        XCTAssertFalse(AppUpdateTrust.embeddedPublicKeyBase64.isEmpty)
        XCTAssertNoThrow(try AppUpdateTrust.publicKey())
        XCTAssertThrowsError(try AppUpdateTrust.publicKey(base64: "")) { error in
            XCTAssertEqual(error as? AppUpdateError, .updatesNotConfigured)
        }
        XCTAssertThrowsError(try AppUpdateTrust.publicKey(base64: "not-valid-base64!!!")) { error in
            XCTAssertEqual(error as? AppUpdateError, .invalidPublicKey)
        }
    }

    func testTwoVersionFeedSelectsNewestEligible() throws {
        let unsigned: [String: Any] = [
            "schemaVersion": 1,
            "bundleID": AppUpdateTrust.expectedBundleID,
            "channel": "release",
            "releases": [
                [
                    "version": "1.8",
                    "build": "1",
                    "url": "https://example.com/Kernfield-1.8-1.dmg",
                    "sha256": String(repeating: "11", count: 32),
                    "teamID": "ABCDE12345"
                ],
                [
                    "version": "1.9",
                    "build": "2",
                    "url": "https://example.com/Kernfield-1.9-2.dmg",
                    "sha256": String(repeating: "22", count: 32),
                    "teamID": "ABCDE12345",
                    "notes": "Second"
                ],
                [
                    "version": "1.8",
                    "build": "3",
                    "url": "https://example.com/Kernfield-1.8-3.dmg",
                    "sha256": String(repeating: "33", count: 32),
                    "teamID": "ABCDE12345"
                ]
            ]
        ]
        let feed = try AppUpdateFeedCodec.parse(try sign(unsigned), publicKey: publicKey)
        let newest = AppUpdateFeedCodec.newestEligible(
            in: feed, installedVersion: "1.8", installedBuild: "1"
        )
        XCTAssertEqual(newest?.version, "1.9")
        XCTAssertEqual(newest?.build, "2")
        XCTAssertNil(AppUpdateFeedCodec.newestEligible(
            in: feed, installedVersion: "1.9", installedBuild: "2"
        ))
    }

    func testDownloadVerifiesSHA256WithoutCodesignForDMG() async throws {
        let bytes = Data("fake-dmg-payload-v2".utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let release = AppUpdateRelease(
            version: "1.9", build: "2",
            url: URL(string: "https://example.com/Kernfield-1.9-2.dmg")!,
            sha256: digest, teamID: "ABCDE12345", notes: nil, minimumOS: nil
        )
        let fetch: AppUpdateService.Fetch = { _ in bytes }
        let file = try await AppUpdateService.downloadAndVerify(
            release, fetch: fetch, verifyCodesign: false
        )
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(file.pathExtension.lowercased(), "dmg")
    }

    func testCheckForUpdateAcrossTwoSignedVersions() async throws {
        let v1Bytes = Data("package-v1".utf8)
        let v2Bytes = Data("package-v2-newer".utf8)
        let v1Sha = SHA256.hash(data: v1Bytes).map { String(format: "%02x", $0) }.joined()
        let v2Sha = SHA256.hash(data: v2Bytes).map { String(format: "%02x", $0) }.joined()
        let unsigned: [String: Any] = [
            "schemaVersion": 1,
            "bundleID": AppUpdateTrust.expectedBundleID,
            "channel": "release",
            "releases": [
                [
                    "version": "1.8", "build": "1",
                    "url": "https://example.com/v1.dmg",
                    "sha256": v1Sha, "teamID": "ABCDE12345"
                ],
                [
                    "version": "1.9", "build": "2",
                    "url": "https://example.com/v2.dmg",
                    "sha256": v2Sha, "teamID": "ABCDE12345"
                ]
            ]
        ]
        let feedData = try sign(unsigned)
        let fetch: AppUpdateService.Fetch = { url in
            if url.lastPathComponent == "app-update.json" { return feedData }
            if url.lastPathComponent == "v2.dmg" { return v2Bytes }
            if url.lastPathComponent == "v1.dmg" { return v1Bytes }
            throw AppUpdateError.download(url.absoluteString)
        }
        let release = try await AppUpdateService.checkForUpdate(
            feedURL: URL(string: "https://example.com/app-update.json")!,
            installed: .init(version: "1.8", build: "1", bundleURL: nil),
            publicKey: publicKey,
            fetch: fetch
        )
        XCTAssertEqual(release.version, "1.9")
        XCTAssertEqual(release.build, "2")
        let file = try await AppUpdateService.downloadAndVerify(
            release, fetch: fetch, verifyCodesign: false
        )
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try Data(contentsOf: file), v2Bytes)
        try AppUpdateService.verifyChecksum(v2Bytes, sha256: v2Sha)
    }

    func testPythonSignedFeedVectorVerifiesWithTestKey() throws {
        // Vector produced by Scripts/Release/sign_app_update_feed.py with the
        // committed public key / local testdata private key.
        let vector = """
        {"bundleID":"H-Engineering.Kernfield---Open-Engineering-Workbench","channel":"release","releases":[{"build":"2","notes":"Fixes","sha256":"abababababababababababababababababababababababababababababababab","teamID":"ABCDE12345","url":"https://example.com/x.zip","version":"1.9"}],"schemaVersion":1,"signature":"qcx7T7IrYZY2MKL2v5aQogh0uLJTzZHKOkQYM/5lrEArl37yigNYdNvGtBdh3yePiC5QQQrtGsL2L2sG4fEJDg=="}
        """
        let data = Data(vector.utf8)
        let testPublicKey = try AppUpdateTrust.publicKey(base64: "P/uj4OWg/ihWlWXIDVIok5oFfiXA4vVC5TkY41lhG4w=")
        let feed = try AppUpdateFeedCodec.parse(data, publicKey: testPublicKey)
        XCTAssertEqual(feed.releases.first?.version, "1.9")
        XCTAssertEqual(feed.releases.first?.url.absoluteString, "https://example.com/x.zip")
    }

    func testZIPWithoutAppIsRejected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("contents", isDirectory: true)
        let archive = root.appendingPathComponent("empty-app.zip")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try Data("no application".utf8).write(to: contents.appendingPathComponent("readme.txt"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", contents.path, archive.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let bytes = try Data(contentsOf: archive)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let release = AppUpdateRelease(
            version: "1.9", build: "2", url: URL(string: "https://example.com/\(UUID().uuidString).zip")!,
            sha256: digest, teamID: "ABCDE12345", notes: nil, minimumOS: nil
        )
        let fetch: AppUpdateService.Fetch = { _ in bytes }
        do {
            _ = try await AppUpdateService.downloadAndVerify(release, fetch: fetch)
            XCTFail("ZIP without .app must not be accepted")
        } catch let error as AppUpdateError {
            guard case .codesign(let detail) = error else { return XCTFail("unexpected error: \(error)") }
            XCTAssertEqual(detail, "ZIP contains no app bundle")
        }
    }

    private func sign(_ unsigned: [String: Any]) throws -> Data {
        let canonical = try AppUpdateFeedCodec.canonicalJSON(unsigned)
        let signature = try privateKey.signature(for: canonical)
        var signed = unsigned
        signed["signature"] = signature.base64EncodedString()
        return try JSONSerialization.data(withJSONObject: signed, options: [.sortedKeys])
    }
}
