//
//  KernfieldGroupBoxStyle.swift
//  Kernfield - Open Engineering Workbench
//
//  One look for every GroupBox in the workbench: the label reads as a section
//  heading above a quiet, hairline-bordered container. A GroupBox inside
//  another one drops its container, so panels never stack box in box.
//

import SwiftUI

struct KernfieldGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        KernfieldGroupBox(configuration: configuration)
    }
}

private struct KernfieldGroupBox: View {
    let configuration: GroupBoxStyleConfiguration
    @Environment(\.kernfieldGroupBoxDepth) private var depth

    var body: some View {
        VStack(alignment: .leading, spacing: depth == 0 ? 8 : 6) {
            configuration.label
                .font(depth == 0 ? .headline : .subheadline.weight(.semibold))
                .foregroundStyle(depth == 0 ? .primary : .secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var content: some View {
        let inner = VStack(alignment: .leading, spacing: 0) {
            configuration.content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.kernfieldGroupBoxDepth, depth + 1)

        if depth == 0 {
            inner
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.background.secondary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.separator)
                )
        } else {
            inner
        }
    }
}

private struct KernfieldGroupBoxDepthKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var kernfieldGroupBoxDepth: Int {
        get { self[KernfieldGroupBoxDepthKey.self] }
        set { self[KernfieldGroupBoxDepthKey.self] = newValue }
    }
}
