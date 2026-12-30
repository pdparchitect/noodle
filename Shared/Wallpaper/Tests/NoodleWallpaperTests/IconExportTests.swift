// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import XCTest
@testable import NoodleWallpaper

@MainActor final class IconExportTests: XCTestCase {
    private func picture(width: Int, height: Int) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<width { for y in 0..<height { bitmap.setColor(NSColor(deviceRed: 0, green: 1, blue: 0, alpha: 1), atX: x, y: y) } }
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    /// The corners a badge cuts off are in what leaves the app.
    func testAPictureLeavesWholeAndAtItsOwnSize() throws {
        let icon = IconAppearance(symbol: "globe", colour: 2, image: try picture(width: 40, height: 30))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(IconExport.png(icon, symbol: "sparkles"))))
        XCTAssertEqual([bitmap.pixelsWide, bitmap.pixelsHigh], [40, 30])
        XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB)).greenComponent, 1, accuracy: 0.05)
    }

    func testASymbolIsDrawnLargeOnItsColour() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(IconExport.png(IconAppearance(symbol: "circle.fill", colour: 0), symbol: "sparkles"))))
        XCTAssertEqual([bitmap.pixelsWide, bitmap.pixelsHigh], [1024, 1024])
        let corner = try XCTUnwrap(bitmap.colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB)), middle = try XCTUnwrap(bitmap.colorAt(x: 512, y: 512)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(corner.alphaComponent, 1, accuracy: 0.01)
        XCTAssertLessThan(corner.redComponent, 0.4)
        XCTAssertGreaterThan(middle.redComponent, 0.95)
    }

    func testACopiedIconCanBePastedAgain() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertNil(IconExport.picture(on: pasteboard))
        let png = try picture(width: 8, height: 8)
        IconExport.copy(png, to: pasteboard)
        XCTAssertEqual(IconExport.picture(on: pasteboard), png)
        XCTAssertNotNil(pasteboard.data(forType: .tiff))
        XCTAssertNoThrow(try IconImage.prepare(png, encoding: .jpeg(quality: 0.86)))
    }

    func testAFileIsNamedForItsBot() {
        XCTAssertEqual(IconExport.filename("Theo"), "Theo.png")
        XCTAssertEqual(IconExport.filename("A/B: C"), "A-B- C.png")
        XCTAssertEqual(IconExport.filename("  "), "Icon.png")
        XCTAssertEqual(IconExport.filename(".hidden"), "Icon.png")
    }
}
