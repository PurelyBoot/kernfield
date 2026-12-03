//
//  PreviewCapture.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import AVFoundation
import Foundation
import SceneKit
import UniformTypeIdentifiers

enum PreviewCaptureError: LocalizedError {
    case cancelled
    case noImage
    case writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: return L("Export cancelled.")
        case .noImage: return L("Could not capture preview image.")
        case .writerFailed(let detail): return L("Video export failed: \(detail)")
        }
    }
}

enum PreviewCapture {
    @MainActor
    static func capturePNG(
        from scnView: SCNView,
        suggestedName: String,
        exportDirectory: URL? = nil
    ) throws -> URL {
        guard let image = scnView.snapshot() as NSImage? else {
            throw PreviewCaptureError.noImage
        }
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw PreviewCaptureError.noImage
        }

        let url = try resolveOutputURL(
            suggestedName: suggestedName,
            ext: "png",
            exportDirectory: exportDirectory,
            panelTitle: L("Export PNG"),
            contentTypes: [.png]
        )
        try png.write(to: url)
        return url
    }

    /// Writes a short H.264 MP4 from an ordered image sequence (e.g. FEM scale animation).
    static func writeMP4(
        frames: [NSImage],
        fps: Int = 24,
        suggestedName: String,
        exportDirectory: URL? = nil
    ) async throws -> URL {
        guard !frames.isEmpty else { throw PreviewCaptureError.noImage }

        let outputURL = try await MainActor.run {
            try resolveOutputURL(
                suggestedName: suggestedName,
                ext: "mp4",
                exportDirectory: exportDirectory,
                panelTitle: L("Export Video"),
                contentTypes: [.mpeg4Movie]
            )
        }

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        guard let firstCG = frames[0].cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw PreviewCaptureError.noImage
        }
        let width = firstCG.width
        let height = firstCG.height

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        // Index at the start of the file: phones can play it while it loads.
        writer.shouldOptimizeForNetworkUse = true
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        guard writer.canAdd(input) else {
            throw PreviewCaptureError.writerFailed(L("Cannot add video input."))
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw PreviewCaptureError.writerFailed(writer.error?.localizedDescription ?? L("startWriting failed"))
        }
        writer.startSession(atSourceTime: .zero)

        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        for (index, image) in frames.enumerated() {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            guard let buffer = pixelBuffer(from: image, width: width, height: height) else {
                continue
            }
            let time = CMTimeMultiply(frameDuration, multiplier: Int32(index))
            adaptor.append(buffer, withPresentationTime: time)
        }

        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw PreviewCaptureError.writerFailed(writer.error?.localizedDescription ?? L("finishWriting failed"))
        }
        return outputURL
    }

    @MainActor
    private static func resolveOutputURL(
        suggestedName: String,
        ext: String,
        exportDirectory: URL?,
        panelTitle: String,
        contentTypes: [UTType]
    ) throws -> URL {
        let stem = ProjectExportNaming.sanitizeStem(
            URL(fileURLWithPath: suggestedName).deletingPathExtension().lastPathComponent
        )
        if let exportDirectory {
            try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
            return ProjectExportNaming.nextVersionedURL(directory: exportDirectory, stem: stem, ext: ext)
        }

        let panel = NSSavePanel()
        panel.title = panelTitle
        panel.nameFieldStringValue = "\(stem)_v001.\(ext)"
        panel.allowedContentTypes = contentTypes
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else {
            throw PreviewCaptureError.cancelled
        }
        return url
    }

    private static func pixelBuffer(from image: NSImage, width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32ARGB,
            attrs as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer = buffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else { return nil }

        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixelBuffer
    }
}
