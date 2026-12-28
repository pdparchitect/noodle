// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleCore
import XCTest

/// Pictures are told apart by their contents the same way wherever NoodleCore runs, with or without ImageIO.
final class PicturesTests: XCTestCase {
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEUlEQVR4nGP4z8AARAxg8j8AG/ID/fPnS7EAAAAASUVORK5CYII=")!
    static let jpeg = Data(base64Encoded:
            "/9j/4AAQSkZJRgABAQAASABIAAD/4QBMRXhpZgAATU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAA6ABAAMAAAABAAEAAKACAAQA"
            + "AAABAAAAAqADAAQAAAABAAAAAgAAAAD/7QA4UGhvdG9zaG9wIDMuMAA4QklNBAQAAAAAAAA4QklNBCUAAAAAABDUHYzZjwCyBOmA"
            + "CZjs+EJ+/8AAEQgAAgACAwEiAAIRAQMRAf/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIBAwMCBAMFBQQE"
            + "AAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldY"
            + "WVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk"
            + "5ebn6Onq8fLz9PX29/j5+v/EAB8BAAMBAQEBAQEBAQEAAAAAAAABAgMEBQYHCAkKC//EALURAAIBAgQEAwQHBQQEAAECdwABAgMR"
            + "BAUhMQYSQVEHYXETIjKBCBRCkaGxwQkjM1LwFWJy0QoWJDThJfEXGBkaJicoKSo1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdo"
            + "aWpzdHV2d3h5eoKDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uLj5OXm5+jp6vLz"
            + "9PX29/j5+v/bAEMAAgICAgICAwICAwUDAwMFBgUFBQUGCAYGBgYGCAoICAgICAgKCgoKCgoKCgwMDAwMDA4ODg4ODw8PDw8PDw8P"
            + "D//bAEMBAgICBAQEBwQEBxALCQsQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEP/dAAQA"
            + "Af/aAAwDAQACEQMRAD8A/Iv/AISDX/8AoJXP/f5/8aP+Eg1//oJXP/f5/wDGseiv6oP7UP/Z")!
    private static let gif = Data(base64Encoded: "R0lGODdhAgACAJEAAAAAAAAA//8AAP///yH5BAQAAAAALAAAAAACAAIAAAIDlBIFADs=")!
    private static let heic = Data(base64Encoded:
            "AAAAJGZ0eXBoZWljAAAAAG1pZjFNaVBybWlhZk1pSEJoZWljAAABh21ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAHBpY3QAAAAAAAAA"
            + "AAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAAADnBpdG0AAAAAAAEAAAAjaWluZgAAAAAAAQAAABVp"
            + "bmZlAgAAAAABAABodmMxAAAAAOdpcHJwAAAAxmlwY28AAAATY29scm5jbHgAAgACAAaAAAAADGNsbGkAywBAAAAAFGlzcGUAAAAA"
            + "AAAAAgAAAAIAAAAJaXJvdAAAAAAQcGl4aQAAAAADCAgIAAAAcmh2Y0MBA3AAAACwAAAAAAAe8AD8/fj4AAALA6AAAQAXQAEMAf//"
            + "A3AAAAMAsAAAAwAAAwAecCShAAEAJEIBAQNwAAADALAAAAMAAAMAHqAUIEHAoQQYh7kWVTcCAgYAgKIAAQAJRAHAYXLIQFMkAAAA"
            + "GWlwbWEAAAAAAAAAAQABBoECAwWGhAAAAB5pbG9jAAAAAEQAAAEAAQAAAAEAAAG7AAAAUAAAAAFtZGF0AAAAAAAAAGAAAABMKAGv"
            + "o38QY7b3gFtjiDb4QUzWMkdCzH//1vwACw8/AanXsybWH/5MxgEsuMEtp1YkqDR9N3/hB6PcOzFjmSp39E1AIWBKMNcHRFgXUg==")!

    func testPicturesAreKnownByTheirContents() throws {
        XCTAssertEqual(Pictures.mediaType(of: Self.png), "image/png")
        XCTAssertEqual(Pictures.mediaType(of: Self.jpeg), "image/jpeg")
        XCTAssertEqual(Pictures.mediaType(of: Self.gif), "image/gif")
        XCTAssertEqual(Pictures.mediaType(of: Self.heic), "image/heic")
        XCTAssertNil(Pictures.mediaType(of: Data("PNG is not a picture".utf8)))
        XCTAssertNil(Pictures.mediaType(of: Data("%PDF-1.7\n".utf8)))
        XCTAssertNil(Pictures.mediaType(of: Data()))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("named.txt")
        try Self.jpeg.write(to: file)
        XCTAssertEqual(Pictures.mediaType(at: file), "image/jpeg", "the name decided, not the contents")
        XCTAssertNil(Pictures.mediaType(at: folder.appendingPathComponent("missing.png")))
    }

    func testOnlyAWholePictureDecodes() {
        XCTAssertTrue(Pictures.decodes(Self.png))
        XCTAssertTrue(Pictures.decodes(Self.jpeg))
        XCTAssertFalse(Pictures.decodes(Data("not a picture".utf8)))
        XCTAssertFalse(Pictures.decodes(Data()))
    }

    func testMediaTypesFollowCommonFileExtensions() {
        XCTAssertEqual(Pictures.mediaType(forFilenameExtension: "jpg"), "image/jpeg")
        XCTAssertEqual(Pictures.mediaType(forFilenameExtension: "png"), "image/png")
        XCTAssertEqual(Pictures.mediaType(forFilenameExtension: "pdf"), "application/pdf")
        XCTAssertEqual(Pictures.mediaType(forFilenameExtension: "txt"), "text/plain")
        XCTAssertEqual(Pictures.mediaType(forFilenameExtension: "json"), "application/json")
        XCTAssertEqual(Pictures.mediaType(forFilenameExtension: "mp4"), "video/mp4")
        XCTAssertNil(Pictures.mediaType(forFilenameExtension: "no-such-extension"))
        XCTAssertNil(Pictures.mediaType(forFilenameExtension: ""))
    }

    #if !canImport(ImageIO)
    /// Where there is no ImageIO, pictures are redrawn with Wuffs and stb_image_write: a preview is at most the size
    /// asked for, never enlarged, upright, JPEG unless see-through; anything else is nil.
    func testPreviewsAreSmallUprightAndKeepWhatIsSeeThrough() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pictures-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String, _ data: Data) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }
        // Red on the left, blue on the right; the right half see-through when asked.
        func picture(width: Int, height: Int, seeThrough: Bool = false) -> Pictures.Redrawn {
            var pixels = [UInt8]()
            for _ in 0..<height {
                for x in 0..<width { pixels += x < width / 2 ? [255, 0, 0, 255] : [0, 0, 255, seeThrough ? 0 : 255] }
            }
            return Pictures.Redrawn(pixels: pixels, width: width, height: height, opaque: !seeThrough)
        }
        func redrawn(_ data: Data?) throws -> Pictures.Redrawn {
            let url = try file("redrawn-\(UUID())", try XCTUnwrap(data))
            return try XCTUnwrap(Pictures.redrawn(url, pixels: 10_000))
        }
        func colour(_ picture: Pictures.Redrawn, x: Int, y: Int) -> [UInt8] {
            Array(picture.pixels[(y * picture.width + x) * 4..<(y * picture.width + x) * 4 + 4])
        }

        let photo = try file("photo.png", try XCTUnwrap(Pictures.encoded(picture(width: 300, height: 200), as: .png)))
        let preview = Pictures.preview(at: photo, pixels: 100)
        XCTAssertEqual(preview.flatMap(Pictures.mediaType(of:)), "image/jpeg")
        let small = try redrawn(preview)
        XCTAssertEqual([small.width, small.height], [100, 67])
        XCTAssertGreaterThan(colour(small, x: 10, y: 30)[0], 200, "red stays on the left")
        XCTAssertGreaterThan(colour(small, x: 90, y: 30)[2], 200, "blue stays on the right")

        let tiny = try file("tiny.png", try XCTUnwrap(Pictures.encoded(picture(width: 50, height: 30), as: .png)))
        XCTAssertEqual(try redrawn(Pictures.preview(at: tiny, pixels: 100)).width, 50, "a small picture is not enlarged")

        let clear = try file("clear.png", try XCTUnwrap(Pictures.encoded(picture(width: 300, height: 200, seeThrough: true), as: .png)))
        let clearPreview = Pictures.preview(at: clear, pixels: 100)
        XCTAssertEqual(clearPreview.flatMap(Pictures.mediaType(of:)), "image/png")
        XCTAssertEqual(colour(try redrawn(clearPreview), x: 90, y: 30)[3], 0, "what is see-through stays so")
        let face = try redrawn(Pictures.jpegThumbnail(at: clear, maxPixelSize: 100))
        XCTAssertEqual(colour(face, x: 90, y: 30).prefix(3).map { $0 > 240 }, [true, true, true], "a JPEG shows it on white")

        // Taken with the camera on its side: EXIF says to turn it a quarter clockwise, so the left comes to the top.
        let jpeg = try XCTUnwrap(Pictures.encoded(picture(width: 300, height: 200), as: .jpeg(90)))
        var tiff: [UInt8] = Array("MM".utf8) + [0, 42, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, 6, 0, 0, 0, 0, 0, 0]
        tiff = Array("Exif".utf8) + [0, 0] + tiff
        let sideways = Data(jpeg.prefix(2) + [0xFF, 0xE1, UInt8((tiff.count + 2) >> 8), UInt8((tiff.count + 2) & 0xFF)] + tiff + jpeg.dropFirst(2))
        XCTAssertEqual(Pictures.exifOrientation(of: sideways), 6)
        let upright = try redrawn(Pictures.preview(at: try file("sideways.jpg", sideways), pixels: 100))
        XCTAssertEqual([upright.width, upright.height], [67, 100])
        XCTAssertGreaterThan(colour(upright, x: 33, y: 10)[0], 200, "red on top")
        XCTAssertGreaterThan(colour(upright, x: 33, y: 90)[2], 200, "blue below")

        // Nothing for what is not a picture it redraws, a damaged one, or one too big to decode, told from its header.
        XCTAssertNil(Pictures.preview(at: try file("note.txt", Data("not a picture".utf8)), pixels: 100))
        XCTAssertNil(Pictures.preview(at: try file("photo.heic", Self.heic), pixels: 100))
        let png = try Data(contentsOf: photo)
        XCTAssertNil(Pictures.preview(at: try file("cut.png", png.prefix(png.count / 2)), pixels: 100))
        XCTAssertNil(Pictures.preview(at: try file("empty.png", Data()), pixels: 100))
        var header = Data(Array("IHDR".utf8) + [0, 0, 0x27, 0x10, 0, 0, 0x27, 0x10, 8, 6, 0, 0, 0])
        header = Data([0, 0, 0, 13]) + header + Self.bigEndian(Self.crc32(header))
        XCTAssertNil(Pictures.preview(at: try file("huge.png", png.prefix(8) + header + png.dropFirst(33)), pixels: 100),
                     "10,000 by 10,000, more than noodled decodes, is refused before it is decoded")
        XCTAssertNil(Pictures.redrawn(photo, pixels: 100, mostPixels: 300 * 200 - 1), "one pixel more than allowed is refused")
        XCTAssertNotNil(Pictures.redrawn(photo, pixels: 100, mostPixels: 300 * 200))
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }

    private static func bigEndian(_ value: UInt32) -> Data { Data([24, 16, 8, 0].map { UInt8(value >> $0 & 0xFF) }) }
    #endif
}
