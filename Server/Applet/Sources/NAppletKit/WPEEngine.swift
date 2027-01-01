// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletService
import Foundation
import NoodleWPE
import NoodletWeb

/// Noodlets' pages in WPE WebKit, headless: what Apple's WebKit is to Noodle Applet on a Mac. Each page is given its
/// package's site, bridge, scripts and navigation rules from `NoodletWeb`, as the Mac's are.
@MainActor public final class WPEEngine: NoodletEngine {
    /// Where WebKit keeps the content rules it compiles.
    private let filters: URL

    /// `webkit` is the WebKit Noodle Server Applet carries, used with what it carries when it is there.
    public init(data: URL, webkit: URL? = nil) {
        filters = data.appendingPathComponent("ContentRules", isDirectory: true)
        WPEWebKit.start(scheme: NoodletPackageSite.scheme, webkit: webkit, data: data)
    }

    public func page(_ setup: NoodletPageSetup) throws -> any NoodletEnginePage {
        try FileManager.default.createDirectory(at: filters, withIntermediateDirectories: true)
        return try WPEPage(setup, filters: filters)
    }
}

/// One noodlet's page in WPE WebKit.
@MainActor final class WPEPage: NoodletEnginePage {
    var failed: ((String) -> Void)?
    var rendering: AppletRenderingState?
    /// A headless page draws whether or not anyone watches it.
    var watched = false

    private let bridge: NoodletBridge
    private let root: URL
    private let entry: String
    private let log: AppletLog
    private var page: OpaquePointer?
    private let relay: Unmanaged<Relay>
    private var loading: CheckedContinuation<Void, Error>?
    private var stopped = false

    /// What WebKit's thread reaches the page through: it may outlive the page, and asks only what never changes.
    final class Relay: @unchecked Sendable {
        weak var page: WPEPage?
        let embeds: [String]?
        init(embeds: [String]?) { self.embeds = embeds }
    }

    init(_ setup: NoodletPageSetup, filters: URL) throws {
        bridge = setup.bridge
        root = setup.package.url.resolvingSymlinksInPath()
        entry = setup.package.manifest.entry
        log = setup.log
        relay = .passRetained(Relay(embeds: setup.package.manifest.embeds))
        let data = setup.websiteData
        let cache = data.appendingPathComponent("Cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        // As on the Mac: the bridge's script last, so the page's own scripts find it ready.
        let scripts = setup.scripts + [NoodletBridge.presentation(of: setup.package.manifest), bridge.script(root: root)].compactMap { $0 }
        let localNetwork = setup.package.manifest.permissions?.contains("local-network") == true
        let rules = localNetwork ? nil : NoodletManifest.localNetworkRules
        var callbacks = NWCallbacks(message: Self.message, scheme: Self.scheme, navigate: Self.navigate, respond: Self.respond,
                                    committed: Self.committed, loaded: Self.loaded, ended: Self.ended, started: nil, changed: nil,
                                    dialog: nil, popup: nil, choose: nil, closed: nil, frame: nil)
        var error: UnsafeMutablePointer<CChar>?
        let made = withCStrings(scripts) { scriptPointers in
            withCStrings([NoodletPackageSite.sharedArrayBuffer]) { framePointers in
                data.path.withCString { dataPath in
                    cache.path.withCString { cachePath in
                        filters.path.withCString { filterPath in
                            withOptionalCString(rules) { rulesPointer in
                                var options = NWPageSetup(
                                    data_directory: dataPath, cache_directory: cachePath, session: nil,
                                    width: Int32(setup.size.width), height: Int32(setup.size.height),
                                    scripts: scriptPointers.baseAddress, script_count: scriptPointers.count,
                                    frame_scripts: framePointers.baseAddress, frame_script_count: framePointers.count,
                                    content_rules: rulesPointer, filter_store: filterPath, muted: !setup.foreground, popups: false,
                                    local_network: localNetwork)
                                return nw_page_new(&options, &callbacks, relay.toOpaque(), &error)
                            }
                        }
                    }
                }
            }
        }
        guard let made else {
            relay.release()
            let message = error.map { String(cString: $0) } ?? "WebKit could not make the page."
            nw_free(error)
            throw AppletError(message)
        }
        page = made
        relay.takeUnretainedValue().page = self
    }

    func load() async throws {
        guard let page else { throw AppletError("\(AppletFormat.title) stopped.") }
        // A missing entry fails here, rather than loading as a page that says so.
        _ = try NoodletPath.open(entry, in: root)
        let url = try NoodletPackageSite.url(entry)
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.finishLoad(AppletError("Page did not finish loading within 20 seconds. Inspect logs, then restart."))
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            loading = continuation
            nw_page_load(page, url.absoluteString)
        }
    }

    private func finishLoad(_ error: Error?) {
        guard let loading else { return }
        self.loading = nil
        if let error { loading.resume(throwing: error) } else { loading.resume() }
    }

    func evaluate(_ source: String) async throws -> String {
        guard let page else { throw AppletError("\(AppletFormat.title) stopped.") }
        do { return try await WPEWebKit.evaluate(page, source) } catch let error as WPEError { throw AppletError(error.message) }
    }

    func picture(width: Int?) async throws -> NoodletPicture {
        guard let page else { throw AppletError("\(AppletFormat.title) stopped.") }
        let taken: WPEPicture
        do { taken = try await WPEWebKit.picture(page) } catch let error as WPEError { throw AppletError(error.message) }
        let picture = NoodletPicture(width: taken.width, height: taken.height, stride: taken.stride, pixels: taken.pixels)
        guard let width, width > 0, width != picture.width else { return picture }
        return picture.scaled(width: width)
    }

    func deliver(_ input: SurfaceInput) async throws {
        guard let page else { throw AppletError("The page has stopped.") }
        switch input {
        case .pointer(let phase, let x, let y, let count): point(page, phase, button: 1, x: x, y: y, count: count)
        case .secondary(let phase, let x, let y): point(page, phase, button: 3, x: x, y: y, count: 1)
        // Content moves by `dx`, `dy` as the live view sends them; WPE's deltas point the other way.
        case .scroll(let x, let y, let dx, let dy): nw_page_scroll(page, x, y, -dx, -dy)
        case .paste(let text): try await WPEWebKit.paste(text, into: page)
        case .key, .text, .hold: break
        }
    }

    private func point(_ page: OpaquePointer, _ phase: SurfaceInput.Phase, button: UInt32, x: Double, y: Double, count: Int) {
        switch phase {
        case .move: nw_page_pointer(page, 0, 0, x, y, 0)
        case .drag: nw_page_pointer(page, 0, button, x, y, 0)
        case .down: nw_page_pointer(page, 1, button, x, y, UInt32(max(count, 1)))
        case .up: nw_page_pointer(page, 2, button, x, y, UInt32(max(count, 1)))
        }
    }

    func setMuted(_ muted: Bool) {
        if let page { nw_page_set_muted(page, muted) }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        bridge.stop()
        finishLoad(AppletError("\(AppletFormat.title) stopped."))
        if let page {
            nw_page_stop(page)
            self.page = nil
            relay.release()
        }
    }

    // MARK: From WebKit's thread

    private static func page(_ context: UnsafeMutableRawPointer?) -> Relay {
        Unmanaged<Relay>.fromOpaque(context!).takeUnretainedValue()
    }

    /// The bridge answers only the noodlet's own main page: WPE does not say which frame sent a message, so the
    /// message carries the token only the main page's scripts know, and the main frame must be on the package.
    private static let message: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafePointer<CChar>?,
                                                UnsafePointer<CChar>?) -> Void = { context, reply, json, uri in
        let relay = page(context)
        let text = json.map { String(cString: $0) } ?? "null"
        let address = uri.map { String(cString: $0) }.flatMap(URL.init(string:))
        let reply = UInt(bitPattern: reply)
        Task { @MainActor in
            guard let page = relay.page else { return nw_reply(UnsafeMutableRawPointer(bitPattern: reply), nil, "Session ended.") }
            await page.answer(text, from: address, reply: UnsafeMutableRawPointer(bitPattern: reply))
        }
    }

    private func answer(_ json: String, from url: URL?, reply: UnsafeMutableRawPointer?) async {
        var result: Any?, failure: String?
        if !NoodletBridge.isTrustedSource(isMainFrame: true, url: url) {
            failure = "The bridge is available only to the \(AppletFormat.noun)'s main page."
        } else if let body = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] {
            (result, failure) = await bridge.receive(body)
        } else {
            failure = "The bridge takes an object."
        }
        if let failure { return nw_reply(reply, nil, failure) }
        let encoded = result.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed]) }
        nw_reply(reply, encoded.map { String(decoding: $0, as: UTF8.self) } ?? "null", nil)
    }

    private static let scheme: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafePointer<CChar>?,
                                               UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void = { context, request, uri, method, range in
        let relay = page(context)
        let url = uri.map { String(cString: $0) }.flatMap(URL.init(string:))
        let method = method.map { String(cString: $0) }, range = range.map { String(cString: $0) }
        let request = UInt(bitPattern: request)
        Task { @MainActor in
            let held = relay.page.map { ($0.root, $0.bridge.responses.take(url)) }
            Task.detached {
                // A page gone answers nothing found, as a URL outside its package does.
                let reply = held.flatMap { $0.1 }.map(NoodletPackageSite.reply(sending:))
                    ?? NoodletPackageSite.reply(to: held == nil ? nil : url, method: method, range: range,
                                                root: held?.0 ?? URL(fileURLWithPath: "/nonexistent"), offline: false)
                // Read whole: what WebKit asks of a large file, as media does, comes in ranges.
                var body = reply.body ?? Data()
                if let file = reply.file, reply.length > 0 { body.append((try? file.read(upToCount: reply.length)) ?? Data()) }
                let names = Array(reply.headers.keys), values = names.map { reply.headers[$0]! }
                withCStrings(names) { names in
                    withCStrings(values) { values in
                        body.withUnsafeBytes { bytes in
                            nw_scheme_reply(UnsafeMutableRawPointer(bitPattern: request), Int32(reply.status), names.baseAddress,
                                            values.baseAddress, names.count, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
                        }
                    }
                }
            }
        }
    }

    /// WPE does not say whether a navigation is the main frame's or a frame's, so one goes ahead when either may, as
    /// `NoodletNavigation` decides; a main frame that then leaves the package ends the page (`committed`).
    /// Nothing is saved or opened elsewhere: a server has nobody to choose where.
    private static let navigate: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Bool, UnsafePointer<CChar>?) -> Bool = {
        context, uri, link, current in
        guard let url = uri.map({ String(cString: $0) }).flatMap(URL.init(string:)) else { return false }
        let source = current.map { String(cString: $0) }.flatMap(URL.init(string:))?.scheme
        let embeds = page(context).embeds
        return [false, true].contains { inFrame in
            NoodletNavigation.decide(url, shouldPerformDownload: false, linkActivated: link, mainFrame: true,
                                     sourceScheme: source, inFrame: inFrame, embeds: embeds) == .allow
        }
    }

    private static let respond: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Bool, UnsafePointer<CChar>?, Bool, Int32,
                                                UnsafePointer<CChar>?) -> Int32 = { _, uri, canShow, disposition, _, _, _ in
        let url = uri.map { String(cString: $0) }.flatMap(URL.init(string:))
        return NoodletNavigation.respond(to: url, canShow: canShow, disposition: disposition.map { String(cString: $0) } ?? "") == .allow ? 1 : 0
    }

    private static let committed: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void = { context, uri in
        let relay = page(context)
        let address = uri.map { String(cString: $0) } ?? ""
        guard address != "about:blank", URL(string: address).map(NoodletPackageSite.contains) != true else { return }
        Task { @MainActor in
            guard let page = relay.page else { return }
            page.log.append("navigation", "The page left its package for \(URL(string: address)?.host ?? "another page").")
            page.end("It left its package.")
        }
    }

    private static let loaded: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Bool) -> Void = { context, error, _ in
        let relay = page(context)
        let message = error.map { String(cString: $0) }
        Task { @MainActor in relay.page?.finishLoad(message.map { AppletError($0) }) }
    }

    private static let ended: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void = { context, reason in
        let relay = page(context)
        let reason = reason.map { String(cString: $0) } ?? "Its web process ended."
        Task { @MainActor in relay.page?.end(reason) }
    }

    private func end(_ reason: String) {
        finishLoad(AppletError(reason))
        let failed = failed
        stop()
        failed?(reason)
    }
}
