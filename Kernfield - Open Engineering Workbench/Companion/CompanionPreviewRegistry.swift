//
//  CompanionPreviewRegistry.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation
import SceneKit

/// The results viewer that is currently on screen registers here, so the
/// phone can fetch a PNG of exactly what the Mac shows and trigger the time
/// video export of that viewer. SceneKit snapshots need a live view; with no
/// viewer open the phone falls back to exported images.
@MainActor
final class CompanionPreviewRegistry {
    static let shared = CompanionPreviewRegistry()

    struct Entry {
        weak var scnView: SCNView?
        var label: String
        var exportTimeVideo: (() async -> URL?)?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var order: [ObjectIdentifier] = []
    private(set) var isExportingVideo = false

    func register(scnView: SCNView, label: String, exportTimeVideo: (() async -> URL?)?) {
        let key = ObjectIdentifier(scnView)
        entries[key] = Entry(scnView: scnView, label: label, exportTimeVideo: exportTimeVideo)
        order.removeAll { $0 == key }
        order.append(key)
    }

    func unregister(scnView: SCNView?) {
        guard let scnView else { return }
        let key = ObjectIdentifier(scnView)
        entries[key] = nil
        order.removeAll { $0 == key }
    }

    /// The most recently registered viewer that is still in a window.
    var active: Entry? {
        for key in order.reversed() {
            if let entry = entries[key], let view = entry.scnView, view.window != nil {
                return entry
            }
        }
        return nil
    }

    func snapshotPNG(maxDimension: CGFloat = 1600) -> Data? {
        guard let view = active?.scnView else { return nil }
        let image = view.snapshot()
        return Self.pngData(image, maxDimension: maxDimension)
    }

    func exportActiveTimeVideo() async -> URL? {
        guard !isExportingVideo, let export = active?.exportTimeVideo else { return nil }
        isExportingVideo = true
        defer { isExportingVideo = false }
        return await export()
    }

    static func pngData(_ image: NSImage, maxDimension: CGFloat) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        let scale = min(1, maxDimension / max(width, height, 1))
        let targetWidth = max(1, Int(width * scale))
        let targetHeight = max(1, Int(height * scale))
        guard let context = CGContext(
            data: nil, width: targetWidth, height: targetHeight, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .png, properties: [:])
    }
}
