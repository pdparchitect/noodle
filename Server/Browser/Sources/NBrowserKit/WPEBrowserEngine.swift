// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import BrowserService
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import NoodleWPE
import NoodletFormat
import SurfaceEncoding

/// Browsers' pages in WPE WebKit, headless: what Apple's WebKit is to Noodle Browser on a Mac. Each browser keeps its
/// cookies, storage and caches apart, in a session of its own; what its tabs are asked is the dispatcher's.
@MainActor public final class WPEBrowserEngine: BrowserEngine {
    /// The size pages are drawn at, as a Mac's browser draws its pages for bots.
    public nonisolated static let width = 1280, height = 800
    public weak var dispatcher: BrowserDispatcher?
    /// Where each browser's website data is kept, in a folder of its own.
    private let root: URL
    /// Whether pages may reach this machine and its network.
    private let localNetwork: Bool
    private let largest: UInt64
    private var sessions: [UUID: (pointer: OpaquePointer, relay: Unmanaged<SessionRelay>)] = [:]
    private var downloads: [UInt: Download] = [:]

    /// What WebKit's thread reaches a browser's session through.
    final class SessionRelay: @unchecked Sendable {
        let browserID: UUID
        let beforeLaunch = nw_launch_sequence()
        weak var engine: WPEBrowserEngine?
        init(browserID: UUID, engine: WPEBrowserEngine) { self.browserID = browserID; self.engine = engine }
    }

    /// A download under way, known to the dispatcher by this object.
    final class Download {
        let browserID: UUID
        let incoming: URL
        var destination: URL?
        /// Why nbrowserd stopped it, which says more than the cancel WebKit reports.
        var refused: String?
        init(browserID: UUID, incoming: URL) { self.browserID = browserID; self.incoming = incoming }
    }

    /// `webkit` is the WebKit nbrowserd carries, if it carries one.
    public init(data: URL, webkit: URL? = nil, localNetwork: Bool = false, largestDownload: UInt64 = WPEBrowserEngine.largestDownload) {
        root = data
        self.localNetwork = localNetwork
        self.largest = largestDownload
        WPEWebKit.start(scheme: nil, webkit: webkit, data: data)
        nw_frame_extension(Bundle.module.bundleURL.path)
    }

    public func makeTab(browserID: UUID, info: BrowserTabInfo) throws -> any BrowserEngineTab {
        try WPETab(browserID: browserID, info: info, engine: self, session: session(browserID),
                   filters: root.appendingPathComponent("ContentRules", isDirectory: true),
                   rules: localNetwork ? nil : NoodletManifest.localNetworkRules)
    }

    // Never block the main actor while another browser is handling a request.
    var waitForLaunches: @Sendable (UInt64, UInt64) async -> Bool = { before, through in
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                done.resume(returning: nw_wait_for_launches(before, through))
            }
        }
    }

    public func removeWebsiteData(of browserID: UUID) async throws {
        if let session = sessions.removeValue(forKey: browserID) {
            // stop() has detached the tabs. A process starting for an abandoned navigation may
            // still need this browser's directories. Leave the session intact if it never answers.
            let before = session.relay.takeUnretainedValue().beforeLaunch
            let through = nw_launch_sequence()
            guard await waitForLaunches(before, through) else {
                sessions[browserID] = session
                throw BrowserError("WebKit has not confirmed startup. Try deleting this browser again in 30 seconds.")
            }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let call = Unmanaged.passRetained(WPECall(done)).toOpaque()
                nw_session_clear(session.pointer, call) { call, _ in
                    Unmanaged<WPECall<CheckedContinuation<Void, Never>>>.fromOpaque(call!).takeRetainedValue().value.resume()
                }
            }
            nw_session_free(session.pointer)
            session.relay.release()
        }
        // WebKit's network process may still be letting go of a file or two as the folder goes.
        let folder = folder(browserID)
        for _ in 0..<3 where FileManager.default.fileExists(atPath: folder.path) { try? FileManager.default.removeItem(at: folder) }
        if FileManager.default.fileExists(atPath: folder.path) { throw BrowserError("Could not delete this browser's website data.") }
    }

    /// Ends every browser's session, as nbrowserd stops.
    public func shutdown() {
        if let first = sessions.values.map({ $0.relay.takeUnretainedValue().beforeLaunch }).min() {
            _ = nw_wait_for_launches(first, nw_launch_sequence())
        }
        for session in sessions.values {
            nw_session_free(session.pointer)
            session.relay.release()
        }
        sessions.removeAll()
    }

    private func folder(_ browserID: UUID) -> URL { root.appendingPathComponent(browserID.uuidString.lowercased(), isDirectory: true) }

    private func session(_ browserID: UUID) throws -> OpaquePointer {
        if let session = sessions[browserID] { return session.pointer }
        let folder = folder(browserID)
        let data = folder.appendingPathComponent("Data"), cache = folder.appendingPathComponent("Cache")
        for place in [data, cache] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let relay = Unmanaged.passRetained(SessionRelay(browserID: browserID, engine: self))
        var callbacks = NWSessionCallbacks(download: Self.download, download_finished: Self.downloadFinished)
        guard let pointer = nw_session_new(data.path, cache.path, folder.appendingPathComponent("Incoming").path, largest,
                                          localNetwork, &callbacks, relay.toOpaque()) else {
            relay.release()
            if !localNetwork, let reason = nw_proxy_error() { throw BrowserError(String(cString: reason)) }
            throw BrowserError("WebKit could not keep this browser's data.")
        }
        sessions[browserID] = (pointer, relay)
        return pointer
    }

    // MARK: Downloads

    /// What a browser here downloads at most: pages start downloads without a click, so each is bounded, and so is how
    /// many run at once.
    public nonisolated static let largestDownload: UInt64 = 2 << 30
    static let downloadsAtOnce = 4

    private func began(_ handle: UInt, browserID: UUID, suggested: String, incoming: URL) {
        guard let dispatcher else { return nw_download_cancel(UnsafeMutableRawPointer(bitPattern: handle)) }
        let download = Download(browserID: browserID, incoming: incoming)
        if downloads.values.filter({ $0.browserID == browserID }).count >= Self.downloadsAtOnce {
            download.refused = "This browser already has \(Self.downloadsAtOnce) downloads under way."
        }
        downloads[handle] = download
        dispatcher.track(ObjectIdentifier(download), browserID: browserID, cancel: { nw_download_cancel(UnsafeMutableRawPointer(bitPattern: handle)) })
        download.destination = dispatcher.downloadDestination(for: ObjectIdentifier(download), suggestedFilename: suggested)
        if download.destination == nil || download.refused != nil { nw_download_cancel(UnsafeMutableRawPointer(bitPattern: handle)) }
    }

    private func finished(_ handle: UInt, error: String?) {
        guard let download = downloads.removeValue(forKey: handle) else { return }
        var failure = (download.refused ?? error).map { BrowserError($0) as Error }
        if failure == nil, let destination = download.destination {
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: download.incoming, to: destination)
            } catch { failure = error }
        }
        if failure != nil { try? FileManager.default.removeItem(at: download.incoming) }
        dispatcher?.downloadFinished(ObjectIdentifier(download), error: failure)
    }

    private static let download: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                                                 UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void = {
        context, download, _, _, suggested, path in
        let relay = Unmanaged<SessionRelay>.fromOpaque(context!).takeUnretainedValue()
        let handle = UInt(bitPattern: download)
        let name = suggested.map { String(cString: $0) } ?? "download"
        let incoming = URL(fileURLWithPath: path.map { String(cString: $0) } ?? "/nonexistent")
        DispatchQueue.main.async {
            MainActor.assumeIsolated { relay.engine?.began(handle, browserID: relay.browserID, suggested: name, incoming: incoming) }
        }
    }

    private static let downloadFinished: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void = {
        context, download, error in
        let relay = Unmanaged<SessionRelay>.fromOpaque(context!).takeUnretainedValue()
        let handle = UInt(bitPattern: download)
        let message = error.map { String(cString: $0) }
        DispatchQueue.main.async { MainActor.assumeIsolated { relay.engine?.finished(handle, error: message) } }
    }
}

/// One tab's page in WPE WebKit. What bots and people ask of it is the shared rules', in `BrowserEngineTab`'s extensions
/// and the dispatcher; this is only how WebKit does it.
@MainActor final class WPETab: BrowserEngineTab {
    /// Where bots' and the dispatcher's own scripts run, out of the page's reach.
    static let controlWorld = "NoodleBrowserControl"

    let id: UUID
    let browserID: UUID
    var dispatcher: BrowserDispatcher? { engine?.dispatcher }
    var info: BrowserTabInfo
    var page = BrowserPageState()
    private(set) var isStopped = false
    private var document = NSObject()
    private final class Frame {
        let name: String
        init(_ name: String) { self.name = name }
    }
    private var children: [String: BrowserFrame] = [:]
    var pageFrames: [String: BrowserFrame] {
        var frames = children
        frames["main"] = BrowserFrame(isMain: true, url: info.url, handle: document)
        return frames
    }

    private weak var engine: WPEBrowserEngine?
    private var pointer: OpaquePointer?
    private let relay: Unmanaged<Relay>
    private var position: CGPoint?
    private var pressed = false
    private var reply: UInt?
    private(set) var dialog: BrowserDialog?
    private var upload: (urls: [URL], continuation: CheckedContinuation<Void, Error>?)?
    /// The last picture taken for a screenshot, for its preview.
    private var lastPicture: WPEPicture?
    var watched = false
    private(set) var attended = false
    private var attention: Task<Void, Never>?
    var mediaResting = false
    var mustKeepRunning: Bool { dialog != nil || upload != nil || watched }

    /// What WebKit's thread reaches the tab through: it may outlive the tab.
    final class Relay: @unchecked Sendable {
        weak var tab: WPETab?
        /// Whether its page stays off this machine and its network, read on WebKit's thread.
        let keepsLocal: Bool
        init(keepsLocal: Bool) { self.keepsLocal = keepsLocal }
    }

    init(browserID: UUID, info: BrowserTabInfo, engine: WPEBrowserEngine, session: OpaquePointer, filters: URL, rules: String?) throws {
        id = info.id
        self.browserID = browserID
        self.info = info
        self.engine = engine
        relay = .passRetained(Relay(keepsLocal: rules != nil))
        try FileManager.default.createDirectory(at: filters, withIntermediateDirectories: true)
        var callbacks = NWCallbacks(message: nil, scheme: nil, navigate: Self.navigate, respond: Self.respond, committed: Self.committed,
                                    loaded: Self.loaded, ended: Self.ended, started: Self.started, changed: Self.changed,
                                    dialog: Self.dialog, popup: Self.popup, choose: Self.choose, closed: Self.closed, frame: Self.frame)
        let muted = (try? engine.dispatcher?.library.profile(browserID).muted) ?? true
        var error: UnsafeMutablePointer<CChar>?
        let made = withCStrings([BrowserWebMCP.source]) { frameScripts in
            filters.path.withCString { filterPath in
                withOptionalCString(rules) { rulesPointer in
                    var setup = NWPageSetup(data_directory: nil, cache_directory: nil, session: session,
                                            width: Int32(WPEBrowserEngine.width), height: Int32(WPEBrowserEngine.height),
                                            scripts: nil, script_count: 0,
                                            frame_scripts: frameScripts.baseAddress, frame_script_count: frameScripts.count,
                                            content_rules: rulesPointer, filter_store: filterPath, muted: muted, popups: true, local_network: false)
                    return nw_page_new(&setup, &callbacks, relay.toOpaque(), &error)
                }
            }
        }
        guard let made else {
            relay.release()
            let message = error.map { String(cString: $0) } ?? "WebKit could not make the page."
            nw_free(error)
            throw BrowserError(message)
        }
        pointer = made
        relay.takeUnretainedValue().tab = self
    }

    // MARK: Navigation

    func navigate(_ url: URL) {
        info.error = nil
        if relay.takeUnretainedValue().keepsLocal, NoodletManifest.isLocalNetwork(url.absoluteString) {
            info.error = Self.localAddress
            dispatcher?.saveTab(self)
            return
        }
        if let pointer { nw_page_load(pointer, url.absoluteString) }
    }
    static let localAddress = "This address is on the server or its local network, which its browsers don’t reach."
    func goBack() { if let pointer { nw_page_go(pointer, 0) } }
    func goForward() { if let pointer { nw_page_go(pointer, 1) } }
    func reload() { if let pointer { nw_page_go(pointer, 2) } }
    func stopLoading() { if let pointer { nw_page_go(pointer, 3) } }
    /// A page that stopped loads its address again rather than its history, which WPE keeps only while it runs.
    var history: Any? { get { nil } set {} }

    func stop() {
        guard !isStopped else { return }
        resetPointer()
        isStopped = true
        attention?.cancel(); attention = nil
        finishUpload(.failure(BrowserError("Tab closed during upload.")))
        answerDialog(accept: false, text: nil)
        if let pointer {
            nw_page_stop(pointer)
            self.pointer = nil
            relay.release()
        }
    }

    // MARK: Scripts

    func run(_ source: String, arguments: [String: Any], in frame: BrowserFrame?, world: BrowserScriptWorld, limit: Duration) async throws -> Any? {
        guard let pointer, !isStopped else { throw BrowserError("Tab is closed.") }
        let name = (frame?.handle as? Frame)?.name
        let current = name.flatMap { children[$0]?.handle }
        if let frame, frame.handle !== (frame.isMain ? document : current) {
            throw BrowserError("Frame is no longer available. Inspect the page again.")
        }
        let body = try Self.body(source, arguments: arguments)
        let json = try await Self.within(limit) {
            do { return try await WPEWebKit.evaluate(pointer, body, world: world == .control ? Self.controlWorld : nil, frame: name) }
            catch { throw Self.scriptError(error) }
        }
        let value = try JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed])
        return value is NSNull ? nil : value
    }

    /// What `work` answers, or a timeout once `limit` passes, whichever comes first; the page may answer later, to nobody.
    private static func within<T>(_ limit: Duration, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once(continuation)
            Task { @MainActor in
                do { once.finish(.success(try await work())) } catch { once.finish(.failure(error)) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                once.finish(.failure(BrowserError("Browser operation timed out. Inspect its state before retrying.")))
            }
        }
    }

    /// `source` as a function's body, with each argument a variable of its own, as Apple's WebKit gives them.
    static func body(_ source: String, arguments: [String: Any]) throws -> String {
        guard !arguments.isEmpty else { return source }
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        let literal = String(decoding: try JSONSerialization.data(withJSONObject: [encoded]), as: UTF8.self).dropFirst().dropLast()
        let names = arguments.keys.sorted().joined(separator: ", ")
        return "const { \(names) } = JSON.parse(\(literal));\n\(source)"
    }

    /// A script's exception in the page's own words, such as "Element not found"; a plain Error's name is left out, as
    /// on a Mac.
    static func scriptError(_ error: Error) -> Error {
        let message = error.localizedDescription
        return BrowserError(message.hasPrefix("Error: ") ? String(message.dropFirst(7)) : message)
    }

    // MARK: Input

    var pointerState: BrowserPointerState {
        .init(x: Double(position?.x ?? 0), y: Double(position?.y ?? 0), visible: position != nil, pressed: pressed)
    }

    func movePointer(to point: CGPoint) throws {
        guard let pointer, point.x >= 0, point.y >= 0, point.x < Double(WPEBrowserEngine.width), point.y < Double(WPEBrowserEngine.height) else {
            throw BrowserError("Pointer is outside the browser viewport.")
        }
        nw_page_pointer(pointer, 0, pressed ? 1 : 0, point.x, point.y, 0)
        position = point
    }

    func pressPointer(count: Int) throws {
        guard !pressed else { throw BrowserError("Mouse is already pressed.") }
        guard let position else { throw BrowserError("Move the mouse to a target before pressing it.") }
        guard let pointer else { throw BrowserError("Browser viewport is unavailable.") }
        nw_page_pointer(pointer, 1, 1, position.x, position.y, UInt32(max(count, 1)))
        pressed = true
    }

    func releasePointer(count: Int) throws {
        guard pressed, let position else { throw BrowserError("Mouse is not pressed.") }
        pressed = false
        guard let pointer else { throw BrowserError("Browser viewport is unavailable.") }
        nw_page_pointer(pointer, 2, 1, position.x, position.y, UInt32(max(count, 1)))
    }

    func clearPointer() {
        if let pointer, position != nil {
            nw_page_pointer(pointer, 0, 0, -100, -100, 0)
            if pressed { nw_page_pointer(pointer, 2, 1, -100, -100, 1) }
        }
        pressed = false
        position = nil
    }

    /// The keys bots press by name, as WPE knows them.
    static let keys: [String: UInt32] = ["Enter": 0xff0d, "Tab": 0xff09, "Escape": 0xff1b, "Backspace": 0xff08, "Space": 0x20,
                                         "ArrowLeft": 0xff51, "ArrowUp": 0xff52, "ArrowRight": 0xff53, "ArrowDown": 0xff54]

    func press(_ key: String) throws {
        guard let value = Self.keys[key], let pointer else { throw BrowserError("Unsupported key or unavailable tab.") }
        nw_page_key(pointer, value, true)
        nw_page_key(pointer, value, false)
    }

    func paste(_ text: String) async throws {
        guard let pointer, !isStopped else { throw BrowserError("Tab is closed.") }
        try await WPEWebKit.paste(text, into: pointer)
    }

    func apply(_ input: SurfaceInput) throws {
        guard let pointer else { return }
        switch input {
        case .paste: throw BrowserError("Paste needs the active tab.")
        case .pointer(let phase, let x, let y, let count): point(pointer, phase, button: 1, x: x, y: y, count: count)
        case .secondary(let phase, let x, let y): point(pointer, phase, button: 3, x: x, y: y, count: 1)
        // Content moves by `dx`, `dy` as the live view sends them; WPE's deltas point the other way.
        case .scroll(let x, let y, let dx, let dy): nw_page_scroll(pointer, x, y, -dx, -dy)
        case .key(let key):
            let names: [SurfaceInput.Key: String] = [.enter: "Enter", .tab: "Tab", .escape: "Escape", .backspace: "Backspace",
                                                     .space: "Space", .left: "ArrowLeft", .right: "ArrowRight", .up: "ArrowUp", .down: "ArrowDown"]
            if let name = names[key] { try press(name) }
        case .text(let text):
            for scalar in text.unicodeScalars {
                let value = nw_keyval(scalar.value)
                nw_page_key(pointer, value, true)
                nw_page_key(pointer, value, false)
            }
        case .hold(let key, let down):
            guard let value = Self.keys[key] ?? key.unicodeScalars.first.map({ nw_keyval($0.value) }) else { return }
            nw_page_key(pointer, value, down)
        }
    }

    private func point(_ pointer: OpaquePointer, _ phase: SurfaceInput.Phase, button: UInt32, x: Double, y: Double, count: Int) {
        switch phase {
        case .move: nw_page_pointer(pointer, 0, 0, x, y, 0)
        case .drag: nw_page_pointer(pointer, 0, button, x, y, 0)
        case .down: nw_page_pointer(pointer, 1, button, x, y, UInt32(max(count, 1)))
        case .up: nw_page_pointer(pointer, 2, button, x, y, UInt32(max(count, 1)))
        }
    }

    // MARK: Pictures

    /// What the page shows, with the bot's pointer on it.
    func picture() async throws -> WPEPicture {
        guard let pointer, !isStopped else { throw BrowserError("Tab is closed.") }
        let state = pointerState
        // A page stuck in a loop never draws; the Mac gives up on it after as long.
        var picture = try await Self.within(.seconds(20)) {
            do { return try await WPEWebKit.picture(pointer) } catch { throw BrowserError(error.localizedDescription) }
        }
        if state.visible { picture.drawPointer(at: CGPoint(x: state.x, y: state.y), pressed: state.pressed) }
        return picture
    }

    func snapshot() async throws -> Data {
        let picture = try await picture()
        lastPicture = picture
        do { return try picture.png() } catch { throw BrowserError("Could not encode screenshot.") }
    }

    func preview(of snapshot: Data) throws -> Data? {
        guard let picture = lastPicture else { return nil }
        return JPEG.encode([UInt8](picture.pixels), width: picture.width, height: picture.height, stride: picture.stride, quality: 60)
    }

    // MARK: Dialogs and uploads

    func answerDialog(accept: Bool, text: String?) {
        let held = reply
        reply = nil
        dialog = nil
        if let held { nw_dialog_answer(UnsafeMutableRawPointer(bitPattern: held), accept, text) }
    }

    func attach(_ files: [URL], target: String, frame: String?) async throws {
        guard upload == nil else { throw BrowserError("An upload is already pending.") }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            upload = (files, continuation)
            Task { [weak self] in
                guard let self else { return }
                do {
                    _ = try await self.evaluate("const e=document.querySelector(target); if(!e || e.tagName !== 'INPUT' || e.type !== 'file') throw Error('Target must be a file input'); return await new Promise((resolve,reject)=>{const timer=setTimeout(()=>{e.removeEventListener('change',changed,true);reject(Error('Upload selection did not complete'))},8000);function changed(){clearTimeout(timer);resolve(true)}e.addEventListener('change',changed,{once:true,capture:true});e.click()});", arguments: ["target": target], frame: frame, world: .control)
                    self.finishUpload(.success(()))
                } catch { self.finishUpload(.failure(error)) }
            }
        }
    }

    private func finishUpload(_ result: Result<Void, Error>) {
        let pending = upload
        upload = nil
        pending?.continuation?.resume(with: result)
    }

    func mute(_ muted: Bool) { if let pointer { nw_page_set_muted(pointer, muted) } }

    func attend(for span: Duration) {
        attention?.cancel()
        attended = true
        attention = Task { [weak self] in
            do { try await Task.sleep(for: span) } catch { return }
            self?.attended = false
        }
    }
    func endAttention() { attention?.cancel(); attention = nil; attended = false }

    // MARK: From WebKit's thread, in order, on the main thread

    private static func on(_ context: UnsafeMutableRawPointer?, _ work: @escaping @MainActor (WPETab) -> Void) {
        let relay = Unmanaged<Relay>.fromOpaque(context!).takeUnretainedValue()
        DispatchQueue.main.async { MainActor.assumeIsolated { if let tab = relay.tab, !tab.isStopped { work(tab) } } }
    }

    private static let navigate: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Bool, UnsafePointer<CChar>?) -> Bool = {
        context, uri, _, _ in
        guard let url = uri.map({ String(cString: $0) }).flatMap(URL.init(string:)) else { return false }
        if Unmanaged<Relay>.fromOpaque(context!).takeUnretainedValue().keepsLocal, NoodletManifest.isLocalNetwork(url.absoluteString) {
            on(context) { tab in
                tab.info.error = WPETab.localAddress
                tab.dispatcher?.saveTab(tab)
            }
            return false
        }
        if WPETab.permitsNavigation(url) { return true }
        on(context) { tab in
            tab.info.error = "This link requires an external application."
            tab.dispatcher?.saveTab(tab)
        }
        return false
    }

    private static let respond: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Bool, UnsafePointer<CChar>?, Bool, Int32,
                                                UnsafePointer<CChar>?) -> Int32 = { context, uri, canShow, _, main, status, headers in
        guard let url = uri.map({ String(cString: $0) }).flatMap(URL.init(string:)) else { return 0 }
        var fields: [String: String] = [:]
        for line in (headers.map { String(cString: $0) } ?? "").split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            fields[name] = fields[name].map { "\($0), \(value)" } ?? value
        }
        guard let response = HTTPURLResponse(url: url, statusCode: Int(status), httpVersion: nil, headerFields: fields) else { return 1 }
        let download = WPETab.downloads(response, canShow: canShow)
        on(context) { tab in tab.page.received(response, isMain: main) }
        return download ? 2 : 1
    }

    private static let frame: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void = {
        context, name, uri in
        let key = String(cString: name!), address = uri.map { String(cString: $0) }
        on(context) { tab in
            tab.children[key] = address.map { BrowserFrame(isMain: false, url: $0, handle: Frame(key)) }
        }
    }

    private static let started: @convention(c) (UnsafeMutableRawPointer?) -> Void = { context in
        on(context) { tab in
            tab.document = NSObject()
            tab.children.removeAll()
            if tab.dialog != nil { tab.answerDialog(accept: false, text: nil) }
            tab.pageStarted()
        }
    }

    private static let changed: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, Bool) -> Void = {
        context, uri, title, loading in
        let address = uri.map { String(cString: $0) } ?? "", name = title.map { String(cString: $0) } ?? ""
        on(context) { tab in
            if !address.isEmpty { tab.info.url = address }
            tab.info.title = !name.isEmpty ? name : (URL(string: tab.info.url)?.host ?? "New Tab")
            tab.info.loading = loading
            tab.pageChanged()
        }
    }

    private static let committed: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void = { context, _ in
        on(context) { tab in tab.page.committed() }
    }

    private static let loaded: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Bool) -> Void = { context, error, interrupted in
        let message = error.map { String(cString: $0) }
        on(context) { tab in
            guard let message else {
                tab.page.finishedLoading()
                tab.info.loading = false
                tab.pageChanged()
                return
            }
            guard !interrupted else { return }
            tab.info.error = message
            tab.info.loading = false
            tab.dispatcher?.saveTab(tab)
        }
    }

    private static let ended: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void = { context, _ in
        on(context) { tab in
            tab.children.removeAll()
            tab.resetPointer()
            tab.info.error = "Page process stopped. Reload this tab to continue."
            tab.info.loading = false
            tab.dispatcher?.saveTab(tab)
        }
    }

    private static let dialog: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?,
                                               UnsafePointer<CChar>?) -> Void = { context, dialog, kind, message, text in
        let handle = UInt(bitPattern: dialog)
        let words = message.map { String(cString: $0) } ?? "", defaultText = text.map { String(cString: $0) }
        let relay = Unmanaged<Relay>.fromOpaque(context!).takeUnretainedValue()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let tab = relay.tab, !tab.isStopped else { return nw_dialog_answer(UnsafeMutableRawPointer(bitPattern: handle), false, nil) }
                tab.answerDialog(accept: false, text: nil)
                tab.dialog = BrowserDialog(kind: kind == 0 ? "alert" : kind == 2 ? "prompt" : "confirm", message: words,
                                           defaultText: defaultText, origin: URL(string: tab.info.url)?.host ?? "")
                tab.reply = handle
            }
        }
    }

    private init(opener: WPETab, info: BrowserTabInfo, pointer: OpaquePointer, relay: Unmanaged<Relay>) {
        id = info.id
        browserID = opener.browserID
        self.info = info
        engine = opener.engine
        self.pointer = pointer
        self.relay = relay
        relay.takeUnretainedValue().tab = self
    }

    // WebKit needs the view synchronously. Hand the dispatcher its relay before any of the child's events,
    // without waiting on the main actor (which can itself be waiting on WebKit).
    private static let popup: @convention(c) (UnsafeMutableRawPointer?, OpaquePointer?) -> UnsafeMutableRawPointer? = { context, pointer in
        let opener = Unmanaged<Relay>.fromOpaque(context!).takeUnretainedValue()
        let child = Unmanaged.passRetained(Relay(keepsLocal: opener.keepsLocal))
        let handle = UInt(bitPattern: pointer)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let page = OpaquePointer(bitPattern: handle)!
                var adopted = false
                if let tab = opener.tab, !tab.isStopped {
                    _ = tab.dispatcher?.popup(from: tab, seen: false) { info in
                        adopted = true
                        return WPETab(opener: tab, info: info, pointer: page, relay: child)
                    }
                }
                if !adopted { nw_page_stop(page); child.release() }
            }
        }
        return child.toOpaque()
    }

    private static let choose: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Bool) -> Void = { context, request, multiple in
        let handle = UInt(bitPattern: request)
        let relay = Unmanaged<Relay>.fromOpaque(context!).takeUnretainedValue()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let request = UnsafeMutableRawPointer(bitPattern: handle)
                guard let tab = relay.tab, !tab.isStopped, let pending = tab.upload else {
                    nw_choose_files(request, nil, 0)
                    relay.tab?.info.error = "Use the upload command to provide files."
                    if let tab = relay.tab { tab.dispatcher?.saveTab(tab) }
                    return
                }
                guard multiple || pending.urls.count == 1 else {
                    nw_choose_files(request, nil, 0)
                    return tab.finishUpload(.failure(BrowserError("This upload control does not accept these files.")))
                }
                withCStrings(pending.urls.map(\.path)) { nw_choose_files(request, $0.baseAddress, $0.count) }
            }
        }
    }

    private static let closed: @convention(c) (UnsafeMutableRawPointer?) -> Void = { context in
        on(context) { tab in try? tab.dispatcher?.closeTab(browserID: tab.browserID, tabID: tab.id) }
    }
}

/// The first of a page's answer and its time running out.
@MainActor private final class Once<T> {
    private var continuation: CheckedContinuation<T, Error>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    func finish(_ result: Result<T, Error>) {
        let value = continuation
        continuation = nil
        value?.resume(with: result)
    }
}

extension WPEPicture {
    /// The bot's pointer, a ring that fills while pressed, as the Mac draws it over the page.
    mutating func drawPointer(at point: CGPoint, pressed: Bool) {
        let radius = 9.0, ring = 2.5
        let (width, height, stride) = (self.width, self.height, self.stride)
        pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            let x0 = max(0, Int(point.x - radius - 1)), x1 = min(width - 1, Int(point.x + radius + 1))
            let y0 = max(0, Int(point.y - radius - 1)), y1 = min(height - 1, Int(point.y + radius + 1))
            guard x0 <= x1, y0 <= y1 else { return }
            for y in y0...y1 {
                for x in x0...x1 {
                    let distance = ((Double(x) - point.x) * (Double(x) - point.x) + (Double(y) - point.y) * (Double(y) - point.y)).squareRoot()
                    guard distance <= radius else { continue }
                    let edge = distance > radius - ring
                    guard edge || pressed else { continue }
                    let at = y * stride + x * 4
                    // An accent blue ring with a white rim, opaque: BGRA.
                    let colour: [UInt8] = distance > radius - 1 ? [255, 255, 255, 255] : [230, 122, 10, 255]
                    for channel in 0..<4 { bytes[at + channel] = colour[channel] }
                }
            }
        }
    }
}
