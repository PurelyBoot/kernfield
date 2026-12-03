//
//  ScriptModulePackage.swift
//  Kernfield - Open Engineering Workbench
//

import Compression
import CryptoKit
import Foundation

enum ScriptModulePackageError: LocalizedError, Equatable {
    case notAnArchive
    case unsupported(String)
    case unsafePath(String)
    case tooLarge
    case corrupt(String)
    case missingManifest
    case invalidManifest(String)
    case alreadyInstalled(String)
    case checksumMismatch(expected: String, actual: String)
    case insecureURL(String)
    case download(String)
    case wrongModule(expected: String, found: String)

    var errorDescription: String? {
        switch self {
        case .notAnArchive:
            return L("The file is not a ZIP archive.")
        case .unsupported(let detail):
            return String(format: L("Unsupported ZIP feature: %@."), detail)
        case .unsafePath(let path):
            return String(format: L("The archive contains an unsafe path and was rejected: %@"), path)
        case .tooLarge:
            return String(format: L("The module is larger than %d MB or has more than %d files."),
                          ScriptModulePackage.maximumTotalBytes / 1_000_000, ScriptModulePackage.maximumFiles)
        case .corrupt(let detail):
            return String(format: L("The archive is damaged: %@"), detail)
        case .missingManifest:
            return L("No module.json found (expected at the top level or in one <name>.kfmodule folder).")
        case .invalidManifest(let detail):
            return String(format: L("module.json is not valid: %@"), detail)
        case .alreadyInstalled(let id):
            return String(format: L("A module with id “%@” is already installed."), id)
        case .checksumMismatch(let expected, let actual):
            return String(format: L("The download does not match the gallery index (SHA-256 %@… expected, %@… received). Nothing was installed."),
                          String(expected.prefix(12)), String(actual.prefix(12)))
        case .insecureURL(let url):
            return String(format: L("Only HTTPS addresses are allowed: %@"), url)
        case .download(let detail):
            return String(format: L("Download failed: %@"), detail)
        case .wrongModule(let expected, let found):
            return String(format: L("The gallery lists “%@”, but the archive contains “%@”. Nothing was installed."), expected, found)
        }
    }
}

/// One file of a module package (path relative to the module folder).
struct ScriptModulePackageFile: Equatable, Sendable {
    var path: String
    var data: Data
    var isExecutable: Bool
}

/// Validated contents of a module archive or folder, ready to review and install.
struct ScriptModulePackageContents: Equatable, Sendable, Identifiable {
    var manifest: ScriptModuleManifest
    var files: [ScriptModulePackageFile]
    /// Shown to the user before installing (ignored entries, …).
    var warnings: [String]
    /// File or folder name it came from.
    var sourceName: String
    /// SHA-256 of the archive (empty for a folder).
    var archiveSHA256: String

    var id: String { manifest.id + "|" + archiveSHA256 + "|" + sourceName }
    var totalBytes: Int { files.reduce(0) { $0 + $1.data.count } }
}

/// What a share export left out, so the user can check before sending.
struct ScriptModuleExportReport: Equatable, Sendable {
    var archive: URL
    var included: [String]
    var excluded: [String]
    /// Files that still mention a personal path (e.g. /Users/name); not modified.
    var personalPathFiles: [String]
}

/// Module archive (`.kfmod`, a plain ZIP; `.zip` / `.kfmodule.zip` are read too):
/// export without logs and personal files, import with path-traversal,
/// symlink and size checks, installation always untrusted.
enum ScriptModulePackage {
    static let archiveExtension = "kfmod"
    static let maximumTotalBytes = 50_000_000
    static let maximumFiles = 1_000

    // MARK: Export

    /// Files and folders that never belong into a shared module.
    static func isExcludedFromSharing(_ relativePath: String) -> Bool {
        let parts = relativePath.split(separator: "/").map(String.init)
        guard let name = parts.last else { return true }
        if parts.contains(where: { $0.hasPrefix(".") || $0 == "__pycache__" || $0 == "__MACOSX" }) { return true }
        let artefacts: Set<String> = [ScriptModuleRunner.logFileName, ScriptModuleRunner.inputFileName, ScriptModuleRunner.outputFileName]
        if artefacts.contains(name) { return true }
        return name.hasSuffix(".pyc") || name.hasSuffix(".log") || name.hasSuffix("~")
    }

    /// Reads a module folder: regular files only (symlinks are skipped), without artefacts.
    static func collectFiles(in folder: URL) throws -> (files: [ScriptModulePackageFile], excluded: [String]) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]) else {
            throw ScriptModulePackageError.missingManifest
        }
        var files: [ScriptModulePackageFile] = []
        var excluded: [String] = []
        var total = 0
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey])
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            var relative = url.standardizedFileURL.path
            let rawBase = folder.standardizedFileURL.path
            if relative.hasPrefix(rawBase + "/") { relative = String(relative.dropFirst(rawBase.count + 1)) }
            if values.isSymbolicLink == true {
                excluded.append(relative)
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if values.isDirectory == true {
                if isExcludedFromSharing(relative) { excluded.append(relative + "/"); enumerator.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true, full.hasPrefix(base + "/") else { continue }
            if isExcludedFromSharing(relative) { excluded.append(relative); continue }
            let data = try Data(contentsOf: url)
            total += data.count
            guard total <= maximumTotalBytes, files.count < maximumFiles else { throw ScriptModulePackageError.tooLarge }
            let executable = fm.isExecutableFile(atPath: url.path)
            files.append(.init(path: relative, data: data, isExecutable: executable))
        }
        return (files.sorted { $0.path < $1.path }, excluded.sorted())
    }

    /// Files whose text mentions the user's home folder (or any /Users/<name>/).
    static func personalPathFiles(_ files: [ScriptModulePackageFile], home: String = NSHomeDirectory()) -> [String] {
        files.filter { file in
            guard file.data.count < 2_000_000, let text = String(data: file.data, encoding: .utf8) else { return false }
            return text.contains(home) || text.range(of: #"/Users/[^/\s"']+/"#, options: .regularExpression) != nil
        }.map(\.path)
    }

    /// Writes `<id>.kfmod` into `directory` and reports what was included.
    static func export(folder: URL, to directory: URL) throws -> ScriptModuleExportReport {
        let entry = ScriptModuleLibrary.load(folder)
        guard let manifest = entry.manifest else {
            throw ScriptModulePackageError.invalidManifest(entry.error ?? "")
        }
        let (files, excluded) = try collectFiles(in: folder)
        guard files.contains(where: { $0.path == ScriptModuleManifest.fileName }) else { throw ScriptModulePackageError.missingManifest }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let archive = directory.appendingPathComponent(installFolderName(for: manifest.id))
            .deletingPathExtension().appendingPathExtension(archiveExtension)
        let root = installFolderName(for: manifest.id) + "/"
        try zip(files.map { .init(path: root + $0.path, data: $0.data, isExecutable: $0.isExecutable) })
            .write(to: archive, options: .atomic)
        return ScriptModuleExportReport(archive: archive, included: files.map(\.path), excluded: excluded,
                                        personalPathFiles: personalPathFiles(files))
    }

    // MARK: Import

    static func inspect(archive url: URL) throws -> ScriptModulePackageContents {
        let data = try Data(contentsOf: url)
        return try inspect(archiveData: data, sourceName: url.lastPathComponent)
    }

    static func inspect(archiveData data: Data, sourceName: String) throws -> ScriptModulePackageContents {
        var warnings: [String] = []
        var entries = try unzip(data)
        let ignored = entries.filter { isExcludedFromSharing($0.path) }.map(\.path)
        entries.removeAll { isExcludedFromSharing($0.path) }
        if !ignored.isEmpty {
            warnings.append(String(format: L("Not installed (system or log files): %@"), ignored.joined(separator: ", ")))
        }
        // module.json at the top, or inside exactly one top-level folder.
        let prefix: String
        if entries.contains(where: { $0.path == ScriptModuleManifest.fileName }) {
            prefix = ""
        } else {
            let roots = Set(entries.compactMap { $0.path.split(separator: "/").first.map(String.init) })
            guard roots.count == 1, let root = roots.first,
                  entries.contains(where: { $0.path == root + "/" + ScriptModuleManifest.fileName }) else {
                throw ScriptModulePackageError.missingManifest
            }
            prefix = root + "/"
        }
        let files = entries.map { ScriptModulePackageFile(path: String($0.path.dropFirst(prefix.count)), data: $0.data, isExecutable: $0.isExecutable) }
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return try contents(files: files, warnings: warnings, sourceName: sourceName, sha: sha)
    }

    static func inspect(folder: URL) throws -> ScriptModulePackageContents {
        let (files, excluded) = try collectFiles(in: folder)
        var warnings: [String] = []
        if !excluded.isEmpty {
            warnings.append(String(format: L("Not installed (system or log files, symbolic links): %@"), excluded.joined(separator: ", ")))
        }
        return try contents(files: files, warnings: warnings, sourceName: folder.lastPathComponent, sha: "")
    }

    private static func contents(files: [ScriptModulePackageFile], warnings: [String], sourceName: String, sha: String) throws -> ScriptModulePackageContents {
        guard let manifestFile = files.first(where: { $0.path == ScriptModuleManifest.fileName }) else {
            throw ScriptModulePackageError.missingManifest
        }
        let manifest: ScriptModuleManifest
        do {
            manifest = try JSONDecoder().decode(ScriptModuleManifest.self, from: manifestFile.data)
        } catch {
            throw ScriptModulePackageError.invalidManifest(error.localizedDescription)
        }
        let errors = manifest.validationErrors
        guard errors.isEmpty else { throw ScriptModulePackageError.invalidManifest(errors.joined(separator: " ")) }
        var warnings = warnings
        if let program = manifest.command.first, program.hasPrefix("/") {
            warnings.append(String(format: L("The command starts an absolute path outside the module: %@"), program))
        }
        if manifest.runtime == .compute {
            warnings.append(L("Runs in the compute container with access to the shared case folder."))
        }
        return ScriptModulePackageContents(manifest: manifest, files: files, warnings: warnings,
                                           sourceName: sourceName, archiveSHA256: sha)
    }

    // MARK: Install

    static func installFolderName(for id: String) -> String {
        let safe = id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." ? $0 : "_" }
        return String(safe).trimmingCharacters(in: CharacterSet(charactersIn: ".")) + "." + ScriptModuleManifest.folderExtension
    }

    /// The installed folder holding a module with this id, if any.
    static func installedFolder(id: String, in directory: URL) -> URL? {
        ScriptModuleLibrary.scan(directory).first { $0.manifest?.id == id }?.folder
            ?? {
                let candidate = directory.appendingPathComponent(installFolderName(for: id))
                return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
            }()
    }

    /// Writes the files into the library. A new or replaced module is never trusted.
    @discardableResult
    static func install(_ contents: ScriptModulePackageContents, into directory: URL = ScriptModuleLibrary.defaultDirectory,
                        replacing: Bool = false, trashesReplacedVersion: Bool = true,
                        defaults: UserDefaults = .standard) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let existing = installedFolder(id: contents.manifest.id, in: directory)
        if existing != nil, !replacing { throw ScriptModulePackageError.alreadyInstalled(contents.manifest.id) }
        let staging = directory.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let stagingBase = staging.standardizedFileURL.path + "/"
        for file in contents.files {
            guard let safe = safeRelativePath(file.path) else { throw ScriptModulePackageError.unsafePath(file.path) }
            let target = staging.appendingPathComponent(safe)
            guard target.standardizedFileURL.path.hasPrefix(stagingBase) else { throw ScriptModulePackageError.unsafePath(file.path) }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: target)
            try fm.setAttributes([.posixPermissions: file.isExecutable ? 0o755 : 0o644], ofItemAtPath: target.path)
        }
        let destination = existing ?? directory.appendingPathComponent(installFolderName(for: contents.manifest.id))
        if fm.fileExists(atPath: destination.path) {
            // The replaced version goes to the Trash so it can be recovered.
            if trashesReplacedVersion { try fm.trashItem(at: destination, resultingItemURL: nil) } else { try fm.removeItem(at: destination) }
        }
        try fm.moveItem(at: staging, to: destination)
        // Trust is bound to id + module.json hash; clear it so even identical
        // content must be allowed again after an install.
        ScriptModuleLibrary.setTrusted(false, entry: ScriptModuleLibrary.load(destination), defaults: defaults)
        return destination
    }

    // MARK: Paths

    /// Normalised relative path, or nil if it could leave the module folder.
    static func safeRelativePath(_ raw: String) -> String? {
        guard !raw.isEmpty, !raw.hasPrefix("/"), !raw.contains("\\"), !raw.contains("\0"), !raw.contains(":") else { return nil }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return parts.joined(separator: "/")
    }

    // MARK: ZIP (stored + deflate, no ZIP64, no encryption)

    struct ZipEntry: Equatable {
        var path: String
        var data: Data
        var isExecutable: Bool
    }

    /// `uncheckedNames` and `symbolicLinks` only exist to build hostile archives in tests.
    static func zip(_ files: [ScriptModulePackageFile], date: Date = Date(),
                    uncheckedNames: Bool = false, symbolicLinks: Set<String> = []) throws -> Data {
        var out = Data()
        var central = Data()
        let (dosTime, dosDate) = dosDateTime(date)
        for file in files {
            guard let name = (uncheckedNames ? file.path : safeRelativePath(file.path))?.data(using: .utf8) else {
                throw ScriptModulePackageError.unsafePath(file.path)
            }
            let crc = crc32(file.data)
            var method: UInt16 = 0
            var payload = file.data
            if let deflated = deflate(file.data), deflated.count < file.data.count {
                method = 8
                payload = deflated
            }
            guard out.count < Int(UInt32.max), payload.count < Int(UInt32.max) else { throw ScriptModulePackageError.tooLarge }
            let offset = UInt32(out.count)
            out.append(le32(0x0403_4b50)); out.append(le16(20)); out.append(le16(0x0800)); out.append(le16(method))
            out.append(le16(dosTime)); out.append(le16(dosDate)); out.append(le32(crc))
            out.append(le32(UInt32(payload.count))); out.append(le32(UInt32(file.data.count)))
            out.append(le16(UInt16(name.count))); out.append(le16(0)); out.append(name); out.append(payload)

            let type: UInt32 = symbolicLinks.contains(file.path) ? 0o120000 : 0o100000
            let mode: UInt32 = (type | (file.isExecutable ? 0o755 : 0o644)) << 16
            central.append(le32(0x0201_4b50)); central.append(le16(0x0314)); central.append(le16(20)); central.append(le16(0x0800))
            central.append(le16(method)); central.append(le16(dosTime)); central.append(le16(dosDate)); central.append(le32(crc))
            central.append(le32(UInt32(payload.count))); central.append(le32(UInt32(file.data.count)))
            central.append(le16(UInt16(name.count))); central.append(le16(0)); central.append(le16(0)); central.append(le16(0))
            central.append(le16(0)); central.append(le32(mode)); central.append(le32(offset)); central.append(name)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.append(le32(0x0605_4b50)); out.append(le16(0)); out.append(le16(0))
        out.append(le16(UInt16(files.count))); out.append(le16(UInt16(files.count)))
        out.append(le32(UInt32(central.count))); out.append(le32(centralOffset)); out.append(le16(0))
        return out
    }

    static func unzip(_ data: Data) throws -> [ZipEntry] {
        let bytes = [UInt8](data)
        func u16(_ o: Int) throws -> Int {
            guard o >= 0, o + 2 <= bytes.count else { throw ScriptModulePackageError.corrupt("offset") }
            return Int(bytes[o]) | Int(bytes[o + 1]) << 8
        }
        func u32(_ o: Int) throws -> Int {
            guard o >= 0, o + 4 <= bytes.count else { throw ScriptModulePackageError.corrupt("offset") }
            return Int(bytes[o]) | Int(bytes[o + 1]) << 8 | Int(bytes[o + 2]) << 16 | Int(bytes[o + 3]) << 24
        }
        guard bytes.count >= 22, bytes[0] == 0x50, bytes[1] == 0x4b else { throw ScriptModulePackageError.notAnArchive }
        // End of central directory: scan back over a possible comment.
        var eocd = -1
        var o = bytes.count - 22
        while o >= max(0, bytes.count - 22 - 65_535) {
            if try u32(o) == 0x0605_4b50 { eocd = o; break }
            o -= 1
        }
        guard eocd >= 0 else { throw ScriptModulePackageError.notAnArchive }
        let count = try u16(eocd + 10)
        let centralSize = try u32(eocd + 12), centralOffset = try u32(eocd + 16)
        guard count <= maximumFiles else { throw ScriptModulePackageError.tooLarge }
        guard centralOffset != 0xFFFF_FFFF, centralOffset + centralSize <= eocd else { throw ScriptModulePackageError.unsupported("ZIP64") }
        var entries: [ZipEntry] = []
        var seen = Set<String>()
        var total = 0
        var p = centralOffset
        for _ in 0..<count {
            guard try u32(p) == 0x0201_4b50 else { throw ScriptModulePackageError.corrupt("central directory") }
            let flags = try u16(p + 8), method = try u16(p + 10)
            let crc = UInt32(try u32(p + 16))
            let compressed = try u32(p + 20), size = try u32(p + 24)
            let nameLength = try u16(p + 28), extraLength = try u16(p + 30), commentLength = try u16(p + 32)
            let external = UInt32(try u32(p + 38)), localOffset = try u32(p + 42)
            guard p + 46 + nameLength <= bytes.count else { throw ScriptModulePackageError.corrupt("name") }
            let rawName = String(decoding: bytes[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
            p += 46 + nameLength + extraLength + commentLength
            if flags & 0x1 != 0 { throw ScriptModulePackageError.unsupported(L("encryption")) }
            if compressed == 0xFFFF_FFFF || size == 0xFFFF_FFFF { throw ScriptModulePackageError.unsupported("ZIP64") }
            let unixMode = external >> 16
            if unixMode & 0o170000 == 0o120000 { throw ScriptModulePackageError.unsafePath(rawName + " (symbolic link)") }
            if rawName.hasSuffix("/") {
                // Directory entry: only check the path.
                guard safeRelativePath(String(rawName.dropLast())) != nil else { throw ScriptModulePackageError.unsafePath(rawName) }
                continue
            }
            guard let name = safeRelativePath(rawName) else { throw ScriptModulePackageError.unsafePath(rawName) }
            guard seen.insert(name.lowercased()).inserted else { throw ScriptModulePackageError.corrupt(String(format: L("duplicate entry %@"), name)) }
            total += size
            guard total <= maximumTotalBytes else { throw ScriptModulePackageError.tooLarge }
            guard try u32(localOffset) == 0x0403_4b50 else { throw ScriptModulePackageError.corrupt("local header") }
            let start = localOffset + 30 + (try u16(localOffset + 26)) + (try u16(localOffset + 28))
            guard start >= 0, start + compressed <= bytes.count else { throw ScriptModulePackageError.corrupt("data") }
            let payload = Data(bytes[start..<(start + compressed)])
            let content: Data
            switch method {
            case 0: content = payload
            case 8:
                guard let inflated = inflate(payload, size: size) else { throw ScriptModulePackageError.corrupt(name) }
                content = inflated
            default:
                throw ScriptModulePackageError.unsupported(String(format: L("compression method %d"), method))
            }
            guard content.count == size, crc32(content) == crc else { throw ScriptModulePackageError.corrupt(String(format: L("checksum of %@"), name)) }
            entries.append(.init(path: name, data: content, isExecutable: unixMode & 0o111 != 0))
        }
        return entries
    }

    private static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count + data.count / 10 + 1_024
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return output.prefix(written)
    }

    private static func inflate(_ data: Data, size: Int) -> Data? {
        if size == 0 { return Data() }
        guard !data.isEmpty else { return nil }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == size ? output : nil
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data { c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let time = UInt16(((c.hour ?? 0) << 11) | ((c.minute ?? 0) << 5) | ((c.second ?? 0) / 2))
        let day = UInt16(((max(1980, c.year ?? 1980) - 1980) << 9) | ((c.month ?? 1) << 5) | (c.day ?? 1))
        return (time, day)
    }

    private static func le16(_ v: UInt16) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8)]) }
    private static func le32(_ v: UInt32) -> Data { Data((0..<4).map { UInt8((v >> (8 * UInt32($0))) & 0xFF) }) }
}
