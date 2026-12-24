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

/// Three lamps in a row; only the current level is lit. A toolbar menu shows
/// only images and text of its label, so the lamps are one drawn image.
struct ExperienceTrafficLight: View {
    var level: WorkbenchExperienceLevel

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: Self.lamps(level))
            Text(verbatim: level.title)
        }
    }

    static func lamps(_ level: WorkbenchExperienceLevel) -> NSImage {
        let diameter: CGFloat = 9
        let step: CGFloat = 12
        let colors: [NSColor?] = WorkbenchExperienceLevel.allCases.map { $0 == level ? NSColor($0.trafficLightColor) : nil }
        let width: CGFloat = step * CGFloat(colors.count - 1) + diameter + 2
        // Drawn on demand, so the colours follow light and dark mode.
        let image = NSImage(size: NSSize(width: width, height: diameter + 2), flipped: false) { _ in
            for (index, color) in colors.enumerated() {
                let circle = NSBezierPath(ovalIn: NSRect(x: 1 + step * CGFloat(index), y: 1, width: diameter, height: diameter))
                (color ?? NSColor.labelColor.withAlphaComponent(0.18)).setFill()
                circle.fill()
                NSColor.labelColor.withAlphaComponent(0.25).setStroke()
                circle.lineWidth = 0.5
                circle.stroke()
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
