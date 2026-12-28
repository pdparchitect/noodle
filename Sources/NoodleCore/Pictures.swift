// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(ImageIO)
import ImageIO
import UniformTypeIdentifiers
#elseif canImport(CPictures)
import CPictures
#endif

/// What a file or its bytes are, told from its contents where it matters. ImageIO knows every
/// picture the system can show; without it the common kinds are known by their signatures, and
/// media types follow file extensions from a short list.
package enum Pictures {
    /// The picture's media type, or nil when the data is not a picture.
    package static func mediaType(of data: Data) -> String? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return mediaType(of: source)
        #else
        return signedMediaType(data)
        #endif
    }

    /// The same for a file, whatever its name says.
    package static func mediaType(at url: URL) -> String? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return mediaType(of: source)
        #else
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return signedMediaType((try? handle.read(upToCount: 32)) ?? Data())
        #endif
    }

    /// Whether devices can show `data` as a picture. Without ImageIO nothing is decoded, so a
    /// picture's signature is taken at its word.
    package static func decodes(_ data: Data) -> Bool {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
        #else
        return signedMediaType(data) != nil
        #endif
    }

    /// The media type a file with this extension usually has.
    package static func mediaType(forFilenameExtension pathExtension: String) -> String? {
        #if canImport(UniformTypeIdentifiers)
        return UTType(filenameExtension: pathExtension)?.preferredMIMEType
        #else
        return extensionMediaTypes[pathExtension.lowercased()]
        #endif
    }

    /// A JPEG of the picture at most `maxPixelSize` on its longer side, turned upright. Nil
    /// for anything that is not a picture, and wherever pictures cannot be redrawn.
    package static func jpegThumbnail(at url: URL, maxPixelSize: Int) -> Data? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), mediaType(of: source) != nil, CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
              ] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
        #elseif canImport(CPictures)
        guard var picture = redrawn(url, pixels: maxPixelSize) else { return nil }
        if !picture.opaque { cpictures_flatten(&picture.pixels, UInt32(picture.width), UInt32(picture.height)) }
        return encoded(picture, as: .jpeg(86))
        #else
        return nil
        #endif
    }

    /// A small picture of a conversation file for devices to show without downloading it: at most `pixels` on its
    /// longer side, turned upright and never enlarged, as JPEG, or PNG where it is see-through. Nil for anything that
    /// is not a picture this system can redraw: without ImageIO, PNG, JPEG and GIF.
    package static func preview(at url: URL, pixels: Int) -> Data? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), mediaType(of: source) != nil, CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixels,
              ] as CFDictionary) else { return nil }
        let seeThrough = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let data = NSMutableData()
        let type = seeThrough ? UTType.png.identifier : UTType.jpeg.identifier
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
        #elseif canImport(CPictures)
        guard let picture = redrawn(url, pixels: pixels) else { return nil }
        return encoded(picture, as: picture.opaque ? .jpeg(80) : .png)
        #else
        return nil
        #endif
    }

    #if !canImport(ImageIO) && canImport(CPictures)
    /// Files come from bots and people: one larger than this is not read to be redrawn, nor a picture with more pixels,
    /// told from its header before any are decoded. A 48-megapixel photo fits.
    static let largestRedrawnFile = 64 * 1024 * 1024
    static let mostRedrawnPixels: UInt64 = 64_000_000

    struct Redrawn {
        var pixels: [UInt8]
        var width: Int
        var height: Int
        var opaque: Bool
    }

    enum Format { case jpeg(Int32), png }

    /// The picture at `url` at most `pixels` on its longer side, never enlarged, turned as its EXIF says.
    static func redrawn(_ url: URL, pixels: Int, mostPixels: UInt64 = mostRedrawnPixels) -> Redrawn? {
        guard pixels > 0, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= largestRedrawnFile,
              let data = try? Data(contentsOf: url) else { return nil }
        var decoded: UnsafeMutablePointer<UInt8>?
        var width: UInt32 = 0, height: UInt32 = 0
        let status = data.withUnsafeBytes { bytes in
            cpictures_decode(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, mostPixels, &decoded, &width, &height)
        }
        guard status == 0, let decoded else { return nil }
        defer { cpictures_free(decoded) }
        let scale = min(1, Double(pixels) / Double(max(width, height)))
        let shrunkWidth = max(1, Int((Double(width) * scale).rounded())), shrunkHeight = max(1, Int((Double(height) * scale).rounded()))
        var shrunk = [UInt8](repeating: 0, count: shrunkWidth * shrunkHeight * 4)
        cpictures_shrink(decoded, width, height, &shrunk, UInt32(shrunkWidth), UInt32(shrunkHeight))
        var picture = Redrawn(pixels: shrunk, width: shrunkWidth, height: shrunkHeight, opaque: false)
        let orientation = exifOrientation(of: data)
        if orientation != 1 {
            cpictures_orient(shrunk, UInt32(shrunkWidth), UInt32(shrunkHeight), Int32(orientation), &picture.pixels)
            if orientation >= 5 { (picture.width, picture.height) = (shrunkHeight, shrunkWidth) }
        }
        picture.opaque = cpictures_opaque(picture.pixels, UInt32(picture.width), UInt32(picture.height)) != 0
        return picture
    }

    static func encoded(_ picture: Redrawn, as format: Format) -> Data? {
        var length = 0
        let bytes: UnsafeMutablePointer<UInt8>?
        switch format {
        case .jpeg(let quality): bytes = cpictures_jpeg(picture.pixels, UInt32(picture.width), UInt32(picture.height), quality, &length)
        case .png: bytes = cpictures_png(picture.pixels, UInt32(picture.width), UInt32(picture.height), &length)
        }
        guard let bytes else { return nil }
        defer { cpictures_free(bytes) }
        return Data(bytes: bytes, count: length)
    }

    /// The orientation, 1 to 8, a JPEG's EXIF says to show it in; 1 when it says none. ImageIO reads it itself.
    static func exifOrientation(of data: Data) -> Int {
        let bytes = [UInt8](data.prefix(256 * 1024))
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return 1 }
        var offset = 2
        while offset + 4 <= bytes.count, bytes[offset] == 0xFF {
            let marker = bytes[offset + 1]
            if marker == 0xFF { offset += 1; continue }
            if marker == 0xDA || marker == 0xD9 { break }
            let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            guard length >= 2, offset + 2 + length <= bytes.count else { break }
            if marker == 0xE1, length >= 8, Array(bytes[offset + 4..<offset + 10]) == Array("Exif\0\0".utf8) {
                return tiffOrientation(Array(bytes[offset + 10..<offset + 2 + length])) ?? 1
            }
            offset += 2 + length
        }
        return 1
    }

    private static func tiffOrientation(_ tiff: [UInt8]) -> Int? {
        let little: Bool
        switch (tiff.first, tiff.dropFirst().first) {
        case (0x49, 0x49): little = true
        case (0x4D, 0x4D): little = false
        default: return nil
        }
        func number(at offset: Int, bytes count: Int) -> Int? {
            guard offset >= 0, offset + count <= tiff.count else { return nil }
            let part = tiff[offset..<offset + count].map(Int.init)
            return (little ? part.reversed() : part).reduce(0) { $0 << 8 | $1 }
        }
        guard number(at: 2, bytes: 2) == 42, let directory = number(at: 4, bytes: 4), let entries = number(at: directory, bytes: 2) else { return nil }
        for entry in 0..<min(entries, 512) {
            let at = directory + 2 + entry * 12
            guard let tag = number(at: at, bytes: 2) else { return nil }
            if tag == 0x0112 { return number(at: at + 8, bytes: 2).flatMap { (1...8).contains($0) ? $0 : nil } }
        }
        return nil
    }
    #endif

    #if canImport(ImageIO)
    private static func mediaType(of source: CGImageSource) -> String? {
        // ImageIO makes a source of any bytes; only one it recognises as a picture counts.
        guard let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image) else { return nil }
        return type.preferredMIMEType
    }
    #else
    private static func signedMediaType(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(32))
        func starts(_ prefix: [UInt8], at offset: Int = 0) -> Bool {
            bytes.count >= offset + prefix.count && Array(bytes[offset..<offset + prefix.count]) == prefix
        }
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if starts([0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if starts(Array("GIF87a".utf8)) || starts(Array("GIF89a".utf8)) { return "image/gif" }
        if starts(Array("RIFF".utf8)), starts(Array("WEBP".utf8), at: 8) { return "image/webp" }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return "image/tiff" }
        if starts(Array("ftyp".utf8), at: 4), bytes.count >= 12 {
            switch String(decoding: bytes[8..<12], as: UTF8.self) {
            case "heic", "heix", "hevc", "hevx": return "image/heic"
            case "mif1", "msf1": return "image/heif"
            case "avif": return "image/avif"
            default: return nil
            }
        }
        return nil
    }

    private static let extensionMediaTypes = [
        "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif", "webp": "image/webp",
        "heic": "image/heic", "heif": "image/heif", "tif": "image/tiff", "tiff": "image/tiff", "svg": "image/svg+xml",
        "pdf": "application/pdf", "txt": "text/plain", "md": "text/markdown", "csv": "text/csv", "html": "text/html",
        "htm": "text/html", "json": "application/json", "xml": "application/xml", "zip": "application/zip",
        "mp4": "video/mp4", "m4v": "video/x-m4v", "mov": "video/quicktime", "mp3": "audio/mpeg", "m4a": "audio/mp4",
        "wav": "audio/wav", "aac": "audio/aac",
    ]
    #endif
}
