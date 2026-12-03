//
//  UserModulePackageTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import CryptoKit
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class UserModulePackageTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldPackage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private let manifestJSON = #"{"id": "beam", "title": "Beam", "version": "1.2.0", "author": "Test", "command": ["python3", "main.py"]}"#

    /// A module folder with real files plus artefacts that must not be shared.
    private func makeModule(named name: String = "beam.kfmodule", manifest: String? = nil) throws -> URL {
        let folder = root.appendingPathComponent("src", isDirectory: true).appendingPathComponent(name, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appendingPathComponent("__pycache__"), withIntermediateDirectories: true)
        try Data((manifest ?? manifestJSON).utf8).write(to: folder.appendingPathComponent("module.json"))
        try Data(String(repeating: "print('beam')\n", count: 200).utf8).write(to: folder.appendingPathComponent("main.py"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent("main.py").path)
        try Data("def f(): return 1\n".utf8).write(to: folder.appendingPathComponent("lib/helper.py"))
        for junk in [".DS_Store", "log.txt", "output.json", "__pycache__/helper.cpython-312.pyc"] {
            try Data("junk".utf8).write(to: folder.appendingPathComponent(junk))
        }
        try fm.createSymbolicLink(at: folder.appendingPathComponent("link.txt"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        return folder
    }

    // MARK: Export / import round trip

    func testExportStripsArtefactsAndRoundTrips() throws {
        let folder = try makeModule()
        let report = try ScriptModulePackage.export(folder: folder, to: root.appendingPathComponent("out"))
        XCTAssertEqual(report.archive.lastPathComponent, "beam.kfmod")
        XCTAssertEqual(report.included, ["lib/helper.py", "main.py", "module.json"])
        XCTAssertTrue(report.excluded.contains(".DS_Store"))
        XCTAssertTrue(report.excluded.contains("log.txt"))
        XCTAssertTrue(report.excluded.contains("output.json"))
        XCTAssertTrue(report.excluded.contains("link.txt"), "symbolic links are never followed")
        XCTAssertTrue(report.excluded.contains { $0.hasPrefix("__pycache__") })

        // Readable as a normal ZIP by the system tool (interoperability).
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        check.arguments = ["-tq", report.archive.path]
        check.standardOutput = FileHandle.nullDevice
        try check.run(); check.waitUntilExit()
        XCTAssertEqual(check.terminationStatus, 0, "unzip -t accepts the archive")

        let contents = try ScriptModulePackage.inspect(archive: report.archive)
        XCTAssertEqual(contents.manifest.id, "beam")
        XCTAssertEqual(contents.files.map(\.path), ["lib/helper.py", "main.py", "module.json"])
        XCTAssertEqual(contents.files.first { $0.path == "main.py" }?.data, try Data(contentsOf: folder.appendingPathComponent("main.py")))
        XCTAssertEqual(contents.files.first { $0.path == "main.py" }?.isExecutable, true)
        XCTAssertEqual(contents.archiveSHA256.count, 64)

        // Installing never inherits trust, even for identical module.json content.
        let library = root.appendingPathComponent("library", isDirectory: true)
        let defaults = makeTemporaryDefaults("package")
        let installed = try ScriptModulePackage.install(contents, into: library, defaults: defaults)
        ScriptModuleLibrary.setTrusted(true, entry: ScriptModuleLibrary.load(installed), defaults: defaults)
        XCTAssertTrue(ScriptModuleLibrary.isTrusted(ScriptModuleLibrary.load(installed), defaults: defaults))
        XCTAssertThrowsError(try ScriptModulePackage.install(contents, into: library, defaults: defaults)) {
            XCTAssertEqual($0 as? ScriptModulePackageError, .alreadyInstalled("beam"))
        }
        let replaced = try ScriptModulePackage.install(contents, into: library, replacing: true,
                                                       trashesReplacedVersion: false, defaults: defaults)
        XCTAssertEqual(replaced.lastPathComponent, "beam.kfmodule")
        XCTAssertFalse(ScriptModuleLibrary.isTrusted(ScriptModuleLibrary.load(replaced), defaults: defaults), "re-installed modules need a new OK")
        XCTAssertEqual(ScriptModuleLibrary.scan(library).count, 1)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: replaced.appendingPathComponent("main.py").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: replaced.appendingPathComponent("log.txt").path))
        XCTAssertFalse((try FileManager.default.contentsOfDirectory(atPath: library.path)).contains { $0.hasPrefix(".install-") },
                       "no staging folder is left behind")

        // A folder (drag and drop) installs the same files.
        let fromFolder = try ScriptModulePackage.inspect(folder: folder)
        XCTAssertEqual(fromFolder.files.map(\.path), contents.files.map(\.path))
        XCTAssertFalse(fromFolder.warnings.isEmpty, "skipped files are listed")
    }

    func testArchiveWithoutTopFolderAndPersonalPaths() throws {
        let files = [
            ScriptModulePackageFile(path: "module.json", data: Data(manifestJSON.utf8), isExecutable: false),
            ScriptModulePackageFile(path: "main.py", data: Data("open('/Users/alice/secret.csv')\n".utf8), isExecutable: false),
        ]
        let contents = try ScriptModulePackage.inspect(archiveData: try ScriptModulePackage.zip(files), sourceName: "flat.zip")
        XCTAssertEqual(contents.manifest.id, "beam")
        XCTAssertEqual(ScriptModulePackage.personalPathFiles(files, home: "/Users/bob"), ["main.py"])
    }

    // MARK: Hostile archives

    func testPathTraversalAndSymlinksAreRejected() throws {
        let manifest = ScriptModulePackageFile(path: "m.kfmodule/module.json", data: Data(manifestJSON.utf8), isExecutable: false)
        for evil in ["../evil.sh", "m.kfmodule/../../evil.sh", "/etc/evil", "m.kfmodule/./x", "m.kfmodule//x", "C:\\evil", "m.kfmodule\\..\\evil", "a:b"] {
            let data = try ScriptModulePackage.zip([manifest, .init(path: evil, data: Data("x".utf8), isExecutable: true)], uncheckedNames: true)
            XCTAssertThrowsError(try ScriptModulePackage.inspect(archiveData: data, sourceName: "evil.zip"), evil) { error in
                guard case .unsafePath = error as? ScriptModulePackageError else { return XCTFail("\(evil): \(error)") }
            }
        }
        let link = try ScriptModulePackage.zip([manifest, .init(path: "m.kfmodule/run", data: Data("/bin/sh".utf8), isExecutable: true)],
                                               symbolicLinks: ["m.kfmodule/run"])
        XCTAssertThrowsError(try ScriptModulePackage.inspect(archiveData: link, sourceName: "link.zip")) { error in
            guard case .unsafePath = error as? ScriptModulePackageError else { return XCTFail("\(error)") }
        }
        // Damaged data and non-archives give a message, not a crash.
        var damaged = try ScriptModulePackage.zip([manifest, .init(path: "m.kfmodule/main.py", data: Data(repeating: 65, count: 4_000), isExecutable: false)])
        damaged[60] ^= 0xFF
        XCTAssertThrowsError(try ScriptModulePackage.inspect(archiveData: damaged, sourceName: "bad.zip"))
        XCTAssertThrowsError(try ScriptModulePackage.inspect(archiveData: Data("hello".utf8), sourceName: "x.zip")) {
            XCTAssertEqual($0 as? ScriptModulePackageError, .notAnArchive)
        }
        // A manifest that does not validate is refused before anything is written.
        let invalid = try ScriptModulePackage.zip([.init(path: "module.json", data: Data(#"{"id": "a b", "title": "", "command": []}"#.utf8), isExecutable: false)])
        XCTAssertThrowsError(try ScriptModulePackage.inspect(archiveData: invalid, sourceName: "invalid.zip")) { error in
            guard case .invalidManifest = error as? ScriptModulePackageError else { return XCTFail("\(error)") }
        }
        XCTAssertNil(ScriptModulePackage.safeRelativePath(".."))
        XCTAssertEqual(ScriptModulePackage.safeRelativePath("lib/helper.py"), "lib/helper.py")
    }

    // MARK: Gallery

    private func indexJSON(sha: String, url: String = "https://example.org/beam.kfmod", version: String = "1.3.0") -> Data {
        Data("""
        {"schemaVersion": 1, "modules": [
          {"id": "beam", "title": "Beam", "description": "Cantilever", "author": "Test", "version": "\(version)",
           "sha256": "\(sha)", "url": "\(url)", "minimumSchemaVersion": 1},
          {"id": "insecure", "title": "X", "version": "1", "sha256": "\(sha)", "url": "http://example.org/x.kfmod"},
          {"id": "badsha", "title": "Y", "version": "1", "sha256": "1234", "url": "https://example.org/y.kfmod"},
          {"title": "no id", "sha256": "\(sha)", "url": "https://example.org/z.kfmod"},
          {"id": "beam", "title": "Duplicate", "sha256": "\(sha)", "url": "https://example.org/b2.kfmod"},
          {"id": "future", "title": "Future", "version": "1", "sha256": "\(sha)", "url": "https://example.org/f.kfmod", "minimumSchemaVersion": 99}
        ]}
        """.utf8)
    }

    func testIndexParsingSkipsInvalidEntries() throws {
        let sha = String(repeating: "a", count: 64)
        let index = try ScriptModuleGallery.parse(indexJSON(sha: sha))
        XCTAssertEqual(index.modules.map(\.id), ["beam", "future"])
        XCTAssertEqual(index.warnings.count, 4, index.warnings.joined(separator: " | "))
        let beam = try XCTUnwrap(index.modules.first)
        XCTAssertEqual(beam.downloadURL.absoluteString, "https://example.org/beam.kfmod")
        XCTAssertEqual(beam.minimumSchemaVersion, 1)
        XCTAssertThrowsError(try ScriptModuleGallery.parse(Data("not json".utf8)))
        XCTAssertEqual(ScriptModuleGallery.defaultIndexURL.scheme, "https")
    }

    func testOptionalTopicsInManifestAndGallery() throws {
        var manifest = try JSONDecoder().decode(ScriptModuleManifest.self, from: Data(manifestJSON.utf8))
        XCTAssertTrue(manifest.topics.isEmpty)
        manifest.topics = ["space", "air"]
        let decoded = try JSONDecoder().decode(ScriptModuleManifest.self, from: JSONEncoder().encode(manifest))
        XCTAssertEqual(decoded.topics, ["space", "air"])

        let sha = String(repeating: "a", count: 64)
        let json = Data("""
        {"modules":[{"id":"example","url":"https://example.org/example.kfmod","sha256":"\(sha)","topics":["space","air"]}]}
        """.utf8)
        let entry = try XCTUnwrap(ScriptModuleGallery.parse(json).modules.first)
        XCTAssertEqual(entry.topics, ["space", "air"])
    }

    func testDownloadVerifiesChecksumAndModule() async throws {
        let folder = try makeModule()
        let archive = try Data(contentsOf: ScriptModulePackage.export(folder: folder, to: root.appendingPathComponent("out")).archive)
        let sha = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        let fetch: ScriptModuleGallery.Fetch = { _ in archive }
        let good = try XCTUnwrap(ScriptModuleGallery.parse(indexJSON(sha: sha)).modules.first)
        let contents = try await ScriptModuleGallery.download(good, fetch: fetch)
        XCTAssertEqual(contents.manifest.id, "beam")
        XCTAssertEqual(contents.archiveSHA256, sha)

        var tampered = good
        tampered.sha256 = String(repeating: "0", count: 64)
        do {
            _ = try await ScriptModuleGallery.download(tampered, fetch: fetch)
            XCTFail("a checksum mismatch must not pass")
        } catch {
            guard case .checksumMismatch = error as? ScriptModulePackageError else { return XCTFail("\(error)") }
        }
        var other = good
        other.id = "other"
        do {
            _ = try await ScriptModuleGallery.download(other, fetch: fetch)
            XCTFail("the archive must contain the listed module")
        } catch {
            XCTAssertEqual(error as? ScriptModulePackageError, .wrongModule(expected: "other", found: "beam"))
        }
        var insecure = good
        insecure.downloadURL = URL(string: "http://example.org/beam.kfmod")!
        do {
            _ = try await ScriptModuleGallery.download(insecure, fetch: fetch)
            XCTFail("HTTP must be refused")
        } catch {
            XCTAssertEqual(error as? ScriptModulePackageError, .insecureURL("http://example.org/beam.kfmod"))
        }
    }

    func testUpdateDetection() throws {
        XCTAssertEqual(ScriptModuleGallery.compareVersions("1.10", "1.9"), .orderedDescending)
        XCTAssertEqual(ScriptModuleGallery.compareVersions("1.2", "1.2.0"), .orderedSame)
        XCTAssertEqual(ScriptModuleGallery.compareVersions("v2.0", "2.0"), .orderedSame)
        XCTAssertEqual(ScriptModuleGallery.compareVersions("2.0-beta", "2.0"), .orderedAscending)
        XCTAssertEqual(ScriptModuleGallery.compareVersions("0.9", "1.0"), .orderedAscending)

        let sha = String(repeating: "b", count: 64)
        let index = try ScriptModuleGallery.parse(indexJSON(sha: sha))
        let beam = try XCTUnwrap(index.modules.first { $0.id == "beam" })
        let future = try XCTUnwrap(index.modules.first { $0.id == "future" })
        func installed(_ version: String?) throws -> [ScriptModuleLibrary.Entry] {
            var manifest = try JSONDecoder().decode(ScriptModuleManifest.self, from: Data(manifestJSON.utf8))
            manifest.version = version
            return [.init(folder: root, manifest: manifest, error: nil, fingerprint: "")]
        }
        XCTAssertEqual(ScriptModuleGallery.status(of: beam, installed: []), .notInstalled)
        XCTAssertEqual(ScriptModuleGallery.status(of: beam, installed: try installed("1.2.0")),
                       .updateAvailable(installed: "1.2.0", available: "1.3.0"))
        XCTAssertEqual(ScriptModuleGallery.status(of: beam, installed: try installed("1.3.0")), .installed(version: "1.3.0"))
        XCTAssertEqual(ScriptModuleGallery.status(of: beam, installed: try installed(nil)),
                       .updateAvailable(installed: "0", available: "1.3.0"))
        XCTAssertEqual(ScriptModuleGallery.status(of: future, installed: []), .needsNewerKernfield(schema: 99))
    }
}
