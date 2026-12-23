// Zeichnet den Hintergrund des Installationsfensters (640 × 436 Punkte, 1x und 2x
// in einem TIFF). Die untersten 36 Punkte bleiben frei: Dort liegt die Pfadleiste,
// wenn sie im Finder eingeblendet ist. Aufruf: swift make_dmg_background.swift <Ausgabe.tiff> <Version>
import AppKit

let size = NSSize(width: 640, height: 436)
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let version = CommandLine.arguments[2]
let teal = NSColor(srgbRed: 0.08, green: 0.56, blue: 0.50, alpha: 1)
let ink = NSColor(srgbRed: 0.10, green: 0.14, blue: 0.16, alpha: 1)

/// `top`: Abstand der Textoberkante vom oberen Fensterrand.
func text(_ string: String, _ font: NSFont, _ color: NSColor, centre: CGFloat, top: CGFloat) {
    let line = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
    let box = line.size()
    line.draw(at: NSPoint(x: centre - box.width / 2, y: size.height - top - box.height))
}

func draw() {
    NSGradient(starting: NSColor(white: 0.985, alpha: 1), ending: NSColor(srgbRed: 0.86, green: 0.91, blue: 0.91, alpha: 1))!
        .draw(in: NSRect(origin: .zero, size: size), angle: -90)
    // Stromlinien um einen Körper hinter dem Pfeil: Potentialströmung um einen Kreis.
    teal.withAlphaComponent(0.13).setStroke()
    let centre = NSPoint(x: 320, y: size.height - 185), radius: CGFloat = 62
    for psi in stride(from: CGFloat(-230), through: 230, by: 23) {
        let path = NSBezierPath()
        path.lineWidth = 1
        for x in stride(from: CGFloat(-10), through: 650, by: 5) {
            let dx = x - centre.x
            // y·(1 − R²/(x² + y²)) = ψ, von außen her gelöst.
            var y = psi + (psi < 0 ? -radius : radius)
            for _ in 0..<60 { y = psi + y * radius * radius / max(dx * dx + y * y, radius * radius) }
            let point = NSPoint(x: x, y: centre.y + y)
            if path.isEmpty { path.move(to: point) } else { path.line(to: point) }
        }
        path.stroke()
    }
    text("Kernfield \(version)", .systemFont(ofSize: 24, weight: .semibold), ink, centre: 320, top: 26)
    text("Open Engineering Workbench", .systemFont(ofSize: 13), ink.withAlphaComponent(0.65), centre: 320, top: 58)

    let arrow = NSBezierPath()
    let y = size.height - 185, left: CGFloat = 250, right: CGFloat = 392
    arrow.move(to: NSPoint(x: left, y: y - 15))
    for p in [(right - 32, y - 15), (right - 32, y - 32), (right, y), (right - 32, y + 32), (right - 32, y + 15), (left, y + 15)] {
        arrow.line(to: NSPoint(x: p.0, y: p.1))
    }
    arrow.close()
    arrow.lineJoinStyle = .round
    arrow.lineWidth = 6
    teal.setFill(); teal.setStroke()
    arrow.fill(); arrow.stroke()
    text("Hierher ziehen", .systemFont(ofSize: 14, weight: .semibold), .white, centre: 309, top: 176.5)

    text("Zum Installieren Kernfield auf den Ordner „Applications“ ziehen.", .systemFont(ofSize: 13, weight: .medium), ink, centre: 320, top: 316)
    text("Beim Update vorher Kernfield beenden und dann „Ersetzen“ wählen.", .systemFont(ofSize: 12), ink.withAlphaComponent(0.75), centre: 320, top: 336)
    text("Drag Kernfield to Applications. To update, quit Kernfield first and choose Replace.", .systemFont(ofSize: 11), ink.withAlphaComponent(0.65), centre: 320, top: 358)
}

let image = NSImage(size: size)
for scale in [1, 2] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    image.addRepresentation(rep)
}
try image.tiffRepresentation(using: .lzw, factor: 0)!.write(to: output)
