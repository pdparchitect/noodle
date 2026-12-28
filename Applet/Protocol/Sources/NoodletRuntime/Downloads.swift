// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletFormat
import WebKit

/// What a noodlet's page may do with a navigation it starts. The privileged page stays on its
/// package; saving a file and following a web link are left to the person, who picks where the
/// file goes or sees the link open in their browser. A frame inside the page may also show a site
/// the manifest embeds, such as a video player; the bridge never answers a frame.
public enum NoodletNavigation: Equatable, Sendable {
    /// Load it in the page: the package's own files and about:blank, and in a frame a site it embeds.
    case allow
    /// Save it as a file the person chooses: `<a download>` to a package file, a blob or a data URL.
    case download
    /// Show it in the person's browser: a web link followed from the main page.
    case openExternally
    case cancel

    /// `mainFrame` is whether the main page started it; `inFrame`, whether it loads into a frame
    /// inside the page rather than the page itself or a new window. Each step of a redirect is
    /// asked again, so a listed site cannot bring an unlisted one into its frame. `sourceScheme`
    /// is the protocol of the starting frame's security origin, nil when WebKit names no frame.
    public static func decide(_ url: URL, shouldPerformDownload: Bool, linkActivated: Bool,
                              mainFrame: Bool, sourceScheme: String?, inFrame: Bool = false,
                              embeds: [String]? = nil) -> NoodletNavigation {
        let scheme = url.scheme?.lowercased() ?? ""
        let local = NoodletPackageScheme.contains(url)
        let blank = url.absoluteString == "about:blank"
        // Only the package saves files, moves the page or frames its own pages, which share the
        // page's origin; an embedded site's frame does none of it, even after a click inside it.
        let fromPackage = NoodletPackageScheme.isOrigin(sourceScheme)
        if shouldPerformDownload { return fromPackage && (local || scheme == "blob" || scheme == "data") ? .download : .cancel }
        if inFrame {
            if blank || (local && fromPackage) || NoodletManifest.mayEmbed(url, in: embeds ?? []) { return .allow }
        } else if (blank || local) && (mainFrame || fromPackage) {
            return .allow
        }
        if scheme == "http" || scheme == "https", linkActivated, mainFrame { return .openExternally }
        return .cancel
    }

    /// What becomes of a response to a navigation `decide` allowed: what WebKit cannot show, or
    /// is sent as an attachment, is saved rather than shown. Only the package's own files are: an
    /// embedded site never brings up a save panel.
    public static func respond(to url: URL?, canShow: Bool, disposition: String) -> NoodletNavigation {
        let attachment = disposition.lowercased().hasPrefix("attachment")
        if canShow && !attachment { return .allow }
        return url.map(NoodletPackageScheme.contains) == true ? .download : .cancel
    }
}

/// Saves what a page downloads where the person chooses. WebKit writes each download to a private
/// staging file; once it finishes, the file goes to the place picked in the save panel (on iOS,
/// the document picker), so nothing reaches the person's folders without their say.
@MainActor final class NoodletDownloads: NSObject, WKDownloadDelegate {
    private struct Item {
        let download: WKDownload
        var staged: URL?
        var destination: URL?
    }

    private weak var web: WKWebView?
    private let log: (String, String) -> Void
    private var items: [ObjectIdentifier: Item] = [:]

    init(web: WKWebView, log: @escaping (String, String) -> Void) {
        self.web = web
        self.log = log
    }

    /// Remembers the name the last link clicked gives what it downloads, for `name(of:in:of:)`.
    static let linkNames = """
        addEventListener('click', event => {
          const link = event.target instanceof Element && event.target.closest('a[download]');
          if (link) window.noodleDownload = [link.href, link.download];
        }, true);
        """

    /// The name the page gives what `url` downloads: its link's, else the file's own.
    static func name(of url: URL, in frame: WKFrameInfo?, of web: WKWebView) async -> String {
        let link = try? await web.callAsyncJavaScript(
            "const link = window.noodleDownload; return link && link[0] === url ? link[1] : ''",
            arguments: ["url": url.absoluteString], in: frame, contentWorld: .defaultClient) as? String
        return link.flatMap { $0.isEmpty ? nil : $0 } ?? url.lastPathComponent
    }

    /// Saves a file of the package where the person chooses. WebKit downloads outside the page,
    /// where the package is out of reach, so the app copies it.
    func save(_ relative: String, in root: URL, named name: String) {
        Task { @MainActor [weak self] in
            do {
                let staged = try NoodletFiles.stagingURL(named: name)
                defer { Self.discard(staged) }
                let source = try NoodletPath.open(relative, in: root)
                try (try source.readToEnd() ?? Data()).write(to: staged)
                #if os(macOS)
                guard let web = self?.web, let destination = try await NoodletFiles.chooseDestination(named: name, over: web)
                else { return }
                try NoodletFiles.export(staged, to: destination)
                #else
                guard let web = self?.web, try await NoodletFiles.export(staged, over: web) else { return }
                #endif
                self?.log("files", "Saved \(staged.lastPathComponent).")
            } catch {
                self?.log("files", "\(name) could not be saved: \(error.localizedDescription)")
            }
        }
    }

    func receive(_ download: WKDownload) {
        items[ObjectIdentifier(download)] = Item(download: download)
        download.delegate = self
    }

    /// Ends every download still running, with the noodlet.
    func cancelAll() {
        let running = items.values
        items.removeAll()
        for item in running {
            item.download.cancel { _ in }
            if let staged = item.staged { Self.discard(staged) }
        }
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        let key = ObjectIdentifier(download)
        guard let web, items[key] != nil else { return nil }
        do {
            #if os(macOS)
            guard let destination = try await NoodletFiles.chooseDestination(named: suggestedFilename, over: web) else {
                items.removeValue(forKey: key)
                return nil
            }
            #else
            // The document picker asks where it goes once the file is complete.
            let destination: URL? = nil
            #endif
            guard items[key] != nil else { return nil }
            let staged = try NoodletFiles.stagingURL(named: suggestedFilename)
            items[key]?.staged = staged
            items[key]?.destination = destination
            return staged
        } catch {
            items.removeValue(forKey: key)
            log("files", error.localizedDescription)
            return nil
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = items.removeValue(forKey: ObjectIdentifier(download)), let staged = item.staged else { return }
        Task { @MainActor [weak self] in
            defer { Self.discard(staged) }
            do {
                #if os(macOS)
                guard let destination = item.destination else { return }
                try NoodletFiles.export(staged, to: destination)
                #else
                guard let web = self?.web, try await NoodletFiles.export(staged, over: web) else { return }
                #endif
                self?.log("files", "Saved \(staged.lastPathComponent).")
            } catch {
                self?.log("files", "The download could not be saved: \(error.localizedDescription)")
            }
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let item = items.removeValue(forKey: ObjectIdentifier(download))
        if let staged = item?.staged { Self.discard(staged) }
        log("files", "The download failed: \(error.localizedDescription)")
    }

    private static func discard(_ staged: URL) {
        try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
    }
}
