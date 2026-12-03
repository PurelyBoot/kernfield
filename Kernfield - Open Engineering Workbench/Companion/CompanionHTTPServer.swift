//
//  CompanionHTTPServer.swift
//  Kernfield - Open Engineering Workbench
//

import Darwin
import Foundation

/// Minimal HTTP/1.1 server on BSD sockets: one request per connection, bound to
/// explicit local addresses only (never the wildcard address).
///
/// Not Network.framework: an NWListener bound to the Tailscale address (utun)
/// accepts connections but then fails them with ENOTCONN ("Socket is not
/// connected"), so phones on the tailnet never got an answer.
final class CompanionHTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (CompanionHTTPRequest, String) async -> CompanionHTTPResponse
    enum ListenerEvent: Sendable {
        case ready(address: String)
        case failed(address: String, message: String)
    }

    private let queue = DispatchQueue(label: "Kernfield.companion.http")
    private let ioQueue = DispatchQueue(label: "Kernfield.companion.io", attributes: .concurrent)
    private let handler: Handler
    private let onListenerEvent: @Sendable (ListenerEvent) -> Void
    private var sources: [DispatchSourceRead] = []
    private let lock = NSLock()
    private var openConnections = 0
    private let maxConnections = 24
    private let requestTimeout: TimeInterval = 15

    init(handler: @escaping Handler, onListenerEvent: @escaping @Sendable (ListenerEvent) -> Void) {
        self.handler = handler
        self.onListenerEvent = onListenerEvent
    }

    deinit {
        sources.forEach { $0.cancel() }
    }

    func start(addresses: [String], port: UInt16) {
        queue.async { [self] in
            stopListeners()
            for address in addresses {
                switch Self.makeListeningSocket(address: address, port: port) {
                case .success(let fd):
                    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
                    source.setEventHandler { [weak self] in self?.acceptPending(on: fd) }
                    source.setCancelHandler { Darwin.close(fd) }
                    source.resume()
                    sources.append(source)
                    onListenerEvent(.ready(address: address))
                case .failure(let message):
                    onListenerEvent(.failed(address: address, message: message))
                }
            }
        }
    }

    func stop() {
        queue.sync { stopListeners() }
    }

    private func stopListeners() {
        sources.forEach { $0.cancel() }
        sources = []
    }

    enum SocketResult { case success(Int32), failure(String) }

    /// A non-blocking listening socket bound to exactly `address:port`.
    static func makeListeningSocket(address: String, port: UInt16) -> SocketResult {
        let isIPv6 = address.contains(":")
        let fd = socket(isIPv6 ? AF_INET6 : AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return .failure(String(cString: strerror(errno))) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var result: Int32
        if isIPv6 {
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &one, socklen_t(MemoryLayout<Int32>.size))
            var socketAddress = sockaddr_in6()
            socketAddress.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            socketAddress.sin6_family = sa_family_t(AF_INET6)
            socketAddress.sin6_port = port.bigEndian
            guard inet_pton(AF_INET6, address, &socketAddress.sin6_addr) == 1 else {
                Darwin.close(fd)
                return .failure("Invalid address \(address)")
            }
            result = withUnsafePointer(to: &socketAddress) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            }
        } else {
            var socketAddress = sockaddr_in()
            socketAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            socketAddress.sin_family = sa_family_t(AF_INET)
            socketAddress.sin_port = port.bigEndian
            guard inet_pton(AF_INET, address, &socketAddress.sin_addr) == 1 else {
                Darwin.close(fd)
                return .failure("Invalid address \(address)")
            }
            result = withUnsafePointer(to: &socketAddress) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        guard result == 0, listen(fd, 64) == 0 else {
            let message = String(cString: strerror(errno))
            Darwin.close(fd)
            return .failure(message)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return .success(fd)
    }

    private func acceptPending(on listener: Int32) {
        while true {
            var storage = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let client = withUnsafeMutablePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listener, $0, &length) }
            }
            guard client >= 0 else { return }  // EAGAIN: nothing more to accept.
            let remote = Self.hostString(&storage, length: length)
            lock.lock()
            let accepted = openConnections < maxConnections
            if accepted { openConnections += 1 }
            lock.unlock()
            guard accepted else {
                Darwin.close(client)
                continue
            }
            ioQueue.async { [self] in serve(client, remote: remote) }
        }
    }

    private static func hostString(_ storage: inout sockaddr_storage, length: socklen_t) -> String {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
        }
        guard status == 0 else { return "unknown" }
        let text = String(cString: host)
        return text.split(separator: "%").first.map(String.init) ?? text
    }

    /// Reads one request (blocking with timeouts), answers it and closes.
    private func serve(_ client: Int32, remote: String) {
        var one: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: Int(requestTimeout), tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        // Slow phones on a relay may take a while for large videos.
        var sendTimeout = timeval(tv_sec: 120, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
        _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)

        let deadline = Date().addingTimeInterval(requestTimeout)
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            switch CompanionHTTPParser.parse(buffer) {
            case .complete(let request):
                let handler = self.handler
                Task {
                    let response = await handler(request, remote)
                    self.ioQueue.async { self.finish(client, response: response, headOnly: request.method == "HEAD") }
                }
                return
            case .tooLarge:
                finish(client, response: .error(413, "Request too large"), headOnly: false)
                return
            case .invalid:
                finish(client, response: .error(400, "Bad request"), headOnly: false)
                return
            case .incomplete:
                guard Date() < deadline else { return close(client: client) }
                let count = read(client, &chunk, chunk.count)
                guard count > 0 else { return close(client: client) }
                buffer.append(contentsOf: chunk[0..<count])
            }
        }
    }

    private func finish(_ client: Int32, response: CompanionHTTPResponse, headOnly: Bool) {
        let data = response.serialized(headOnly: headOnly)
        data.withUnsafeBytes { raw in
            guard var pointer = raw.baseAddress else { return }
            var remaining = raw.count
            while remaining > 0 {
                let written = write(client, pointer, remaining)
                if written <= 0 {
                    if written < 0 && errno == EINTR { continue }
                    break
                }
                remaining -= written
                pointer += written
            }
        }
        shutdown(client, SHUT_WR)
        close(client: client)
    }

    private func close(client: Int32) {
        Darwin.close(client)
        lock.lock()
        openConnections -= 1
        lock.unlock()
    }
}
