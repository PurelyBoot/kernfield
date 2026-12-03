//
//  ComputeProgressBus.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Thread-safe progress mailbox. Writers never touch the MainActor; the UI polls.
final class ComputeProgressBus: @unchecked Sendable {
    private let lock = NSLock()
    private var message: String = ""
    private var fraction: Double = 0
    private var updatedAt: Date = .distantPast

    func publish(_ message: String, fraction: Double) {
        lock.lock()
        // Completed-step reports and log heartbeats can arrive out of order. A
        // delayed heartbeat must never make the visible bar move backwards.
        guard fraction.isFinite else {
            lock.unlock()
            return
        }
        let clamped = min(1, max(0, fraction))
        guard clamped >= self.fraction else {
            lock.unlock()
            return
        }
        self.message = message
        self.fraction = clamped
        self.updatedAt = Date()
        lock.unlock()
    }

    func snapshot() -> (message: String, fraction: Double, updatedAt: Date) {
        lock.lock()
        defer { lock.unlock() }
        return (message, fraction, updatedAt)
    }
}
