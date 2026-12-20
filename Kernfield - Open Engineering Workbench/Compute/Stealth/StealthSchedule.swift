//
//  StealthSchedule.swift
//  Kernfield - Open Engineering Workbench
//
//  When stealth mode throttles the solvers: off, always, or inside per-weekday
//  time windows (for example Saturday and Sunday 01:00–08:00).
//

import Foundation

enum StealthModeSetting: String, CaseIterable, Identifiable, Codable, Sendable {
    case off
    case always
    case scheduled

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return L("Off")
        case .always: return L("On now")
        case .scheduled: return L("On schedule")
        }
    }
}

/// One weekday's quiet window, in minutes after midnight. A window whose end
/// is earlier than its start runs past midnight into the next day (22:00–06:00);
/// equal start and end mean the whole day.
struct StealthDayWindow: Codable, Equatable, Sendable {
    var isEnabled: Bool
    var startMinute: Int
    var endMinute: Int

    static let minutesPerDay = 24 * 60

    init(isEnabled: Bool, startMinute: Int, endMinute: Int) {
        self.isEnabled = isEnabled
        self.startMinute = Self.normalized(startMinute)
        self.endMinute = Self.normalized(endMinute)
    }

    var crossesMidnight: Bool { endMinute < startMinute }
    var coversWholeDay: Bool { endMinute == startMinute }

    /// Whether `minute` of the window's own day lies in the window.
    func containsSameDay(_ minute: Int) -> Bool {
        guard isEnabled else { return false }
        if coversWholeDay { return true }
        if crossesMidnight { return minute >= startMinute }
        return minute >= startMinute && minute < endMinute
    }

    /// Whether `minute` of the following day still belongs to this window.
    func containsNextDay(_ minute: Int) -> Bool {
        isEnabled && crossesMidnight && minute < endMinute
    }

    static func normalized(_ minute: Int) -> Int {
        ((minute % minutesPerDay) + minutesPerDay) % minutesPerDay
    }

    static func clockText(_ minute: Int) -> String {
        let minute = normalized(minute)
        return String(format: "%02d:%02d", minute / 60, minute % 60)
    }
}

struct StealthSchedule: Codable, Equatable, Sendable {
    /// Indexed like `Calendar` weekdays minus one: 0 = Sunday … 6 = Saturday.
    private(set) var days: [StealthDayWindow]

    init(days: [StealthDayWindow]) {
        var days = Array(days.prefix(7))
        while days.count < 7 { days.append(StealthDayWindow(isEnabled: false, startMinute: 60, endMinute: 8 * 60)) }
        self.days = days
    }

    /// Saturday and Sunday 01:00–08:00; weekdays prepared with the same
    /// times but switched off.
    static let weekendNights = StealthSchedule(days: (0..<7).map { index in
        StealthDayWindow(isEnabled: index == 0 || index == 6, startMinute: 60, endMinute: 8 * 60)
    })

    subscript(weekdayIndex index: Int) -> StealthDayWindow {
        get { days[Self.clampedIndex(index)] }
        set { days[Self.clampedIndex(index)] = newValue }
    }

    func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday else { return false }
        let index = weekday - 1
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let previous = (index + 6) % 7
        return days[Self.clampedIndex(index)].containsSameDay(minute)
            || days[previous].containsNextDay(minute)
    }

    /// Weekday indices in display order, Monday first (ISO / German week).
    static let mondayFirstOrder = [1, 2, 3, 4, 5, 6, 0]

    private static func clampedIndex(_ index: Int) -> Int { min(max(index, 0), 6) }
}
