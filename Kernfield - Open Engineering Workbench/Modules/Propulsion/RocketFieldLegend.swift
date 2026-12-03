//
//  RocketFieldLegend.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SwiftUI

/// Physical colour scale of one field: what the 0…1 colour coordinate means.
struct RocketFieldScale: Equatable, Sendable {
    var lower: Double
    var upper: Double
    var unit: String
    /// Logarithmic scale (pressure); the midpoint is the geometric mean.
    var isLogarithmic: Bool = false
    /// Optional labelled value inside the range (e.g. ambient pressure).
    var marker: Double?

    var midpoint: Double {
        isLogarithmic ? (lower * upper).squareRoot() : (lower + upper) / 2
    }

    /// Compact number for legends: 3–4 significant digits, never scientific
    /// notation for everyday magnitudes, locale-aware decimal separator.
    static func format(_ value: Double, locale: Locale = KernfieldLanguage.current.locale) -> String {
        let magnitude = abs(value)
        let digits: Int
        switch magnitude {
        case 0: digits = 0
        case ..<0.01: return String(format: "%.1e", value)
        case ..<1: digits = 3
        case ..<10: digits = 2
        case ..<100: digits = 1
        default: digits = 0
        }
        return value.formatted(.number.precision(.fractionLength(digits)).grouping(.never).locale(locale))
    }

    func label(_ value: Double) -> String {
        unit.isEmpty ? Self.format(value) : "\(Self.format(value)) \(unit)"
    }
}

/// Horizontal colour bar with single-line min / mid / max labels.
struct RocketFieldLegend: View {
    let scale: RocketFieldScale
    /// Colour at normalized position 0…1.
    let color: (Double) -> Color
    var steps = 48

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                ForEach(0..<steps, id: \.self) { index in
                    color(Double(index) / Double(steps - 1))
                }
            }
            .frame(height: 10)
            .clipShape(RoundedRectangle(cornerRadius: 2))
            HStack {
                Text(verbatim: scale.label(scale.lower))
                Spacer(minLength: 8)
                Text(verbatim: scale.label(scale.midpoint))
                Spacer(minLength: 8)
                Text(verbatim: scale.label(scale.upper))
            }
            .lineLimit(1)
            .fixedSize(horizontal: false, vertical: true)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

extension RocketJetResult {
    /// Gas constant implied by the exit state (as used when sampling frames).
    var effectiveGasConstant: Double {
        let te = max(1, exitTemperatureKelvin)
        return exitVelocityMPS * exitVelocityMPS / max(1e-9, exitMach * exitMach * gamma * te)
    }

    /// Stagnation temperature that normalizes the temperature plane.
    var stagnationTemperatureKelvin: Double {
        exitTemperatureKelvin * (1 + (gamma - 1) / 2 * exitMach * exitMach)
    }

    /// Physical range behind the quantized planes written by `RocketJetSimulation`.
    func scale(for mode: RocketJetDisplayMode) -> RocketFieldScale? {
        switch mode {
        case .temperature:
            return RocketFieldScale(lower: 0, upper: stagnationTemperatureKelvin, unit: "K")
        case .velocity:
            return RocketFieldScale(lower: 0, upper: 1.2 * exitVelocityMPS, unit: "m/s")
        case .pressure:
            let pa = ambientPressurePa / 1e5
            return RocketFieldScale(lower: pa / 16, upper: pa * 16, unit: "bar", isLogarithmic: true, marker: pa)
        case .visual, .schlieren:
            return nil
        }
    }

    /// True while the result still belongs to this design and optical palette.
    func isCurrent(for p: RocketPerformanceResult, engine: RocketEngineSettings) -> Bool {
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 1e-6 * max(1, abs(a), abs(b)) }
        return close(exitVelocityMPS, p.exitVelocityMPS) && close(exitPressurePa, p.exitPressurePa)
            && close(exitAreaM2, p.exitAreaM2) && close(chamberPressurePa, p.chamberPressurePa)
            && propellant == engine.propellant && close(mixtureRatio, engine.mixtureRatio)
    }
}

enum RocketJetColor {
    /// SwiftUI colour of the renderer's palette for a display mode at t ∈ 0…1.
    static func color(_ mode: RocketJetDisplayMode, _ t: Double) -> Color {
        let c: SIMD3<Float>
        switch mode {
        case .pressure: c = RocketJetRenderer.diverging(Float(t))
        default: c = RocketJetRenderer.ramp(Float(t))
        }
        return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }
}

/// Renders playback frames into video images with time stamp and colour bar.
enum RocketJetVideo {
    /// Pixel scale so that the video is at least ~1280 px wide.
    static func scale(for result: RocketJetResult) -> Int {
        max(1, min(16, Int((1280.0 / Double(max(1, result.nx + RocketJetComposite.engineCells(result)))).rounded(.up))))
    }

    static func image(frame: RocketJetFrame, result: RocketJetResult, mode: RocketJetDisplayMode) -> NSImage? {
        let s = scale(for: result)
        guard let field = RocketJetComposite.image(frame: frame, result: result, mode: mode, scale: s) else { return nil }
        let fieldWidth = field.width
        let fieldHeight = field.height
        let band = 44
        // H.264 needs even dimensions.
        let width = (fieldWidth + 1) / 2 * 2
        let height = (fieldHeight + band + 1) / 2 * 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let context = graphics.cgContext
        context.setFillColor(CGColor(red: 0.05, green: 0.09, blue: 0.20, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(field, in: CGRect(x: 0, y: band, width: fieldWidth, height: fieldHeight))

        let font = NSFont.monospacedSystemFont(ofSize: 15, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let header = String(format: "T+ %.2f ms · %@ · Pc %.0f %%", frame.time * 1000, mode.title, frame.pressureFraction * 100)
        NSAttributedString(string: header, attributes: attributes)
            .draw(at: NSPoint(x: 12, y: CGFloat(height) - 26))

        if let scale = result.scale(for: mode) {
            let barX = 12.0, barWidth = Double(width) * 0.45, barY = 24.0
            let n = 64
            for k in 0..<n {
                let t = Double(k) / Double(n - 1)
                let c: SIMD3<Float> = mode == .pressure ? RocketJetRenderer.diverging(Float(t)) : RocketJetRenderer.ramp(Float(t))
                context.setFillColor(CGColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1))
                context.fill(CGRect(x: barX + barWidth * Double(k) / Double(n), y: barY, width: barWidth / Double(n) + 1, height: 10))
            }
            let small: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                                                        .foregroundColor: NSColor.white.withAlphaComponent(0.85)]
            NSAttributedString(string: scale.label(scale.lower), attributes: small).draw(at: NSPoint(x: barX, y: 6))
            let upper = NSAttributedString(string: scale.label(scale.upper), attributes: small)
            upper.draw(at: NSPoint(x: barX + barWidth - upper.size().width, y: 6))
        } else {
            let small: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                                                        .foregroundColor: NSColor.white.withAlphaComponent(0.85)]
            NSAttributedString(string: L("Kernfield · 2D axisymmetric Euler · not a photograph"), attributes: small)
                .draw(at: NSPoint(x: 12, y: 14))
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    static func images(result: RocketJetResult, mode: RocketJetDisplayMode) -> [NSImage] {
        result.frames.compactMap { image(frame: $0, result: result, mode: mode) }
    }
}
