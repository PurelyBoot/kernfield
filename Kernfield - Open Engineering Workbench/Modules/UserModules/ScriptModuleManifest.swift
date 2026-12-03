//
//  ScriptModuleManifest.swift
//  Kernfield - Open Engineering Workbench
//

import CryptoKit
import Foundation

/// A user module: a folder `<name>.kfmodule` with `module.json` and a script.
///
/// Kernfield builds the input form from the manifest, runs the command with
/// the inputs as JSON and shows what the script writes back. No recompiling:
/// drop the folder into `~/Library/Application Support/Kernfield/Modules` (or
/// use Settings → Modules → New module from template) and reload.
///
/// Protocol (see `ScriptModuleRunner` and docs/MODULES.md):
/// - env `KERNFIELD_INPUT`  → input.json  {inputs, geometry, project, runDirectory}
/// - env `KERNFIELD_OUTPUT` → output.json the script writes (`ScriptModuleOutput`)
/// - stdout lines `PROGRESS <0…1> <text>` update the progress bar
struct ScriptModuleManifest: Codable, Equatable, Sendable {
    static let fileName = "module.json"
    static let folderExtension = "kfmodule"
    static let currentSchemaVersion = 1

    enum Runtime: String, Codable, Sendable {
        /// Runs on the Mac (python3, swift, a binary in the folder …).
        case mac
        /// Runs in the compute container (OpenFOAM, CalculiX, gmsh available).
        case compute
    }

    var schemaVersion: Int = currentSchemaVersion
    /// Unique, becomes "user.<id>" in the sidebar.
    var id: String
    var title: String
    var subtitle: String = ""
    /// SF Symbol name for the sidebar.
    var systemImage: String?
    var runtime: Runtime = .mac
    /// Program and arguments, run inside the module folder.
    var command: [String]
    var timeoutSeconds: Double = 600
    var inputs: [Input] = []
    /// Passes the project geometry (STL path) to the script.
    var usesGeometry: Bool = false
    var author: String?
    var version: String?
    /// Optional subject IDs matching ModuleTopic raw values.
    var topics: [String] = []

    struct Input: Codable, Equatable, Sendable, Identifiable {
        enum Kind: String, Codable, Sendable { case number, integer, bool, choice, text }

        var id: String
        var label: String
        var kind: Kind = .number
        var unit: String?
        var defaultValue: ScriptModuleValue?
        var min: Double?
        var max: Double?
        var options: [String]?
        var help: String?

        enum CodingKeys: String, CodingKey {
            case id, label, unit, min, max, options, help
            case kind = "type"
            case defaultValue = "default"
        }

        init(id: String, label: String, kind: Kind = .number, unit: String? = nil, defaultValue: ScriptModuleValue? = nil,
             min: Double? = nil, max: Double? = nil, options: [String]? = nil, help: String? = nil) {
            self.id = id
            self.label = label
            self.kind = kind
            self.unit = unit
            self.defaultValue = defaultValue
            self.min = min
            self.max = max
            self.options = options
            self.help = help
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            label = try c.decodeIfPresent(String.self, forKey: .label) ?? id
            kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .number
            unit = try c.decodeIfPresent(String.self, forKey: .unit)
            defaultValue = try c.decodeIfPresent(ScriptModuleValue.self, forKey: .defaultValue)
            min = try c.decodeIfPresent(Double.self, forKey: .min)
            max = try c.decodeIfPresent(Double.self, forKey: .max)
            options = try c.decodeIfPresent([String].self, forKey: .options)
            help = try c.decodeIfPresent(String.self, forKey: .help)
        }

        /// The default, or a sensible empty value for the kind.
        var initialValue: ScriptModuleValue {
            if let defaultValue { return defaultValue }
            switch kind {
            case .number: return .number(min ?? 0)
            case .integer: return .number((min ?? 0).rounded())
            case .bool: return .bool(false)
            case .choice: return .text(options?.first ?? "")
            case .text: return .text("")
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, id, title, subtitle, systemImage, runtime, command, timeoutSeconds, inputs, usesGeometry, author, version, topics
    }

    init(id: String, title: String, subtitle: String = "", systemImage: String? = nil, runtime: Runtime = .mac,
         command: [String], timeoutSeconds: Double = 600, inputs: [Input] = [], usesGeometry: Bool = false,
         author: String? = nil, version: String? = nil, topics: [String] = []) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.runtime = runtime
        self.command = command
        self.timeoutSeconds = timeoutSeconds
        self.inputs = inputs
        self.usesGeometry = usesGeometry
        self.author = author
        self.version = version
        self.topics = topics
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        systemImage = try c.decodeIfPresent(String.self, forKey: .systemImage)
        runtime = try c.decodeIfPresent(Runtime.self, forKey: .runtime) ?? .mac
        command = try c.decode([String].self, forKey: .command)
        timeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? 600
        inputs = try c.decodeIfPresent([Input].self, forKey: .inputs) ?? []
        usesGeometry = try c.decodeIfPresent(Bool.self, forKey: .usesGeometry) ?? false
        author = try c.decodeIfPresent(String.self, forKey: .author)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        topics = try c.decodeIfPresent([String].self, forKey: .topics) ?? []
    }

    var moduleID: String { "user.\(id)" }

    /// Problems that keep the module from loading, in plain words.
    var validationErrors: [String] {
        var errors: [String] = []
        if schemaVersion > Self.currentSchemaVersion {
            errors.append(L("Needs a newer Kernfield (schema \(schemaVersion))."))
        }
        if id.isEmpty || id.contains(where: { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }) {
            errors.append(L("“id” may only contain letters, digits, - _ and ."))
        }
        if title.trimmingCharacters(in: .whitespaces).isEmpty { errors.append(L("“title” is empty.")) }
        if command.isEmpty { errors.append(L("“command” is empty.")) }
        let ids = inputs.map(\.id)
        if Set(ids).count != ids.count { errors.append(L("Two inputs share the same id.")) }
        for input in inputs where input.kind == .choice && (input.options ?? []).isEmpty {
            errors.append(L("Input “\(input.id)” is a choice without options."))
        }
        return errors
    }
}

/// Input or output value: number, flag or text.
enum ScriptModuleValue: Codable, Equatable, Sendable {
    case number(Double)
    case bool(Bool)
    case text(String)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let bool = try? c.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? c.decode(Double.self) {
            self = .number(number)
        } else {
            self = .text(try c.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .number(let value): try c.encode(value)
        case .bool(let value): try c.encode(value)
        case .text(let value): try c.encode(value)
        }
    }

    var number: Double? { if case .number(let v) = self { return v }; return nil }
    var bool: Bool? { if case .bool(let v) = self { return v }; return nil }
    var text: String? { if case .text(let v) = self { return v }; return nil }

    var display: String {
        switch self {
        case .number(let v): return v.rounded() == v && abs(v) < 1e12 ? String(Int(v)) : String(format: "%.6g", v)
        case .bool(let v): return v ? L("yes") : L("no")
        case .text(let v): return v
        }
    }
}

/// What a script writes to `KERNFIELD_OUTPUT`. Every part is optional.
struct ScriptModuleOutput: Codable, Equatable, Sendable {
    struct Figure: Codable, Equatable, Sendable, Identifiable {
        enum Status: String, Codable, Sendable { case ok, warning, fail }
        var label: String
        var value: ScriptModuleValue
        var unit: String?
        var status: Status?
        var id: String { label }
    }

    struct Table: Codable, Equatable, Sendable {
        var title: String?
        var columns: [String]
        var rows: [[ScriptModuleValue]]
    }

    struct Series: Codable, Equatable, Sendable {
        var title: String
        var xLabel: String?
        var yLabel: String?
        /// [[x, y], …]
        var points: [[Double]]
    }

    var figures: [Figure] = []
    var tables: [Table] = []
    var series: [Series] = []
    /// File names in the run folder (PNG/JPEG shown inline).
    var images: [String] = []
    /// Other result files in the run folder, listed with an open button.
    var files: [String] = []
    var messages: [String] = []

    init(figures: [Figure] = [], tables: [Table] = [], series: [Series] = [], images: [String] = [],
         files: [String] = [], messages: [String] = []) {
        self.figures = figures
        self.tables = tables
        self.series = series
        self.images = images
        self.files = files
        self.messages = messages
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        figures = try c.decodeIfPresent([Figure].self, forKey: .figures) ?? []
        tables = try c.decodeIfPresent([Table].self, forKey: .tables) ?? []
        series = try c.decodeIfPresent([Series].self, forKey: .series) ?? []
        images = try c.decodeIfPresent([String].self, forKey: .images) ?? []
        files = try c.decodeIfPresent([String].self, forKey: .files) ?? []
        messages = try c.decodeIfPresent([String].self, forKey: .messages) ?? []
    }
}

/// Finds and validates module folders.
enum ScriptModuleLibrary {
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kernfield/Modules", isDirectory: true)
    }

    struct Entry: Sendable {
        var folder: URL
        var manifest: ScriptModuleManifest?
        var error: String?
        /// SHA-256 of module.json; trust is bound to it, so an edited command needs a new OK.
        var fingerprint: String
    }

    static func scan(_ directory: URL = defaultDirectory) -> [Entry] {
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        return folders
            .filter { $0.pathExtension == ScriptModuleManifest.folderExtension }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map(load)
    }

    static func load(_ folder: URL) -> Entry {
        let url = folder.appendingPathComponent(ScriptModuleManifest.fileName)
        guard let data = try? Data(contentsOf: url) else {
            return Entry(folder: folder, error: L("module.json is missing."), fingerprint: "")
        }
        let fingerprint = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        do {
            let manifest = try JSONDecoder().decode(ScriptModuleManifest.self, from: data)
            let errors = manifest.validationErrors
            return Entry(folder: folder, manifest: errors.isEmpty ? manifest : nil,
                         error: errors.isEmpty ? nil : errors.joined(separator: " "), fingerprint: fingerprint)
        } catch {
            return Entry(folder: folder, error: L("module.json is not valid: \(error.localizedDescription)"), fingerprint: fingerprint)
        }
    }

    // MARK: Trust

    private static let trustKey = "Kernfield.userModules.trusted"

    static func isTrusted(_ entry: Entry, defaults: UserDefaults = .standard) -> Bool {
        guard let id = entry.manifest?.id else { return false }
        return (defaults.dictionary(forKey: trustKey) as? [String: String])?[id] == entry.fingerprint
    }

    static func setTrusted(_ trusted: Bool, entry: Entry, defaults: UserDefaults = .standard) {
        guard let id = entry.manifest?.id else { return }
        var map = (defaults.dictionary(forKey: trustKey) as? [String: String]) ?? [:]
        map[id] = trusted ? entry.fingerprint : nil
        defaults.set(map, forKey: trustKey)
    }
}
