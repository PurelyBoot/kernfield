//
//  CompanionIcon.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation

/// The Kernfield app icon as web app icon (home screen, favicon, header).
/// Rendered full-bleed on the icon's navy, because iOS rounds the corners itself.
@MainActor
enum CompanionIcon {
    private static var cache: [Int: Data] = [:]
    static let background = CGColor(red: 22 / 255, green: 41 / 255, blue: 60 / 255, alpha: 1)

    /// Public, data-free routes: the icon must load before the page has a session.
    static func route(_ path: String) -> CompanionHTTPResponse? {
        let size: Int
        switch path {
        case "/apple-touch-icon.png", "/apple-touch-icon-precomposed.png": size = 180
        case "/icon.png", "/favicon.ico": size = 64
        case "/icon-512.png": size = 512
        case "/manifest.webmanifest":
            return CompanionHTTPResponse(status: 200, headers: [("Content-Type", "application/manifest+json")], body: Data(manifest.utf8))
        default: return nil
        }
        guard let png = png(size: size) else { return .error(404, "No icon") }
        return CompanionHTTPResponse(status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "max-age=86400")], body: png)
    }

    static let manifest = """
    {"name":"Kernfield","short_name":"Kernfield","start_url":"/","display":"standalone",
    "background_color":"#16293c","theme_color":"#16293c",
    "icons":[{"src":"/apple-touch-icon.png","sizes":"180x180","type":"image/png"},{"src":"/icon-512.png","sizes":"512x512","type":"image/png"}]}
    """

    static func png(size: Int) -> Data? {
        if let cached = cache[size] { return cached }
        guard let icon = NSImage(named: NSImage.applicationIconName),
              let cgIcon = icon.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(
                data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        // Slightly enlarged so the macOS icon's transparent margin is cropped.
        let side = CGFloat(size) * 1.06
        let inset = (CGFloat(size) - side) / 2
        context.draw(cgIcon, in: CGRect(x: inset, y: inset, width: side, height: side))
        guard let image = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        cache[size] = png
        return png
    }
}
