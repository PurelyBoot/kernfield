//
//  AppUpdateService.swift
//  Kernfield - Open Engineering Workbench
//
//  App binary updates only. User-module (.kfmod) updates stay in ScriptModuleGallery.
//

import CryptoKit
import Foundation

struct AppUpdateInstalledIdentity: Equatable, Sendable {
    var version: String
    var build: String
    var bundleURL: URL?
}

enum AppUpdateService {
    typealias Fetch = @Sendable (URL) async throws -> Data

    static let urlSessionFetch: Fetch = { url in
        try requireHTTPS(url)
        let session = URLSession(configuration: .ephemeral)
        let (data, response) = try await session.data(from: url)
        if let final = response.url { try requireHTTPS(final) }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AppUpdateError.httpStatus(http.statusCode)
        }
        return data
    }

    static func installedIdentity(bundle: Bundle = .main) -> AppUpdateInstalledIdentity {
        let info = bundle.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "0"
        let build = info["CFBundleVersion"] as? String ?? "0"
        return AppUpdateInstalledIdentity(version: version, build: build, bundleURL: bundle.bundleURL)
    }

    static func loadFeed(
        from url: URL = AppUpdateTrust.feedURL,
        publicKey: Curve25519.Signing.PublicKey? = nil,
        fetch: Fetch = urlSessionFetch
    ) async throws -> AppUpdateFeed {
        try requireHTTPS(url)
        let data = try await fetch(url)
        guard data.count <= AppUpdateTrust.maximumFeedBytes else { throw AppUpdateError.tooLarge }
        return try AppUpdateFeedCodec.parse(data, publicKey: publicKey)
    }

    static func checkForUpdate(
        feedURL: URL = AppUpdateTrust.feedURL,
        installed: AppUpdateInstalledIdentity = installedIdentity(),
        publicKey: Curve25519.Signing.PublicKey? = nil,
        fetch: Fetch = urlSessionFetch
    ) async throws -> AppUpdateRelease {
        let feed = try await loadFeed(from: feedURL, publicKey: publicKey, fetch: fetch)
        guard let release = AppUpdateFeedCodec.newestEligible(
            in: feed,
            installedVersion: installed.version,
            installedBuild: installed.build
        ) else {
            throw AppUpdateError.noUpdate
        }
        return release
    }

    /// Downloads the package, verifies SHA-256, and optionally verifies a nested .app
    /// with codesign / Developer ID / team ID (same checks as Scripts/Release/verify_app.py,
    /// minus Gatekeeper/stapler when those tools are unavailable).
    static func downloadAndVerify(
        _ release: AppUpdateRelease,
        fetch: Fetch = urlSessionFetch,
        verifyCodesign: Bool = true
    ) async throws -> URL {
        try requireHTTPS(release.url)
        let data = try await fetch(release.url)
        guard data.count <= AppUpdateTrust.maximumPackageBytes else { throw AppUpdateError.tooLarge }
        try verifyChecksum(data, sha256: release.sha256)

        let downloads = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldAppUpdates", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let fileName = release.url.lastPathComponent.isEmpty
            ? "Kernfield-\(release.version)-\(release.build).bin"
            : release.url.lastPathComponent
        let destination = downloads.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try data.write(to: destination, options: .atomic)

        if verifyCodesign {
            // ZIP path: nested .app must carry Developer ID Application + team ID.
            // DMG path skips this (verifyCodesign == false); Gatekeeper/notarization
            // apply when the user opens the package. Installation stays manual.
            guard destination.pathExtension.lowercased() == "zip" else {
                throw AppUpdateError.codesign("codesign verification requires a ZIP package")
            }
            guard let app = try findAppBundle(in: destination) else {
                throw AppUpdateError.codesign("ZIP contains no app bundle")
            }
            try verifyDeveloperIDApp(app, teamID: release.teamID,
                                     expectedVersion: release.version,
                                     expectedBuild: release.build)
        }
        return destination
    }

    static func verifyChecksum(_ data: Data, sha256 expected: String) throws {
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == expected.lowercased() else {
            throw AppUpdateError.checksumMismatch(expected: expected.lowercased(), actual: actual)
        }
    }

    static func requireHTTPS(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https" else {
            throw AppUpdateError.insecureURL(url.absoluteString)
        }
    }

    // MARK: - Codesign helpers

    static func verifyDeveloperIDApp(
        _ app: URL,
        teamID: String,
        expectedVersion: String? = nil,
        expectedBuild: String? = nil
    ) throws {
        let infoURL = app.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: infoURL) as? [String: Any] else {
            throw AppUpdateError.codesign("Info.plist unreadable")
        }
        guard info["CFBundleIdentifier"] as? String == AppUpdateTrust.expectedBundleID else {
            throw AppUpdateError.codesign("bundle ID mismatch")
        }
        if let expectedVersion, info["CFBundleShortVersionString"] as? String != expectedVersion {
            throw AppUpdateError.codesign("version mismatch")
        }
        if let expectedBuild, info["CFBundleVersion"] as? String != expectedBuild {
            throw AppUpdateError.codesign("build mismatch")
        }

        try runChecked(["/usr/bin/codesign", "--verify", "--deep", "--strict", app.path])
        let display = try runChecked(["/usr/bin/codesign", "--display", "--verbose=4", app.path])
        guard display.contains("TeamIdentifier=\(teamID)") else {
            throw AppUpdateError.codesign("team ID mismatch")
        }
        guard display.contains("Authority=Developer ID Application:") else {
            throw AppUpdateError.codesign("Developer ID Application signature missing")
        }
    }

    private static func findAppBundle(in package: URL) throws -> URL? {
        if package.pathExtension == "app" { return package }
        if package.pathExtension.lowercased() == "zip" {
            let extract = package.deletingLastPathComponent()
                .appendingPathComponent(package.deletingPathExtension().lastPathComponent + "-extracted",
                                        isDirectory: true)
            if FileManager.default.fileExists(atPath: extract.path) {
                try FileManager.default.removeItem(at: extract)
            }
            try FileManager.default.createDirectory(at: extract, withIntermediateDirectories: true)
            try runChecked(["/usr/bin/ditto", "-x", "-k", package.path, extract.path])
            return try firstApp(under: extract)
        }
        // DMG: do not attach automatically; caller opens it for manual install.
        return nil
    }

    private static func firstApp(under root: URL) throws -> URL? {
        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        while let item = enumerator?.nextObject() as? URL {
            if item.pathExtension == "app" { return item }
        }
        return nil
    }

    @discardableResult
    private static func runChecked(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do {
            try process.run()
        } catch {
            throw AppUpdateError.codesign(error.localizedDescription)
        }
        process.waitUntilExit()
        let combined = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
            .orEmpty + String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8).orEmpty
        guard process.terminationStatus == 0 else {
            throw AppUpdateError.codesign(combined.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return combined
    }
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}
