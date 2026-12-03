//
//  HeatshrinkDecoder.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Minimal heatshrink decoder (window 11/12, lookahead 4) for Prusa bgcode blocks.
enum HeatshrinkDecoder {
    enum DecoderError: LocalizedError {
        case truncated
        case invalid

        var errorDescription: String? {
            switch self {
            case .truncated: return L("Heatshrink stream truncated.")
            case .invalid: return L("Invalid heatshrink stream.")
            }
        }
    }

    static func decode(_ input: Data, windowBits: Int, lookaheadBits: Int = 4, expectedSize: Int) throws -> Data {
        guard (10...12).contains(windowBits), lookaheadBits > 0, lookaheadBits < windowBits,
              expectedSize >= 0, expectedSize <= 256 * 1024 * 1024 else {
            throw DecoderError.invalid
        }
        let windowSize = 1 << windowBits
        var window = [UInt8](repeating: 0, count: windowSize)
        var windowPos = 0
        var output = Data()
        output.reserveCapacity(expectedSize)

        var bitBuffer: UInt32 = 0
        var bitCount = 0
        var index = 0
        let bytes = [UInt8](input)

        func ensureBits(_ n: Int) throws {
            while bitCount < n {
                guard index < bytes.count else { throw DecoderError.truncated }
                bitBuffer |= UInt32(bytes[index]) << (24 - bitCount)
                index += 1
                bitCount += 8
            }
        }

        func getBits(_ n: Int) throws -> Int {
            try ensureBits(n)
            let value = Int(bitBuffer >> (32 - n))
            bitBuffer <<= n
            bitCount -= n
            return value
        }

        func emit(_ byte: UInt8) {
            output.append(byte)
            window[windowPos] = byte
            windowPos = (windowPos + 1) & (windowSize - 1)
        }

        while output.count < expectedSize {
            let tag: Int
            tag = try getBits(1)
            if tag == 1 {
                let literal = try getBits(8)
                emit(UInt8(literal & 0xFF))
            } else {
                // Heatshrink encodes distance minus one; zero means the previous byte.
                let backrefIndex = try getBits(windowBits) + 1
                let length = try getBits(lookaheadBits) + 1
                // The reference decoder starts with a zero-filled window. A
                // backreference may reach that initial history near block start.
                guard length <= expectedSize - output.count else {
                    throw DecoderError.invalid
                }
                for _ in 0..<length {
                    let src = (windowPos &- backrefIndex) & (windowSize - 1)
                    emit(window[src])
                }
            }
        }
        return output
    }
}
