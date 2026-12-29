// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(AVFoundation)
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
#endif

/// Owns an immutable temporary copy, so previews and Apply never depend on an
/// expired picker permission or a subsequently moved original file.
public final class PreparedBackgroundFile: @unchecked Sendable, Equatable {
    public static func == (lhs: PreparedBackgroundFile, rhs: PreparedBackgroundFile) -> Bool { lhs.url == rhs.url }
    public let url: URL
    public let kind: BackgroundMediaKind
    private let directory: URL
    private init(url: URL, kind: BackgroundMediaKind, directory: URL) {
        self.url = url; self.kind = kind; self.directory = directory
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
}

#if canImport(AVFoundation)
extension PreparedBackgroundFile {
    /// Photos and generated images use the same still-image conversion as Noodle.
    public static func prepare(imageData: Data) throws -> PreparedBackgroundFile {
        let data = try BackgroundMedia.jpegData(from: imageData)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-background-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let url = directory.appendingPathComponent("wallpaper.jpg")
            try data.write(to: url, options: .atomic)
            return PreparedBackgroundFile(url: url, kind: .image, directory: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    public static func prepare(_ sourceURL: URL) async throws -> PreparedBackgroundFile {
        guard sourceURL.isFileURL else { throw ConversationBackgroundError.invalidMedia }
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }
        let values = try sourceURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 1_073_741_824 else {
            throw ConversationBackgroundError.invalidMedia
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-background-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            // Inspect the private copy, not a mutable external file.
            let copy = directory.appendingPathComponent("source.\(sourceURL.pathExtension.lowercased())")
            try FileManager.default.copyItem(at: sourceURL, to: copy)
            let copied = try copy.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard copied.isRegularFile == true, copied.isSymbolicLink != true,
                  let copiedSize = copied.fileSize, copiedSize > 0, copiedSize <= 1_073_741_824 else {
                throw ConversationBackgroundError.invalidMedia
            }
            try Task.checkCancellation()
            if ShaderSourceFile.isShader(copy) {
                let target = directory.appendingPathComponent("wallpaper.metal")
                try FileManager.default.moveItem(at: copy, to: target)
                try await BackgroundMedia.checkShader(at: target)
                return PreparedBackgroundFile(url: target, kind: .shader, directory: directory)
            }
            if let source = CGImageSourceCreateWithURL(copy as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
               let identifier = CGImageSourceGetType(source) as String?, UTType(identifier)?.conforms(to: .image) == true {
                guard copiedSize <= 536_870_912, let first = BackgroundMedia.image(at: copy, index: 0) else {
                    throw ConversationBackgroundError.invalidMedia
                }
                let count = CGImageSourceGetCount(source)
                let heic = identifier == UTType.heic.identifier || identifier == UTType.heif.identifier
                if heic && count > 1 {
                    guard count <= 120 else { throw ConversationBackgroundError.invalidMedia }
                    let target = directory.appendingPathComponent("wallpaper.heic")
                    try FileManager.default.moveItem(at: copy, to: target)
                    return PreparedBackgroundFile(url: target, kind: .dynamicImage, directory: directory)
                }
                let target = directory.appendingPathComponent("wallpaper.jpg")
                guard let destination = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                    throw ConversationBackgroundError.invalidMedia
                }
                CGImageDestinationAddImage(destination, first, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw ConversationBackgroundError.invalidMedia }
                try FileManager.default.removeItem(at: copy)
                return PreparedBackgroundFile(url: target, kind: .image, directory: directory)
            }
            guard ["mp4", "m4v", "mov"].contains(copy.pathExtension) else { throw ConversationBackgroundError.invalidMedia }
            let asset = BackgroundMedia.videoAsset(at: copy)
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    let playable = try await asset.load(.isPlayable)
                    let duration = try await asset.load(.duration).seconds
                    let tracks = try await asset.loadTracks(withMediaType: .video)
                    guard playable, duration.isFinite, duration > 0, !tracks.isEmpty else {
                        throw ConversationBackgroundError.invalidMedia
                    }
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(12))
                    asset.cancelLoading()
                    throw ConversationBackgroundError.invalidMedia
                }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
            try Task.checkCancellation()
            return PreparedBackgroundFile(url: copy, kind: .video, directory: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}

public enum BackgroundMedia {
    public static var allowedContentTypes: [UTType] {
        [.image, .mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "m4v")!, .metalShader]
    }

    /// A shader must name something to draw and, where this device has a GPU, compile: the compiler's
    /// message is shown when it doesn't.
    static func checkShader(at url: URL) async throws {
        let program = try ShaderProgram(source: ShaderSourceFile.read(url))
        #if canImport(Metal)
        do { _ = try await ShaderPipeline.compile(program) } catch ShaderError.noDevice {}
        #endif
    }

    public static func image(data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              ConversationBackground.isImageSource(source) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2560,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    public static func jpegData(from data: Data) throws -> Data {
        guard data.count <= 50 * 1024 * 1024, let image = image(data: data) else {
            throw ConversationBackgroundError.invalidImage
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ConversationBackgroundError.invalidImage
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConversationBackgroundError.invalidImage }
        return output as Data
    }
    public static func videoAsset(at url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
    }

    public static func image(at url: URL, index: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              index >= 0, index < CGImageSourceGetCount(source) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2560,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    public static func frameCount(at url: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return 0 }
        return min(120, CGImageSourceGetCount(source))
    }

    /// A small copy of a background for a phone: a video as 720p MP4 without sound, a dynamic
    /// picture as its first picture in JPEG. Written whole or not at all.
    public static func writeCompactCopy(of source: URL, kind: BackgroundMediaKind, to target: URL) async throws {
        let staging = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).\(target.pathExtension)")
        defer { try? FileManager.default.removeItem(at: staging) }
        if kind == .shader {
            // A shader is its own small copy.
            try FileManager.default.copyItem(at: source, to: staging)
        } else if kind == .video {
            let asset = videoAsset(at: source)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ConversationBackgroundError.invalidMedia }
            let silent = AVMutableComposition()
            guard let video = silent.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw ConversationBackgroundError.invalidMedia
            }
            try video.insertTimeRange(CMTimeRange(start: .zero, duration: try await asset.load(.duration)), of: track, at: .zero)
            video.preferredTransform = try await track.load(.preferredTransform)
            guard let export = AVAssetExportSession(asset: silent, presetName: AVAssetExportPreset1280x720) else {
                throw ConversationBackgroundError.invalidMedia
            }
            try await export.export(to: staging, as: .mp4)
        } else {
            guard let image = image(at: source, index: 0),
                  let destination = CGImageDestinationCreateWithURL(staging as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw ConversationBackgroundError.invalidMedia
            }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw ConversationBackgroundError.invalidMedia }
        }
        if FileManager.default.fileExists(atPath: target.path) { return }
        try FileManager.default.moveItem(at: staging, to: target)
    }

    public static func poster(at url: URL, kind: BackgroundMediaKind?) async -> CGImage? {
        #if canImport(Metal)
        if kind == .shader { return try? await ShaderPipeline.still(of: url, width: 1280, height: 800) }
        #endif
        if kind != .video { return image(at: url, index: 0) }
        let generator = AVAssetImageGenerator(asset: videoAsset(at: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 2560, height: 2560)
        return try? await generator.image(at: .zero).image
    }
}
#endif
