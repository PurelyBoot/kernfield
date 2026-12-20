//
//  StealthSensorReader.swift
//  Kernfield - Open Engineering Workbench
//
//  Read-only access to the Apple SMC for CPU temperature and fan speed.
//
//  The approach follows the MIT-licensed SoCMetrics library (swift-soc-metrics
//  by Clint Branham) and its lineage (smcFanControl, macmon, mactop): open the
//  `AppleSMC` user client, enumerate the keys once, average the `flt`-typed
//  `Tp…`/`Te…` CPU sensors and read the `F<n>Ac`/`F<n>Tg`/`F<n>Mn` fan keys.
//  Reading is unprivileged; Kernfield never writes to the SMC. All values are
//  optional because the keys are undocumented and differ between Mac models.
//

import Foundation
import IOKit

final class StealthSensorReader: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: io_connect_t = 0
    private var opened = false
    private var cpuKeys: [(key: UInt32, size: UInt32)] = []
    private var fanCount = 0

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    /// One sample; safe to call from any thread, but it blocks briefly, so
    /// call it off the main actor. The first call enumerates the SMC keys.
    func sample() -> StealthSensorSample {
        lock.lock()
        defer { lock.unlock() }
        var sample = StealthSensorSample(thermalState: ProcessInfo.processInfo.thermalState)
        guard openIfNeeded() else { return sample }
        sample.cpuTemperatureC = meanTemperature()
        if fanCount > 0 {
            sample.fanRPM = meanFan(suffix: "Ac")
            sample.fanTargetRPM = meanFan(suffix: "Tg")
            sample.fanMinimumRPM = meanFan(suffix: "Mn")
        }
        return sample
    }

    // MARK: - SMC plumbing

    /// The SMC request/response is the C struct `SMCKeyData_t` (80 bytes).
    /// Swift would lay out an equivalent struct differently, so the request
    /// is packed into raw bytes at the C offsets instead.
    private enum Layout {
        static let size = 80
        static let key = 0
        static let dataSize = 28
        static let dataType = 32
        static let result = 40
        static let command = 42
        static let index = 44
        static let bytes = 48
    }

    private enum Command {
        static let selector: UInt32 = 2 // kSMCHandleYPCEvent
        static let readKey: UInt8 = 5
        static let keyFromIndex: UInt8 = 8
        static let keyInfo: UInt8 = 9
    }

    private static let floatType = fourCC("flt ")

    private func openIfNeeded() -> Bool {
        if opened { return connection != 0 }
        opened = true
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        var handle: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &handle) == KERN_SUCCESS else { return false }
        connection = handle
        cpuKeys = discoverCPUTemperatureKeys()
        fanCount = Int(readRaw(key: Self.fourCC("FNum"), size: 1)?.first ?? 0)
        return true
    }

    private func call(_ request: [UInt8]) -> [UInt8]? {
        var input = request
        var output = [UInt8](repeating: 0, count: Layout.size)
        var outputSize = Layout.size
        let status = IOConnectCallStructMethod(connection, Command.selector, &input, Layout.size, &output, &outputSize)
        guard status == KERN_SUCCESS, output[Layout.result] == 0 else { return nil }
        return output
    }

    private func request(command: UInt8, key: UInt32 = 0, dataSize: UInt32 = 0, index: UInt32 = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: Layout.size)
        Self.store(key, into: &bytes, at: Layout.key)
        Self.store(dataSize, into: &bytes, at: Layout.dataSize)
        Self.store(index, into: &bytes, at: Layout.index)
        bytes[Layout.command] = command
        return bytes
    }

    private func keyInfo(_ key: UInt32) -> (size: UInt32, type: UInt32)? {
        guard let output = call(request(command: Command.keyInfo, key: key)) else { return nil }
        return (Self.load(output, at: Layout.dataSize), Self.load(output, at: Layout.dataType))
    }

    private func readRaw(key: UInt32, size: UInt32) -> ArraySlice<UInt8>? {
        guard size > 0, size <= 32,
              let output = call(request(command: Command.readKey, key: key, dataSize: size)) else { return nil }
        return output[Layout.bytes..<(Layout.bytes + Int(size))]
    }

    private func readFloat(key: UInt32, size: UInt32) -> Double? {
        guard size >= 4, let raw = readRaw(key: key, size: size) else { return nil }
        let value = Double(raw.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
        return value.isFinite ? value : nil
    }

    private func discoverCPUTemperatureKeys() -> [(key: UInt32, size: UInt32)] {
        // "#KEY" holds the number of keys as a big-endian UInt32.
        guard let countBytes = readRaw(key: Self.fourCC("#KEY"), size: 4) else { return [] }
        let count = countBytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        var keys: [(key: UInt32, size: UInt32)] = []
        for index in 0..<count {
            guard let output = call(request(command: Command.keyFromIndex, index: index)) else { continue }
            let key = Self.load(output, at: Layout.key)
            let name = Self.name(key)
            guard name.hasPrefix("Tp") || name.hasPrefix("Te"),
                  let info = keyInfo(key), info.type == Self.floatType else { continue }
            keys.append((key, info.size))
        }
        return keys
    }

    /// Mean over sensors in a sane 0–150 °C band, so a failed sensor that
    /// reads garbage cannot skew the value.
    private func meanTemperature() -> Double? {
        let values = cpuKeys.compactMap { readFloat(key: $0.key, size: $0.size) }.filter { $0 > 0 && $0 < 150 }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private func meanFan(suffix: String) -> Double? {
        let values = (0..<min(fanCount, 10)).compactMap { fan -> Double? in
            let key = Self.fourCC("F\(fan)\(suffix)")
            guard let info = keyInfo(key), info.type == Self.floatType else { return nil }
            return readFloat(key: key, size: info.size)
        }.filter { $0 >= 0 && $0 < 20_000 }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    // MARK: - Byte helpers (native little-endian, as the C struct)

    private static func store(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        withUnsafeBytes(of: value) { raw in
            for i in 0..<4 { bytes[offset + i] = raw[i] }
        }
    }

    private static func load(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes[offset..<(offset + 4)].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    }

    static func fourCC(_ text: String) -> UInt32 {
        text.utf8.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    static func name(_ key: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: key >> UInt32($0)) }
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }
}
