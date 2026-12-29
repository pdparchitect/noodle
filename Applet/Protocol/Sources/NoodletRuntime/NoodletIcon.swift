// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ImageIO
import NoodletFormat
import SwiftUI

/// A noodlet's icon: its own icon.png, else its symbol, or its title's first letter, on its colour.
/// One that names no colour keeps the same one everywhere, taken from its title.
public struct NoodletIcon: View {
    private let manifest: NoodletManifest
    private let picture: CGImage?
    private let size: CGFloat

    /// `package` is the noodlet's folder, where this device has it.
    public init(_ manifest: NoodletManifest, package: URL?, size: CGFloat) {
        self.manifest = manifest
        self.size = size
        picture = package.flatMap(Self.picture)
    }

    /// The icon as an image, for menus and whatever else takes no view.
    @MainActor public static func image(_ manifest: NoodletManifest, package: URL?, pixels: Int = 256) -> CGImage? {
        ImageRenderer(content: NoodletIcon(manifest, package: package, size: CGFloat(pixels))).cgImage
    }

    #if os(macOS)
    /// The icon as an app's icns file, with the margin every Mac icon leaves around itself.
    @MainActor public static func file(_ manifest: NoodletManifest, package: URL?) -> Data? {
        let data = NSMutableData(), sizes = [16, 32, 128, 256, 512, 1024]
        guard let file = CGImageDestinationCreateWithData(data, "com.apple.icns" as CFString, sizes.count, nil) else { return nil }
        for size in sizes {
            let icon = NoodletIcon(manifest, package: package, size: CGFloat(size) * 824 / 1024).frame(width: CGFloat(size), height: CGFloat(size))
            guard let image = ImageRenderer(content: icon).cgImage else { return nil }
            // The format holds 1024 pixels only as 512 points at double scale.
            let dpi = size == 1024 ? 144 : 72
            CGImageDestinationAddImage(file, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        }
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
    #endif

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        ZStack {
            if let picture {
                Image(decorative: picture, scale: 1).resizable().scaledToFill()
            } else {
                let colour = Self.colour(of: manifest)
                LinearGradient(colors: [colour.mix(with: .white, by: 0.22), colour.mix(with: .black, by: 0.12)],
                               startPoint: .top, endPoint: .bottom)
                mark.foregroundStyle(Self.isLight(colour) ? .black.opacity(0.75) : .white)
            }
        }
        .frame(width: size, height: size).clipShape(shape)
        .overlay(shape.strokeBorder(.black.opacity(0.1), lineWidth: max(0.5, size / 128)))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var mark: some View {
        if let symbol = manifest.symbol, Self.exists(symbol) {
            // Measured large: a symbol's own size is rounded, which at a text size puts it off centre once stretched.
            Image(systemName: symbol).resizable().scaledToFit().font(.system(size: 512, weight: .medium)).frame(width: size * 0.56, height: size * 0.5)
        } else if let letter = manifest.title.first(where: { $0.isLetter || $0.isNumber }) {
            Text(String(letter).uppercased()).font(.system(size: size * 0.56, weight: .semibold, design: .rounded))
        } else {
            Image(systemName: "square.grid.2x2").resizable().scaledToFit().frame(width: size * 0.5, height: size * 0.5)
        }
    }

    /// Read at the size of an app icon, however large the file is.
    private static func picture(in package: URL) -> CGImage? {
        guard let url = try? NoodletPath.child("icon.png", in: package), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 512,
        ] as CFDictionary)
    }

    private static func exists(_ symbol: String) -> Bool {
        #if os(macOS)
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil
        #else
        UIImage(systemName: symbol) != nil
        #endif
    }

    private static let palette: [UInt32] = [
        0xF25C54, 0xF7893B, 0xE5A50A, 0x3FA34D, 0x16A394, 0x1E9BD7, 0x3B6FE0, 0x6C5CE7, 0xA652D6, 0xE0529C, 0x8A6A4F, 0x5B6B82,
    ]
    private static func colour(of manifest: NoodletManifest) -> Color {
        if let chosen = manifest.color, NoodletManifest.isHexColour(chosen) {
            let digits = chosen.dropFirst().map(String.init)
            return colour(UInt32((digits.count == 3 ? digits.flatMap { [$0, $0] } : digits).joined(), radix: 16) ?? 0)
        }
        // Swift's own hashes change with every launch.
        let hash = manifest.title.utf8.reduce(UInt64(5381)) { ($0 &* 33) ^ UInt64($1) }
        return colour(palette[Int((hash ^ hash >> 17) % UInt64(palette.count))])
    }
    private static func colour(_ value: UInt32) -> Color {
        Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
    private static func isLight(_ colour: Color) -> Bool { colour.resolve(in: EnvironmentValues()).luminance > 0.55 }
}

private extension Color.Resolved {
    var luminance: Float { 0.2126 * linearRed + 0.7152 * linearGreen + 0.0722 * linearBlue }
}
