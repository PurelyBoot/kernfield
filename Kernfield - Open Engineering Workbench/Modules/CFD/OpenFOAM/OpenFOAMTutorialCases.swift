import Foundation

/// Copies installed OpenFOAM examples to the configured shared case folder.
/// Discovery uses the active toolchain so the menu matches its actual version.
enum OpenFOAMTutorialCases {
    static let markerName = ".kernfield-tutorial-source"

    static func copiedCases(in mountPath: String) -> [URL] {
        guard !mountPath.isEmpty else { return [] }
        let root = URL(fileURLWithPath: mountPath, isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent(markerName).path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func stlFiles(at caseURL: URL) -> [URL] {
        let folder = caseURL.appendingPathComponent("constant/triSurface", isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [
            .isRegularFileKey, .isSymbolicLinkKey
        ])) ?? []).filter { file in
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return file.pathExtension.lowercased() == "stl"
                && values?.isRegularFile == true && values?.isSymbolicLink != true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func editableFiles(at caseURL: URL) -> [String] {
        let fm = FileManager.default
        var files: [String] = []
        for directory in ["0", "0.orig", "0.org", "constant", "system"] {
            let root = caseURL.appendingPathComponent(directory, isDirectory: true)
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey
            ], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let file as URL in enumerator {
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true,
                      (values?.fileSize ?? 0) <= 512_000,
                      !file.path.contains("/triSurface/"),
                      let data = try? Data(contentsOf: file), !data.contains(0),
                      String(data: data, encoding: .utf8) != nil else { continue }
                let base = caseURL.resolvingSymlinksInPath().pathComponents
                let components = file.resolvingSymlinksInPath().pathComponents
                guard components.starts(with: base) else { continue }
                files.append(components.dropFirst(base.count).joined(separator: "/"))
            }
        }
        return files.sorted()
    }

    static func bootstrap(_ settings: ComputeSettings) -> String {
        let path = settings.environmentBootstrapPath.isEmpty
            ? ComputeSettings.defaultEnvironmentBootstrapPath : settings.environmentBootstrapPath
        return "source \(ShellQuoting.quote(path))"
    }

    static func discover(compute: any ComputeBackend, settings: ComputeSettings) async throws -> [String] {
        guard let mapping = compute.pathMapping ?? settings.pathMapping else {
            throw ComputeBackendError.notReady(L("Configure a shared mount before loading tutorials."))
        }
        let index = URL(fileURLWithPath: settings.macPath, isDirectory: true)
            .appendingPathComponent(".kernfield-tutorial-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: index) }
        guard let remoteIndex = mapping.remotePath(forMacPath: index.path) else {
            throw ComputeBackendError.notReady(L("Tutorial index is outside the shared mount."))
        }
        let command = "\(bootstrap(settings)); test -d \"$FOAM_TUTORIALS\" || exit 2; find \"$FOAM_TUTORIALS\" -type f -name Allrun -print | sed \"s|^$FOAM_TUTORIALS/||; s|/Allrun$||\" | sort > \(ShellQuoting.quote(remoteIndex))"
        let result = try await compute.exec(command, workingDirectory: nil)
        guard result.succeeded else { throw ComputeBackendError.executionFailed(result.standardOutput) }
        let contents = try String(contentsOf: index, encoding: .utf8)
        return contents.split(whereSeparator: \.isNewline).map(String.init)
            .filter(isSafeRelativePath)
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
            && !path.contains("\n") && !path.contains("\r")
    }

    static func copy(
        _ relativePath: String, compute: any ComputeBackend, settings: ComputeSettings
    ) async throws -> URL {
        guard isSafeRelativePath(relativePath),
              let mapping = compute.pathMapping ?? settings.pathMapping else {
            throw ComputeBackendError.notReady(L("Tutorial path or shared mount is unavailable."))
        }
        let root = URL(fileURLWithPath: settings.macPath, isDirectory: true)
        let folder = try CaseDirectoryAllocator.create(in: root,
            name: "Tutorial_\(URL(fileURLWithPath: relativePath).lastPathComponent)")
        do {
            guard let remote = mapping.remotePath(forMacPath: folder.path) else {
                throw ComputeBackendError.notReady(L("Tutorial destination is outside the shared mount."))
            }
            // Without the owner: the examples belong to root, and a shared folder
            // would pass that on, so the Mac could not write into the copy.
            // Quote the relative path separately so only FOAM_TUTORIALS expands.
            let safeCommand = "\(bootstrap(settings)); cp -R --preserve=mode,timestamps -- \"$FOAM_TUTORIALS\"/\(ShellQuoting.quote(relativePath))/. \(ShellQuoting.quote(remote))/"
            let result = try await compute.exec(safeCommand, workingDirectory: nil)
            guard result.succeeded else { throw ComputeBackendError.executionFailed(result.standardOutput) }
            try relativePath.write(to: folder.appendingPathComponent(markerName), atomically: true, encoding: .utf8)
            return folder
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    static let pidFileName = ".kernfield.Allrun.pid"

    private static func remotePath(_ folder: URL, compute: any ComputeBackend, settings: ComputeSettings) throws -> String {
        guard let mapping = compute.pathMapping ?? settings.pathMapping,
              let remote = mapping.remotePath(forMacPath: folder.path),
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("Allrun").path) else {
            throw ComputeBackendError.notReady(L("The copied tutorial or its Allrun script is unavailable."))
        }
        return remote
    }

    /// Removes meshes, results and logs of an earlier run. Allrun skips every
    /// program whose log still exists, so a second run would do nothing.
    static func cleanCommand(remote: String) -> String {
        "cd \(ShellQuoting.quote(remote)) || exit 1; if [ -f ./Allclean ]; then bash ./Allclean; else . \"$WM_PROJECT_DIR/bin/tools/CleanFunctions\"; cleanCase; fi; rm -f log.* \(OpenFOAMTutorialProgress.recordName)"
    }

    /// Own session (setsid), so that a stop reaches the script and every
    /// solver process below it and nothing else.
    static func runCommand(remote: String) -> String {
        "cd \(ShellQuoting.quote(remote)) || exit 1; setsid bash ./Allrun > \(OpenFOAMTutorialProgress.allrunLogName) 2>&1 & echo $! > \(ShellQuoting.quote(remote + "/" + pidFileName)); wait $!; status=$?; rm -f \(ShellQuoting.quote(remote + "/" + pidFileName)); exit $status"
    }

    static func stopCommand(remote: String) -> String {
        "pid=$(cat \(ShellQuoting.quote(remote + "/" + pidFileName)) 2>/dev/null); case \"$pid\" in ''|*[!0-9]*) exit 0;; esac; pkill -TERM -s \"$pid\"; sleep 2; pkill -KILL -s \"$pid\"; exit 0"
    }

    /// Smallest and largest values of the usual fields at the last written time.
    static func fieldCommand(remote: String) -> String {
        """
        cd \(ShellQuoting.quote(remote)) || exit 1; prefix=; parallel=; \
        last=$(foamListTimes -latestTime 2>/dev/null | tail -n 1); \
        if [ -z "$last" ] && [ -d processor0 ]; then n=$(ls -d processor[0-9]* | wc -l); prefix="mpirun -np $n"; parallel=-parallel; \
        last=$(foamListTimes -processor -latestTime 2>/dev/null | tail -n 1); folder=processor0/$last; else folder=$last; fi; \
        [ -n "$last" ] || exit 0; funcs=; \
        [ -f "$folder/U" ] && funcs="$funcs cellMaxMag(U)"; \
        for f in p p_rgh T; do [ -f "$folder/$f" ] && funcs="$funcs cellMin($f) cellMax($f)"; done; \
        [ -n "$funcs" ] || exit 0; \
        $prefix foamPostProcess $parallel -latestTime -funcs "($funcs)" > \(OpenFOAMTutorialProgress.fieldLogName) 2>&1
        """
    }

    /// Runs Allrun from a clean state; returns its exit code.
    static func run(at folder: URL, compute: any ComputeBackend, settings: ComputeSettings) async throws -> Int32 {
        let remote = try remotePath(folder, compute: compute, settings: settings)
        let cleaned = try await compute.exec("\(bootstrap(settings)); \(cleanCommand(remote: remote))", workingDirectory: nil)
        guard cleaned.succeeded else { throw ComputeBackendError.executionFailed(cleaned.standardOutput) }
        OpenFOAMTutorialProgress.Record(startedAt: Date(), outcome: .running).save(caseURL: folder)
        return try await compute.exec("\(bootstrap(settings)); \(runCommand(remote: remote))", workingDirectory: nil).exitCode
    }

    static func stop(at folder: URL, compute: any ComputeBackend, settings: ComputeSettings) async throws {
        _ = try await compute.exec(stopCommand(remote: remotePath(folder, compute: compute, settings: settings)), workingDirectory: nil)
    }

    /// Best effort: a case without these fields simply has fewer figures.
    static func evaluateFields(at folder: URL, compute: any ComputeBackend, settings: ComputeSettings) async {
        guard let remote = try? remotePath(folder, compute: compute, settings: settings) else { return }
        _ = try? await compute.exec("\(bootstrap(settings)); \(fieldCommand(remote: remote))", workingDirectory: nil, timeoutSeconds: 120)
    }
}
