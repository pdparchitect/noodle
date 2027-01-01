// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@_exported import NoodletFormat
@_exported import NoodletWeb
import ObjectiveC
import WebKit

#if canImport(AppKit)
import AppKit
public typealias NoodletImage = NSImage
public typealias NoodletColor = NSColor
#else
import UIKit
public typealias NoodletImage = UIImage
public typealias NoodletColor = UIColor
#endif

/// What the app running a page adds for where it runs, such as a window, file dialogs or the
/// sound a recording hears.
@MainActor public protocol NoodletPageHost: AnyObject {
    /// Answers a page operation the runtime leaves to its app. Throw `NoodletPage.unknownOperation`
    /// for one this app does not have.
    func perform(_ operation: String, body: [String: Any]) async throws -> Any
}

/// A noodlet's page in a web view confined to it: only its own folder loads, only its main page
/// reaches the bridge, Internet and local network access are separate decisions,
/// and a camera or microphone is offered only when declared. Its data and secrets go to a `NoodletStore`; what depends on
/// the app goes to its `host`.
@MainActor public final class NoodletPage: NSObject, WKNavigationDelegate, WKUIDelegate,
    WKScriptMessageHandlerWithReply
{
    public static let unknownOperation = NoodletBridge.unknownOperation
    /// What every page may use; an app adds its own, such as "files" or "window".
    public static let commonFeatures = NoodletBridge.commonFeatures

    public let root: URL
    /// `root` with its links resolved, as the package is served from it.
    private let served: URL
    private let package: NoodletPackageScheme
    public let manifest: NoodletManifest
    public let web: WKWebView
    /// What `noodle.features` lists for the page to check before it relies on something.
    public var features: [String] { bridge.features }
    public weak var host: NoodletPageHost?
    /// How a declared camera or microphone is offered: WebKit's own question, or granted where the
    /// person agreed before the page loaded.
    public var declaredCapture = WKPermissionDecision.prompt
    public var failed: ((String) -> Void)?
    #if os(macOS)
    /// The manifest's menus as the page has since changed them, for an app that offers "menu".
    public private(set) var menus: [NoodletMenu] { didSet { if menus != oldValue { menusChanged?() } } }
    public var menusChanged: (() -> Void)?
    #endif
    private let bridge: NoodletBridge
    private let log: (String, String) -> Void
    private let localNetwork: Bool
    private let offline: Bool
    private let internetGate: NoodletInternetGate?
    private var blocksWeb: Bool { offline || internetGate != nil }
    private let confirmLinks: Bool
    private var dismissLink: (() -> Void)?
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var loadTimer: Task<Void, Never>?
    private var cancellations: [UUID: () -> Void] = [:]
    /// What the page downloads, on its way to where the person chooses.
    private lazy var downloads = NoodletDownloads(web: web, log: log)
    public private(set) var stopped = false
    private var changes: Task<Void, Never>?

    public func followData(_ stream: AsyncStream<(path: String?, personal: Bool?, pageID: UUID?)>) {
        changes?.cancel()
        changes = Task { [weak self] in
            for await change in stream {
                guard let self, !Task.isCancelled, !self.stopped else { return }
                await self.dataChanged(path: change.path, personal: change.personal)
            }
        }
    }

    public func dataChanged(path: String?, personal: Bool?) async {
        guard !stopped else { return }
        _ = try? await evaluate(NoodletBridge.dataChangeScript(path: path, personal: personal))
    }
    /// Whether the page is starting or not responding, for the app to show.
    public let activity = NoodletActivity()
    /// Whether the page paints its own background once it has drawn, as on the web; until then
    /// what is behind it shows.
    public var opaque = true
    var responsiveness = NoodletResponsiveness()
    /// How often the page is asked whether it is still answering.
    var beat = Duration.seconds(1)
    private var watching: Task<Void, Never>?
    private let drawnHandler = NoodletDrawnHandler()
    /// Set for a noodlet that declares bluetooth, which its app asked the person about before the page loaded.
    private var bluetooth: NoodletBluetooth?
    /// Answers the page's Bluetooth in the radio's place, in tests.
    var bluetoothAnswer: (([String: Any]) async throws -> Any)?

    /// `configure` adds the app's own scripts ahead of the bridge. `localNetwork` is whether the
    /// person allowed the noodlet this device and the network it is on, as it declared, and `cache`
    /// keeps what its web requests may use again.
    public init(root: URL, manifest: NoodletManifest, store: any NoodletStore, dataStore: WKWebsiteDataStore,
                frame: CGRect = .zero, features: [String] = [], localNetwork: Bool = false, offline: Bool = false,
                internet: NoodletInternetAccess? = nil, cache: URLCache? = nil, haptics: NoodletHaptics? = nil,
                log: @escaping (String, String) -> Void, configure: (WKWebViewConfiguration) -> Void = { _ in }) {
        self.root = root.standardizedFileURL
        served = root.standardizedFileURL.resolvingSymlinksInPath()
        let usesBluetooth = !offline && manifest.permissions?.contains("bluetooth") == true
        let gate = NoodletInternetGate(offline ? nil : internet)
        confirmLinks = internet != nil
        internetGate = gate
        bridge = NoodletBridge(store: store, features: features + (usesBluetooth ? ["bluetooth"] : []), localNetwork: localNetwork, offline: offline,
                               onInternetAttempt: gate.map { gate in { @MainActor @Sendable in gate.attempted() } },
                               cache: cache, haptics: haptics, log: log)
        package = NoodletPackageScheme(root: served, offline: offline, restrictInternet: gate != nil, responses: bridge.responses)
        self.offline = offline
        self.manifest = manifest
        #if os(macOS)
        menus = manifest.menus ?? []
        #endif
        self.localNetwork = localNetwork
        self.log = log
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.setURLSchemeHandler(package, forURLScheme: NoodletPackageScheme.scheme)
        #if canImport(AppKit)
        // A Mac's WebKit refuses picture in picture unless its app allows it; WebKit still starts it only on a click or key.
        if configuration.preferences.responds(to: NSSelectorFromString("_setAllowsPictureInPictureMediaPlayback:")) {
            configuration.preferences.setValue(true, forKey: "allowsPictureInPictureMediaPlayback")
        }
        #endif
        gate?.install(in: configuration.userContentController)
        configure(configuration)
        if gate != nil { configuration.preferences.javaScriptCanOpenWindowsAutomatically = false }
        web = WKWebView(frame: frame, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        // Until the page draws, what is behind it shows rather than a blank white page.
        #if canImport(AppKit)
        if web.responds(to: NSSelectorFromString("_setDrawsBackground:")) { web.setValue(false, forKey: "drawsBackground") }
        #else
        web.isOpaque = false
        #endif
        // The page sees the look its manifest asks for, else the device's.
        let background = manifest.backgroundColor.flatMap(Self.colour)
        #if canImport(AppKit)
        web.appearance = manifest.theme == .dark ? NSAppearance(named: .darkAqua) : manifest.theme == .light ? NSAppearance(named: .aqua) : nil
        if let background { web.underPageBackgroundColor = background }
        #else
        web.overrideUserInterfaceStyle = manifest.theme == .dark ? .dark : manifest.theme == .light ? .light : .unspecified
        if let background {
            web.isOpaque = false
            web.backgroundColor = background
            web.scrollView.backgroundColor = background
            web.underPageBackgroundColor = background
        }
        if manifest.display?.fitsView == true {
            // An app stays put in its view; what scrolls inside the page still scrolls.
            web.scrollView.isScrollEnabled = false
            web.scrollView.bounces = false
            web.scrollView.pinchGestureRecognizer?.isEnabled = false
            web.scrollView.contentInsetAdjustmentBehavior = .never
        }
        #endif
        if let presentation = NoodletBridge.presentation(of: manifest) {
            configuration.userContentController.addUserScript(WKUserScript(
                source: presentation, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // The package's scripts get SharedArrayBuffer as they are served; scripts in its pages get it here.
        configuration.userContentController.addUserScript(WKUserScript(
            source: NoodletPackageSite.sharedArrayBuffer, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "noodle")
        drawnHandler.page = self
        configuration.userContentController.add(drawnHandler, contentWorld: .defaultClient, name: NoodletDrawnHandler.name)
        configuration.userContentController.addUserScript(WKUserScript(
            source: NoodletDrawnHandler.script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        configuration.userContentController.addUserScript(WKUserScript(
            source: NoodletDownloads.linkNames, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
        configuration.userContentController.addUserScript(WKUserScript(
            source: bridge.script(root: root), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if usesBluetooth {
            configuration.userContentController.addUserScript(WKUserScript(
                source: bridge.bluetoothScript(), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            bluetooth = NoodletBluetooth(title: manifest.title, web: web) { [weak self] in self?.bluetoothEvent($0) }
        }
        bridge.host = { [weak self] operation, body in
            if operation == "bluetooth", let bluetooth = self?.bluetooth {
                if let answer = self?.bluetoothAnswer { return try await answer(body) }
                return try await bluetooth.answer(body)
            }
            if operation == "nowPlaying", let self {
                let icon = NoodletIcon.image(self.manifest, package: self.root, pixels: 512).flatMap(NoodletIcon.png)
                return ["title": self.manifest.title, "artwork": icon.map { "data:image/png;base64," + $0.base64EncodedString() } ?? ""]
            }
            #if os(macOS)
            if operation == "menu", let self, self.features.contains("menu") {
                try self.menus.set(body["id"] as? String ?? "", title: body["title"] as? String,
                                   checked: body["checked"] as? Bool, enabled: body["enabled"] as? Bool)
                return true
            }
            #endif
            guard let host = self?.host else { throw Self.unknownOperation }
            return try await host.perform(operation, body: body)
        }
    }

    /// A manifest's hex colour for the view behind the page.
    public static func colour(_ hex: String) -> NoodletColor? {
        guard NoodletManifest.isHexColour(hex) else { return nil }
        var digits = String(hex.dropFirst())
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard let value = UInt32(digits, radix: 16) else { return nil }
        let channel = { (shift: UInt32) in CGFloat((value >> shift) & 0xFF) / 255 }
        return NoodletColor(red: channel(16), green: channel(8), blue: channel(0), alpha: 1)
    }

    /// Loads the entry page, returning once it has.
    public func load() async throws {
        if responsiveness.began == nil {
            responsiveness.began = .now
            watch()
        }
        if blocksWeb {
            // Also block subresources in frames, including documents that have no package headers.
            guard let list = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "noodlet-offline-v1", encodedContentRuleList: NoodletBridge.offlineRules)
            else { throw AppletError("Could not load the offline policy.") }
            web.configuration.userContentController.add(list)
        } else if !localNetwork {
            let list = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "noodlet-local-network-v1", encodedContentRuleList: NoodletManifest.localNetworkRules)
            if let list { web.configuration.userContentController.add(list) }
        }
        // A missing entry fails here, rather than loading as a page that says so.
        guard !stopped else { throw CancellationError() }
        _ = try NoodletPath.open(manifest.entry, in: served)
        let entry = try NoodletPackageSite.url(manifest.entry)
        try await withCheckedThrowingContinuation { continuation in
            loadContinuation = continuation
            loadTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled else { return }
                self?.finishLoad(AppletError("Page did not finish loading within 20 seconds. Inspect logs, then restart."))
            }
            web.load(URLRequest(url: entry))
        }
    }

    #if os(macOS)
    /// Lets what is behind the window show through the page, for a window that asks for it. False
    /// when this WebKit cannot.
    public func seeThrough() -> Bool {
        web.underPageBackgroundColor = .clear
        opaque = false
        // macOS WebKit still exposes page-background drawing through this guarded
        // SPI; underPageBackgroundColor alone only changes overscroll regions.
        return web.responds(to: NSSelectorFromString("_setDrawsBackground:"))
    }
    /// Tells the page its window became mini or its own again, which lays itself out for the size,
    /// and lets the whole top of a mini window drag it.
    public func tellMini(_ mini: Bool) {
        let strip = WindowPresentation.dragStripScript(manifest.window ?? NoodletWindowOptions(), mini: mini)
        Task {
            _ = try? await evaluate("""
                \(strip)
                document.documentElement.toggleAttribute('data-mini', \(mini));
                window.dispatchEvent(new CustomEvent('minichange', {detail: {mini: \(mini)}}));
                """)
        }
    }
    /// Tells the page its person closed the window while it runs on, or opened it again. Unlike
    /// the page's own visibility, a window that is only covered or on another space does not count.
    public func tellHidden(_ hidden: Bool) {
        Task { _ = try? await evaluate("window.dispatchEvent(new CustomEvent('hiddenchange', {detail: {hidden: \(hidden)}}))") }
    }
    /// Tells the page the person chose one of its menu items, by an id its manifest was checked for.
    public func choose(_ item: String) {
        Task { _ = try? await evaluate("window.dispatchEvent(new CustomEvent('menu', {detail: {id: '\(item)'}}))") }
    }
    /// A page that reloads starts again from its manifest's menus.
    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { menus = manifest.menus ?? [] }
    #endif

    public func stop() {
        guard !stopped else { return }
        stopped = true
        changes?.cancel()
        dismissLink?()
        dismissLink = nil
        internetGate?.stop(in: web.configuration.userContentController)
        bridge.stop()
        bluetooth?.stop()
        let pending = cancellations.values
        cancellations.removeAll()
        for cancel in pending { cancel() }
        finishLoad(AppletError("\(AppletFormat.title) stopped."))
        watching?.cancel()
        watching = nil
        downloads.cancelAll()
        #if os(macOS)
        endIfStuck()
        #endif
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
        web.configuration.userContentController.removeScriptMessageHandler(forName: "noodle", contentWorld: .page)
        web.configuration.userContentController.removeScriptMessageHandler(forName: NoodletDrawnHandler.name, contentWorld: .defaultClient)
        web.navigationDelegate = nil
        web.uiDelegate = nil
    }

    #if os(macOS)
    /// A page's process goes with its view only once its script lets it. One stuck in its script
    /// would run on at full speed with nothing left to stop it, so it is ended when it does not answer.
    private func endIfStuck() {
        let end = NSSelectorFromString("_killWebContentProcessAndResetState")
        guard web.responds(to: end) else { return }
        let deadline = Task { [web, log] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            log("lifecycle", "Ended the page, which was not responding.")
            web.perform(end)
        }
        web.evaluateJavaScript("0", in: nil, in: .defaultClient) { _ in deadline.cancel() }
    }
    #endif

    private func finishLoad(_ error: Error? = nil) {
        loadTimer?.cancel()
        loadTimer = nil
        guard let continuation = loadContinuation else { return }
        loadContinuation = nil
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if loadContinuation != nil, let began = responsiveness.began { log("lifecycle", "Loaded \((.now - began).spoken) after loading began.") }
        finishLoad()
        // Out of sight a page never draws; it counts as drawn once it has loaded.
        if !onScreen { drew() }
    }

    private var onScreen: Bool {
        #if canImport(AppKit)
        web.window?.isVisible == true
        #else
        web.window != nil
        #endif
    }

    /// Asks the page a question on every beat, in a world of the app's own. A page busy in its
    /// script answers only once it is done.
    private func watch() {
        // Holds the page only for each beat, so a closed one goes at once.
        watching = Task { [weak self] in
            while !Task.isCancelled, let beat = self?.ask() { try? await Task.sleep(for: beat) }
        }
    }

    /// Asks unless a question is still unanswered, and returns how long until the next beat.
    private func ask() -> Duration {
        if responsiveness.asked == nil {
            responsiveness.asked = .now
            web.evaluateJavaScript("0", in: nil, in: .defaultClient) { [weak self] _ in
                self?.responsiveness.asked = nil
                self?.noticeMayChange()
            }
        }
        noticeMayChange()
        return beat
    }

    /// The page's first frame is on screen.
    func drew() {
        guard !activity.drawn, !stopped else { return }
        activity.drawn = true
        responsiveness.drawn = true
        if let began = responsiveness.began { log("rendering", "First frame \((.now - began).spoken) after loading began.") }
        if opaque {
            #if canImport(AppKit)
            if web.responds(to: NSSelectorFromString("_setDrawsBackground:")) { web.setValue(true, forKey: "drawsBackground") }
            #else
            if manifest.backgroundColor.flatMap(Self.colour) == nil { web.isOpaque = true }
            #endif
        }
        noticeMayChange()
    }

    private func noticeMayChange() {
        let notice = stopped ? nil : responsiveness.notice(at: .now)
        guard notice != activity.notice else { return }
        if notice == .notResponding { log("lifecycle", "Not responding.") }
        else if activity.notice == .notResponding { log("lifecycle", "Responding again.") }
        activity.notice = notice
        activity.noticeChanged?(notice)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        log("navigation", error.localizedDescription)
        finishLoad(error)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        log("navigation", error.localizedDescription)
        finishLoad(error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let message = "WebKit content process terminated. Restart the \(AppletFormat.noun) to recover."
        log("crash", message)
        finishLoad(AppletError(message))
        failed?(message)
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
        if confirmLinks && !offline && navigationAction.navigationType == .linkActivated,
           navigationAction.targetFrame?.isMainFrame != false, !navigationAction.shouldPerformDownload,
           let source = navigationAction.sourceFrame as WKFrameInfo?,
           Self.isTrustedBridgeSource(isMainFrame: source.isMainFrame, url: source.request.url),
           NoodletFiles.canConfirmLink(navigationAction.request) {
            decisionHandler(.cancel)
            guard dismissLink == nil, !stopped else { return }
            dismissLink = NoodletFiles.confirmLink(url, over: web) { [weak self] accepted in
                guard let self, !self.stopped else { return }
                self.dismissLink = nil
                if accepted { self.openExternally(url) }
            }
            return
        }
        // Restricted shared copies have one document. An external link above can
        // ask the person to use their browser, but never creates a second view.
        if let internetGate, navigationAction.targetFrame?.isMainFrame != true {
            internetGate.attempted(url)
            return decisionHandler(.cancel)
        }
        if blocksWeb && !NoodletPackageSite.contains(url) && !["about", "blob", "data"].contains(url.scheme ?? "") {
            internetGate?.attempted(url)
            return decisionHandler(.cancel)
        }
        // Keep the privileged page on its package origin. Remote content belongs in a browser, or
        // in a frame of the page when it is a site the manifest embeds.
        let target: WKFrameInfo? = navigationAction.targetFrame
        switch NoodletNavigation.decide(url, shouldPerformDownload: navigationAction.shouldPerformDownload,
                                        linkActivated: navigationAction.navigationType == .linkActivated,
                                        mainFrame: Self.fromMainFrame(navigationAction),
                                        sourceScheme: Self.sourceScheme(navigationAction),
                                        inFrame: target.map { !$0.isMainFrame } ?? false, embeds: manifest.embeds) {
        case .allow: decisionHandler(.allow)
        case .download where NoodletPackageSite.contains(url):
            decisionHandler(.cancel)
            let frame: WKFrameInfo? = navigationAction.sourceFrame
            Task { [weak self] in
                guard let self else { return }
                downloads.save(String(url.path.dropFirst()), in: served, named: await NoodletDownloads.name(of: url, in: frame, of: web))
            }
        case .download: decisionHandler(.download)
        case .openExternally:
            if !confirmLinks { openExternally(url) }
            decisionHandler(.cancel)
        case .cancel: decisionHandler(.cancel)
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition") ?? ""
        switch NoodletNavigation.respond(to: navigationResponse.response.url, canShow: navigationResponse.canShowMIMEType,
                                         disposition: disposition) {
        case .allow: decisionHandler(.allow)
        case .download: decisionHandler(.download)
        case .openExternally, .cancel: decisionHandler(.cancel)
        }
    }

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        downloads.receive(download)
    }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        downloads.receive(download)
    }

    /// The page never opens windows of its own: a new window is a web link for the person's browser.
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard !confirmLinks else { return nil }
        // WebKit only asks for a window after a click, unless the page may open them itself, which it may not.
        if let url = navigationAction.request.url,
           NoodletNavigation.decide(url, shouldPerformDownload: false, linkActivated: true,
                                    mainFrame: Self.fromMainFrame(navigationAction),
                                    sourceScheme: Self.sourceScheme(navigationAction)) == .openExternally {
            openExternally(url)
        }
        return nil
    }

    private func openExternally(_ url: URL) {
        guard !offline, !stopped else { return }
        if !NoodletFiles.openExternally(url, over: web) {
            log("navigation", "Web links open in the browser only while the \(AppletFormat.noun) is in the foreground.")
        }
    }

    /// WebKit declares the source frame non-optional but can leave it out; read it as optional.
    private static func fromMainFrame(_ action: WKNavigationAction) -> Bool {
        let source: WKFrameInfo? = action.sourceFrame
        return source?.isMainFrame ?? false
    }

    /// The scheme of the origin of the frame that started `action`, as `NoodletNavigation.decide` takes it.
    private static func sourceScheme(_ action: WKNavigationAction) -> String? {
        let source: WKFrameInfo? = action.sourceFrame
        return source?.securityOrigin.protocol
    }

    #if os(macOS)
    /// A page's `<input type=file>` opens the Mac's file picker. iOS shows its own.
    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        guard !offline, NoodletFiles.seenWindow(of: webView) != nil else {
            log("files", "File inputs need the \(AppletFormat.noun) in the foreground, on the device it runs on.")
            return completionHandler(nil)
        }
        Task { completionHandler(await NoodletFiles.chooseUploads(parameters, over: webView)) }
    }
    #endif

    public func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        guard !offline else { return .deny }
        let needed: Set<String> =
            switch type {
            case .microphone: ["microphone"]
            case .camera: ["camera"]
            case .cameraAndMicrophone: ["camera", "microphone"]
            @unknown default: ["unsupported"]
            }
        return Self.mayCapture(needed, permissions: manifest.permissions, origin: origin.protocol,
                               frame: frame.securityOrigin.protocol) ? declaredCapture : .deny
    }

    /// Whether a page may capture what `needed` names: the manifest declares it and the package
    /// itself asks, never a frame of a site it embeds. `origin` and `frame` are the protocols of the
    /// origin WebKit names and of the asking frame's own.
    nonisolated static func mayCapture(_ needed: Set<String>, permissions: [String]?, origin: String, frame: String) -> Bool {
        NoodletBridge.mayCapture(needed, permissions: permissions, origin: origin, frame: frame)
    }

    #if os(macOS)
    // WebKit has no public delegate for getDisplayMedia and refuses it without this
    // SPI. 1 asks the user to pick a screen; 0 denies. macOS still shows its own picker.
    public static let displayCaptureSelector = NSSelectorFromString(
        "_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:")

    /// Whether this WebKit lets a page capture the screen at all.
    public static var supportsDisplayCapture: Bool {
        objc_getProtocol("WKUIDelegatePrivate").map {
            protocol_getMethodDescription($0, displayCaptureSelector, false, true).name != nil
        } ?? false
    }

    @objc(_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:)
    public func webView(_ webView: WKWebView, requestDisplayCapturePermissionFor origin: WKSecurityOrigin,
                        initiatedBy frame: WKFrameInfo, withSystemAudio: Bool,
                        decisionHandler: @escaping @convention(block) (Int) -> Void) {
        let declared = !offline && manifest.permissions?.contains("screen-capture") == true
        let allowed = !offline && Self.mayCapture(["screen-capture"], permissions: manifest.permissions, origin: origin.protocol,
                                      frame: frame.securityOrigin.protocol)
        log("permissions", allowed ? "Screen capture offered to the user."
            : declared ? "Screen capture denied to a site the \(AppletFormat.noun) embeds."
            : "Screen capture denied; declare screen-capture in \(AppletFormat.manifest).")
        decisionHandler(allowed ? 1 : 0)
    }

    // WebKit refuses a page's pointer lock, which games use to turn with the mouse, unless its app
    // agrees through this SPI. It asks only after a click in a focused page, and Escape releases it.
    // The SPI names no frame, so the guidance has embeds sandboxed, which keeps them from asking.
    @objc(_webViewDidRequestPointerLock:completionHandler:)
    public func webView(_ webView: WKWebView, didRequestPointerLock completionHandler: @escaping @convention(block) (Bool) -> Void) {
        completionHandler(true)
    }
    #endif

    /// Passes the page a value a device sent, or word that it went.
    func bluetoothEvent(_ event: [String: Any]) {
        guard !stopped else { return }
        web.callAsyncJavaScript("window.__noodletBluetooth?.(event)", arguments: ["event": event], in: nil, in: .page)
    }

    /// The bridge dispatch, split from the WebKit callback so it can be exercised without a
    /// WKScriptMessage, which has no public initializer. Returns the (value, error) pair the page receives.
    public func handleBridge(operation: String, body: [String: Any]) async -> (Any?, String?) {
        await bridge.handle(operation: operation, body: body)
    }

    /// Whether a bridge message really came from the noodlet's own main page.
    public nonisolated static func isTrustedBridgeSource(isMainFrame: Bool, url: URL?) -> Bool {
        NoodletBridge.isTrustedSource(isMainFrame: isMainFrame, url: url)
    }

    public func userContentController(_ userContentController: WKUserContentController,
                                      didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard Self.isTrustedBridgeSource(isMainFrame: message.frameInfo.isMainFrame, url: message.frameInfo.request.url),
              let body = message.body as? [String: Any], let operation = body["operation"] as? String
        else { return (nil, "The bridge is available only to the \(AppletFormat.noun)'s main page.") }
        return await handleBridge(operation: operation, body: body)
    }

    /// Runs `source` as the body of an async function in the page, answering with its JSON result.
    public func evaluate(_ source: String) async throws -> String {
        // callAsyncJavaScript awaits promises and preserves thrown JS errors.
        let result: Any
        do {
            result = try await bounded { finish in
                web.callAsyncJavaScript(
                    "const value = await (async () => { \(source)\n})(); return JSON.stringify(value === undefined ? null : value);",
                    arguments: [:], in: nil, in: .page, completionHandler: finish)
            }
        } catch {
            let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
            log("javascript", detail)
            throw AppletError(detail)
        }
        guard let text = result as? String else {
            throw AppletError("JavaScript returned a value that cannot be represented as JSON.")
        }
        return text
    }

    /// What the page shows. `width` is the picture's width in pixels; by default it is the view's
    /// at the screen's scale, and a smaller one costs the page less to draw. `afterScreenUpdates`
    /// waits for the page to draw its latest changes first, which a display that is off may never
    /// do, so that wait gives up after `patience`.
    public func snapshot(
        width: CGFloat? = nil, afterScreenUpdates: Bool = false, patience: Duration = .seconds(20)
    ) async throws -> NoodletImage {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = web.bounds
        configuration.afterScreenUpdates = afterScreenUpdates
        if let width {
            #if canImport(AppKit)
            let scale = web.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
            #else
            let scale = web.traitCollection.displayScale
            #endif
            // WebKit takes the width in points and draws it at the screen's scale.
            configuration.snapshotWidth = NSNumber(value: Double(width / max(scale, 1)))
        }
        return try await bounded(patience: patience) { finish in
            web.takeSnapshot(with: configuration) { image, error in
                if let image { finish(.success(image)) } else {
                    finish(.failure(error ?? AppletError("WebKit returned no screenshot.")))
                }
            }
        }
    }

    private func bounded<T>(
        patience: Duration = .seconds(20), _ begin: (@escaping @MainActor @Sendable (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        guard !stopped else { throw AppletError("\(AppletFormat.title) stopped.") }
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            let result = OperationResult(continuation)
            cancellations[id] = { result.finish(.failure(AppletError("\(AppletFormat.title) stopped."))) }
            let timer = Task { [weak self] in
                try? await Task.sleep(for: patience)
                guard !Task.isCancelled else { return }
                self?.cancellations.removeValue(forKey: id)
                result.finish(.failure(AppletError("Web operation timed out. Inspect logs, terminate, or restart the \(AppletFormat.noun).")))
            }
            begin { [weak self] value in
                timer.cancel()
                self?.cancellations.removeValue(forKey: id)
                result.finish(value)
            }
        }
    }
}

@MainActor private final class OperationResult<T> {
    private var continuation: CheckedContinuation<T, Error>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    func finish(_ result: Result<T, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }
}
