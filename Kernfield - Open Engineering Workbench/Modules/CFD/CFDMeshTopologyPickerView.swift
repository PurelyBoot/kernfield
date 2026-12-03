//
//  CFDMeshTopologyPickerView.swift
//  Kernfield - Open Engineering Workbench
//
//  Selection, short guidance and a plan-view schematic for the external-flow
//  background mesh topology (Cartesian / H-grid / C-grid). Used on Setup and
//  Mesh; Basic mode uses large choice tiles instead of the compact picker.
//

import SwiftUI

struct CFDMeshTopologyPickerView: View {
    @Binding var topology: CFDMeshTopology
    var groundMode: CFDGroundMode
    var check: CFDMeshTopologyCheck?
    var layout: CFDBlockMeshLayout?
    var showsSchematic = true
    var onSelectGroundFreeFlow: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                Picker(L("Mesh topology"), selection: $topology) {
                    ForEach(CFDMeshTopology.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 240)
                .accessibilityIdentifier("cfd.mesh.topology.picker")
            } label: {
                FieldInfoLabel(
                    title: L("Mesh topology"),
                    info: L("Arrangement of the blockMesh background cells. snappyHexMesh still cuts and snaps the body in every topology.")
                )
            }

            Text(topology.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if showsSchematic {
                CFDMeshTopologySchematic(topology: topology)
                    .frame(height: 88)
                    .frame(maxWidth: 280)
                    .accessibilityLabel(Text(topology.schematicAccessibilityLabel))
            }

            if topology == .cGrid, groundMode != .freeFlow {
                Label(
                    L("C-grid needs free stream (no ground plane)."),
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                if let onSelectGroundFreeFlow {
                    Button(L("Use free flow")) { onSelectGroundFreeFlow() }
                        .font(.caption)
                        .accessibilityIdentifier("cfd.mesh.topology.useFreeFlow")
                }
            }

            if let check {
                ForEach(check.errors, id: \.self) { message in
                    Label(message, systemImage: "xmark.octagon")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                ForEach(check.warnings, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if let layout, topology != .cartesian, check?.isValid ?? true {
                Label(
                    L("Block layout checked: \(layout.blocks.count) blocks, \(layout.cellCount) background cells."),
                    systemImage: "checkmark.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("cfd.mesh.topology.layoutSummary")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cfd.mesh.topology")
    }
}

/// Large tiles for Basic experience level.
struct CFDMeshTopologyBasicChoices: View {
    @Binding var topology: CFDMeshTopology
    @Binding var groundMode: CFDGroundMode
    var check: CFDMeshTopologyCheck?
    var layout: CFDBlockMeshLayout?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Background mesh layout")).font(.headline)
            Text(L("How the coarse wind-tunnel cells are arranged before snappyHexMesh refines the body."))
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(CFDMeshTopology.allCases) { option in
                CFDBasicChoice(
                    title: option.title,
                    detail: option.basicDetail,
                    symbol: option.systemImage,
                    selected: topology == option,
                    accessibilityIdentifier: "cfd.mesh.topology.choice.\(option.rawValue)"
                ) {
                    topology = option
                    if option == .cGrid, groundMode != .freeFlow {
                        groundMode = .freeFlow
                    }
                }
            }

            CFDMeshTopologySchematic(topology: topology)
                .frame(height: 72)
                .frame(maxWidth: 260)

            if let check {
                ForEach(check.errors, id: \.self) { message in
                    Label(message, systemImage: "xmark.octagon").font(.caption).foregroundStyle(.red)
                }
                ForEach(check.warnings, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
            if let layout, topology != .cartesian, check?.isValid ?? true {
                Label(
                    L("Checked: \(layout.blocks.count) blocks · \(layout.cellCount) background cells"),
                    systemImage: "checkmark.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

struct CFDMeshTopologySchematic: View {
    let topology: CFDMeshTopology

    var body: some View {
        Canvas { context, size in
            let inset: CGFloat = 6
            let rect = CGRect(x: inset, y: inset, width: size.width - 2 * inset, height: size.height - 2 * inset)
            context.fill(Path(roundedRect: rect, cornerRadius: 6), with: .color(Color.secondary.opacity(0.08)))
            context.stroke(Path(roundedRect: rect, cornerRadius: 6), with: .color(Color.secondary.opacity(0.35)), lineWidth: 1)

            let body = CGRect(
                x: rect.minX + rect.width * 0.38,
                y: rect.minY + rect.height * 0.38,
                width: rect.width * 0.18,
                height: rect.height * 0.24
            )

            switch topology {
            case .cartesian:
                drawCartesian(context: context, rect: rect, body: body)
            case .hGrid:
                drawHGrid(context: context, rect: rect, body: body)
            case .cGrid:
                drawCGrid(context: context, rect: rect, body: body)
            }

            context.fill(Path(roundedRect: body, cornerRadius: 2), with: .color(Color.accentColor.opacity(0.55)))
            // Flow arrow
            var arrow = Path()
            let y = rect.midY
            arrow.move(to: CGPoint(x: rect.minX + 10, y: y))
            arrow.addLine(to: CGPoint(x: rect.minX + 34, y: y))
            context.stroke(arrow, with: .color(Color.secondary), lineWidth: 1.5)
            var head = Path()
            head.move(to: CGPoint(x: rect.minX + 34, y: y))
            head.addLine(to: CGPoint(x: rect.minX + 28, y: y - 4))
            head.move(to: CGPoint(x: rect.minX + 34, y: y))
            head.addLine(to: CGPoint(x: rect.minX + 28, y: y + 4))
            context.stroke(head, with: .color(Color.secondary), lineWidth: 1.5)
        }
        .accessibilityHidden(true)
    }

    private func drawCartesian(context: GraphicsContext, rect: CGRect, body: CGRect) {
        _ = body
        // Single block: light crosshair only.
        var cross = Path()
        cross.move(to: CGPoint(x: rect.midX, y: rect.minY + 4))
        cross.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - 4))
        cross.move(to: CGPoint(x: rect.minX + 4, y: rect.midY))
        cross.addLine(to: CGPoint(x: rect.maxX - 4, y: rect.midY))
        context.stroke(cross, with: .color(Color.secondary.opacity(0.25)),
                       style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
    }

    private func drawHGrid(context: GraphicsContext, rect: CGRect, body: CGRect) {
        let xs = [rect.minX + 4, body.minX - 4, body.maxX + 4, rect.maxX - 4]
        let ys = [rect.minY + 4, body.minY - 4, body.maxY + 4, rect.maxY - 4]
        for x in xs {
            var line = Path()
            line.move(to: CGPoint(x: x, y: ys.first!))
            line.addLine(to: CGPoint(x: x, y: ys.last!))
            context.stroke(line, with: .color(Color.accentColor.opacity(0.45)), lineWidth: 1)
        }
        for y in ys {
            var line = Path()
            line.move(to: CGPoint(x: xs.first!, y: y))
            line.addLine(to: CGPoint(x: xs.last!, y: y))
            context.stroke(line, with: .color(Color.accentColor.opacity(0.45)), lineWidth: 1)
        }
    }

    private func drawCGrid(context: GraphicsContext, rect: CGRect, body: CGRect) {
        let centre = CGPoint(x: body.midX, y: body.midY)
        let radius = max(body.width, body.height) * 1.55
        var arc = Path()
        arc.addArc(center: centre, radius: radius, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        context.stroke(arc, with: .color(Color.accentColor.opacity(0.7)), lineWidth: 1.4)

        var wake = Path()
        wake.move(to: CGPoint(x: centre.x, y: centre.y - radius))
        wake.addLine(to: CGPoint(x: rect.maxX - 8, y: centre.y - radius * 0.85))
        wake.addLine(to: CGPoint(x: rect.maxX - 8, y: centre.y + radius * 0.85))
        wake.addLine(to: CGPoint(x: centre.x, y: centre.y + radius))
        context.stroke(wake, with: .color(Color.accentColor.opacity(0.55)), lineWidth: 1)

        // Radial spokes toward the wake
        for fraction in [-0.6, 0.0, 0.6] as [CGFloat] {
            var spoke = Path()
            spoke.move(to: centre)
            spoke.addLine(to: CGPoint(x: rect.maxX - 10, y: centre.y + radius * fraction))
            context.stroke(spoke, with: .color(Color.secondary.opacity(0.35)),
                           style: StrokeStyle(lineWidth: 0.7, dash: [2, 2]))
        }
    }
}

extension CFDMeshTopology {
    var systemImage: String {
        switch self {
        case .cartesian: return "square"
        case .hGrid: return "square.grid.3x3"
        case .cGrid: return "circle.lefthalf.filled"
        }
    }

    var basicDetail: String {
        switch self {
        case .cartesian:
            return L("One uniform block · works for any body")
        case .hGrid:
            return L("Split at the body · cells grow toward the far field")
        case .cGrid:
            return L("Half-circle inlet · for wings/profiles in free stream")
        }
    }

    var schematicAccessibilityLabel: String {
        switch self {
        case .cartesian: return L("Schematic: single rectangular block around the body")
        case .hGrid: return L("Schematic: H-grid blocks split around the body")
        case .cGrid: return L("Schematic: C-grid with curved inlet and rectangular wake")
        }
    }
}
