//
//  ScriptModuleGallery.swift
//  Kernfield - Open Engineering Workbench
//

import CryptoKit
import Foundation

/// The gallery index: a JSON file listing shared modules (see docs/MODULES.md).
struct ScriptModuleGalleryIndex: Equatable, Sendable {
    static let currentSchemaVersion = 1

    struct Entry: Equatable, Sendable, Identifiable {
        var id: String
        var title: String
        var description: String
        var author: String
        var version: String
        /// SHA-256 (hex) of the archive at `downloadURL`.
        var sha256: String
        var downloadURL: URL
        /// Lowest `ScriptModuleManifest` schema the module needs.
        var minimumSchemaVersion: Int
        var homepage: URL?
        /// Optional subject IDs; unknown values are kept for future versions.
        var topics: [String]
    }

    var schemaVersion: Int
    var modules: [Entry]
    /// Entries that were skipped, in plain words.
    var warnings: [String]
}

enum ScriptModuleGalleryStatus: Equatable, Sendable {
    case notInstalled
    case installed(version: String)
    case updateAvailable(installed: String, available: String)
    case needsNewerKernfield(schema: Int)
}

enum ScriptModuleGallery {
    static let defaultIndexURL = URL(string: "https://raw.githubusercontent.com/PurelyBoot/kernfield-modules/main/index.json")!
    static let indexURLKey = "Kernfield.userModules.galleryIndexURL"
    static let maximumIndexBytes = 2_000_000
    static let maximumArchiveBytes = ScriptModulePackage.maximumTotalBytes

    static func indexURL(defaults: UserDefaults = .standard) -> URL {
        defaults.string(forKey: indexURLKey).flatMap(URL.init(string:)) ?? defaultIndexURL
    }

    static func requireHTTPS(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https", url.host?.isEmpty == false else {
            throw ScriptModulePackageError.insecureURL(url.absoluteString)
        }
    }

    // MARK: Parsing

    private struct RawIndex: Decodable {
        var schemaVersion: Int?
        var modules: [RawEntry]
    }

    private struct RawEntry: Decodable {
        var id: String?
        var title: String?
        var description: String?
        var author: String?
        var version: String?
        var sha256: String?
        var url: String?
        var minimumSchemaVersion: Int?
        var homepage: String?
        var topics: [String]?
    }

    /// Parses the index; invalid entries are skipped with a warning instead of failing the whole list.
    static func parse(_ data: Data) throws -> ScriptModuleGalleryIndex {
        let raw: RawIndex
        do {
            raw = try JSONDecoder().decode(RawIndex.self, from: data)
        } catch {
            throw ScriptModulePackageError.download(String(format: L("the gallery index is not valid JSON (%@)"), error.localizedDescription))
        }
        var entries: [ScriptModuleGalleryIndex.Entry] = []
        var warnings: [String] = []
        var ids = Set<String>()
        for (index, item) in raw.modules.enumerated() {
            let label = item.id ?? "#\(index + 1)"
            guard let id = item.id, !id.isEmpty,
                  id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else {
                warnings.append(String(format: L("Skipped entry %@: missing or invalid id."), label)); continue
            }
            guard let urlText = item.url, let url = URL(string: urlText), (try? requireHTTPS(url)) != nil else {
                warnings.append(String(format: L("Skipped entry %@: the download address must be HTTPS."), label)); continue
            }
            guard let sha = item.sha256?.lowercased(), sha.count == 64, sha.allSatisfy(\.isHexDigit) else {
                warnings.append(String(format: L("Skipped entry %@: sha256 must be 64 hexadecimal characters."), label)); continue
            }
            guard ids.insert(id).inserted else {
                warnings.append(String(format: L("Skipped entry %@: the id appears twice."), label)); continue
            }
            entries.append(.init(
                id: id, title: item.title?.isEmpty == false ? item.title! : id,
                description: item.description ?? "", author: item.author ?? "",
                version: item.version ?? "0", sha256: sha, downloadURL: url,
                minimumSchemaVersion: item.minimumSchemaVersion ?? 1,
                homepage: item.homepage.flatMap(URL.init(string:)).flatMap { (try? requireHTTPS($0)) != nil ? $0 : nil },
                topics: item.topics ?? []
            ))
        }
        let schema = raw.schemaVersion ?? 1
        if schema > ScriptModuleGalleryIndex.currentSchemaVersion {
            warnings.append(L("The gallery index uses a newer format; some details may be missing."))
        }
        return ScriptModuleGalleryIndex(schemaVersion: schema, modules: entries.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending },
                                        warnings: warnings)
    }

    // MARK: Versions and status

    /// Compares dotted versions numerically ("1.10" > "1.9"; "2.0-beta" < "2.0").
    static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        func split(_ v: String) -> (numbers: [Int], suffix: String) {
            let trimmed = v.trimmingCharacters(in: .whitespaces).lowercased().drop { $0 == "v" }
            let parts = trimmed.split(separator: "-", maxSplits: 1)
            let numbers = (parts.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
            return (numbers, parts.count > 1 ? String(parts[1]) : "")
        }
        let (na, sa) = split(a), (nb, sb) = split(b)
        for k in 0..<max(na.count, nb.count) {
            let x = k < na.count ? na[k] : 0, y = k < nb.count ? nb[k] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        // A pre-release suffix sorts before the release.
        if sa == sb { return .orderedSame }
        if sa.isEmpty { return .orderedDescending }
        if sb.isEmpty { return .orderedAscending }
        return sa < sb ? .orderedAscending : .orderedDescending
    }

    static func status(of entry: ScriptModuleGalleryIndex.Entry, installed: [ScriptModuleLibrary.Entry]) -> ScriptModuleGalleryStatus {
        if entry.minimumSchemaVersion > ScriptModuleManifest.currentSchemaVersion {
            return .needsNewerKernfield(schema: entry.minimumSchemaVersion)
        }
        guard let local = installed.first(where: { $0.manifest?.id == entry.id })?.manifest else { return .notInstalled }
        let version = local.version ?? "0"
        return compareVersions(version, entry.version) == .orderedAscending
            ? .updateAvailable(installed: version, available: entry.version)
            : .installed(version: version)
    }

    // MARK: Network (only on explicit user action)

    typealias Fetch = @Sendable (URL) async throws -> Data

    /// HTTPS-only download with a size limit; redirects to other schemes are refused.
    static let urlSessionFetch: Fetch = { url in
        try requireHTTPS(url)
        let session = URLSession(configuration: .ephemeral)
        let (data, response) = try await session.data(from: url)
        if let final = response.url { try requireHTTPS(final) }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ScriptModulePackageError.download(String(format: L("HTTP status %d"), http.statusCode))
        }
        return data
    }

    static func loadIndex(from url: URL, fetch: Fetch = urlSessionFetch) async throws -> ScriptModuleGalleryIndex {
        try requireHTTPS(url)
        let data = try await fetch(url)
        guard data.count <= maximumIndexBytes else { throw ScriptModulePackageError.tooLarge }
        return try parse(data)
    }

    /// Downloads an entry, checks its SHA-256 against the index and returns the
    /// reviewed contents. Installing is a separate, confirmed step.
    static func download(_ entry: ScriptModuleGalleryIndex.Entry, fetch: Fetch = urlSessionFetch) async throws -> ScriptModulePackageContents {
        try requireHTTPS(entry.downloadURL)
        let data = try await fetch(entry.downloadURL)
        guard data.count <= maximumArchiveBytes else { throw ScriptModulePackageError.tooLarge }
        try verify(data, sha256: entry.sha256)
        let contents = try ScriptModulePackage.inspect(archiveData: data, sourceName: entry.downloadURL.lastPathComponent)
        guard contents.manifest.id == entry.id else {
            throw ScriptModulePackageError.wrongModule(expected: entry.id, found: contents.manifest.id)
        }
        return contents
    }

    static func verify(_ data: Data, sha256 expected: String) throws {
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == expected.lowercased() else {
            throw ScriptModulePackageError.checksumMismatch(expected: expected.lowercased(), actual: actual)
        }
    }
}
