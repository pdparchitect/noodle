// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletFormat
import Surface
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The file dialogs a page's standard downloads, file inputs and links open, over the window it is
/// shown in, and only one the person can see.
@MainActor public enum NoodletFiles {
    /// A download's suggested name as a plain file name, never a path.
    nonisolated static func safeName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty path would name the current directory.
        guard !trimmed.isEmpty else { return "download" }
        let last = URL(fileURLWithPath: trimmed).lastPathComponent
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return last.isEmpty || last == "/" || last.hasPrefix(".") ? "download" : last
    }

    /// A private file WebKit writes a download to before it reaches the person's folders.
    nonisolated static func stagingURL(named name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("NoodletDownloads", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(safeName(name))
    }

    static func canConfirmLink(_ request: URLRequest) -> Bool {
        guard let url = request.url, let host = url.host, !host.isEmpty,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil else { return false }
        return request.httpMethod == "GET"
    }

    /// A click opens one address in the browser. It never grants the page Internet access.
    static func confirmLink(_ url: URL, over web: WKWebView, answer: @escaping @MainActor (Bool) -> Void) -> (() -> Void)? {
        let title = "Open this link outside the noodlet?"
        let detail = "The site will receive this address. This won’t change the noodlet’s Internet permission.\n\n" + url.absoluteString
        #if os(macOS)
        guard let window = seenWindow(of: web), window.attachedSheet == nil else { return nil }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open Link")
        alert.beginSheetModal(for: window) { response in answer(response == .alertSecondButtonReturn) }
        return { alert.window.sheetParent?.endSheet(alert.window, returnCode: .cancel) }
        #else
        guard let window = web.window, window.windowScene?.activationState == .foregroundActive,
              var top = window.rootViewController else { return nil }
        while let next = top.presentedViewController { top = next }
        guard !(top is UIAlertController), !top.isBeingDismissed else { return nil }
        let alert = UIAlertController(title: title, message: detail, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in answer(false) })
        alert.addAction(UIAlertAction(title: "Open Link", style: .default) { _ in answer(true) })
        top.present(alert, animated: true)
        return { alert.dismiss(animated: false) }
        #endif
    }

    /// Opens a web link in the person's browser, only while they can see the noodlet.
    static func openExternally(_ url: URL, over web: WKWebView) -> Bool {
        #if os(macOS)
        guard seenWindow(of: web) != nil else { return false }
        return NSWorkspace.shared.open(url)
        #else
        guard let scene = web.window?.windowScene else { return false }
        scene.open(url, options: nil)
        return true
        #endif
    }

    #if os(macOS)
    /// The window a dialog may open over: one the person can see. A noodlet watched from another
    /// device, or recorded, runs in a transparent window nobody is sitting at, so it gets none.
    static func seenWindow(of web: WKWebView) -> NSWindow? {
        guard let window = web.window, window.isVisible, window.alphaValue > 0, !window.ignoresMouseEvents else { return nil }
        return window
    }

    /// Selects an item in a Finder window, and never opens it. Tests put their own in its place.
    public static var select: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    /// Shows a file or folder of the noodlet's data folder in Finder, selected in the folder it is in. False when there is none.
    public static func reveal(_ path: String, in dataRoot: URL) throws -> Bool {
        let item = try NoodletPath.child(path, in: dataRoot)
        guard FileManager.default.fileExists(atPath: item.path) else { return false }
        select(item)
        return true
    }

    /// Asks where a download goes, before WebKit starts writing it.
    static func chooseDestination(named name: String, over web: WKWebView) async throws -> URL? {
        guard let window = seenWindow(of: web) else {
            throw AppletError("Downloads need the noodlet in the foreground.")
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeName(name)
        guard await panel.beginSheetModal(for: window) == .OK else { return nil }
        return panel.url
    }

    /// Puts a finished download where the person chose; the save panel already agreed to replace it.
    static func export(_ staged: URL, to destination: URL) throws {
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.copyItem(at: staged, to: destination)
    }

    /// The files a page's `<input type=file>` gets: what the person picks, as the input allows.
    static func chooseUploads(_ parameters: WKOpenPanelParameters, over web: WKWebView) async -> [URL]? {
        guard let window = seenWindow(of: web) else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        guard await panel.beginSheetModal(for: window) == .OK else { return nil }
        return panel.urls
    }
    #else
    /// Hands a finished download to the document picker, where the person chooses where it goes.
    static func export(_ staged: URL, over web: WKWebView) async throws -> Bool {
        let picker = UIDocumentPickerViewController(forExporting: [staged], asCopy: true)
        return try await !Picker.present(picker, over: web).isEmpty
    }
    #endif

    #if os(iOS)
    /// Waits for the document picker to finish, with what the person picked.
    private final class Picker: NSObject, UIDocumentPickerDelegate {
        private var finish: CheckedContinuation<[URL], Never>?

        static func present(_ picker: UIDocumentPickerViewController, over web: WKWebView) async throws -> [URL] {
            guard var top = web.window?.rootViewController else { throw AppletError("File dialogs need the noodlet on screen.") }
            while let shown = top.presentedViewController { top = shown }
            let delegate = Picker()
            picker.delegate = delegate
            return await withCheckedContinuation { continuation in
                delegate.finish = continuation
                top.present(picker, animated: true)
            }
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done([]) }
        private func done(_ urls: [URL]) {
            finish?.resume(returning: urls)
            finish = nil
        }
    }
    #endif
}

/// What a device showing a noodlet kept elsewhere adds to its page: file dialogs, and nothing of
/// a window it does not have.
@MainActor public final class NoodletDeviceHost: NoodletPageHost {
    public nonisolated static let features = ["files"]

    /// Readies the page of the noodlet `id`, kept elsewhere, from the files that came. What it
    /// declares is asked once with `ask`, as Noodle Applet asks for its own; a refusal throws why.
    /// The files say how it runs, whatever was said of them before they came.
    public static func page(_ id: UUID, from root: URL, store: any NoodletStore, cached: NoodletCache.Copy? = nil,
                            dataStore: WKWebsiteDataStore = .nonPersistent(),
                            features: [String] = features, grants: NoodletGrants = NoodletGrants(),
                            internet: NoodletInternetAccess? = nil, haptics: NoodletHaptics? = nil, log: @escaping (String, String) -> Void,
                            configure: (WKWebViewConfiguration, NoodletManifest) -> Void = { _, _ in },
                            ask: (NoodletManifest) async -> Bool) async throws -> (page: NoodletPage, host: NoodletDeviceHost) {
        let manifest: NoodletManifest
        if let cached, cached.id == id, cached.folder.path == root.path {
            manifest = cached.manifest
        } else {
            manifest = try JSONDecoder().decode(NoodletManifest.self, from: Data(contentsOf: root.appendingPathComponent("noodlet.json")))
        }
        try manifest.validate()
        if grants.needsAsking(manifest, id: id) {
            guard await ask(manifest) else { throw AppletError(NoodletGrants.refusal(manifest)) }
            grants.allow(manifest, id: id)
        }
        let page = NoodletPage(root: root, manifest: manifest, store: store, dataStore: dataStore, features: features,
                               localNetwork: manifest.permissions?.contains("local-network") == true,
                               internet: internet,
                               // Beside the revisions this device keeps, as it outlives each of them.
                               cache: WebNetwork.cache(at: root.deletingLastPathComponent().appendingPathComponent(".web")),
                               haptics: haptics, log: log) { configure($0, manifest) }
        page.declaredCapture = .grant
        return (page, NoodletDeviceHost(page))
    }

    #if os(macOS)
    /// Asks the person at this Mac.
    public static func ask(_ manifest: NoodletManifest) async -> Bool {
        let alert = NSAlert()
        alert.messageText = NoodletGrants.question(manifest)
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don’t Allow")
        return await PlayAlert.ask(alert, permission: true)
    }
    #endif

    private weak var page: NoodletPage?
    /// What was typed so far, played into the page one after another.
    private var typing: Task<Void, Never>?
    #if os(iOS)
    private lazy var keyboard = PageKeyboard { [weak self] in self?.type($0) }
    #endif

    public init(_ page: NoodletPage) {
        self.page = page
        page.host = self
    }

    /// Plays a key or text into the page as a keyboard's key events, after what came before it.
    public func type(_ input: SurfaceInput) {
        guard let page, let script = PageKeys.script(for: input) else { return }
        let previous = typing
        typing = Task { [weak page] in
            await previous?.value
            _ = try? await page?.evaluate(script)
        }
    }

    /// Returns once everything typed so far has reached the page.
    public func typed() async { await typing?.value }

    #if os(iOS)
    /// Shows or hides the phone's keyboard, which types into the page.
    public func toggleKeyboard() {
        guard let web = page?.web else { return }
        if keyboard.superview !== web { web.addSubview(keyboard) }
        if keyboard.isFirstResponder { keyboard.resignFirstResponder() } else { keyboard.becomeFirstResponder() }
    }
    #endif

    /// A device adds no bridge operations of its own: its files come through the page's standard
    /// downloads and file inputs.
    public func perform(_ operation: String, body: [String: Any]) async throws -> Any {
        guard page != nil else { throw AppletError("Noodlet stopped.") }
        throw NoodletPage.unknownOperation
    }
}

#if os(iOS)
/// Takes what is typed on the phone's keyboard for a page that listens for keys, as the live view does.
private final class PageKeyboard: UIView, UIKeyInput {
    private let type: (SurfaceInput) -> Void
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no

    init(type: @escaping (SurfaceInput) -> Void) {
        self.type = type
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    func insertText(_ text: String) { type(text == "\n" ? .key(.enter) : .text(text)) }
    func deleteBackward() { type(.key(.backspace)) }
}
#endif

/// A page in a SwiftUI view.
#if os(macOS)
public struct NoodletPageView: NSViewRepresentable {
    let page: NoodletPage
    public init(_ page: NoodletPage) { self.page = page }
    public func makeNSView(context: Context) -> WKWebView { page.web }
    public func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
public struct NoodletPageView: UIViewRepresentable {
    let page: NoodletPage
    public init(_ page: NoodletPage) { self.page = page }
    public func makeUIView(context: Context) -> WKWebView { page.web }
    public func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
