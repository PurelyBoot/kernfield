//
//  WorkflowStepStrip.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Numbered step strip for modules with their own step enum (CFD).
/// Same look and fitting rules as `CaseWorkflowStepBar`.
struct WorkflowStepStrip<Step: Hashable & Identifiable>: View {
    let steps: [Step]
    let title: KeyPath<Step, String>
    let index: KeyPath<Step, Int>
    let selection: Step
    var status: (Step) -> CaseStepStatus = { _ in .pending }
    let onSelect: (Step) -> Void

    var body: some View {
        StepBarLayout(count: steps.count) { compact in
            ForEach(steps) { step in
                StepBarItem(
                    number: step[keyPath: index] + 1,
                    title: step[keyPath: title],
                    status: status(step),
                    isSelected: step == selection,
                    isCompact: compact && step != selection,
                    accessibilityIdentifier: "workflow.step.\(step[keyPath: index])"
                ) { onSelect(step) }
                if step.id != steps.last?.id {
                    StepBarSeparator()
                }
            }
        }
    }
}

// MARK: - Shared pieces

/// Shows the full bar when it fits; otherwise unselected steps collapse to
/// their number (title in the help tag). Never scrolls sideways.
struct StepBarLayout<Content: View>: View {
    let count: Int
    @ViewBuilder var content: (_ compact: Bool) -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { content(false) }
                .fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 4) { content(true) }
                .fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) { content(true) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }
}

struct StepBarSeparator: View {
    var body: some View {
        Image(systemName: "chevron.compact.right")
            .font(.callout)
            .foregroundStyle(.quaternary)
            .accessibilityHidden(true)
    }
}

/// One step: number disc (with status mark) and title.
struct StepBarItem: View {
    let number: Int
    let title: String
    let status: CaseStepStatus
    let isSelected: Bool
    let isCompact: Bool
    var accessibilityIdentifier: String?
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                disc
                if !isCompact {
                    Text(title)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, isCompact ? 4 : 10)
            .padding(.vertical, 4)
            .background {
                Capsule()
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(isHovered ? 0.06 : 0))
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(Text(verbatim: "\(number). \(title)"))
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .animation(CaseWorkflowMotion.panel, value: status)
        .accessibilityLabel(Text(verbatim: "\(number). \(title), \(status.accessibilityText)"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityIdentifier ?? "workflow.step.\(number - 1)")
    }

    private var disc: some View {
        ZStack {
            Circle()
                .fill(discFill)
            Circle()
                .strokeBorder(discStroke, lineWidth: 1.25)
            if let symbol = status.systemImage, !isSelected {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(status == .done ? status.tint : .white)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Text(verbatim: "\(number)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
            }
        }
        .frame(width: 22, height: 22)
    }

    private var discFill: Color {
        if isSelected { return .accentColor }
        switch status {
        case .pending, .done: return .clear
        case .warning, .blocked: return status.tint
        }
    }

    private var discStroke: Color {
        if isSelected { return .accentColor }
        return status == .pending ? Color.secondary.opacity(0.45) : status.tint.opacity(0.8)
    }
}
