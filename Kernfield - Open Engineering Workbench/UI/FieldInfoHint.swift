//
//  FieldInfoHint.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Compact “i” control: hover shows a short system tooltip; click opens a wrapping popover.
struct FieldInfoHint: View {
    let text: String
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "info.circle")
                .accessibilityLabel(L("More information"))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .imageScale(.medium)
        }
        .buttonStyle(.borderless)
        .help(text)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            // Fixed width forces wrapping; maxWidth alone often stays on one clipped line in popovers.
            Text(text)
                .font(.callout)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 320, alignment: .leading)
                .padding(14)
        }
        .accessibilityLabel("Info")
        .accessibilityValue(text)
    }
}

/// Title + info “i” for use as a `LabeledContent` / `Form` label.
struct FieldInfoLabel: View {
    let title: String
    let info: String

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            FieldInfoHint(text: info)
        }
    }
}

extension View {
    /// Trailing info “i” next to a control (buttons, toggles, pickers).
    func fieldInfo(_ text: String) -> some View {
        HStack(alignment: .center, spacing: 6) {
            self
            FieldInfoHint(text: text)
        }
    }
}
