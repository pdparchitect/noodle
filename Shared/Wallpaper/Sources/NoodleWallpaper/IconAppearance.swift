// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import ImageIO
import SwiftUI

/// The circular icon shared by bots, browsers and computers: a custom image, or
/// a symbol on one of six gradients.
public struct IconAppearance: Equatable, Sendable {
    public var iconSymbol: String?
    public var iconColour: Int
    public var iconImage: Data?

    public init(symbol: String? = nil, colour: Int = 0, image: Data? = nil) {
        iconSymbol = symbol; iconColour = colour; iconImage = image
    }

    /// For apps that store a palette index: a stray one is pinned to the nearest end.
    public func clampingColour() -> IconAppearance {
        var icon = self
        icon.iconColour = IconPalette.clamped(iconColour)
        return icon
    }
}

public enum IconPalette {
    public static let gradients: [[Color]] = [
        [.blue, .cyan], [.purple, .pink], [.orange, .yellow],
        [.mint, .teal], [.indigo, .blue], [.pink, .orange]
    ]

    /// Bots store an arbitrary seed rather than a palette index, so any integer
    /// wraps onto the palette. Indexes already in range are unchanged.
    public static func index(for colour: Int) -> Int {
        Int(colour.magnitude % UInt(gradients.count))
    }

    /// Browsers and computers store a palette index, and pin a stray one to the nearest end.
    public static func clamped(_ colour: Int) -> Int {
        max(0, min(gradients.count - 1, colour))
    }
}

public struct IconBadge: View {
    let appearance: IconAppearance
    let symbol: String
    let size: CGFloat
    var showsShadow = true
    let initials: String?
    @Environment(\.displayScale) private var displayScale

    /// `symbol` is drawn while the appearance has not chosen one of its own, or `initials` for a person.
    public init(appearance: IconAppearance, symbol: String, size: CGFloat, showsShadow: Bool = true, initials: String? = nil) {
        self.appearance = appearance; self.symbol = symbol; self.size = size; self.showsShadow = showsShadow; self.initials = initials
    }

    public var body: some View {
        ZStack {
            if let data = appearance.iconImage,
               let image = IconImage.thumbnail(data, pixels: Int((size * displayScale).rounded(.up))) {
                Image(decorative: image, scale: displayScale).resizable().interpolation(.high).scaledToFill()
            } else {
                Circle().fill(LinearGradient(colors: IconPalette.gradients[IconPalette.index(for: appearance.iconColour)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                if appearance.iconSymbol == nil, let initials {
                    Text(initials).font(.system(size: size * 0.36, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                } else {
                    Image(systemName: appearance.iconSymbol ?? symbol)
                        .font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(.white)
                }
            }
        }.frame(width: size, height: size).clipShape(Circle())
            .shadow(color: .black.opacity(showsShadow ? 0.2 : 0), radius: 3, y: 1).accessibilityHidden(true)
    }
}

/// How an app stores a chosen icon image. Existing icons in either format keep decoding.
public enum IconImageEncoding: Sendable {
    /// Lossless, refused above `maxBytes` so it stays small enough for the app's settings file.
    case png(maxBytes: Int)
    case jpeg(quality: Double)
}

public enum IconImageError: LocalizedError, Equatable {
    case invalidImage, sourceTooLarge, encodedTooLarge, photosUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidImage: "That image could not be used."
        case .sourceTooLarge: "Choose an image smaller than 50 MB."
        case .encodedTooLarge: "The image is too large. Choose a smaller image."
        case .photosUnavailable: "Photos could not provide this image. Try Choose File instead."
        }
    }
}

public enum IconImage {
    static let maxSourceBytes = 50 * 1024 * 1024

    /// Scales the image to fit 512 pixels, applying its orientation, and encodes it for storage.
    public static func prepare(_ data: Data, encoding: IconImageEncoding) throws -> Data {
        guard data.count <= maxSourceBytes else { throw IconImageError.sourceTooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 512,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { throw IconImageError.invalidImage }
        return try encode(image, encoding: encoding)
    }

    /// A camera frame as a picture: its middle square, scaled to fit 512 pixels.
    public static func photo(_ frame: CGImage, encoding: IconImageEncoding) throws -> Data {
        let side = min(frame.width, frame.height)
        guard side > 0, let square = frame.cropping(to: CGRect(x: (frame.width - side) / 2, y: (frame.height - side) / 2,
                                                               width: side, height: side)) else { throw IconImageError.invalidImage }
        let size = min(side, 512)
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw IconImageError.invalidImage
        }
        context.interpolationQuality = .high
        context.draw(square, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let scaled = context.makeImage() else { throw IconImageError.invalidImage }
        return try encode(scaled, encoding: encoding)
    }

    private static func encode(_ image: CGImage, encoding: IconImageEncoding) throws -> Data {
        let bitmap = NSBitmapImageRep(cgImage: image)
        switch encoding {
        case .png(let maxBytes):
            guard let encoded = bitmap.representation(using: .png, properties: [:]) else { throw IconImageError.invalidImage }
            guard encoded.count <= maxBytes else { throw IconImageError.encodedTooLarge }
            return encoded
        case .jpeg(let quality):
            guard let encoded = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
                throw IconImageError.invalidImage
            }
            return encoded
        }
    }

    /// The picture shrunk until its shorter side is `pixels`, never enlarged. SwiftUI shrinks a large
    /// picture into a small badge by sampling too few of its pixels, which looks pixelated.
    /// Badges are drawn again whenever a list they are in changes, so each copy is kept rather than decoded again.
    public static func thumbnail(_ data: Data, pixels: Int) -> CGImage? {
        let key = ThumbnailKey(data: data, pixels: pixels)
        if let cached = thumbnails.object(forKey: key) { return cached.image }
        guard let image = makeThumbnail(data, pixels: pixels) else { return nil }
        thumbnails.setObject(CachedThumbnail(image), forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    private static let thumbnails: NSCache<ThumbnailKey, CachedThumbnail> = {
        let cache = NSCache<ThumbnailKey, CachedThumbnail>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    private static func makeThumbnail(_ data: Data, pixels: Int) -> CGImage? {
        guard pixels > 0, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, min(width, height) > 0 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), max(width, height) * pixels / min(width, height)),
            kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary)
    }

    public static func load(_ url: URL, encoding: IconImageEncoding) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= maxSourceBytes else {
            throw IconImageError.sourceTooLarge
        }
        return try prepare(Data(contentsOf: url), encoding: encoding)
    }
}

/// The whole picture is compared, so an equal copy finds the same thumbnail and a changed picture never does.
private final class ThumbnailKey: NSObject {
    let data: Data
    let pixels: Int

    init(data: Data, pixels: Int) {
        self.data = data
        self.pixels = pixels
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(data)
        hasher.combine(pixels)
        return hasher.finalize()
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? ThumbnailKey else { return false }
        return pixels == other.pixels && data == other.data
    }
}

private final class CachedThumbnail {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}
