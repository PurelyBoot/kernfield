import Foundation

/// Keeps active solver cases on a local disk and archives them to the configured
/// persistent folder only after a verified copy is ready.
struct ManagedCaseWorkspace: Sendable {
    let workingRoot: URL
    let archiveRoot: URL
    private let isArchiveConfigured: Bool

    init(archivePath: String, workingRoot: URL? = nil, defaultArchiveRoot: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let working = Self.canonicalURL(workingRoot ?? support.appendingPathComponent("Kernfield/temp@Kernfield", isDirectory: true))
        self.workingRoot = working
        let fallback = Self.canonicalURL(defaultArchiveRoot ?? support.appendingPathComponent("Kernfield/archive@Kernfield", isDirectory: true))
        let trimmed = archivePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let requested = trimmed.isEmpty ? nil : Self.canonicalURL(URL(fileURLWithPath: trimmed, isDirectory: true))
        // An archive inside (or equal to) the working folder would compare each
        // case with itself and delete it; a temporary folder is wiped by macOS.
        let usable = requested.flatMap { Self.isSafeArchive($0, workingRoot: working) ? $0 : nil }
        self.archiveRoot = usable ?? fallback
        self.isArchiveConfigured = Self.isSafeArchive(archiveRoot, workingRoot: working)
    }

    /// The archive must be persistent and must not overlap the working folder.
    static func isSafeArchive(_ archive: URL, workingRoot: URL) -> Bool {
        let a = archive.standardizedFileURL.path
        let w = workingRoot.standardizedFileURL.path
        func inside(_ child: String, _ parent: String) -> Bool {
            child == parent || child.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/")
        }
        if inside(a, w) || inside(w, a) { return false }
        let temporaryRoots = ["/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp", "/var/folders", "/private/var/folders",
                              FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path]
        func isTemporary(_ path: String) -> Bool { temporaryRoots.contains { inside(path, $0) } }
        // Tests use a temporary working folder; only there is a temporary archive acceptable.
        return !isTemporary(a) || isTemporary(w)
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: workingRoot, withIntermediateDirectories: true)
    }

    func containsWorkingCase(_ path: String) -> Bool {
        let root = workingRoot.path.hasSuffix("/") ? workingRoot.path : workingRoot.path + "/"
        let normalizedPath = Self.canonicalURL(URL(fileURLWithPath: path)).path
        return normalizedPath == workingRoot.path || normalizedPath.hasPrefix(root)
    }

    func stageCase(from sourcePath: String, markers: [String]) throws -> URL {
        let source = URL(fileURLWithPath: sourcePath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        guard !containsWorkingCase(source.path) else { return source }
        guard markers.contains(where: { FileManager.default.fileExists(atPath: source.appendingPathComponent($0).path) }) else {
            throw WorkspaceError.caseMarkersMissing(source.path)
        }
        try prepare()
        let destination = uniqueDestination(for: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: destination)
        // The archived original stays untouched, so a structural check (same
        // files, same sizes) is enough here. Reading every byte of both copies
        // made opening large cases very slow.
        guard try structureMatches(source, destination) else {
            try? FileManager.default.removeItem(at: destination)
            throw WorkspaceError.copyVerificationFailed(destination.path)
        }
        return destination
    }

    func archiveCase(at sourcePath: String) throws -> URL {
        let source = URL(fileURLWithPath: sourcePath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        guard containsWorkingCase(source.path), source.path != workingRoot.path else {
            throw WorkspaceError.outsideWorkspace(source.path)
        }
        guard isArchiveConfigured else { throw WorkspaceError.archivePathMissing }
        try FileManager.default.createDirectory(at: archiveRoot, withIntermediateDirectories: true)

        // If the local working copy is byte-for-byte the same as the archived
        // version it came from, reuse that archive instead of storing a duplicate.
        // Unchanged staged copies are recognised from metadata first (same files,
        // sizes and modification dates); only then fall back to a byte compare.
        let sameNameArchive = archiveRoot.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        // Never treat a case as its own archive copy.
        if Self.canonicalURL(sameNameArchive).path != source.path,
           FileManager.default.fileExists(atPath: sameNameArchive.path),
           (try? structureMatches(source, sameNameArchive, compareModificationDates: true)) == true
            || (try? contentsMatch(source, sameNameArchive)) == true {
            try FileManager.default.removeItem(at: source)
            return sameNameArchive
        }

        let destination = uniqueArchiveDestination(for: source.lastPathComponent)
        let staged = archiveRoot.appendingPathComponent(".\(destination.lastPathComponent).incoming-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.copyItem(at: source, to: staged)
            guard try contentsMatch(source, staged) else {
                throw WorkspaceError.copyVerificationFailed(staged.path)
            }
            try FileManager.default.moveItem(at: staged, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        try FileManager.default.removeItem(at: source)
        return destination
    }

    private func uniqueDestination(for name: String) -> URL {
        var candidate = workingRoot.appendingPathComponent(name, isDirectory: true)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = workingRoot.appendingPathComponent("\(name)-restored-\(suffix)", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    private func uniqueArchiveDestination(for name: String) -> URL {
        var candidate = archiveRoot.appendingPathComponent(name, isDirectory: true)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = archiveRoot.appendingPathComponent("\(name)-run-\(suffix)", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    private static func canonicalURL(_ url: URL) -> URL {
        let fm = FileManager.default
        var cursor = url.standardizedFileURL
        var missingComponents: [String] = []
        while !fm.fileExists(atPath: cursor.path), cursor.path != "/" {
            missingComponents.insert(cursor.lastPathComponent, at: 0)
            cursor.deleteLastPathComponent()
        }
        cursor = cursor.resolvingSymlinksInPath().standardizedFileURL
        for component in missingComponents {
            cursor.appendPathComponent(component)
        }
        return cursor.standardizedFileURL
    }

    /// Same relative paths, file types and sizes (and optionally modification
    /// dates). Does not read file contents.
    private func structureMatches(_ lhs: URL, _ rhs: URL, compareModificationDates: Bool = false) throws -> Bool {
        let fm = FileManager.default
        let leftPaths = try Set(fm.subpathsOfDirectory(atPath: lhs.path))
        let rightPaths = try Set(fm.subpathsOfDirectory(atPath: rhs.path))
        guard leftPaths == rightPaths else { return false }
        for relative in leftPaths {
            let left = try fm.attributesOfItem(atPath: lhs.appendingPathComponent(relative).path)
            let right = try fm.attributesOfItem(atPath: rhs.appendingPathComponent(relative).path)
            guard (left[.type] as? FileAttributeType) == (right[.type] as? FileAttributeType),
                  (left[.size] as? NSNumber)?.int64Value == (right[.size] as? NSNumber)?.int64Value else { return false }
            if compareModificationDates, (left[.type] as? FileAttributeType) == .typeRegular {
                guard let leftDate = left[.modificationDate] as? Date,
                      let rightDate = right[.modificationDate] as? Date,
                      abs(leftDate.timeIntervalSince(rightDate)) < 1 else { return false }
            }
        }
        return true
    }

    private func contentsMatch(_ lhs: URL, _ rhs: URL) throws -> Bool {
        let fm = FileManager.default
        let leftPaths = try Set(fm.subpathsOfDirectory(atPath: lhs.path))
        let rightPaths = try Set(fm.subpathsOfDirectory(atPath: rhs.path))
        guard leftPaths == rightPaths else { return false }

        for relative in leftPaths {
            let leftPath = lhs.appendingPathComponent(relative).path
            let rightPath = rhs.appendingPathComponent(relative).path
            let left = try fm.attributesOfItem(atPath: leftPath)
            let right = try fm.attributesOfItem(atPath: rightPath)
            let leftType = left[.type] as? FileAttributeType
            let rightType = right[.type] as? FileAttributeType
            guard leftType == rightType,
                  (left[.size] as? NSNumber)?.intValue == (right[.size] as? NSNumber)?.intValue else { return false }
            if leftType == FileAttributeType.typeRegular, !fm.contentsEqual(atPath: leftPath, andPath: rightPath) { return false }
            if leftType == .typeSymbolicLink,
               try fm.destinationOfSymbolicLink(atPath: leftPath) != fm.destinationOfSymbolicLink(atPath: rightPath) {
                return false
            }
        }
        return true
    }

    enum WorkspaceError: LocalizedError {
        case outsideWorkspace(String)
        case archivePathMissing
        case caseMarkersMissing(String)
        case copyVerificationFailed(String)

        var errorDescription: String? {
            switch self {
            case .outsideWorkspace(let path): return L("Case is not inside the managed local workspace: \(path)")
            case .archivePathMissing: return L("Set an archive folder in Compute settings before archiving solver cases.")
            case .caseMarkersMissing(let path): return L("No recognized CFD/FEM case files were found in \(path).")
            case .copyVerificationFailed(let path): return L("The case copy could not be verified; the original was kept. Copy: \(path)")
            }
        }
    }
}
