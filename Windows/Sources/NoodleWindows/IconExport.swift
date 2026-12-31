// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
import UWP
import WindowsFoundation
import WinSDK

/// A bot's whole picture or its Fluent symbol and colour, without the badge's circular mask.
struct IconExport {
    static let side = 1024
    private let width: UInt32
    private let height: UInt32
    let pixels: [UInt8] // top-down straight BGRA

    static func filename(_ name: String) -> String {
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/:").union(.newlines))
            .joined(separator: "-").trimmingCharacters(in: .whitespaces)
        let stem = clean.isEmpty || clean.hasPrefix(".") ? "Icon" : clean
        return Clipboard.windowsFileName(stem + ".png")
    }

    static func make(_ draft: LinkBotDraft) async throws -> Self {
        if let picture = draft.avatarImageData { return try await decode(picture) }
        guard draft.avatarImageDigest == nil else { throw CocoaError(.fileReadUnknown) }
        let colours = BotAvatar.gradients[BotAvatar.paletteIndex(draft.avatarColorIndex)]
        return try symbol(BotAvatar.glyph(draft.avatarSymbolName), colours: colours)
    }

    /// Draw the same font as the picker's FontIcon into a top-down DIB, then blend the gradient through its mask.
    private static func symbol(_ glyph: String, colours: (String, String)) throws -> Self {
        let size = Int32(side)
        var info = BITMAPINFO()
        info.bmiHeader = header(UInt32(side), UInt32(side))
        guard let dc = CreateCompatibleDC(nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { DeleteDC(dc) }
        var memory: UnsafeMutableRawPointer?
        guard let bitmap = CreateDIBSection(dc, &info, UINT(DIB_RGB_COLORS), &memory, nil, 0), let memory else {
            throw CocoaError(.fileWriteUnknown)
        }
        let old = SelectObject(dc, bitmap)
        defer { SelectObject(dc, old); DeleteObject(bitmap) }
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: side * side * 4)
        guard let font = CreateFontW(-size / 2, 0, 0, 0, FW_NORMAL, 0, 0, 0, DWORD(DEFAULT_CHARSET), 0, 0,
                                     DWORD(ANTIALIASED_QUALITY), 0, "Segoe Fluent Icons".wide) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let previous = SelectObject(dc, font)
        defer { SelectObject(dc, previous); DeleteObject(font) }
        SetBkMode(dc, TRANSPARENT)
        SetTextColor(dc, 0xFFFFFF)
        var box = RECT(left: 0, top: 0, right: size, bottom: size)
        var words = glyph.wide
        guard DrawTextW(dc, &words, -1, &box, UINT(DT_CENTER | DT_VCENTER | DT_SINGLELINE)) > 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        GdiFlush()
        let mask = memory.assumingMemoryBound(to: UInt8.self)
        let first = Int(colours.0.dropFirst(), radix: 16)!, last = Int(colours.1.dropFirst(), radix: 16)!
        let range = 2 * (side - 1)
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let i = (y * side + x) * 4, alpha = Int(mask[i]), offset = x + y
                for channel in 0..<3 {
                    let a = (first >> (8 * channel)) & 255, b = (last >> (8 * channel)) & 255
                    let base = a + (b - a) * offset / range
                    pixels[i + channel] = UInt8(base + (255 - base) * alpha / 255)
                }
            }
        }
        return Self(width: UInt32(side), height: UInt32(side), pixels: pixels)
    }

    private static func header(_ width: UInt32, _ height: UInt32) -> BITMAPINFOHEADER {
        var value = BITMAPINFOHEADER()
        value.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        value.biWidth = Int32(width)
        value.biHeight = -Int32(height)
        value.biPlanes = 1
        value.biBitCount = 32
        return value
    }

    /// Windows synthesizes CF_BITMAP from this for programs that do not accept PNG.
    var dib: Data {
        var info = Self.header(width, height)
        // Legacy readers expect bottom-up BI_RGB. Flatten only this fallback, leaving the PNG intact.
        info.biHeight = Int32(height)
        var result = withUnsafeBytes(of: &info) { Data($0) }
        let pitch = Int(width) * 4
        result.reserveCapacity(result.count + pixels.count)
        for row in (0..<Int(height)).reversed() {
            let start = row * pitch
            result.append(contentsOf: pixels[start..<(start + pitch)])
        }
        let offset = Int(info.biSize)
        result.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for i in stride(from: offset, to: bytes.count, by: 4) where bytes[i + 3] != 255 {
                let alpha = Int(bytes[i + 3])
                for c in i..<(i + 3) {
                    bytes[c] = UInt8(255 - ((255 - Int(bytes[c])) * alpha + 127) / 255)
                }
                bytes[i + 3] = 255
            }
        }
        return result
    }

    /// The Windows codecs used by BackgroundPicture also respect the camera's orientation.
    private static func decode(_ data: Data, fitting side: UInt32? = nil) async throws -> Self {
        guard !data.isEmpty, data.count <= BackgroundPicture.limit else { throw CocoaError(.fileReadTooLarge) }
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("picture")
        try data.write(to: source)
        guard let file = try await StorageFile.getFileFromPathAsync(path(source)).get(),
              let stream = try await file.openAsync(.read).get() else { throw CocoaError(.fileReadUnknown) }
        defer { try? stream.close() }
        guard let decoder = try await BitmapDecoder.createAsync(stream).get() else { throw CocoaError(.fileReadCorruptFile) }
        let transform = BitmapTransform()
        let longer = max(decoder.pixelWidth, decoder.pixelHeight)
        var w = decoder.orientedPixelWidth, h = decoder.orientedPixelHeight
        guard w > 0, h > 0 else { throw CocoaError(.fileReadCorruptFile) }
        if let side, longer > side {
            func scaled(_ value: UInt32) -> UInt32 { max(1, UInt32(Double(value) * Double(side) / Double(longer))) }
            transform.scaledWidth = scaled(decoder.pixelWidth)
            transform.scaledHeight = scaled(decoder.pixelHeight)
            transform.interpolationMode = .fant
            w = scaled(w)
            h = scaled(h)
        }
        guard UInt64(w) * UInt64(h) <= 32 * 1024 * 1024,
              let provider = try await decoder.getPixelDataAsync(.bgra8, .straight, transform, .respectExifOrientation,
                                                                 .colorManageToSRgb).get() else { throw CocoaError(.fileReadTooLarge) }
        let pixels = try provider.detachPixelData()
        guard pixels.count == Int(w * h * 4) else { throw CocoaError(.fileReadCorruptFile) }
        return Self(width: w, height: h, pixels: pixels)
    }

    static func pasted(_ data: Data) async throws -> Data {
        let picture = try await decode(data, fitting: 512)
        let transparent = stride(from: 3, to: picture.pixels.count, by: 4).contains { picture.pixels[$0] != 255 }
        var output = try await picture.encoded(jpeg: !transparent)
        if transparent && output.count > BotEditor.pictureLimit {
            // A noisy 512-square RGBA image can exceed the Hub limit even with PNG compression.
            output = try await decode(data, fitting: 448).png()
        }
        guard output.count <= BotEditor.pictureLimit else { throw CocoaError(.fileReadTooLarge) }
        return output
    }

    func png() async throws -> Data { try await encoded(jpeg: false) }

    private func encoded(jpeg: Bool) async throws -> Data {
        let folder = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = jpeg ? "icon.jpg" : "icon.png"
        guard let place = try await StorageFolder.getFolderFromPathAsync(Self.path(folder)).get(),
              let output = try await place.createFileAsync(name, .failIfExists).get(),
              let stream = try await output.openAsync(.readWrite).get() else { throw CocoaError(.fileWriteUnknown) }
        do {
            defer { try? stream.close() }
            let codec = jpeg ? BitmapEncoder.jpegEncoderId : BitmapEncoder.pngEncoderId
            guard let encoder = try await BitmapEncoder.createAsync(codec, stream).get() else { throw CocoaError(.fileWriteUnknown) }
            try encoder.setPixelData(.bgra8, jpeg ? .ignore : .straight, width, height, 96, 96, pixels)
            try await encoder.flushAsync().get()
        }
        return try Data(contentsOf: folder.appendingPathComponent(name))
    }

    private static func path(_ url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }

    private static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NoodleIcon-\(Foundation.UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }
}
