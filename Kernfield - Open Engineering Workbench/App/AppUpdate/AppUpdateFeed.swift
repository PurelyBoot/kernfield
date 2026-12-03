//
//  AppUpdateFeed.swift
//  Kernfield - Open Engineering Workbench
//
//  Signed app-update feed. Separate from .kfmod gallery updates.
//

import CryptoKit
import Foundation

enum AppUpdateTrust {
    /// Ed25519 public key (32 raw bytes, base64). Must match the private release
    /// key kept outside the repository (default `~/Secrets/kernfield-updates/`)
    /// and used by `Scripts/Release/publish_release.sh`. Generated 2026-12-03.
    /// Never ship the test key or the private release key.
    static let embeddedPublicKeyBase64 = "azhNbYP0qZIsV7fOPJKl71qykG/RHaXUakOvCKxDxSo="

    /// Default HTTPS feed. Override with Info.plist key `KernfieldAppUpdateFeedURL`.
    static let defaultFeedURL = URL(string: "https://github.com/PurelyBoot/kernfield/releases/latest/download/app-update.json")!

    static let expectedBundleID = "H-Engineering.Kernfield---Open-Engineering-Workbench"
    static let maximumFeedBytes = 256_000
    static let maximumPackageBytes = 800_000_000

    static var feedURL: URL {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "KernfieldAppUpdateFeedURL") as? String,
           let url = URL(string: raw), url.scheme?.lowercased() == "https" {
            return url
        }
        return defaultFeedURL
    }

    static func publicKey(base64: String = embeddedPublicKeyBase64) throws -> Curve25519.Signing.PublicKey {
        let trimmed = base64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AppUpdateError.updatesNotConfigured }
        guard let data = Data(base64Encoded: trimmed), data.count == 32 else {
            throw AppUpdateError.invalidPublicKey
        }
        return try Curve25519.Signing.PublicKey(rawRepresentation: data)
    }
}

struct AppUpdateRelease: Equatable, Sendable {
    var version: String
    var build: String
    var url: URL
    var sha256: String
    var teamID: String
    var notes: String?
    var minimumOS: String?
}

struct AppUpdateFeed: Equatable, Sendable {
    var schemaVersion: Int
    var bundleID: String
    var channel: String
    var releases: [AppUpdateRelease]
}

enum AppUpdateError: LocalizedError, Equatable {
    case insecureURL(String)
    case httpStatus(Int)
    case tooLarge
    case invalidJSON(String)
    case unsupportedSchema(Int)
    case wrongBundleID(String)
    case missingSignature
    case invalidSignature
    case invalidPublicKey
    /// Embedded Ed25519 public key is empty — release key not configured yet.
    case updatesNotConfigured
    case invalidRelease(String)
    case checksumMismatch(expected: String, actual: String)
    case noUpdate
    case codesign(String)
    case download(String)

    var errorDescription: String? {
        switch self {
        case .insecureURL(let url): return String(format: L("Insecure update URL (HTTPS required): %@"), url)
        case .httpStatus(let code): return String(format: L("HTTP status %d"), code)
        case .tooLarge: return L("Update file is too large.")
        case .invalidJSON(let detail): return String(format: L("Invalid update feed: %@"), detail)
        case .unsupportedSchema(let v): return String(format: L("Unsupported update feed schema %d."), v)
        case .wrongBundleID(let id): return String(format: L("Update feed bundle ID mismatch: %@"), id)
        case .missingSignature: return L("Update feed signature is missing.")
        case .invalidSignature: return L("Update feed signature is invalid.")
        case .invalidPublicKey: return L("Update public key is invalid.")
        case .updatesNotConfigured:
            return L("App updates are not configured yet. Generate an Ed25519 release key, embed only the public key, and host a signed feed.")
        case .invalidRelease(let detail): return String(format: L("Invalid update release: %@"), detail)
        case .checksumMismatch: return L("Update package checksum mismatch.")
        case .noUpdate: return L("Kernfield is up to date.")
        case .codesign(let detail): return String(format: L("Update package signature check failed: %@"), detail)
        case .download(let detail): return String(format: L("Update download failed: %@"), detail)
        }
    }
}

enum AppUpdateFeedCodec {
    /// Parses and verifies an Ed25519-signed feed. The signature covers the
    /// canonical JSON of the document with the `signature` field removed.
    static func parse(
        _ data: Data,
        publicKey: Curve25519.Signing.PublicKey? = nil
    ) throws -> AppUpdateFeed {
        let publicKey = try publicKey ?? AppUpdateTrust.publicKey()
        guard data.count <= AppUpdateTrust.maximumFeedBytes else { throw AppUpdateError.tooLarge }
        let root: [String: Any]
        do {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AppUpdateError.invalidJSON("root must be an object")
            }
            root = object
        } catch let error as AppUpdateError {
            throw error
        } catch {
            throw AppUpdateError.invalidJSON(error.localizedDescription)
        }

        guard let signatureBase64 = root["signature"] as? String, !signatureBase64.isEmpty else {
            throw AppUpdateError.missingSignature
        }
        guard let signature = Data(base64Encoded: signatureBase64), signature.count == 64 else {
            throw AppUpdateError.invalidSignature
        }

        var unsigned = root
        unsigned.removeValue(forKey: "signature")
        let canonical = try canonicalJSON(unsigned)
        guard publicKey.isValidSignature(signature, for: canonical) else {
            throw AppUpdateError.invalidSignature
        }

        let schema = root["schemaVersion"] as? Int ?? 0
        guard schema == 1 else { throw AppUpdateError.unsupportedSchema(schema) }

        let bundleID = root["bundleID"] as? String ?? ""
        guard bundleID == AppUpdateTrust.expectedBundleID else {
            throw AppUpdateError.wrongBundleID(bundleID)
        }

        let channel = root["channel"] as? String ?? "release"
        guard let items = root["releases"] as? [[String: Any]], !items.isEmpty else {
            throw AppUpdateError.invalidRelease("releases missing")
        }

        let releases = try items.map(parseRelease)
        return AppUpdateFeed(schemaVersion: schema, bundleID: bundleID, channel: channel, releases: releases)
    }

    static func canonicalJSON(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw AppUpdateError.invalidJSON("non-JSON types in feed")
        }
        // Foundation escapes "/" as "\/"; Python json.dumps does not. Normalize
        // so release scripts and the app verify the same Ed25519 message.
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        guard var text = String(data: data, encoding: .utf8) else {
            throw AppUpdateError.invalidJSON("canonical UTF-8")
        }
        text = text.replacingOccurrences(of: "\\/", with: "/")
        return Data(text.utf8)
    }

    static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        ScriptModuleGallery.compareVersions(a, b)
    }

    /// Newer means higher marketing version, or same version with a strictly higher build.
    static func isNewer(candidateVersion: String, candidateBuild: String,
                        installedVersion: String, installedBuild: String) -> Bool {
        let versionCmp = compareVersions(candidateVersion, installedVersion)
        if versionCmp == .orderedAscending { return false }
        if versionCmp == .orderedDescending { return true }
        return compareVersions(candidateBuild, installedBuild) == .orderedDescending
    }

    static func newestEligible(
        in feed: AppUpdateFeed,
        installedVersion: String,
        installedBuild: String
    ) -> AppUpdateRelease? {
        feed.releases
            .filter { isNewer(candidateVersion: $0.version, candidateBuild: $0.build,
                              installedVersion: installedVersion, installedBuild: installedBuild) }
            .sorted { lhs, rhs in
                let v = compareVersions(lhs.version, rhs.version)
                if v != .orderedSame { return v == .orderedDescending }
                return compareVersions(lhs.build, rhs.build) == .orderedDescending
            }
            .first
    }

    private static func parseRelease(_ item: [String: Any]) throws -> AppUpdateRelease {
        guard let version = item["version"] as? String, Self.versionPattern.fullMatch(version) else {
            throw AppUpdateError.invalidRelease("version")
        }
        guard let build = item["build"] as? String, Self.versionPattern.fullMatch(build) else {
            throw AppUpdateError.invalidRelease("build")
        }
        guard let urlString = item["url"] as? String, let url = URL(string: urlString),
              url.scheme?.lowercased() == "https" else {
            throw AppUpdateError.invalidRelease("url")
        }
        guard let sha = (item["sha256"] as? String)?.lowercased(),
              sha.count == 64, sha.allSatisfy(\.isHexDigit) else {
            throw AppUpdateError.invalidRelease("sha256")
        }
        guard let teamID = item["teamID"] as? String, Self.teamIDPattern.fullMatch(teamID) else {
            throw AppUpdateError.invalidRelease("teamID")
        }
        return AppUpdateRelease(
            version: version,
            build: build,
            url: url,
            sha256: sha,
            teamID: teamID,
            notes: item["notes"] as? String,
            minimumOS: item["minimumOS"] as? String
        )
    }

    private static let versionPattern = try! NSRegularExpression(pattern: #"^[0-9]+(?:\.[0-9]+)*$"#)
    private static let teamIDPattern = try! NSRegularExpression(pattern: #"^[A-Z0-9]{10}$"#)
}

private extension NSRegularExpression {
    func fullMatch(_ string: String) -> Bool {
        let range = NSRange(string.startIndex..<string.endIndex, in: string)
        return firstMatch(in: string, options: [], range: range)?.range == range
    }
}
