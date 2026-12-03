//
//  CompanionHTTP.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

struct CompanionHTTPRequest: Equatable, Sendable {
    var method: String
    /// Decoded path without the query string.
    var path: String
    var queryItems: [String: String]
    /// Lower-cased header names.
    var headers: [String: String]
    var body: Data

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    func cookie(_ name: String) -> String? {
        guard let raw = header("cookie") else { return nil }
        for part in raw.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, pair[0] == name { return pair[1] }
        }
        return nil
    }
}

enum CompanionHTTPParseResult: Equatable {
    case incomplete
    case invalid
    case tooLarge
    case complete(CompanionHTTPRequest)
}

enum CompanionHTTPParser {
    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 64 * 1024

    static func parse(_ buffer: Data) -> CompanionHTTPParseResult {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: separator) else {
            return buffer.count > maxHeaderBytes ? .tooLarge : .incomplete
        }
        guard headerEnd.lowerBound <= maxHeaderBytes,
              let headerText = String(data: buffer[buffer.startIndex..<headerEnd.lowerBound], encoding: .utf8) else {
            return .invalid
        }
        var lines = headerText.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return .invalid }
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return .invalid }
        let method = String(requestLine[0]).uppercased()
        let target = String(requestLine[1])
        guard target.hasPrefix("/") else { return .invalid }

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return .invalid }
            headers[name] = value
        }

        let bodyStart = headerEnd.upperBound
        var body = Data()
        if headers["transfer-encoding"] != nil { return .invalid }
        if let lengthText = headers["content-length"] {
            guard let length = Int(lengthText), length >= 0 else { return .invalid }
            guard length <= maxBodyBytes else { return .tooLarge }
            let available = buffer.count - (bodyStart - buffer.startIndex)
            guard available >= length else { return .incomplete }
            body = buffer.subdata(in: bodyStart..<(bodyStart + length))
        }

        let pathPart: String
        let queryPart: String?
        if let question = target.firstIndex(of: "?") {
            pathPart = String(target[..<question])
            queryPart = String(target[target.index(after: question)...])
        } else {
            pathPart = target
            queryPart = nil
        }
        guard let decodedPath = pathPart.removingPercentEncoding, !decodedPath.contains("\0") else { return .invalid }
        var query: [String: String] = [:]
        if let queryPart {
            for item in queryPart.split(separator: "&") {
                let pair = item.split(separator: "=", maxSplits: 1).map(String.init)
                let key = pair[0].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? pair[0]
                let value = pair.count > 1 ? (pair[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? pair[1]) : ""
                query[key] = value
            }
        }
        return .complete(CompanionHTTPRequest(method: method, path: decodedPath, queryItems: query, headers: headers, body: body))
    }

    /// Parses a single `bytes=a-b`, `bytes=a-` or `bytes=-n` range.
    static func byteRange(_ header: String?, length: Int) -> ClosedRange<Int>? {
        guard let header, length > 0, header.hasPrefix("bytes="), !header.contains(",") else { return nil }
        let spec = header.dropFirst("bytes=".count)
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = Int(parts[1]), suffix > 0 else { return nil }
            return max(0, length - suffix)...(length - 1)
        }
        guard let start = Int(parts[0]), start >= 0, start < length else { return nil }
        let end = parts[1].isEmpty ? length - 1 : min(Int(parts[1]) ?? -1, length - 1)
        guard end >= start else { return nil }
        return start...end
    }
}

struct CompanionHTTPResponse: Sendable {
    var status: Int
    var headers: [(String, String)] = []
    var body: Data = Data()

    static func json<T: Encodable>(_ value: T, status: Int = 200) -> CompanionHTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = (try? encoder.encode(value)) ?? Data("{}".utf8)
        return CompanionHTTPResponse(status: status, headers: [("Content-Type", "application/json; charset=utf-8")], body: data)
    }

    static func text(_ text: String, status: Int, contentType: String = "text/plain; charset=utf-8") -> CompanionHTTPResponse {
        CompanionHTTPResponse(status: status, headers: [("Content-Type", contentType)], body: Data(text.utf8))
    }

    static func error(_ status: Int, _ message: String) -> CompanionHTTPResponse {
        json(["error": message], status: status)
    }

    static func reasonPhrase(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 303: return "See Other"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 415: return "Unsupported Media Type"
        case 416: return "Range Not Satisfiable"
        case 429: return "Too Many Requests"
        case 503: return "Service Unavailable"
        default: return "Error"
        }
    }

    /// Security headers on every response. No Access-Control-* headers at all:
    /// other origins can neither read responses nor send preflighted requests.
    static let securityHeaders: [(String, String)] = [
        ("Cache-Control", "no-store"),
        ("X-Content-Type-Options", "nosniff"),
        ("X-Frame-Options", "DENY"),
        ("Referrer-Policy", "no-referrer"),
        ("Content-Security-Policy", "default-src 'self'; img-src 'self' data: blob:; media-src 'self'; style-src 'self'; script-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"),
    ]

    func serialized(headOnly: Bool = false) -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reasonPhrase(status))\r\n"
        var all = headers
        let names = Set(headers.map { $0.0.lowercased() })
        for header in Self.securityHeaders where !names.contains(header.0.lowercased()) {
            all.append(header)
        }
        all.append(("Content-Length", String(body.count)))
        all.append(("Connection", "close"))
        for (name, value) in all {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        var data = Data(head.utf8)
        if !headOnly { data.append(body) }
        return data
    }
}

enum CompanionMIME {
    /// ASCII fallback plus RFC 5987 `filename*` so names like "Flügel" survive
    /// (raw UTF-8 in a header is read as Latin-1 by browsers).
    static func contentDisposition(_ type: String, filename: String) -> String {
        let ascii = String(filename.decomposedStringWithCanonicalMapping.unicodeScalars
            .filter { $0.isASCII && $0 != "\"" && $0 != "\\" && $0.value >= 0x20 }
            .map(Character.init))
        var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127)))
        allowed.insert(charactersIn: "-._~")
        let encoded = filename.precomposedStringWithCanonicalMapping.addingPercentEncoding(withAllowedCharacters: allowed) ?? ascii
        return "\(type); filename=\"\(ascii.isEmpty ? "download" : ascii)\"; filename*=UTF-8''\(encoded)"
    }

    static func type(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "pdf": return "application/pdf"
        case "html", "htm": return "text/html; charset=utf-8"
        case "csv": return "text/csv; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "json": return "application/json"
        case "stl": return "model/stl"
        case "step", "stp": return "application/step"
        default: return "application/octet-stream"
        }
    }
}
