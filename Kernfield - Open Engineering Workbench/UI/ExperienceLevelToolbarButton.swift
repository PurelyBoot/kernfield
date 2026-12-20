//
//  ExperienceLevelToolbarButton.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

extension WorkbenchExperienceLevel {
    /// Traffic-light colour: green basic, yellow advanced, red expert.
    var trafficLightColor: Color {
        switch self {
        case .basic: return .green
        case .advanced: return .yellow
        case .expert: return .red
        }
    }

    /// Next level when the traffic light is clicked (wraps around).
    var next: WorkbenchExperienceLevel {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        return all[(index + 1) % all.count]
    }
}

/// Toolbar traffic light for the experience level. A click steps
/// basic → advanced → expert → basic; the menu arrow picks a level directly.
struct ExperienceLevelToolbarButton: View {
    @Bindable var settings: WorkbenchExperienceSettings

    var body: some View {
        Menu {
            Picker("Experience level", selection: $settings.level) {
                ForEach(WorkbenchExperienceLevel.allCases) { level in
                    Label {
                        Text(verbatim: "\(level.title) – \(level.detail)")
                    } icon: {
                        Image(systemName: "circle.fill")
                    }
                    .tag(level)
                }
            }
            .pickerStyle(.inline)
        } label: {
            ExperienceTrafficLight(level: settings.level)
                .accessibilityLabel(Text(verbatim: L("Experience level") + ": " + settings.level.title))
        } primaryAction: {
            settings.level = settings.level.next
        }
        .menuIndicator(.visible)
        .help(Text(verbatim: L("Experience level") + ": " + settings.level.title + " · " + L("Click to switch (green basic, yellow advanced, red expert)")))
        .accessibilityIdentifier("toolbar.experienceLevel")
    }
}

/// Three stacked lamps; only the current level is lit.
struct ExperienceTrafficLight: View {
    var level: WorkbenchExperienceLevel

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(WorkbenchExperienceLevel.allCases) { lamp in
                    Circle()
                        .fill(lamp == level ? lamp.trafficLightColor : Color.secondary.opacity(0.25))
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            Text(verbatim: level.title)
                .font(.callout)
        }
    }
}
