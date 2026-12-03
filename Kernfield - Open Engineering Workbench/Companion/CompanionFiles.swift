//
//  CompanionFiles.swift
//  Kernfield - Open Engineering Workbench
//

import CryptoKit
import Foundation

/// Read-only access to the project's `exports/` folder: listing and
/// downloading results, nothing else.
enum CompanionFiles {
    static let allowedExtensions: Set<String> = ["png", "jpg", "jpeg", "mp4", "m4v", "mov", "html", "pdf", "csv"]

    /// HMAC of the relative path, keyed with the access token: valid for exactly
    /// one file, revoked together with the token.
    static func signature(token: String, path: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("file:\(path)".utf8), using: SymmetricKey(data: Data(token.utf8)))
        return Data(mac).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func kind(of url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "png", "jpg", "jpeg": return "image"
        case "mp4", "m4v", "mov": return "video"
        case "html", "pdf": return "report"
        default: return "data"
        }
    }

    /// Resolves `relativePath` inside `root`; nil for anything that leaves the
    /// folder (.., absolute paths, symlinks out), hidden files or other types.
    static func resolve(root: URL, relativePath: String) -> URL? {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relativePath.contains("\\"),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }) else { return nil }
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = base.appendingPathComponent(relativePath).standardizedFileURL.resolvingSymlinksInPath()
        guard candidate.path.hasPrefix(base.path + "/"),
              allowedExtensions.contains(candidate.pathExtension.lowercased()) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        return candidate
    }

    /// Newest exported images, videos and reports below `root`.
    static func list(root: URL, limit: Int = 40) -> [CompanionFileInfo] {
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: base, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var files: [CompanionFileInfo] = []
        for case let url as URL in enumerator {
            if enumerator.level > 4 { enumerator.skipDescendants(); continue }
            guard allowedExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(base.path + "/") else { continue }
            files.append(CompanionFileInfo(
                path: String(path.dropFirst(base.path.count + 1)),
                name: url.lastPathComponent,
                kind: kind(of: url),
                sizeBytes: Int64(values.fileSize ?? 0),
                modifiedAt: values.contentModificationDate ?? .distantPast
            ))
        }
        return Array(files.sorted { $0.modifiedAt > $1.modifiedAt }.prefix(limit))
    }

    /// `…-rocket-jet-<mode>_v012.mp4` → (mode, 12); nil for other files.
    static func rocketVideoMode(fileName: String) -> (mode: String, version: Int)? {
        let lower = fileName.lowercased()
        guard lower.hasSuffix(".mp4"), let range = lower.range(of: "-rocket-jet-", options: .backwards) else { return nil }
        let rest = lower[range.upperBound...].dropLast(4)  // "<mode>_vNNN"
        guard let marker = rest.range(of: "_v", options: .backwards),
              let version = Int(rest[marker.upperBound...]) else { return nil }
        let mode = String(rest[..<marker.lowerBound])
        return mode.isEmpty ? nil : (mode, version)
    }

    /// Newest video per mode (by date, then version), ordered like `modeOrder`;
    /// unknown modes follow alphabetically. Subfolders count too.
    static func latestRocketVideos(_ files: [CompanionFileInfo], modeOrder: [String]) -> [(mode: String, file: CompanionFileInfo)] {
        var best: [String: (file: CompanionFileInfo, version: Int)] = [:]
        for file in files {
            guard let parsed = rocketVideoMode(fileName: file.name) else { continue }
            if let current = best[parsed.mode] {
                let newer = file.modifiedAt > current.file.modifiedAt
                    || (file.modifiedAt == current.file.modifiedAt && parsed.version > current.version)
                guard newer else { continue }
            }
            best[parsed.mode] = (file, parsed.version)
        }
        let ordered = modeOrder.filter { best[$0] != nil } + best.keys.filter { !modeOrder.contains($0) }.sorted()
        return ordered.compactMap { mode in best[mode].map { (mode, $0.file) } }
    }

    static func images(in directory: URL?, limit: Int) -> [URL] {
        guard let directory,
              let items = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
              ) else { return [] }
        let images = items.filter { ["png", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
        func date(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return Array(images.sorted { date($0) > date($1) }.prefix(limit))
    }
}
