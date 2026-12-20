//
//  StealthModeSettingsSection.swift
//  Kernfield - Open Engineering Workbench
//
//  Settings for stealth mode: off / on now / on schedule, the per-weekday
//  quiet windows, and a live view of temperature, fan and applied throttle.
//

import SwiftUI

struct StealthModeSettingsSection: View {
    @Bindable var controller: StealthModeController
    @Bindable var settings: StealthModeSettings

    @MainActor
    init(controller: StealthModeController? = nil) {
        let controller = controller ?? .shared
        self.controller = controller
        self.settings = controller.settings
    }

    /// Half-hour steps for the start and end pickers.
    private static let clockSteps = Array(stride(from: 0, to: StealthDayWindow.minutesPerDay, by: 30))

    var body: some View {
        Section("Stealth mode") {
            Picker("Mode", selection: $settings.mode) {
                ForEach(StealthModeSetting.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: settings.mode) { _, _ in controller.refreshNow() }

            Text("Slows OpenFOAM and CalculiX just enough that the Mac's fan stays at its quiet minimum, for example overnight. Running calculations continue more slowly and are never cancelled.")
                .font(.caption).foregroundStyle(.secondary)

            if settings.mode == .scheduled {
                ForEach(StealthSchedule.mondayFirstOrder, id: \.self) { index in
                    dayRow(index)
                }
                Text("A window whose end is before its start runs past midnight. The same start and end time covers the whole day.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if settings.mode != .off {
                LabeledContent {
                    Stepper(value: $settings.temperatureCeilingC, in: 55...90, step: 1) {
                        Text(String(format: "%.0f °C", settings.temperatureCeilingC)).monospacedDigit()
                    }
                } label: {
                    FieldInfoLabel(title: L("Starting temperature limit"), info: L("CPU temperature at which stealth mode starts to back off. While running it learns the temperature at which this Mac's fan actually speeds up and adjusts the limit."))
                }
                LabeledContent {
                    Stepper(value: $settings.minimumSharePercent, in: 1...50, step: 1) {
                        Text("\(settings.minimumSharePercent) %").monospacedDigit()
                    }
                } label: {
                    FieldInfoLabel(title: L("Minimum solver share"), info: L("The solvers always keep at least this share of the compute environment's CPUs, so a calculation never stands still."))
                }
                status
            }
        }
    }

    private func dayRow(_ index: Int) -> some View {
        let window = Binding<StealthDayWindow>(
            get: { settings.schedule[weekdayIndex: index] },
            set: { settings.schedule[weekdayIndex: index] = $0; controller.refreshNow() }
        )
        return HStack {
            Toggle(Self.weekdayName(index), isOn: window.isEnabled)
                .frame(minWidth: 130, alignment: .leading)
            Spacer()
            Picker("From", selection: window.startMinute) {
                ForEach(Self.clockSteps, id: \.self) { Text(StealthDayWindow.clockText($0)).tag($0) }
            }
            .frame(width: 130)
            Picker("To", selection: window.endMinute) {
                ForEach(Self.clockSteps, id: \.self) { Text(StealthDayWindow.clockText($0)).tag($0) }
            }
            .frame(width: 120)
        }
        .opacity(window.wrappedValue.isEnabled ? 1 : 0.6)
    }

    @ViewBuilder
    private var status: some View {
        LabeledContent("Status", value: phaseText)
        if let sample = controller.lastSample {
            LabeledContent("CPU temperature", value: sample.cpuTemperatureC.map { String(format: "%.1f °C", $0) } ?? "—")
            LabeledContent("Fan", value: fanText(sample))
        }
        if let regulator = controller.regulator, controller.phase == .throttling {
            LabeledContent("Solver share", value: "\(Int((regulator.share * 100).rounded())) %")
            LabeledContent("Learned fan threshold", value: String(format: "%.1f °C", regulator.temperatureCeilingC))
            if !controller.appliedLimitText.isEmpty {
                LabeledContent("Applied limit", value: controller.appliedLimitText)
            }
        }
    }

    private var phaseText: String {
        switch controller.phase {
        case .off: return L("Off")
        case .waitingForSchedule: return L("Waiting for the next time window")
        case .idle: return L("Active · no calculation running")
        case .throttling: return L("Active · throttling the solvers")
        }
    }

    private func fanText(_ sample: StealthSensorSample) -> String {
        guard let rpm = sample.fanRPM else { return "—" }
        let speed = L("\(Int(rpm.rounded())) rpm")
        guard let minimum = sample.fanMinimumRPM else { return speed }
        return L("\(speed) (minimum \(Int(minimum.rounded())))")
    }

    private static func weekdayName(_ index: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = KernfieldLanguage.current.locale
        let symbols = calendar.weekdaySymbols
        return symbols.indices.contains(index) ? symbols[index] : ""
    }
}
