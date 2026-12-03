//
//  TailscaleAddress.swift
//  Kernfield - Open Engineering Workbench
//

import Darwin
import Foundation

struct NetworkInterfaceAddress: Equatable, Sendable {
    var interface: String
    var address: String
    var isIPv6: Bool
    var isUp: Bool = true
}

/// Where the companion listens. Tailscale gives every device an address from
/// 100.64.0.0/10 (CGNAT) and fd7a:115c:a1e0::/48 on a utun interface.
struct CompanionBinding: Equatable, Sendable {
    var tailscaleIPv4: String?
    var tailscaleIPv6: String?
    var interface: String?

    var hasTailscale: Bool { tailscaleIPv4 != nil || tailscaleIPv6 != nil }

    /// Addresses to bind, Tailscale first; loopback always stays available so
    /// the page can be checked on the Mac itself and as the fallback.
    var listenAddresses: [String] {
        [tailscaleIPv4, tailscaleIPv6].compactMap { $0 } + ["127.0.0.1"]
    }

    /// The address the phone should open (IPv4 is easiest to type and scan).
    var preferredRemoteHost: String? {
        tailscaleIPv4 ?? tailscaleIPv6.map { "[\($0)]" }
    }
}

enum TailscaleAddressSelector {
    static func isTailscaleIPv4(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4, address.split(separator: ".").count == 4 else { return false }
        // 100.64.0.0/10 → first octet 100, second octet 64…127.
        return parts[0] == 100 && (parts[1] & 0xC0) == 0x40
    }

    static func isTailscaleIPv6(_ address: String) -> Bool {
        var storage = in6_addr()
        let plain = address.split(separator: "%").first.map(String.init) ?? address
        guard inet_pton(AF_INET6, plain, &storage) == 1 else { return false }
        let bytes = withUnsafeBytes(of: storage) { Array($0) }
        // fd7a:115c:a1e0::/48
        return bytes[0] == 0xfd && bytes[1] == 0x7a && bytes[2] == 0x11
            && bytes[3] == 0x5c && bytes[4] == 0xa1 && bytes[5] == 0xe0
    }

    /// Picks the Tailscale addresses. Interfaces that carry the Tailscale IPv6
    /// prefix are preferred, because 100.64/10 alone is also used by carrier
    /// NAT; a lone 100.64/10 address only counts on a utun (VPN) interface.
    static func select(from addresses: [NetworkInterfaceAddress]) -> CompanionBinding {
        let up = addresses.filter(\.isUp)
        let confirmedInterfaces = Set(up.filter { $0.isIPv6 && isTailscaleIPv6($0.address) }.map(\.interface))
        func rank(_ item: NetworkInterfaceAddress) -> Int {
            confirmedInterfaces.contains(item.interface) ? 0 : 1
        }
        let v4 = up
            .filter { !$0.isIPv6 && isTailscaleIPv4($0.address) }
            .filter { confirmedInterfaces.contains($0.interface) || $0.interface.hasPrefix("utun") }
            .sorted { (rank($0), $0.interface) < (rank($1), $1.interface) }
            .first
        let v6 = up
            .filter { $0.isIPv6 && isTailscaleIPv6($0.address) }
            .sorted { lhs, rhs in
                // Same interface as the IPv4 address first.
                func rank(_ item: NetworkInterfaceAddress) -> Int { item.interface == v4?.interface ? 0 : 1 }
                return (rank(lhs), lhs.interface) < (rank(rhs), rhs.interface)
            }
            .first
        return CompanionBinding(
            tailscaleIPv4: v4?.address,
            tailscaleIPv6: v6.map { $0.address.split(separator: "%").first.map(String.init) ?? $0.address },
            interface: v4?.interface ?? v6?.interface
        )
    }

    /// Current interface addresses via getifaddrs.
    static func systemAddresses() -> [NetworkInterfaceAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result: [NetworkInterfaceAddress] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let sockaddrPointer = entry.pointee.ifa_addr else { continue }
            let family = Int32(sockaddrPointer.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(sockaddrPointer, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let flags = Int32(entry.pointee.ifa_flags)
            result.append(NetworkInterfaceAddress(
                interface: String(cString: entry.pointee.ifa_name),
                address: String(cString: host),
                isIPv6: family == AF_INET6,
                isUp: (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            ))
        }
        return result
    }

    static func current() -> CompanionBinding {
        select(from: systemAddresses())
    }
}

/// Reads the Mac's MagicDNS name from the Tailscale CLI (`tailscale status --json`).
enum TailscaleCLI {
    static let candidates = [
        "/usr/local/bin/tailscale",
        "/opt/homebrew/bin/tailscale",
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
    ]

    /// `Self.DNSName` without the trailing dot, e.g. `kepler.tailnet.ts.net`.
    static func dnsName(fromStatusJSON data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let me = json["Self"] as? [String: Any],
              var name = me["DNSName"] as? String else { return nil }
        while name.hasSuffix(".") { name.removeLast() }
        let valid = !name.isEmpty && name.contains(".")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
        return valid ? name.lowercased() : nil
    }

    /// Runs off the main actor; nil when Tailscale or its CLI is missing.
    static func magicDNSName(timeout: TimeInterval = 4) async -> String? {
        await Task.detached(priority: .utility) { () -> String? in
            guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["status", "--json"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let deadline = Date().addingTimeInterval(timeout)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            while process.isRunning && Date() < deadline { usleep(50_000) }
            if process.isRunning { process.terminate() }
            return dnsName(fromStatusJSON: data)
        }.value
    }
}
