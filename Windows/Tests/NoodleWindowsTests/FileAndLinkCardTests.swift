import Foundation
import NoodlePatch
import Testing
@testable import NoodleWindowsApp

/// The cards under a message: the page it links to, a file's thumbnail, and which files open in Noodle's own viewer.
@MainActor struct FileAndLinkCardTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("cards-\(UUID().uuidString)", isDirectory: true)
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

    /// Windows makes the thumbnail of a picture itself; a file it has only an icon for has none.
    @Test func aFileHasTheThumbnailExplorerShows() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wallpaper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#)
            .appendingPathComponent("Web/Wallpaper/Windows/img0.jpg")
        if FileManager.default.fileExists(atPath: wallpaper.path) {
            let picture = folder.appendingPathComponent("a.jpg")
            try FileManager.default.copyItem(at: wallpaper, to: picture)
            let made = try #require(await FileThumbnail.picture(of: picture, id: UUID()))
            #expect(try Data(contentsOf: made).starts(with: [0x89, 0x50, 0x4E, 0x47]))
        }
        let unknown = folder.appendingPathComponent("a.noodleunknown")
        try Data("nothing".utf8).write(to: unknown)
        #expect(await FileThumbnail.picture(of: unknown, id: UUID()) == nil)
    }

    @Test func patchesAreReviewedAndOtherFilesAreNot() {
        func file(_ name: String, _ type: String = "application/octet-stream") -> ShownAttachment {
            ShownAttachment(id: UUID(), message: UUID(), filename: name, mediaType: type, byteCount: 1, url: nil, title: nil)
        }
        #expect(FileViewer.isPatch(file("change.patch")))
        #expect(FileViewer.isPatch(file("change", "text/x-diff")))
        #expect(!FileViewer.isPatch(file("notes.md")))
    }
}
