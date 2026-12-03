//
//  MultipassExecutable.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum MultipassExecutable {
    static func resolve(
        fileManager: FileManager = .default,
        pathEnvironment: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> String? {
        let candidates = [
            "/usr/local/bin/multipass",
            "/opt/homebrew/bin/multipass",
            "/usr/local/opt/multipass/bin/multipass"
        ]

        for path in candidates where fileManager.isExecutableFile(atPath: path) {
            return path
        }

        for dir in (pathEnvironment ?? "").split(separator: ":").map(String.init) {
            let path = URL(fileURLWithPath: dir).appendingPathComponent("multipass").path
            if fileManager.isExecutableFile(atPath: path) {
                return path
            }
        }

        return nil
    }

    static func enrichedPATH(
        pathEnvironment: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> String {
        let extras = [
            "/usr/local/bin",
            "/opt/homebrew/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        var parts = extras
        if let pathEnvironment, !pathEnvironment.isEmpty {
            parts.append(contentsOf: pathEnvironment.split(separator: ":").map(String.init))
        }
        var seen = Set<String>()
        return parts.filter { seen.insert($0).inserted }.joined(separator: ":")
    }
}
