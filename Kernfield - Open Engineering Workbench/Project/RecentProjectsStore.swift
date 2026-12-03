//
//  RecentProjectsStore.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

struct RecentProjectEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String { bundlePath }
    var name: String
    var bundlePath: String
    var openedAt: Date

    var bundleURL: URL { URL(fileURLWithPath: bundlePath) }

    var exists: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: bundlePath, isDirectory: &isDir) && isDir.boolValue
    }
}

/// Remembers recently opened/created `.kernfield` bundles (UserDefaults).
enum RecentProjectsStore {
    private static let defaultsKey = "kernfield.recentProjects"
    private static let maxEntries = 3

    static func load() -> [RecentProjectEntry] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([RecentProjectEntry].self, from: data) else {
            return []
        }
        return Array(decoded.filter(\.exists).prefix(maxEntries))
    }

    static func record(name: String, bundleURL: URL) {
        var entries = load()
        entries.removeAll { $0.bundlePath == bundleURL.path }
        entries.insert(
            RecentProjectEntry(name: name, bundlePath: bundleURL.path, openedAt: Date()),
            at: 0
        )
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        save(entries)
    }

    static func remove(path: String) {
        var entries = load()
        entries.removeAll { $0.bundlePath == path }
        save(entries)
    }

    private static func save(_ entries: [RecentProjectEntry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}
