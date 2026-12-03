//
//  CompanionSettings.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import Observation

/// Opt-in phone companion: a small web page served on the Mac's Tailscale
/// address. Off by default; every request needs the access token.
@Observable
final class CompanionSettings {
    private enum Key {
        static let enabled = "Kernfield.companion.enabled"
        static let port = "Kernfield.companion.port"
        static let token = "Kernfield.companion.token"
        static let ntfyURL = "Kernfield.companion.ntfyURL"
        static let notifyFinished = "Kernfield.companion.notifyFinished"
        static let notifyFailed = "Kernfield.companion.notifyFailed"
        static let attachPreview = "Kernfield.companion.attachPreview"
        static let homeHubEnabled = "Kernfield.homeHub.enabled"
        static let homeHubToken = "Kernfield.homeHub.connectorToken"
    }

    static let defaultPort: UInt16 = 8787
    private let defaults: UserDefaults

    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Key.enabled) }
    }
    var port: UInt16 {
        didSet { defaults.set(Int(port), forKey: Key.port) }
    }
    /// 256-bit random token (base64url). Stored in the user's defaults, which
    /// only this macOS user can read; regenerate it to revoke every phone.
    private(set) var token: String {
        didSet { defaults.set(token, forKey: Key.token) }
    }
    /// Optional ntfy topic URL, e.g. `https://ntfy.sh/kernfield-<random>`.
    var ntfyTopicURL: String {
        didSet { defaults.set(ntfyTopicURL, forKey: Key.ntfyURL) }
    }
    var notifyOnFinished: Bool {
        didSet { defaults.set(notifyOnFinished, forKey: Key.notifyFinished) }
    }
    var notifyOnFailure: Bool {
        didSet { defaults.set(notifyOnFailure, forKey: Key.notifyFailed) }
    }
    /// Sends a snapshot of the current view with each push (uploaded to the ntfy server).
    var attachPreviewImage: Bool {
        didSet { defaults.set(attachPreviewImage, forKey: Key.attachPreview) }
    }
    var homeHubEnabled: Bool {
        didSet { defaults.set(homeHubEnabled, forKey: Key.homeHubEnabled) }
    }
    private(set) var homeHubToken: String {
        didSet { defaults.set(homeHubToken, forKey: Key.homeHubToken) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Key.enabled)
        let storedPort = defaults.integer(forKey: Key.port)
        port = (1024...65535).contains(storedPort) ? UInt16(storedPort) : Self.defaultPort
        ntfyTopicURL = defaults.string(forKey: Key.ntfyURL) ?? ""
        notifyOnFinished = defaults.object(forKey: Key.notifyFinished) as? Bool ?? true
        notifyOnFailure = defaults.object(forKey: Key.notifyFailed) as? Bool ?? true
        attachPreviewImage = defaults.object(forKey: Key.attachPreview) as? Bool ?? true
        homeHubEnabled = defaults.bool(forKey: Key.homeHubEnabled)
        let resolvedHomeHubToken: String
        if let stored = defaults.string(forKey: Key.homeHubToken), CompanionToken.isWellFormed(stored) {
            resolvedHomeHubToken = stored
        } else {
            resolvedHomeHubToken = CompanionToken.generate()
            defaults.set(resolvedHomeHubToken, forKey: Key.homeHubToken)
        }
        homeHubToken = resolvedHomeHubToken
        if let stored = defaults.string(forKey: Key.token), CompanionToken.isWellFormed(stored) {
            token = stored
        } else {
            token = CompanionToken.generate()
            defaults.set(token, forKey: Key.token)
        }
    }

    func regenerateToken() {
        token = CompanionToken.generate()
    }

    func regenerateHomeHubToken() {
        homeHubToken = CompanionToken.generate()
    }

    /// A valid http(s) ntfy topic URL, or nil when push is off.
    var ntfyURL: URL? {
        let trimmed = ntfyTopicURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false, url.path.count > 1 else { return nil }
        return url
    }
}
