// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodletFormat
import XCTest

@testable import NoodletRuntime

@MainActor final class IconTests: XCTestCase {
    private func manifest(_ title: String, symbol: String? = nil, color: String? = nil, style: NoodletManifest.IconStyle? = .plain) throws -> NoodletManifest {
        var fields = ["title": title, "runtime": "html", "entry": "index.html"]
        fields["symbol"] = symbol
        fields["color"] = color
        fields["iconStyle"] = style?.rawValue
        return try JSONDecoder().decode(NoodletManifest.self, from: JSONEncoder().encode(fields))
    }
    private func icon(_ manifest: NoodletManifest, package: URL? = nil) throws -> NSBitmapImageRep {
        NSBitmapImageRep(cgImage: try XCTUnwrap(NoodletIcon.image(manifest, package: package, pixels: 128)))
    }
    /// The colour down the left edge, clear of the mark.
    private func edge(_ icon: NSBitmapImageRep) throws -> NSColor {
        try XCTUnwrap(icon.colorAt(x: 8, y: 64)?.usingColorSpace(.sRGB))
    }

    /// The share of pixels that look different: two renders of one icon are not the same to the last bit.
    private func difference(_ one: NSBitmapImageRep, _ other: NSBitmapImageRep) -> Double {
        var changed = 0, all = 0
        for x in stride(from: 0, to: 128, by: 2) {
            for y in stride(from: 0, to: 128, by: 2) {
                guard let a = one.colorAt(x: x, y: y), let b = other.colorAt(x: x, y: y) else { continue }
                all += 1
                if max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent)) > 0.1 { changed += 1 }
            }
        }
        return Double(changed) / Double(all)
    }

    func testTheManifestTakesOnlyAHexColour() throws {
        XCTAssertEqual(try manifest("Doom", color: "#a01010").color, "#a01010")
        XCTAssertNil(try manifest("Doom").color)
        XCTAssertThrowsError(try manifest("Doom", color: "red; }")) {
            XCTAssertEqual($0.localizedDescription, "Unknown color red; }. Use a hex colour such as #1d1d1f.")
        }
        let kept = try JSONDecoder().decode(NoodletManifest.self, from: JSONEncoder().encode(manifest("Doom", color: "#a11")))
        XCTAssertEqual(kept.color, "#a11")
    }

    func testAnIconHasItsNoodletsColourElseASteadyOne() throws {
        let red = try edge(icon(manifest("Doom", symbol: "flame.fill", color: "#d01010")))
        XCTAssertGreaterThan(red.redComponent, red.blueComponent + 0.4)
        let short = try edge(icon(manifest("Doom", symbol: "flame.fill", color: "#11d")))
        XCTAssertGreaterThan(short.blueComponent, short.redComponent + 0.4)
        XCTAssertLessThan(difference(try icon(manifest("Doom")), try icon(manifest("Doom"))), 0.01)
        let colours = Set(try ["Doom", "Chess", "Notes", "Matinee", "Snowball", "Quake"].map { try edge(icon(manifest($0))).description })
        XCTAssertGreaterThan(colours.count, 2)
    }

    func testASymbolSitsInTheMiddle() throws {
        for symbol in ["film", "timer", "keyboard"] {
            let icon = NSBitmapImageRep(cgImage: try XCTUnwrap(NoodletIcon.image(manifest("Matinee", symbol: symbol, color: "#203040"), package: nil, pixels: 512)))
            var columns: [Int] = [], rows: [Int] = []
            for x in 60..<452 {
                for y in 60..<452 where (icon.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0) > 0.7 {
                    columns.append(x)
                    rows.append(y)
                }
            }
            XCTAssertEqual(Double(try XCTUnwrap(columns.min()) + XCTUnwrap(columns.max())) / 2, 255.5, accuracy: 1.5, symbol)
            XCTAssertEqual(Double(try XCTUnwrap(rows.min()) + XCTUnwrap(rows.max())) / 2, 255.5, accuracy: 1.5, symbol)
        }
    }

    /// A symbol this system does not have shows the title's first letter, never an empty square.
    func testAnIconAlwaysHasAMark() throws {
        let letter = try icon(manifest("Matinee"))
        XCTAssertGreaterThan(difference(letter, try icon(manifest("Matinee", symbol: "film"))), 0.03)
        XCTAssertLessThan(difference(letter, try icon(manifest("Matinee", symbol: "no.such.symbol"))), 0.01)
        for title in ["Matinee", "…"] {
            let icon = try icon(manifest(title, color: "#d01010"))
            let marked = (32..<96).contains { at in (icon.colorAt(x: at, y: at)?.usingColorSpace(.sRGB)?.greenComponent ?? 0) > 0.9 }
            XCTAssertTrue(marked, title)
        }
    }

    func testANoodletsOwnIconIsUsedInstead() throws {
        let package = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: package) }
        let drawn = NSImage(size: NSSize(width: 900, height: 600), flipped: false) { NSColor.green.setFill(); $0.fill(); return true }
        let file = package.appendingPathComponent("icon.png")
        try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(drawn.tiffRepresentation))?.representation(using: .png, properties: [:])).write(to: file)
        let own = try icon(manifest("Doom", symbol: "flame.fill", color: "#d01010"), package: package)
        XCTAssertGreaterThan(try edge(own).greenComponent, try edge(own).redComponent + 0.4)
        XCTAssertEqual(own.colorAt(x: 0, y: 0)?.alphaComponent ?? 1, 0, accuracy: 0.05, "Its corners are not rounded.")
        // A damaged one falls back to the drawn icon.
        try Data("not a picture".utf8).write(to: file)
        XCTAssertGreaterThan(try edge(icon(manifest("Doom", color: "#d01010"), package: package)).redComponent, 0.6)
    }

    func testTheManifestTakesOnlyAKnownStyle() throws {
        XCTAssertNil(try manifest("Doom", style: nil).iconStyle)
        for style in NoodletManifest.IconStyle.allCases {
            let kept = try JSONDecoder().decode(NoodletManifest.self, from: JSONEncoder().encode(manifest("Doom", style: style)))
            XCTAssertEqual(kept.iconStyle, style)
        }
        XCTAssertThrowsError(try JSONDecoder().decode(NoodletManifest.self, from: Data(#"{"title":"Doom","runtime":"html","entry":"index.html","iconStyle":"neon"}"#.utf8))) {
            XCTAssertEqual($0.localizedDescription, "Unknown iconStyle neon. Use plain, pattern, toy or poster.")
        }
    }

    func testEachStyleLooksDifferentAndStaysTheSame() throws {
        let styles = NoodletManifest.IconStyle.allCases
        for (index, style) in styles.enumerated() {
            let drawn = try icon(manifest("Doom", symbol: "flame.fill", style: style))
            XCTAssertLessThan(difference(drawn, try icon(manifest("Doom", symbol: "flame.fill", style: style))), 0.01, style.rawValue)
            for other in styles[(index + 1)...] {
                XCTAssertGreaterThan(difference(drawn, try icon(manifest("Doom", symbol: "flame.fill", style: other))), 0.2, "\(style) \(other)")
            }
        }
    }

    /// A noodlet that names no style has a pattern or a poster, and always the same one.
    func testATitleChoosesTheStyle() throws {
        var chosen = Set<NoodletManifest.IconStyle>()
        for title in ["Doom", "Chess", "Notes", "Matinee", "Snowball", "Quake", "Backdrop", "Orbit Hop"] {
            let drawn = try icon(manifest(title, style: nil))
            let same = try NoodletManifest.IconStyle.allCases.filter { difference(drawn, try icon(manifest(title, style: $0))) < 0.01 }
            XCTAssertEqual(same.count, 1, title)
            chosen.formUnion(same)
        }
        XCTAssertEqual(chosen, [.pattern, .poster])
    }

    /// Whatever colour a noodlet has, its mark can be told from what is behind it.
    func testAMarkShowsOnEveryColour() throws {
        for style in NoodletManifest.IconStyle.allCases {
            for color in ["#000000", "#ffffff", "#ffe600", "#808080", "#1d1d1f"] {
                let marked = try icon(manifest("I", symbol: "circle.fill", color: color, style: style))
                let other = try icon(manifest("I", symbol: "minus", color: color, style: style))
                XCTAssertGreaterThan(difference(marked, other), 0.08, "\(style) \(color)")
            }
        }
    }

    /// Whatever keeps an icon knows by this when to draw it again.
    func testTheFingerprintFollowsWhatTheIconIsDrawnFrom() throws {
        let package = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: package) }
        let doom = try manifest("Doom", symbol: "flame", color: "#d01010", style: .toy)
        let first = NoodletIcon.fingerprint(doom, package: package)
        XCTAssertEqual(NoodletIcon.fingerprint(doom, package: package), first)
        for other in [try manifest("Quake", symbol: "flame", color: "#d01010", style: .toy), try manifest("Doom", symbol: "bolt", color: "#d01010", style: .toy),
                      try manifest("Doom", symbol: "flame", color: "#d01011", style: .toy), try manifest("Doom", symbol: "flame", color: "#d01010", style: .poster)] {
            XCTAssertNotEqual(NoodletIcon.fingerprint(other, package: package), first)
        }
        try Data("picture".utf8).write(to: package.appendingPathComponent("icon.png"))
        XCTAssertNotEqual(NoodletIcon.fingerprint(doom, package: package), first)
    }
}
