//
//  MeatPackDecoder.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Decodes MeatPack-packed G-code (Prusa / Marlin).
enum MeatPackDecoder {
    private static let lookup: [UInt8] = [
        0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, // 0-9
        0x2E, // .
        0x20, // space (or E when no-spaces mode is enabled)
        0x0A, // \n
        0x47, // G
        0x58  // X
        // 15 = literal
    ]

    static func decode(_ data: Data) -> String {
        var out = Data()
        out.reserveCapacity(data.count * 2)
        var packingEnabled = false
        var noSpaces = false
        var cmdPending = 0 // counts leading 0xFF
        var i = 0
        let bytes = [UInt8](data)

        func lookupChar(_ code: UInt8) -> UInt8 {
            if code == 11, noSpaces { return 0x45 }
            if code < 15 { return lookup[Int(code)] }
            return 0
        }

        while i < bytes.count {
            let b = bytes[i]
            i += 1

            if cmdPending > 0 {
                if b == 0xFF {
                    cmdPending = 2
                    continue
                }
                if cmdPending == 2 {
                    switch b {
                    case 251: packingEnabled = true
                    case 250: packingEnabled = false
                    case 249:
                        packingEnabled = false
                        noSpaces = false
                    case 247: noSpaces = true
                    case 246: noSpaces = false
                    default: break
                    }
                    cmdPending = 0
                    continue
                }
                cmdPending = 0
                out.append(b)
                // While packing, a single 0xFF announces two literal characters, e.g. “P5” or “J-”.
                if packingEnabled, i < bytes.count {
                    out.append(bytes[i])
                    i += 1
                }
                continue
            }

            if b == 0xFF {
                cmdPending = 1
                continue
            }

            if !packingEnabled {
                out.append(b)
                continue
            }

            let low = b & 0x0F
            let high = (b >> 4) & 0x0F
            if low == 0x0F {
                guard i < bytes.count else { break }
                out.append(bytes[i])
                i += 1
            } else {
                out.append(lookupChar(low))
            }
            if high == 0x0F {
                guard i < bytes.count else { break }
                out.append(bytes[i])
                i += 1
            } else {
                out.append(lookupChar(high))
            }
        }

        return String(decoding: out, as: UTF8.self)
    }
}
