//
//  VTKLegacyScanner.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Byte-level tokenizer for legacy VTK files written by foamToVTK and by
/// Kernfield itself. Handles both `ASCII` and `BINARY` (big-endian) encodings.
///
/// The previous readers split the whole file into `String` lines and converted
/// every token with `Float(String)`, which dominated load time for volume
/// meshes. This scanner works directly on the bytes and never allocates per
/// number.
struct VTKLegacyScanner {
    enum Encoding: Equatable { case ascii, binary }

    /// Element type named in a legacy VTK array header.
    enum ValueType: Equatable {
        case float32, float64, int8, uint8, int16, uint16, int32, uint32, int64, uint64

        init?(vtkName: String) {
            switch vtkName.lowercased() {
            case "float": self = .float32
            case "double": self = .float64
            case "char": self = .int8
            case "unsigned_char", "bit": self = .uint8
            case "short": self = .int16
            case "unsigned_short": self = .uint16
            case "int", "vtktypeint32": self = .int32
            case "unsigned_int", "vtktypeuint32": self = .uint32
            case "long", "vtkidtype", "vtktypeint64": self = .int64
            case "unsigned_long", "vtktypeuint64": self = .uint64
            default: return nil
            }
        }

        var byteCount: Int {
            switch self {
            case .int8, .uint8: return 1
            case .int16, .uint16: return 2
            case .float32, .int32, .uint32: return 4
            case .float64, .int64, .uint64: return 8
            }
        }
    }

    let bytes: [UInt8]
    private(set) var offset: Int = 0
    var encoding: Encoding = .ascii

    init(data: Data) {
        bytes = [UInt8](data)
    }

    init(text: String) {
        bytes = Array(text.utf8)
    }

    var isAtEnd: Bool { offset >= bytes.count }
    var progress: Double { bytes.isEmpty ? 1 : Double(offset) / Double(bytes.count) }

    // MARK: Lines

    /// Next line with content, without its terminator. Leading blank lines and
    /// surrounding spaces are dropped. Returns nil at end of file.
    mutating func nextNonEmptyLine() -> String? {
        while offset < bytes.count {
            let line = readRawLine()
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    /// Reads up to and including the next `\n`.
    mutating func readRawLine() -> String {
        let start = offset
        while offset < bytes.count, bytes[offset] != 0x0A { offset += 1 }
        var end = offset
        if offset < bytes.count { offset += 1 } // consume \n
        if end > start, bytes[end - 1] == 0x0D { end -= 1 }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    /// Skips the line terminator that follows a binary block, if present.
    mutating func skipBinaryTerminator() {
        if offset < bytes.count, bytes[offset] == 0x0D { offset += 1 }
        if offset < bytes.count, bytes[offset] == 0x0A { offset += 1 }
    }

    // MARK: Numbers

    /// Reads up to `count` numbers of `type` and appends them as Float.
    /// Returns how many were read; fewer means the data ended early (ASCII:
    /// a non-numeric token was reached and left unconsumed).
    @discardableResult
    mutating func readFloats(count: Int, type: ValueType, into output: inout [Float]) -> Int {
        guard count > 0 else { return 0 }
        output.reserveCapacity(output.count + count)
        switch encoding {
        case .ascii:
            var read = 0
            while read < count, let value = nextASCIINumber() {
                output.append(Float(value))
                read += 1
            }
            return read
        case .binary:
            let available = min(count, (bytes.count - offset) / type.byteCount)
            for _ in 0..<available {
                output.append(Float(readBinaryValue(type)))
            }
            if available == count { skipBinaryTerminator() }
            return available
        }
    }

    /// Reads up to `count` integers and appends them.
    @discardableResult
    mutating func readInts(count: Int, type: ValueType = .int32, into output: inout [Int32]) -> Int {
        guard count > 0 else { return 0 }
        output.reserveCapacity(output.count + count)
        switch encoding {
        case .ascii:
            var read = 0
            while read < count, let value = nextASCIINumber() {
                output.append(Int32(clamping: Int(value)))
                read += 1
            }
            return read
        case .binary:
            let available = min(count, (bytes.count - offset) / type.byteCount)
            for _ in 0..<available {
                output.append(Int32(clamping: Int(readBinaryValue(type))))
            }
            if available == count { skipBinaryTerminator() }
            return available
        }
    }

    /// Skips `count` values without converting them (connectivity we do not need).
    @discardableResult
    mutating func skipValues(count: Int, type: ValueType = .int32) -> Int {
        guard count > 0 else { return 0 }
        switch encoding {
        case .ascii:
            var skipped = 0
            while skipped < count {
                skipWhitespace()
                guard offset < bytes.count, Self.isNumberStart(bytes[offset]) else { break }
                while offset < bytes.count, !Self.isWhitespace(bytes[offset]) { offset += 1 }
                skipped += 1
            }
            return skipped
        case .binary:
            let available = min(count, (bytes.count - offset) / type.byteCount)
            offset += available * type.byteCount
            if available == count { skipBinaryTerminator() }
            return available
        }
    }

    // MARK: ASCII number parsing

    @inline(__always)
    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 || byte == 0x0B || byte == 0x0C
    }

    @inline(__always)
    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    @inline(__always)
    private static func isNumberStart(_ byte: UInt8) -> Bool {
        isDigit(byte) || byte == 0x2D || byte == 0x2B || byte == 0x2E
            || byte == 0x6E || byte == 0x4E || byte == 0x69 || byte == 0x49 // n N i I (nan/inf)
    }

    @inline(__always)
    private mutating func skipWhitespace() {
        while offset < bytes.count, Self.isWhitespace(bytes[offset]) { offset += 1 }
    }

    private static let exactPowersOfTen: [Double] = [
        1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
        1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22
    ]

    /// Parses the next whitespace-separated number. A token that is not a
    /// number (for example the next section keyword) is left unconsumed.
    mutating func nextASCIINumber() -> Double? {
        skipWhitespace()
        guard offset < bytes.count else { return nil }
        let start = offset
        var i = offset
        var negative = false
        if bytes[i] == 0x2D || bytes[i] == 0x2B {
            negative = bytes[i] == 0x2D
            i += 1
        }

        var mantissa: UInt64 = 0
        var exponent = 0
        var digits = 0
        while i < bytes.count, Self.isDigit(bytes[i]) {
            if digits < 19 {
                mantissa = mantissa &* 10 &+ UInt64(bytes[i] &- 0x30)
            } else {
                exponent += 1
            }
            digits += 1
            i += 1
        }
        if i < bytes.count, bytes[i] == 0x2E {
            i += 1
            while i < bytes.count, Self.isDigit(bytes[i]) {
                if digits < 19 {
                    mantissa = mantissa &* 10 &+ UInt64(bytes[i] &- 0x30)
                    exponent -= 1
                }
                digits += 1
                i += 1
            }
        }

        guard digits > 0 else {
            return parseSpecialToken(from: start)
        }

        if i < bytes.count, bytes[i] == 0x65 || bytes[i] == 0x45 { // e E
            var j = i + 1
            var expNegative = false
            if j < bytes.count, bytes[j] == 0x2D || bytes[j] == 0x2B {
                expNegative = bytes[j] == 0x2D
                j += 1
            }
            if j < bytes.count, Self.isDigit(bytes[j]) {
                var value = 0
                while j < bytes.count, Self.isDigit(bytes[j]) {
                    if value < 10_000 { value = value * 10 + Int(bytes[j] - 0x30) }
                    j += 1
                }
                exponent += expNegative ? -value : value
                i = j
            }
        }

        // A number must end at whitespace or end of file.
        if i < bytes.count, !Self.isWhitespace(bytes[i]) {
            return parseSpecialToken(from: start)
        }
        offset = i

        var result = Double(mantissa)
        if exponent != 0 {
            if exponent > 0, exponent < Self.exactPowersOfTen.count {
                result *= Self.exactPowersOfTen[exponent]
            } else if exponent < 0, -exponent < Self.exactPowersOfTen.count {
                result /= Self.exactPowersOfTen[-exponent]
            } else {
                result *= pow(10, Double(exponent))
            }
        }
        return negative ? -result : result
    }

    /// nan / inf tokens, or anything else that still parses as a Double.
    /// Leaves the offset untouched when the token is not numeric.
    private mutating func parseSpecialToken(from start: Int) -> Double? {
        var end = start
        while end < bytes.count, !Self.isWhitespace(bytes[end]) { end += 1 }
        let token = String(decoding: bytes[start..<end], as: UTF8.self)
        let lower = token.lowercased()
        let value: Double?
        switch lower {
        case "nan", "+nan", "-nan": value = .nan
        case "inf", "+inf", "infinity", "+infinity": value = .infinity
        case "-inf", "-infinity": value = -.infinity
        default: value = Double(token)
        }
        guard let value else {
            offset = start
            return nil
        }
        offset = end
        return value
    }

    // MARK: Binary values (legacy VTK is big-endian)

    @inline(__always)
    private mutating func readBigEndian(_ size: Int) -> UInt64 {
        var value: UInt64 = 0
        for k in 0..<size {
            value = (value << 8) | UInt64(bytes[offset + k])
        }
        offset += size
        return value
    }

    @inline(__always)
    private mutating func readBinaryValue(_ type: ValueType) -> Double {
        switch type {
        case .float32: return Double(Float(bitPattern: UInt32(truncatingIfNeeded: readBigEndian(4))))
        case .float64: return Double(bitPattern: readBigEndian(8))
        case .int8: return Double(Int8(bitPattern: UInt8(truncatingIfNeeded: readBigEndian(1))))
        case .uint8: return Double(readBigEndian(1))
        case .int16: return Double(Int16(bitPattern: UInt16(truncatingIfNeeded: readBigEndian(2))))
        case .uint16: return Double(readBigEndian(2))
        case .int32: return Double(Int32(bitPattern: UInt32(truncatingIfNeeded: readBigEndian(4))))
        case .uint32: return Double(readBigEndian(4))
        case .int64: return Double(Int64(bitPattern: readBigEndian(8)))
        case .uint64: return Double(readBigEndian(8))
        }
    }
}

/// One named data array from a legacy VTK attribute section.
struct VTKLegacyArray: Sendable {
    var name: String
    var components: Int
    var values: [Float]
}

/// Format-neutral content of a legacy VTK file. The POLYDATA and
/// UNSTRUCTURED_GRID readers build their results from this.
struct VTKLegacyDocument: Sendable {
    enum Section { case point, cell }

    var dataset: String = ""
    var encoding: VTKLegacyScanner.Encoding = .ascii
    /// Point count declared in the POINTS header (nil when there is none).
    var declaredPointCount: Int?
    /// Flat xyz coordinates as read (may be short for a truncated file).
    var pointValues: [Float] = []
    /// POLYGONS / TRIANGLE_STRIPS cell stream: n, i0, i1, …
    var polygonStream: [Int32] = []
    var polygonCount = 0
    /// LINES cell stream: n, i0, i1, …
    var lineStream: [Int32] = []
    var lineCount = 0
    /// UNSTRUCTURED_GRID cell count.
    var cellCount = 0
    /// Connectivity (n, i0, i1, …) and VTK cell types; only read with `keepsCells`.
    var cellStream: [Int32] = []
    var cellTypes: [Int32] = []
    var pointArrays: [VTKLegacyArray] = []
    var cellArrays: [VTKLegacyArray] = []

    /// Parses the whole file. Unknown sections are skipped line by line in
    /// ASCII files; binary files only contain the sections handled here.
    static func parse(
        _ scanner: inout VTKLegacyScanner,
        keepsCells: Bool = false,
        onProgress: ((Double) -> Void)? = nil
    ) -> VTKLegacyDocument {
        var document = VTKLegacyDocument()
        var section: Section?
        var sectionCount = 0
        var lastReported = 0.0

        func report(_ scanner: VTKLegacyScanner) {
            guard let onProgress else { return }
            let p = scanner.progress
            if p - lastReported >= 0.02 {
                lastReported = p
                onProgress(p)
            }
        }

        func store(_ array: VTKLegacyArray) {
            switch section {
            case .point: document.pointArrays.append(array)
            case .cell: document.cellArrays.append(array)
            case nil: break
            }
        }

        // "# vtk DataFile Version x.y" is followed by a free-text title line.
        let start = scanner
        if let first = scanner.nextNonEmptyLine(), first.hasPrefix("#") {
            _ = scanner.readRawLine()
        } else {
            scanner = start
        }

        while let line = scanner.nextNonEmptyLine() {
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let keyword = tokens.first?.uppercased() else { continue }

            switch keyword {
            case "ASCII":
                scanner.encoding = .ascii
                document.encoding = .ascii
            case "BINARY":
                scanner.encoding = .binary
                document.encoding = .binary
            case "DATASET":
                document.dataset = tokens.count >= 2 ? tokens[1].uppercased() : ""
            case "POINTS":
                guard tokens.count >= 2, let count = Int(tokens[1]), count >= 0 else {
                    document.declaredPointCount = nil
                    continue
                }
                let type = tokens.count >= 3 ? (VTKLegacyScanner.ValueType(vtkName: tokens[2]) ?? .float32) : .float32
                document.declaredPointCount = count
                document.pointValues.removeAll(keepingCapacity: true)
                scanner.readFloats(count: count * 3, type: type, into: &document.pointValues)
            case "POLYGONS", "TRIANGLE_STRIPS":
                let count = tokens.count >= 2 ? Int(tokens[1]) ?? 0 : 0
                let size = tokens.count >= 3 ? Int(tokens[2]) ?? 0 : 0
                document.polygonCount += count
                scanner.readInts(count: size, into: &document.polygonStream)
            case "LINES":
                let count = tokens.count >= 2 ? Int(tokens[1]) ?? 0 : 0
                let size = tokens.count >= 3 ? Int(tokens[2]) ?? 0 : 0
                document.lineCount += count
                scanner.readInts(count: size, into: &document.lineStream)
            case "VERTICES":
                let size = tokens.count >= 3 ? Int(tokens[2]) ?? 0 : 0
                scanner.skipValues(count: size)
            case "CELLS":
                document.cellCount = tokens.count >= 2 ? Int(tokens[1]) ?? 0 : 0
                let size = tokens.count >= 3 ? Int(tokens[2]) ?? 0 : 0
                if keepsCells { scanner.readInts(count: size, into: &document.cellStream) } else { scanner.skipValues(count: size) }
            case "CELL_TYPES":
                let count = tokens.count >= 2 ? Int(tokens[1]) ?? 0 : 0
                if keepsCells { scanner.readInts(count: count, into: &document.cellTypes) } else { scanner.skipValues(count: count) }
            case "POINT_DATA":
                section = .point
                sectionCount = tokens.count >= 2 ? Int(tokens[1]) ?? 0 : 0
            case "CELL_DATA":
                section = .cell
                sectionCount = tokens.count >= 2 ? Int(tokens[1]) ?? 0 : 0
            case "SCALARS":
                let name = tokens.count >= 2 ? tokens[1] : "scalar"
                let type = tokens.count >= 3 ? (VTKLegacyScanner.ValueType(vtkName: tokens[2]) ?? .float32) : .float32
                let components = tokens.count >= 4 ? max(1, Int(tokens[3]) ?? 1) : 1
                // Optional LOOKUP_TABLE line precedes the data.
                let mark = scanner
                if let next = scanner.nextNonEmptyLine(), !next.uppercased().hasPrefix("LOOKUP_TABLE") {
                    scanner = mark
                }
                var values: [Float] = []
                scanner.readFloats(count: sectionCount * components, type: type, into: &values)
                store(VTKLegacyArray(name: name, components: components, values: values))
            case "VECTORS", "NORMALS":
                let name = tokens.count >= 2 ? tokens[1] : (keyword == "VECTORS" ? "U" : "normals")
                let type = tokens.count >= 3 ? (VTKLegacyScanner.ValueType(vtkName: tokens[2]) ?? .float32) : .float32
                var values: [Float] = []
                scanner.readFloats(count: sectionCount * 3, type: type, into: &values)
                if keyword == "VECTORS" {
                    store(VTKLegacyArray(name: name, components: 3, values: values))
                }
            case "FIELD":
                let arrayCount = tokens.count >= 3 ? Int(tokens[2]) ?? 0 : 0
                for _ in 0..<arrayCount {
                    let mark = scanner
                    guard let header = scanner.nextNonEmptyLine() else { break }
                    let h = header.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                    guard h.count >= 4,
                          let components = Int(h[1]),
                          let tuples = Int(h[2]),
                          let type = VTKLegacyScanner.ValueType(vtkName: h[3]) else {
                        // Not an array header: hand it back to the outer loop.
                        scanner = mark
                        break
                    }
                    var values: [Float] = []
                    if components > 0, tuples > 0 {
                        scanner.readFloats(count: components * tuples, type: type, into: &values)
                    }
                    if components > 0, tuples > 0 {
                        store(VTKLegacyArray(name: h[0], components: components, values: values))
                    }
                    report(scanner)
                }
            default:
                break
            }
            report(scanner)
        }
        onProgress?(1)
        return document
    }

    func array(named name: String, in section: Section) -> VTKLegacyArray? {
        let arrays = section == .point ? pointArrays : cellArrays
        return arrays.last { $0.name == name }
    }
}
