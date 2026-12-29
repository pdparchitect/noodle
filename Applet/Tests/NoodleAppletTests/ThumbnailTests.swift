// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import AppletCore
import SwiftUI
import XCTest

@testable import NoodleApplet

@MainActor final class ThumbnailTests: XCTestCase {
    private func image(width: Int, height: Int) -> NSImage {
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        image.unlockFocus()
        return image
    }
    /// Cards scroll past, so their pictures come ready to draw at the size a card shows, and a second look costs nothing.
    func testPicturesAreReadAtTheSizeOfACard() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        func save(_ width: Int, _ height: Int, _ modified: TimeInterval) throws -> CardPicture {
            let tiff = try XCTUnwrap(image(width: width, height: height).tiffRepresentation)
            try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: file.path)
            return try XCTUnwrap(CardPicture(file))
        }
        // A card is up to 400 by 160 points, and the picture fills it.
        let wide = try save(3200, 2000, 1)
        XCTAssertNil(wide.ready)
        let loaded = await wide.load()
        XCTAssertEqual(loaded.map { [$0.width, $0.height] }, [800, 500])
        XCTAssertTrue(wide.ready === loaded)
        let tall = await (try save(1600, 3200, 2)).load()
        XCTAssertEqual(tall.map { [$0.width, $0.height] }, [800, 1600], "Taken again, it is read again")
        let small = await (try save(120, 80, 3)).load()
        XCTAssertLessThanOrEqual(try XCTUnwrap(small).width, 240, "Never blown up")
        XCTAssertNil(CardPicture(file.appendingPathExtension("gone")))
    }
    /// A noodlet's picture and video are copied as files of its name, the picture as an image too.
    func testCopiesItsPictureAndVideo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "ThumbnailTests." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        let pasteboard = NSPasteboard(name: .init(suite))
        defer {
            pasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = botLibrary(root: root, defaults: defaults)
        try NoodletPackage.install(htmlNoodlet("Day/Night: 2"), to: library.documents.appendingPathComponent("Day.\(AppletBuildIdentity.current.fileExtension)"))
        library.scan()
        let entry = try XCTUnwrap(library.entries.first)
        let picture = library.thumbnail(of: entry), video = library.clip(of: entry.id)
        try FileManager.default.createDirectory(at: video.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2]).write(to: picture)
        try Data([3, 4]).write(to: video)
        func copied() throws -> (name: String, data: Data) {
            let url = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self])?.first as? URL)
            return (url.lastPathComponent, try Data(contentsOf: url))
        }

        // Quick Look shows both by its name, the video first, and copying one takes nothing from it.
        let shown = library.previews(of: entry)
        XCTAssertEqual(shown.map(\.lastPathComponent), ["Day-Night- 2.mp4", "Day-Night- 2.png"])

        library.copyPreview(picture, of: entry, to: pasteboard)
        XCTAssertEqual(try shown.map { try Data(contentsOf: $0) }, [Data([3, 4]), Data([1, 2])])
        XCTAssertEqual(try copied().name, "Day-Night- 2.png")
        XCTAssertEqual(try copied().data, Data([1, 2]))
        XCTAssertEqual(pasteboard.data(forType: .png), Data([1, 2]))

        library.copyPreview(video, of: entry, to: pasteboard)
        XCTAssertEqual(try copied().name, "Day-Night- 2.mp4")
        XCTAssertEqual(try copied().data, Data([3, 4]))
        XCTAssertNil(pasteboard.data(forType: .png))

        try FileManager.default.removeItem(at: video)
        XCTAssertEqual(library.previews(of: entry).map(\.pathExtension), ["png"])

        // One that has gone since the menu opened leaves the clipboard as it was.
        try FileManager.default.removeItem(at: picture)
        library.copyPreview(picture, of: entry, to: pasteboard)
        XCTAssertNotNil(library.error)
        XCTAssertNotNil(pasteboard.string(forType: .fileURL))
    }
    /// A card in the library grid gets the width of its column. An aspect-fill preview is wider
    /// than it is tall, and if that width reaches the card the card grows past its column and
    /// draws over its neighbours.
    func testAWidePreviewDoesNotWidenTheCard() {
        let host = NSHostingView(rootView: NoodletThumbnail(image: Image(nsImage: image(width: 1600, height: 900))))
        host.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(
            host.fittingSize.width, 160,
            "A 16:9 preview must not ask for the 284pt its height implies")
    }
}
