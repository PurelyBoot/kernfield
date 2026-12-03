import CoreGraphics
import Foundation
import simd

/// Pure sketch-canvas transforms: zoom, pan and fit. Geometrical origin stays at (0,0).
enum CADSketchViewport {
    static let minZoom: CGFloat = 0.05
    static let maxZoom: CGFloat = 64
    /// Base world units across the shorter canvas edge at zoom = 1.
    static let referenceSpan: CGFloat = 180
    /// Origin snap is slightly larger than geometry snaps so lines land on 0,0 reliably.
    static let originSnapPixels: CGFloat = 14
    static let geometrySnapPixels: CGFloat = 10

    static func clampZoom(_ zoom: CGFloat) -> CGFloat {
        min(maxZoom, max(minZoom, zoom))
    }

    static func drawingScale(size: CGSize, zoom: CGFloat) -> Double {
        Double(min(size.width, size.height) / referenceSpan * zoom)
    }

    /// Sketch (x,y) → canvas pixels. +Y is up; `pan` is a canvas-pixel offset of the view.
    static func canvasPoint(x: Double, y: Double, size: CGSize, zoom: CGFloat, pan: CGSize) -> CGPoint {
        let scale = drawingScale(size: size, zoom: zoom)
        return CGPoint(
            x: size.width / 2 + pan.width + x * scale,
            y: size.height / 2 + pan.height - y * scale
        )
    }

    static func modelPoint(_ point: CGPoint, size: CGSize, zoom: CGFloat, pan: CGSize) -> CGPoint {
        let scale = drawingScale(size: size, zoom: zoom)
        return CGPoint(
            x: (point.x - size.width / 2 - pan.width) / scale,
            y: (size.height / 2 + pan.height - point.y) / scale
        )
    }

    /// Zoom and pan so `bounds` (sketch units) fills the canvas with padding.
    static func fit(bounds: (minX: Double, maxX: Double, minY: Double, maxY: Double), size: CGSize, padding: CGFloat = 0.12) -> (zoom: CGFloat, pan: CGSize) {
        let width = max(bounds.maxX - bounds.minX, 1e-6)
        let height = max(bounds.maxY - bounds.minY, 1e-6)
        let usable = CGSize(
            width: max(size.width * (1 - padding * 2), 1),
            height: max(size.height * (1 - padding * 2), 1)
        )
        let zoomX = usable.width / CGFloat(width) / (min(size.width, size.height) / referenceSpan)
        let zoomY = usable.height / CGFloat(height) / (min(size.width, size.height) / referenceSpan)
        let zoom = clampZoom(min(zoomX, zoomY))
        let scale = drawingScale(size: size, zoom: zoom)
        let midX = (bounds.minX + bounds.maxX) / 2
        let midY = (bounds.minY + bounds.maxY) / 2
        // Keep geometrical mid under the canvas centre.
        let pan = CGSize(width: -midX * scale, height: midY * scale)
        return (zoom, pan)
    }

    /// Axis-aligned bounds of sketch entities on one workplane; falls back to a 100×100 mm box around the origin.
    static func sketchBounds(features: [CADFeature], plane: CADSketchPlane, offset: Double) -> (minX: Double, maxX: Double, minY: Double, maxY: Double) {
        var minX = Double.infinity, maxX = -Double.infinity
        var minY = Double.infinity, maxY = -Double.infinity
        var found = false
        for feature in features where feature.isEnabled && feature.isOnWorkplane(plane, offset: offset) {
            for point in CADSketchPoints.points(of: feature) {
                minX = min(minX, point.position.x); maxX = max(maxX, point.position.x)
                minY = min(minY, point.position.y); maxY = max(maxY, point.position.y)
                found = true
            }
            if feature.kind == .sketchCircle {
                let r = (feature.parameters["diameter"] ?? 0) / 2
                let cx = feature.parameters["x"] ?? 0, cy = feature.parameters["y"] ?? 0
                minX = min(minX, cx - r); maxX = max(maxX, cx + r)
                minY = min(minY, cy - r); maxY = max(maxY, cy + r)
                found = true
            }
        }
        if !found { return (-50, 50, -50, 50) }
        let pad = max(max(maxX - minX, maxY - minY) * 0.05, 5)
        return (minX - pad, maxX + pad, minY - pad, maxY + pad)
    }
}
