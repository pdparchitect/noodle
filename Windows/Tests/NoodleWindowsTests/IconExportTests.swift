// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import Testing
@testable import NoodleWindowsApp

/// No system clipboard access: the PNG representation passes straight to the paste path.
struct IconExportTests {
    @Test func filenameFitsWindowsAndUsesTheBotName() {
        #expect(IconExport.filename("Theo") == "Theo.png")
        #expect(IconExport.filename(" A/B: C? ") == "A-B- C_.png")
        #expect(IconExport.filename("CON") == "_CON.png")
        #expect(IconExport.filename(" .hidden ") == "Icon.png")
        #expect(IconExport.filename(" ") == "Icon.png")
    }

    @Test func fullPictureIncludingCornersAndAlphaRoundTripsAsPNG() async throws {
        let image = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAACgAAAAeCAYAAABe3VzdAAAAO0lEQVR4nO3OMQ0AMAzAsPInvUklsDM7nBDwzPn4rUYAAtYIQMAaAQhYIwABawQgYI0ABKwRgIA14gG8JgUbZD8DkNQAAAAASUVORK5CYII="))
        let icon = try await IconExport.make(LinkBotDraft(name: "A", provider: "", avatarImageData: image))
        let png = try await icon.png()
        #expect(png.prefix(8) == Data([137, 80, 78, 71, 13, 10, 26, 10]))
        let again = try await IconExport.make(LinkBotDraft(name: "B", provider: "", avatarImageData: png))
        let dib = again.dib
        #expect(dib.count == 40 + 40 * 30 * 4)
        #expect(Array(dib[4..<12]) == [40, 0, 0, 0, 30, 0, 0, 0])
        #expect(Array(dib[40..<44]) == [0, 255, 0, 255])
        #expect(again.pixels.last == 0)
        #expect(Array(dib.suffix(4)) == [255, 255, 255, 255])
    }

    @Test func pastingTransparentPNGPreservesAlphaAndOnlyTheLegacyBitmapFlattensIt() async throws {
        // Half-transparent red at top left, opaque green at bottom right.
        let image = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAE0lEQVQI12P4z8DQwAAH/xn+AwAb/QN+v8axtwAAAABJRU5ErkJggg=="))
        let pasted = try await IconExport.pasted(image)
        #expect(pasted.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
        let icon = try await IconExport.make(LinkBotDraft(name: "A", provider: "", avatarImageData: pasted))
        #expect(Array(icon.pixels.prefix(8)) == [0, 0, 255, 128, 0, 0, 0, 0])
        #expect(Array(icon.dib.suffix(16)) == [
            255, 255, 255, 255, 0, 255, 0, 255,
            127, 127, 255, 255, 255, 255, 255, 255
        ])
    }

    @Test func symbolIsSquareAndPastesAsASmallerJPEG() async throws {
        let draft = LinkBotDraft(name: "A", provider: "", avatarSymbolName: "bolt.fill", avatarColorIndex: 0)
        let icon = try await IconExport.make(draft)
        let dib = icon.dib
        #expect(dib.count == 40 + 1024 * 1024 * 4)
        #expect(Array(icon.pixels.prefix(4)) == [255, 122, 0, 255])
        #expect(Array(icon.pixels.suffix(4)) == [230, 173, 50, 255])
        #expect(dib.range(of: Data(repeating: 255, count: 12)) != nil)
        let png = try await icon.png()
        let jpeg = try await IconExport.pasted(png)
        #expect(jpeg.starts(with: [0xFF, 0xD8]))
        #expect(jpeg.count <= BotEditor.pictureLimit)
        let result = try await IconExport.make(LinkBotDraft(name: "B", provider: "", avatarImageData: jpeg))
        #expect(result.dib.count == 40 + 512 * 512 * 4)
    }

    @Test func pasteRejectsInvalidBytesAndAnUnfetchedPhotoNeverExportsAsASymbol() async {
        await #expect(throws: (any Error).self) { try await IconExport.pasted(Data([1, 2, 3])) }
        var draft = LinkBotDraft(name: "A", provider: "")
        draft.avatarImageDigest = "pending"
        await #expect(throws: (any Error).self) { try await IconExport.make(draft) }
    }
}
