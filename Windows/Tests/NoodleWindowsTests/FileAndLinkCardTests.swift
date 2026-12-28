// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodlePatch
import Testing
import UWP
import WindowsFoundation
@testable import NoodleWindowsApp

/// The cards under a message: the page it links to, a file's thumbnail, and which files open in Noodle's own viewer.
@MainActor struct FileAndLinkCardTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("cards-\(Foundation.UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The first link anyone may open has a card, as on the Mac: not one in code, on this network, or attached already.
    @Test func aMessagesFirstPublicLinkHasACard() {
        #expect(LinkCard.url(in: "See [the page](https://example.com/a#top) and https://example.org", attached: [])?.absoluteString == "https://example.com/a")
        #expect(LinkCard.url(in: "Run `https://example.com/code` or\n```\nhttps://example.com/block\n```\nat http://192.168.0.2/x", attached: []) == nil)
        #expect(LinkCard.url(in: "https://example.com/a", attached: [URL(string: "https://example.com/a#part")!]) == nil)
        #expect(LinkCard.url(in: "It is here (https://example.com/a). Read it!", attached: [])?.absoluteString == "https://example.com/a")
        #expect(LinkCard.url(in: "- https://example.com/a_(b)?c=1&d=2, then", attached: [])?.absoluteString == "https://example.com/a_(b)?c=1&d=2")
        #expect(LinkCard.url(in: "Nothing here", attached: []) == nil)
    }

    /// A page is fetched once and kept with its picture for later launches; one that fails is not asked for again.
    @Test func aPagesCardIsFetchedOnceAndKept() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        final class Asked: @unchecked Sendable { var urls: [String] = [] }
        let asked = Asked()
        let fetch: @Sendable (URL, Int) async -> (data: Data, address: URL, type: String)? = { url, _ in
            asked.urls.append(url.absoluteString)
            switch url.path {
            case "/page": return (Data(#"<meta property="og:title" content="A page"><meta property="og:image" content="/p.png">"#.utf8), url, "text/html")
            case "/p.png": return (Data("picture".utf8), url, "image/png")
            default: return nil
            }
        }
        let page = URL(string: "https://example.com/page")!, missing = URL(string: "https://example.com/missing")!
        let previews = LinkPreviews(folder: folder, fetch: fetch)
        let shown = await previews.page(page)
        #expect(shown.title == "A page")
        #expect(try Data(contentsOf: #require(shown.picture)) == Data("picture".utf8))
        #expect(await previews.page(missing) == LinkPreviews.Page())
        #expect(await previews.page(missing) == LinkPreviews.Page())
        #expect(asked.urls == [page.absoluteString, "https://example.com/p.png", missing.absoluteString])

        let later = LinkPreviews(folder: folder, fetch: fetch)
        #expect(later.kept(page) == shown)
        #expect(asked.urls.count == 3)
    }

    /// While nothing answers, as offline, a card shows bare and its page is asked for again the next time; a page whose
    /// picture nothing answered for keeps its title meanwhile.
    @Test func aPageNobodyAnsweredForIsAskedForAgain() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        final class Network: @unchecked Sendable { var isUp = false, hasPictures = false }
        let network = Network(), page = URL(string: "https://example.com/page")!
        let previews = LinkPreviews(folder: folder) { url, _ in
            guard network.isUp, url == page || network.hasPictures else { throw URLError(.notConnectedToInternet) }
            return url == page ? (Data(#"<title>A page</title><meta property="og:image" content="/p.png">"#.utf8), url, "text/html")
                : (Data("picture".utf8), url, "image/png")
        }
        #expect(await previews.page(page) == LinkPreviews.Page())
        network.isUp = true
        #expect(await previews.page(page) == LinkPreviews.Page(title: "A page"))
        #expect(previews.kept(page) == nil)
        network.hasPictures = true
        #expect(await previews.page(page).picture != nil)
        #expect(previews.kept(page)?.title == "A page")
    }

    /// An address made to be slow to trim does not hold up the conversation it is in.
    @Test func aHostileAddressIsReadInAMoment() {
        let start = ContinuousClock.now
        #expect(LinkCard.url(in: "https://example.com/" + String(repeating: ")", count: 200_000), attached: [])?.absoluteString == "https://example.com/")
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    /// Thumbnails of earlier launches, which may be of files gone since, are deleted; this launch's stay.
    @Test func earlierThumbnailsAreCleared() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let earlier = base.appendingPathComponent("earlier", isDirectory: true), now = base.appendingPathComponent("now", isDirectory: true)
        for folder in [earlier, now] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("picture".utf8).write(to: folder.appendingPathComponent("a.png"))
        }
        try Data("picture".utf8).write(to: base.appendingPathComponent("loose.png"))
        FileThumbnail.clear(base, keeping: now)
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.path) == ["now"])
        #expect(FileManager.default.fileExists(atPath: now.appendingPathComponent("a.png").path))
    }

    /// Windows makes the thumbnail of a picture itself; a file it has only an icon for has none.
    @Test func aFileHasTheThumbnailExplorerShows() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wallpaper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#)
            .appendingPathComponent("Web/Wallpaper/Windows/img0.jpg")
        if FileManager.default.fileExists(atPath: wallpaper.path) {
            let picture = folder.appendingPathComponent("a.jpg")
            let id = Foundation.UUID()
            // The file is unavailable at first. The same attachment must recover once it arrives.
            #expect(await FileThumbnail.picture(of: picture, id: id) == nil)
            try FileManager.default.copyItem(at: wallpaper, to: picture)
            let expectsImage = try await Self.windowsHasImage(for: picture)
            let result = await FileThumbnail.picture(of: picture, id: id)
            if expectsImage {
                let made = try #require(result)
                #expect(try Data(contentsOf: made).starts(with: [0x89, 0x50, 0x4E, 0x47]))
            } else {
                #expect(result == nil)
            }
        } else {
            print("Windows thumbnail check: img0.jpg is absent")
        }
        let unknown = folder.appendingPathComponent("a.noodleunknown")
        try Data("nothing".utf8).write(to: unknown)
        #expect(await FileThumbnail.picture(of: unknown, id: Foundation.UUID()) == nil)
    }

    private nonisolated static func windowsHasImage(for picture: URL) async throws -> Bool {
        let path = picture.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? picture.path
        let input = try #require(try await StorageFile.getFileFromPathAsync(path).get())
        guard let thumbnail = try await input.getThumbnailAsync(.singleItem, 560).get() else {
            print("Windows returned no thumbnail for the wallpaper copy")
            return false
        }
        defer { try? thumbnail.close() }
        let image = thumbnail.type == .image
        print("Windows wallpaper thumbnail: \(image ? "image" : "icon") (\(thumbnail.type))")
        return image
    }

    @Test func patchesAreReviewedAndOtherFilesAreNot() {
        func file(_ name: String, _ type: String = "application/octet-stream") -> ShownAttachment {
            ShownAttachment(id: Foundation.UUID(), message: Foundation.UUID(), filename: name, mediaType: type, byteCount: 1, url: nil, title: nil)
        }
        #expect(FileViewer.isPatch(file("change.patch")))
        #expect(FileViewer.isPatch(file("change", "text/x-diff")))
        #expect(!FileViewer.isPatch(file("notes.md")))
    }
}
