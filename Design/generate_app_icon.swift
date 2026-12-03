// Run with: swift Design/generate_app_icon.swift
// Generates the raster sizes required by the macOS asset catalog from the same
// field-and-core geometry used by KernfieldBrandMark.
import AppKit
import CoreGraphics
import Foundation

let output = URL(fileURLWithPath: "Kernfield - Open Engineering Workbench/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
let sizes = [16, 32, 64, 128, 256, 512, 1024]

func drawIcon(size: Int) throws {
    let side = CGFloat(size)
    guard let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { throw NSError(domain: "KernfieldIcon", code: 1) }

    context.setFillColor(CGColor(red: 0.07, green: 0.12, blue: 0.18, alpha: 1))
    context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerWidth: side * 0.23, cornerHeight: side * 0.23, transform: nil))
    context.fillPath()

    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * side, y: y * side) }
    context.setStrokeColor(CGColor(red: 0.29, green: 0.62, blue: 0.94, alpha: 0.9))
    context.setLineWidth(side * 0.035)
    context.setLineJoin(.round)
    context.move(to: p(0.50, 0.14))
    for point in [p(0.79, 0.31), p(0.79, 0.69), p(0.50, 0.86), p(0.21, 0.69), p(0.21, 0.31), p(0.50, 0.14)] {
        context.addLine(to: point)
    }
    context.strokePath()

    context.setLineCap(.round)
    context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.setLineWidth(side * 0.085)
    context.move(to: p(0.38, 0.30))
    context.addLine(to: p(0.38, 0.70))
    context.strokePath()

    context.setStrokeColor(CGColor(red: 0.17, green: 0.83, blue: 0.70, alpha: 1))
    context.setLineWidth(side * 0.078)
    context.move(to: p(0.39, 0.51))
    context.addLine(to: p(0.64, 0.30))
    context.move(to: p(0.43, 0.49))
    context.addLine(to: p(0.65, 0.70))
    context.strokePath()

    context.setFillColor(CGColor(red: 1, green: 0.72, blue: 0.31, alpha: 1))
    context.fillEllipse(in: CGRect(x: side * 0.74, y: side * 0.755, width: side * 0.085, height: side * 0.085))

    guard let image = context.makeImage() else { throw NSError(domain: "KernfieldIcon", code: 2) }
    let bitmap = NSBitmapImageRep(cgImage: image)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw NSError(domain: "KernfieldIcon", code: 3) }
    try png.write(to: output.appendingPathComponent("icon-\(size).png"), options: .atomic)
}

for size in sizes { try drawIcon(size: size) }
