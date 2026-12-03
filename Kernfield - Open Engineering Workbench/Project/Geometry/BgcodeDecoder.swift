//
//  BgcodeDecoder.swift
//  Kernfield - Open Engineering Workbench
//

import Compression
import Foundation

enum BgcodeDecoderError: LocalizedError {
    case notBgcode
    case unsupportedVersion(UInt32)
    case truncated
    case decompressFailed(String)
    case noGCode

    var errorDescription: String? {
        switch self {
        case .notBgcode:
            return L("Not a Prusa binary G-code (.bgcode) file.")
        case .unsupportedVersion(let v):
            return L("Unsupported bgcode version \(v).")
        case .truncated:
            return L("bgcode file is truncated or corrupt.")
        case .decompressFailed(let detail):
            return L("Could not decompress bgcode block: \(detail)")
        case .noGCode:
            return L("No G-code blocks found in the bgcode file.")
        }
    }
}

struct BgcodeMetadata: Equatable, Sendable {
    var printerINI: String = ""
    var printINI: String = ""
    var slicerINI: String = ""
    var nozzleDiameterMm: Double?
    var layerHeightMm: Double?
}

struct BgcodeDecodeResult: Sendable {
    var gcodeASCII: String
    var metadata: BgcodeMetadata
}

/// Reads Prusa `.bgcode` into ASCII G-code (MeatPack + Deflate/Heatshrink).
enum BgcodeDecoder {
    private static let magic: UInt32 = 0x4544_4347 // "GCDE" little-endian

    static func decode(fileAt url: URL) throws -> BgcodeDecodeResult {
        let data = try Data(contentsOf: url)
        return try decode(data: data)
    }

    static func decode(data: Data) throws -> BgcodeDecodeResult {
        guard data.count >= 10 else { throw BgcodeDecoderError.truncated }
        let magic = readU32(data, 0)
        guard magic == Self.magic else { throw BgcodeDecoderError.notBgcode }
        let version = readU32(data, 4)
        guard version == 1 else { throw BgcodeDecoderError.unsupportedVersion(version) }
        let checksumType = readU16(data, 8)

        var offset = 10
        var gcodeParts: [String] = []
        var meta = BgcodeMetadata()

        while offset + 8 <= data.count {
            let type = Int(readU16(data, offset)); offset += 2
            let compression = Int(readU16(data, offset)); offset += 2
            let uncompressedSize = Int(readU32(data, offset)); offset += 4
            var compressedSize = uncompressedSize
            if compression != 0 {
                guard offset + 4 <= data.count else { throw BgcodeDecoderError.truncated }
                compressedSize = Int(readU32(data, offset)); offset += 4
            }

            // Block parameters: encoding u16 for most types; thumbnail has 3×u16.
            let paramBytes: Int
            switch type {
            case 5: paramBytes = 6 // thumbnail
            default: paramBytes = 2 // encoding
            }
            guard offset + paramBytes <= data.count else { throw BgcodeDecoderError.truncated }
            let encoding = Int(readU16(data, offset))
            offset += paramBytes

            let payloadSize = compression == 0 ? uncompressedSize : compressedSize
            guard offset + payloadSize <= data.count else { throw BgcodeDecoderError.truncated }
            let payload = data.subdata(in: offset..<(offset + payloadSize))
            offset += payloadSize

            if checksumType == 1 {
                guard offset + 4 <= data.count else { throw BgcodeDecoderError.truncated }
                offset += 4 // skip CRC32
            }

            let raw: Data
            do {
                raw = try decompress(payload, compression: compression, expectedSize: uncompressedSize)
            } catch {
                throw BgcodeDecoderError.decompressFailed(error.localizedDescription)
            }

            switch type {
            case 1: // GCode
                let text: String
                switch encoding {
                case 0:
                    text = String(decoding: raw, as: UTF8.self)
                case 1, 2:
                    text = MeatPackDecoder.decode(raw)
                default:
                    text = String(decoding: raw, as: UTF8.self)
                }
                gcodeParts.append(text)
            case 3: // Printer metadata INI
                meta.printerINI = String(decoding: raw, as: UTF8.self)
                meta.nozzleDiameterMm = iniDouble(meta.printerINI, keys: ["nozzle_diameter", "nozzle_diameter[]"])
            case 4: // Print metadata
                meta.printINI = String(decoding: raw, as: UTF8.self)
            case 2: // Slicer metadata
                meta.slicerINI = String(decoding: raw, as: UTF8.self)
                meta.layerHeightMm = iniDouble(meta.slicerINI, keys: ["layer_height", "Layer height"])
                if meta.nozzleDiameterMm == nil {
                    meta.nozzleDiameterMm = iniDouble(meta.slicerINI, keys: ["nozzle_diameter", "nozzle_diameter[]"])
                }
            default:
                break
            }
        }

        let joined = gcodeParts.joined()
        guard !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BgcodeDecoderError.noGCode
        }
        return BgcodeDecodeResult(gcodeASCII: joined, metadata: meta)
    }

    private static func decompress(_ payload: Data, compression: Int, expectedSize: Int) throws -> Data {
        switch compression {
        case 0:
            return payload
        case 1:
            return try inflateZlibOrRaw(payload, expectedSize: max(expectedSize, payload.count))
        case 2:
            return try HeatshrinkDecoder.decode(payload, windowBits: 11, lookaheadBits: 4, expectedSize: expectedSize)
        case 3:
            return try HeatshrinkDecoder.decode(payload, windowBits: 12, lookaheadBits: 4, expectedSize: expectedSize)
        default:
            throw BgcodeDecoderError.decompressFailed(L("unknown compression \(compression)"))
        }
    }

    private static func inflateZlibOrRaw(_ payload: Data, expectedSize: Int) throws -> Data {
        if let zlib = try? inflate(payload, expectedSize: expectedSize, algorithm: COMPRESSION_ZLIB),
           zlib.count == expectedSize || !zlib.isEmpty {
            return zlib.count >= expectedSize ? Data(zlib.prefix(expectedSize)) : zlib
        }
        // Some writers store raw DEFLATE; Apple's ZLIB path may still succeed with wrapper guess.
        throw BgcodeDecoderError.decompressFailed("deflate")
    }

    private static func inflate(_ payload: Data, expectedSize: Int, algorithm: compression_algorithm) throws -> Data {
        let capacity = max(expectedSize, 64)
        var destination = Data(count: capacity)
        let written: Int = destination.withUnsafeMutableBytes { destPtr in
            payload.withUnsafeBytes { srcPtr in
                guard let dst = destPtr.bindMemory(to: UInt8.self).baseAddress,
                      let src = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dst, capacity, src, payload.count, nil, algorithm)
            }
        }
        guard written > 0 else { throw BgcodeDecoderError.decompressFailed(L("zlib returned 0")) }
        return Data(destination.prefix(written))
    }

    private static func iniDouble(_ ini: String, keys: [String]) -> Double? {
        for line in ini.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard parts.count == 2 else { continue }
            let key = parts[0].lowercased()
            guard keys.contains(where: { $0.lowercased() == key || key.hasPrefix($0.lowercased()) }) else { continue }
            let value = parts[1].split(separator: ",").first.map(String.init) ?? parts[1]
            if let d = Double(value) { return d }
        }
        return nil
    }

    private static func readU16(_ data: Data, _ offset: Int) -> UInt16 {
        data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
        }
    }

    private static func readU32(_ data: Data, _ offset: Int) -> UInt32 {
        data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
        }
    }
}
