//
//  RocketJetEngineOverlay.swift
//  Kernfield - Open Engineering Workbench
//

import CoreGraphics
import Foundation

/// Field image with the chamber and nozzle drawn to scale upstream of the
/// exit plane. With the interior simulated, the chamber / nozzle grid is drawn
/// inside the walls and the jet grid already contains the outer flow along the
/// bell; otherwise the interior is shaded from the chamber state only.
enum RocketJetComposite {
    /// Cells added left of the field for the engine (with a small margin).
    static func engineCells(_ result: RocketJetResult) -> Int {
        guard let start = result.engineWall.map(\.x).min(), start < 0 else { return 0 }
        let covered = Double(result.upstreamCells) * result.cellSize
        let rest = -start * 1.06 - covered
        return rest > 0 ? Int((rest / result.cellSize).rounded(.up)) + 2 : 0
    }

    /// Width / height of the composite in cells (aspect ratio for the view).
    static func aspectRatio(_ result: RocketJetResult) -> CGFloat {
        CGFloat(result.nx + engineCells(result)) / CGFloat(2 * result.nr)
    }

    /// Pixel scale for the on-screen view (enough detail for the nozzle lip).
    static func viewScale(_ result: RocketJetResult) -> Int {
        max(1, min(4, Int((1200.0 / Double(max(1, result.nx + engineCells(result)))).rounded(.up))))
    }

    static func image(frame: RocketJetFrame, result: RocketJetResult, mode: RocketJetDisplayMode, scale s: Int) -> CGImage? {
        guard let field = RocketJetRenderer.image(frame: frame, result: result, mode: mode) else { return nil }
        let engine = engineCells(result)
        let width = (result.nx + engine) * s
        let height = 2 * result.nr * s
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(ambientColor(result: result, mode: mode))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = s > 1 ? .high : .none
        let fieldX = CGFloat(engine * s)
        context.draw(field, in: CGRect(x: fieldX, y: 0, width: CGFloat(result.nx * s), height: CGFloat(height)))
        let exitX = fieldX + CGFloat(result.upstreamCells * s)
        drawEngine(in: context, result: result, frame: frame, mode: mode,
                   originX: exitX, axisY: CGFloat(height) / 2, pixelsPerMetre: CGFloat(s) / CGFloat(result.cellSize))
        return context.makeImage()
    }

    /// Colour of still ambient air in this view mode (same palette as the field).
    static func ambientColor(result: RocketJetResult, mode: RocketJetDisplayMode) -> CGColor {
        let rgb = RocketJetRenderer.color(
            temperature: Float(288 / max(300, result.stagnationTemperatureKelvin)),
            exhaust: 0, igniter: 0, schlieren: 0, velocity: 0, pressure: 0.5, mode: mode,
            palette: RocketJetRenderer.visualPalette(propellant: result.propellant, mixtureRatio: result.mixtureRatio)
        )
        return CGColor(srgbRed: CGFloat(rgb.0) / 255, green: CGFloat(rgb.1) / 255, blue: CGFloat(rgb.2) / 255, alpha: 1)
    }

    private static func drawEngine(
        in context: CGContext, result: RocketJetResult, frame: RocketJetFrame, mode: RocketJetDisplayMode,
        originX: CGFloat, axisY: CGFloat, pixelsPerMetre k: CGFloat
    ) {
        let wall = result.engineWall
        guard wall.count > 2 else { return }
        func point(_ p: SIMD2<Double>, _ side: CGFloat, _ offset: CGFloat = 0) -> CGPoint {
            CGPoint(x: originX + CGFloat(p.x) * k, y: axisY + side * (CGFloat(p.y) * k + offset))
        }
        let thickness = max(2.5, CGFloat(result.interior?.wallThickness ?? 0.10 * result.exitRadius) * k)

        // Gas inside the engine (not simulated): chamber glow scaled with the start-up.
        let gas = CGMutablePath()
        gas.move(to: point(wall[0], 1))
        for p in wall.dropFirst() { gas.addLine(to: point(p, 1)) }
        for p in wall.reversed() { gas.addLine(to: point(p, -1)) }
        gas.closeSubpath()
        let glow = CGFloat(max(0, min(1, frame.temperatureFraction)))
        let interior: CGColor
        switch mode {
        case .visual:
            interior = CGColor(srgbRed: 0.55 + 0.45 * glow, green: 0.30 + 0.45 * glow, blue: 0.12 + 0.25 * glow, alpha: 1)
        case .schlieren:
            interior = CGColor(gray: 0.82, alpha: 1)
        default:
            interior = CGColor(srgbRed: 0.16, green: 0.17, blue: 0.20, alpha: 1)
        }
        context.addPath(gas)
        context.setFillColor(interior)
        context.fillPath()
        if let plan = result.interior, let image = RocketJetRenderer.interiorImage(frame: frame, result: result, mode: mode) {
            // Simulated chamber / nozzle flow, clipped to the gas path.
            context.saveGState()
            context.addPath(gas)
            context.clip()
            context.interpolationQuality = .high
            let width = CGFloat(Double(plan.nx) * plan.cellSize) * k
            let half = CGFloat(Double(plan.nr) * plan.cellSize) * k
            context.draw(image, in: CGRect(x: originX + CGFloat(plan.x0) * k, y: axisY - half, width: width, height: 2 * half))
            context.restoreGState()
        }

        // Walls: inner contour plus a constant outward offset, mirrored about the axis.
        for side: CGFloat in [1, -1] {
            let shell = CGMutablePath()
            shell.move(to: point(wall[0], side))
            for p in wall.dropFirst() { shell.addLine(to: point(p, side)) }
            for p in wall.reversed() { shell.addLine(to: point(p, side, thickness)) }
            shell.closeSubpath()
            context.addPath(shell)
            context.setFillColor(CGColor(srgbRed: 0.58, green: 0.60, blue: 0.64, alpha: 1))
            context.fillPath()
            context.addPath(shell)
            context.setStrokeColor(CGColor(srgbRed: 0.22, green: 0.23, blue: 0.26, alpha: 1))
            context.setLineWidth(max(1, thickness * 0.18))
            context.strokePath()
        }
        // Injector face closing the chamber.
        let head = wall[0]
        let face = CGRect(x: originX + CGFloat(head.x) * k - thickness, y: axisY - CGFloat(head.y) * k - thickness,
                          width: thickness, height: 2 * (CGFloat(head.y) * k + thickness))
        context.setFillColor(CGColor(srgbRed: 0.45, green: 0.47, blue: 0.51, alpha: 1))
        context.fill(face)
    }
}
