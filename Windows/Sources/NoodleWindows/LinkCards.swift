import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HubWire
import NoodleCore
import WinUI

/// The card of a web page a message links to: its picture, title and site, in the row of a Teams link preview. Its size
/// never changes, so the conversation does not move as pages load.
@MainActor enum LinkCard {
    /// The first page anyone on the web may open that the words link to, leaving out code; nil when `attached` has it.
    static func url(in body: String, attached: [URL]) -> URL? {
        for line in MarkdownLine.lines(of: body) {
            let text: String
            switch line {
            case .heading(let words), .bullet(_, let words), .numbered(_, _, let words), .quote(let words), .text(let words): text = words
            case .blank, .code, .rule: continue
            }
            for piece in InlineMarkdown.runs(text) where !piece.code {
                let written = piece.link ?? address(in: piece.text)
                guard let link = written.flatMap(URL.init(string:)).flatMap({ MessageLink.publicWebURL(from: $0) }) else { continue }
                return attached.contains { MessageLink.publicWebURL(from: $0) == link } ? nil : link
            }
        }
        return nil
    }

    /// The first web address written out in the words, without the punctuation after it.
    private static func address(in text: String) -> String? {
        guard let start = text.range(of: #"https?://"#, options: [.regularExpression, .caseInsensitive])?.lowerBound else { return nil }
        var address = text[start...].prefix { !$0.isWhitespace && !"<>\"“”".contains($0) }
        while let last = address.last, ".,;:!?'’*_".contains(last) || (last == ")" && !address.contains("(")) || (last == "]" && !address.contains("[")) {
            address.removeLast()
        }
        return String(address)
    }

    static func element(_ url: URL) -> FrameworkElement {
        let host = url.host ?? url.absoluteString
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let card = Xaml.load("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" HorizontalAlignment="Left" Width="380" Height="88" Padding="0"
                CornerRadius="8" HorizontalContentAlignment="Stretch" VerticalContentAlignment="Stretch"
                ToolTipService.ToolTip="\(MessageText.escaped(url.absoluteString))">
          <Grid ColumnSpacing="12">
            <Grid.ColumnDefinitions><ColumnDefinition Width="116"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
            <Grid x:Name="Picture" Background="{ThemeResource SubtleFillColorSecondaryBrush}">
              <FontIcon Glyph="&#xE71B;" FontSize="22" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            </Grid>
            <StackPanel Grid.Column="1" VerticalAlignment="Center" Spacing="2" Margin="0,0,12,0">
              <TextBlock x:Name="Title" Text="\(MessageText.escaped(site))" Style="{StaticResource BodyStrongTextBlockStyle}" TextWrapping="Wrap" MaxLines="2"
                         TextTrimming="CharacterEllipsis"/>
              <TextBlock Text="\(MessageText.escaped(site))" Style="{StaticResource CaptionTextBlockStyle}" TextTrimming="CharacterEllipsis"
                         Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            </StackPanel>
          </Grid>
        </Button>
        """) as! Button
        try? AutomationProperties.setName(card, "Open link: \(site)")
        card.click.addHandler { _, _ in Browser.open(url) }
        func show(_ page: LinkPreviews.Page) {
            if let title = page.title {
                (Xaml.find(card, "Title") as TextBlock).text = title
                try? AutomationProperties.setName(card, "Open link: \(title)")
            }
            // In a Grid, as Image has no Swift projection.
            guard let picture = page.picture, let image = (try? XamlReader.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
              <Image Stretch="UniformToFill" HorizontalAlignment="Center" VerticalAlignment="Center">
                <Image.Source><BitmapImage UriSource="\(MessageText.escaped(picture.absoluteString))" DecodePixelWidth="348"/></Image.Source>
              </Image>
            </Grid>
            """)) as? Grid else { return }
            let holder: Grid = Xaml.find(card, "Picture")
            holder.children.clear()
            holder.children.append(image)
        }
        if let page = LinkPreviews.shared.kept(url) { show(page) } else {
            Task { @MainActor in show(await LinkPreviews.shared.page(url)) }
        }
        return card
    }
}

/// Pages' titles and pictures for their cards, kept on this PC for a week, as the Mac keeps them. One that could not be
/// fetched is remembered as such until Noodle starts again.
@MainActor final class LinkPreviews {
    struct Page: Equatable {
        var title: String?
        var picture: URL?
    }

    private struct Saved: Codable {
        var address: URL
        var title: String?
        var hasPicture: Bool
        var savedAt: Date
    }

    static let shared = LinkPreviews(folder: HubSource.folder.appendingPathComponent("Link Previews", isDirectory: true))
    static let lifetime: TimeInterval = 7 * 86_400
    private let folder: URL
    private let fetch: @Sendable (URL, Int) async -> (data: Data, address: URL, type: String)?
    private var pages: [URL: Page] = [:]
    private var loading: [URL: Task<Page, Never>] = [:]
    /// A few pages at a time, so a conversation full of links does not start them all.
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var running = 0

    /// `fetch` answers what is at an address, at most so many bytes of it, where it came from and its kind.
    init(folder: URL, fetch: @escaping @Sendable (URL, Int) async -> (data: Data, address: URL, type: String)? = LinkFetch.get) {
        self.folder = folder
        self.fetch = fetch
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if Date().timeIntervalSince(date) >= Self.lifetime { try? FileManager.default.removeItem(at: file) }
        }
    }

    private func file(_ url: URL, _ suffix: String) -> URL {
        folder.appendingPathComponent(CardPicture.name(for: Data(url.absoluteString.utf8)) + suffix)
    }

    func kept(_ url: URL) -> Page? {
        if let page = pages[url] { return page }
        guard let data = try? Data(contentsOf: file(url, ".json")), let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.address == url,
              Date().timeIntervalSince(saved.savedAt) < Self.lifetime else { return nil }
        let page = Page(title: saved.title, picture: saved.hasPicture ? file(url, ".img") : nil)
        pages[url] = page
        return page
    }

    func page(_ url: URL) async -> Page {
        if let page = kept(url) { return page }
        if let running = loading[url] { return await running.value }
        let task = Task { @MainActor in await self.load(url) }
        loading[url] = task
        let page = await task.value
        loading[url] = nil
        pages[url] = page
        return page
    }

    private func load(_ url: URL) async -> Page {
        if running >= 4 { await withCheckedContinuation { waiting.append($0) } } else { running += 1 }
        defer { if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() } }
        guard let page = await fetch(url, 1 << 20) else { return Page() }
        var card = PageCard(html: "", at: page.address), picture: Data?
        if page.type.hasPrefix("text/html") || page.type.hasPrefix("application/xhtml") {
            card = PageCard(html: String(decoding: page.data, as: UTF8.self), at: page.address)
            if let address = card.picture, let image = await fetch(address, 8 << 20), Self.isPicture(image.type) { picture = image.data }
        } else if Self.isPicture(page.type), page.data.count < 1 << 20 {
            picture = page.data
        }
        var shown = Page(title: card.title)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let picture {
                try AtomicFile.write(picture, to: file(url, ".img"))
                shown.picture = file(url, ".img")
            }
            try AtomicFile.write(JSONEncoder().encode(Saved(address: url, title: shown.title, hasPicture: shown.picture != nil, savedAt: Date())), to: file(url, ".json"))
        } catch {
            NoodleApp.log.warning("A link's card was not kept: \(error.localizedDescription, privacy: .public)")
        }
        return shown
    }

    /// What Windows draws; not a vector picture.
    private static func isPicture(_ type: String) -> Bool { type.hasPrefix("image/") && !type.contains("svg") }
}

/// Gets a page or picture from the open web, with no cookies kept or sent, following only to addresses anyone may fetch.
enum LinkFetch {
    @Sendable static func get(_ url: URL, limit: Int) async -> (data: Data, address: URL, type: String)? {
        await withCheckedContinuation { answer in
            let request = Request(limit: limit) { answer.resume(returning: $0) }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 10
            configuration.timeoutIntervalForResource = 10
            configuration.httpShouldSetCookies = false
            configuration.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (compatible; link preview)", "Accept": "text/html,image/*;q=0.9"]
            let session = URLSession(configuration: configuration, delegate: request, delegateQueue: nil)
            session.dataTask(with: url).resume()
            session.finishTasksAndInvalidate()
        }
    }

    /// One request; the session calls it on one queue, never at once.
    private final class Request: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let limit: Int
        private let done: ((data: Data, address: URL, type: String)?) -> Void
        private var data = Data()
        private var isWhole = false

        init(limit: Int, done: @escaping ((data: Data, address: URL, type: String)?) -> Void) {
            self.limit = limit
            self.done = done
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url.flatMap { MessageLink.publicWebURL(from: $0) } == nil ? nil : request)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            self.data.append(data)
            // A page's tags come first: what fits is enough.
            if self.data.count >= limit { isWhole = true; dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard error == nil || isWhole, let response = task.response as? HTTPURLResponse, response.statusCode == 200,
                  let address = response.url else { return done(nil) }
            done((data.prefix(limit), address, response.mimeType?.lowercased() ?? ""))
        }
    }
}
