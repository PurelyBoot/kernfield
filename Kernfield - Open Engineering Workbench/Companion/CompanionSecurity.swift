//
//  CompanionSecurity.swift
//  Kernfield - Open Engineering Workbench
//

import CryptoKit
import Foundation
import Security

enum CompanionToken {
    /// 32 random bytes as base64url without padding (43 characters).
    static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // SystemRandomNumberGenerator is also cryptographically secure.
            var generator = SystemRandomNumberGenerator()
            bytes = bytes.map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func isWellFormed(_ token: String) -> Bool {
        token.count >= 32 && token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Compares fixed-length SHA-256 digests with an XOR accumulator, so the
    /// time taken depends neither on where the inputs differ nor on their length.
    static func constantTimeEquals(_ candidate: String, _ expected: String) -> Bool {
        let a = Array(SHA256.hash(data: Data(candidate.utf8)))
        let b = Array(SHA256.hash(data: Data(expected.utf8)))
        var difference: UInt8 = 0
        for index in 0..<a.count {
            difference |= a[index] ^ b[index]
        }
        return difference == 0 && !expected.isEmpty
    }
}

/// Where a request's credential came from. The query form is only accepted on
/// the entry page and is immediately swapped for an HttpOnly cookie.
enum CompanionCredential: Equatable {
    case none
    case bearer(String)
    case cookie(String)
    case query(String)

    var value: String? {
        switch self {
        case .none: return nil
        case .bearer(let value), .cookie(let value), .query(let value): return value
        }
    }
}

enum CompanionAuthDecision: Equatable {
    case allowed
    /// Valid query token: set the session cookie and redirect to strip it from the URL.
    case allowedSetCookie
    case denied
    case throttled
}

enum CompanionAuth {
    static let cookieName = "kf_session"

    static func credential(for request: CompanionHTTPRequest) -> CompanionCredential {
        if let header = request.header("authorization"), header.lowercased().hasPrefix("bearer ") {
            return .bearer(String(header.dropFirst(7)).trimmingCharacters(in: .whitespaces))
        }
        if let cookie = request.cookie(cookieName), !cookie.isEmpty {
            return .cookie(cookie)
        }
        if request.method == "GET", let query = request.queryItems["t"], !query.isEmpty {
            return .query(query)
        }
        return .none
    }

    static func decide(
        credential: CompanionCredential,
        expectedToken: String,
        remoteHost: String,
        limiter: CompanionRateLimiter,
        now: Date = Date()
    ) -> CompanionAuthDecision {
        if limiter.isBlocked(key: "auth:\(remoteHost)", now: now) {
            return .throttled
        }
        guard let value = credential.value, CompanionToken.constantTimeEquals(value, expectedToken) else {
            limiter.record(key: "auth:\(remoteHost)", now: now)
            return .denied
        }
        if case .query = credential { return .allowedSetCookie }
        return .allowed
    }
}

/// Sliding-window limiter: at most `limit` events per `window` for each key.
/// Used for failed logins (per client address) and for phone actions.
final class CompanionRateLimiter: @unchecked Sendable {
    private let limit: Int
    private let window: TimeInterval
    private var events: [String: [Date]] = [:]
    private let lock = NSLock()

    init(limit: Int, window: TimeInterval) {
        self.limit = limit
        self.window = window
    }

    func isBlocked(key: String, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        prune(key: key, now: now)
        return (events[key]?.count ?? 0) >= limit
    }

    func record(key: String, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        prune(key: key, now: now)
        events[key, default: []].append(now)
    }

    /// Records the event only when it is still within the limit.
    func allow(key: String, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        prune(key: key, now: now)
        guard (events[key]?.count ?? 0) < limit else { return false }
        events[key, default: []].append(now)
        return true
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        events = [:]
    }

    private func prune(key: String, now: Date) {
        guard var list = events[key] else { return }
        list.removeAll { now.timeIntervalSince($0) >= window }
        events[key] = list.isEmpty ? nil : list
    }
}
