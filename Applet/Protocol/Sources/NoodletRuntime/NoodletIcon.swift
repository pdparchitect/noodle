// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CryptoKit
import ImageIO
import NoodletFormat
import SwiftUI

/// A noodlet's icon: its own icon.png, else its symbol, or its title's first letter, drawn in its colour and style.
/// One that names no colour or style keeps the same ones everywhere, taken from its title.
public struct NoodletIcon: View {
    private let manifest: NoodletManifest
    private let picture: CGImage?
    private let size: CGFloat

    /// `package` is the noodlet's folder, where this device has it.
    public init(_ manifest: NoodletManifest, package: URL?, size: CGFloat) {
        self.init(manifest, picture: package.flatMap(Self.picture), size: size)
    }

    /// A caller preparing many icons can read each picture away from the main actor.
    public init(_ manifest: NoodletManifest, picture: CGImage?, size: CGFloat) {
        self.manifest = manifest
        self.size = size
        self.picture = picture
    }

    /// The icon as an image, for menus and whatever else takes no view.
    @MainActor public static func image(_ manifest: NoodletManifest, package: URL?, pixels: Int = 256) -> CGImage? {
        ImageRenderer(content: NoodletIcon(manifest, package: package, size: CGFloat(pixels))).cgImage
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }

    /// Changes whenever the icon would look different, for whatever keeps a copy of it.
    public static func fingerprint(_ manifest: NoodletManifest, package: URL) -> String {
        let picture = (try? NoodletPath.child("icon.png", in: package)).flatMap { try? Data(contentsOf: $0) }
        // Raise the first number when the drawing below changes.
        let parts = ["2", manifest.title, manifest.symbol ?? "", manifest.color ?? "", manifest.iconStyle?.rawValue ?? ""]
        var hash = SHA256()
        hash.update(data: Data(parts.joined(separator: "\n").utf8))
        if let picture { hash.update(data: picture) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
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
                switch manifest.iconStyle ?? (Self.seed(manifest.title) >> 8 & 1 == 0 ? .pattern : .poster) {
                case .plain: plain
                case .pattern: pattern
                case .toy: toy
                case .poster: poster
                }
            }
        }
        .frame(width: size, height: size).clipShape(shape)
        .overlay(shape.strokeBorder(.black.opacity(0.1), lineWidth: max(0.5, size / 128)))
        .accessibilityHidden(true)
    }

    private var plain: some View {
        let colour = Self.colour(of: manifest)
        return ZStack {
            LinearGradient(colors: [colour.mix(with: .white, by: 0.22), colour.mix(with: .black, by: 0.12)],
                           startPoint: .top, endPoint: .bottom)
            mark().foregroundStyle(Self.isLight(colour) ? .black.opacity(0.75) : .white)
        }
    }

    private var pattern: some View {
        let colour = Self.colour(of: manifest), tint = Tint(colour), light = Self.isLight(colour)
        return ZStack {
            LinearGradient(colors: [tint.lit(0.12), tint.shaded(0.2)], startPoint: .topLeading, endPoint: .bottomTrailing)
            shapes(AnyShapeStyle(tint.lit(0.45).opacity(0.4)))
            mark().foregroundStyle(light ? .black.opacity(0.75) : .white)
                .shadow(color: light ? .clear : tint.shaded(0.7).opacity(0.6), radius: size * 0.03, y: size * 0.02)
        }
    }

    private var poster: some View {
        let colour = Self.colour(of: manifest), tint = Tint(colour)
        // A light colour is darkened, or its pale mark would be lost on it.
        let bold = Self.isLight(colour) ? [tint.shaded(0.2), tint.shaded(0.36)] : [tint.lit(0.18), tint.shaded(0.12)]
        return ZStack {
            LinearGradient(colors: [tint.shaded(0.5), tint.shaded(0.68)], startPoint: .top, endPoint: .bottom)
            shapes(AnyShapeStyle(LinearGradient(colors: bold, startPoint: .top, endPoint: .bottom)))
            mark(width: 0.72, height: 0.7).foregroundStyle(Color(red: 1, green: 0.97, blue: 0.92))
                .rotationEffect(.degrees(-10)).offset(x: size * 0.05, y: size * 0.07)
                .shadow(color: tint.shaded(0.85).opacity(0.55), radius: size * 0.025, y: size * 0.02)
        }
    }

    private var toy: some View {
        let colour = Self.colour(of: manifest), tint = Tint(colour), light = Self.isLight(colour)
        let depth = size * 0.08, layers = max(4, Int(depth))
        return ZStack {
            // Across the colour wheel, and dark behind a light object.
            RadialGradient(colors: [tint.opposite(light ? 0.62 : 0.98), tint.opposite(light ? 0.42 : 0.86)],
                           center: UnitPoint(x: 0.4, y: 0.25), startRadius: 0, endRadius: size * 0.95)
            Ellipse().fill(.black.opacity(0.3)).frame(width: size * 0.6, height: size * 0.12).blur(radius: size * 0.035).offset(y: size * 0.35)
            ZStack {
                ForEach(0..<layers, id: \.self) { layer in
                    let back = depth * (1 - Double(layer) / Double(layers))
                    mark().foregroundStyle(tint.shaded(0.48 - 0.15 * Double(layer) / Double(layers))).offset(x: back * 0.5, y: back)
                }
                mark().foregroundStyle(LinearGradient(colors: [tint.lit(0.35), tint.lit(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing))
            }.rotationEffect(.degrees(-8)).offset(x: -size * 0.02, y: -size * 0.04)
        }
    }

    /// Rings, rays, waves, tiles or stripes, whichever the title gives.
    private func shapes(_ fill: AnyShapeStyle) -> some View {
        let seed = Self.seed(manifest.title) >> 16, right = seed >> 8 & 1 == 0
        let kind = Int(seed % 5)
        return Path { path in
            let centre = CGPoint(x: size * (right ? 0.82 : 0.18), y: size * 0.16)
            switch kind {
            case 0:
                for ring in [1.05, 0.79, 0.53, 0.27] {
                    path.addEllipse(in: CGRect(x: centre.x, y: centre.y, width: 0, height: 0).insetBy(dx: -size * ring, dy: -size * ring))
                }
            case 1:
                for ray in 0..<9 {
                    let from = Double(ray) * .pi / 4.5, to = from + .pi / 9
                    path.move(to: centre)
                    path.addLine(to: CGPoint(x: centre.x + cos(from) * size * 2, y: centre.y + sin(from) * size * 2))
                    path.addLine(to: CGPoint(x: centre.x + cos(to) * size * 2, y: centre.y + sin(to) * size * 2))
                    path.closeSubpath()
                }
            case 2:
                for wave in 0..<3 {
                    let line = { (x: Double) in size * (0.14 + 0.34 * Double(wave) + 0.06 * sin(x * 6 + (right ? 0 : 3) + Double(wave))) }
                    let steps = stride(from: 0.0, through: 1, by: 0.02)
                    path.addLines(steps.map { CGPoint(x: $0 * size, y: line($0)) } + steps.reversed().map { CGPoint(x: $0 * size, y: line($0) + size * 0.17) })
                    path.closeSubpath()
                }
            case 3:
                let side = size / 3
                for tile in 0..<9 {
                    let corner = Int(seed >> (10 + 2 * tile) & 3), box = CGRect(x: Double(tile % 3) * side, y: Double(tile / 3) * side, width: side, height: side)
                    let from = CGPoint(x: corner == 0 || corner == 3 ? box.minX : box.maxX, y: corner < 2 ? box.minY : box.maxY)
                    path.move(to: from)
                    path.addArc(center: from, radius: side, startAngle: .degrees(Double(corner) * 90), endAngle: .degrees(Double(corner) * 90 + 90), clockwise: false)
                    path.closeSubpath()
                }
            default:
                for stripe in 0..<5 {
                    let x = size * (0.44 * Double(stripe) - 0.95), edges = [CGPoint(x: x, y: size), CGPoint(x: x + size * 0.22, y: size), CGPoint(x: x + size * 1.22, y: 0), CGPoint(x: x + size, y: 0)]
                    path.addLines(right ? edges : edges.map { CGPoint(x: size - $0.x, y: $0.y) })
                    path.closeSubpath()
                }
            }
        }.fill(fill, style: FillStyle(eoFill: kind == 0))
    }

    @ViewBuilder private func mark(width: Double = 0.56, height: Double = 0.5) -> some View {
        if let symbol = manifest.symbol, Self.exists(symbol) {
            // Measured large: a symbol's own size is rounded, which at a text size puts it off centre once stretched.
            Image(systemName: symbol).resizable().scaledToFit().font(.system(size: 512, weight: .medium)).frame(width: size * width, height: size * height)
        } else if let letter = manifest.title.first(where: { $0.isLetter || $0.isNumber }) {
            Text(String(letter).uppercased()).font(.system(size: size * height * 1.12, weight: manifest.iconStyle == .plain ? .semibold : .heavy, design: .rounded)).fixedSize()
        } else {
            Image(systemName: "square.grid.2x2").resizable().scaledToFit().frame(width: size * height, height: size * height)
        }
    }

    /// Read at the size of an app icon, however large the file is.
    nonisolated public static func picture(in package: URL) -> CGImage? {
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
    public static func colour(of manifest: NoodletManifest) -> Color {
        if let chosen = manifest.color, NoodletManifest.isHexColour(chosen) {
            let digits = chosen.dropFirst().map(String.init)
            return colour(UInt32((digits.count == 3 ? digits.flatMap { [$0, $0] } : digits).joined(), radix: 16) ?? 0)
        }
        let hash = titleHash(manifest.title)
        return colour(palette[Int((hash ^ hash >> 17) % UInt64(palette.count))])
    }
    // Swift's own hashes change with every launch.
    private static func titleHash(_ title: String) -> UInt64 { title.utf8.reduce(5381) { ($0 &* 33) ^ UInt64($1) } }
    /// The title's hash with its bits well mixed, so that each few of them can decide something on their own.
    private static func seed(_ title: String) -> UInt64 {
        var mixed = titleHash(title)
        mixed = (mixed ^ mixed >> 30) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ mixed >> 27) &* 0x94D0_49BB_1331_11EB
        return mixed ^ mixed >> 31
    }
    private static func colour(_ value: UInt32) -> Color {
        Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
    private static func isLight(_ colour: Color) -> Bool { colour.resolve(in: EnvironmentValues()).luminance > 0.55 }
}

private extension Color.Resolved {
    var luminance: Float { 0.2126 * linearRed + 0.7152 * linearGreen + 0.0722 * linearBlue }
}

/// Lighter and darker shades of a colour as paint has them: light leans to yellow and shade to blue.
private struct Tint {
    private var hue = 0.0, saturation = 0.0, brightness = 0.0

    init(_ colour: Color) {
        let c = colour.resolve(in: EnvironmentValues()), red = Double(c.red), green = Double(c.green), blue = Double(c.blue)
        brightness = max(red, green, blue)
        let range = brightness - min(red, green, blue)
        guard range > 0.001 else { return }
        saturation = range / brightness
        hue = brightness == red ? (green - blue) / range : brightness == green ? 2 + (blue - red) / range : 4 + (red - green) / range
        hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
    }

    func lit(_ amount: Double) -> Color {
        shade(hue: leaning(to: 60, by: 60 * amount), saturation: saturation * (1 - amount * 0.75), brightness: brightness + (1 - brightness) * min(1, amount * 1.6))
    }
    func shaded(_ amount: Double) -> Color {
        shade(hue: leaning(to: 240, by: 40 * amount), saturation: min(1, saturation * (1 + amount * 0.3)), brightness: brightness * (1 - amount))
    }
    func opposite(_ brightness: Double) -> Color {
        shade(hue: hue + 180, saturation: saturation * 0.38, brightness: brightness)
    }

    private func leaning(to target: Double, by most: Double) -> Double {
        let way = (target - hue + 540).truncatingRemainder(dividingBy: 360) - 180
        return hue + max(-most, min(most, way))
    }
    private func shade(hue: Double, saturation: Double, brightness: Double) -> Color {
        Color(hue: (hue + 360).truncatingRemainder(dividingBy: 360) / 360, saturation: saturation, brightness: brightness)
    }
}
