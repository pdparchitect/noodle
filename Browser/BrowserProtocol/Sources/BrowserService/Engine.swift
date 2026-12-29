// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The web engine a host runs browsers' pages in: Apple's WebKit on a Mac, WPE WebKit on a server.
@MainActor public protocol BrowserEngine: AnyObject {
    /// A tab showing nothing yet, in the browser's own cookies and storage.
    func makeTab(browserID: UUID, info: BrowserTabInfo) throws -> any BrowserEngineTab
    /// Deletes the browser's cookies, storage and caches, once none of its tabs is left.
    func removeWebsiteData(of browserID: UUID) async throws

    // A host whose windows show the tabs adds these.

    /// A page is about to stop, though its tab stays.
    func pageWillStop(_ tab: any BrowserEngineTab)
    /// A tab is gone for good.
    func tabClosed(_ tabID: UUID)
}

extension BrowserEngine {
    public func pageWillStop(_ tab: any BrowserEngineTab) {}
    public func tabClosed(_ tabID: UUID) {}
}

/// Where a script runs: among the page's own scripts, or apart from them, where they cannot see or change it.
public enum BrowserScriptWorld: Sendable { case page, control }

/// One document's frame. `handle` is the engine's own, the same object for as long as it means the same frame.
@MainActor public struct BrowserFrame {
    public let isMain: Bool
    public let url: String
    public let handle: AnyObject
    public init(isMain: Bool, url: String, handle: AnyObject) {
        self.isMain = isMain; self.url = url; self.handle = handle
    }
}

/// A browser's tab in a host's web engine. What bots and people ask of it is worked out in `BrowserDispatcher` and
/// the extensions beside it, the same in every engine.
@MainActor public protocol BrowserEngineTab: AnyObject {
    var id: UUID { get }
    var browserID: UUID { get }
    var dispatcher: BrowserDispatcher? { get }
    var info: BrowserTabInfo { get set }
    /// What is known of the page, kept here for the shared rules; an engine only stores it and says when documents change.
    var page: BrowserPageState { get set }
    /// The page's frames, by the name bots use; `main` is the page itself.
    var pageFrames: [String: BrowserFrame] { get }
    var isStopped: Bool { get }

    func navigate(_ url: URL)
    func goBack()
    func goForward()
    func reload()
    func stopLoading()
    /// Ends the page and whatever waits on it.
    func stop()
    /// What goes back and forward, for a page that stopped and loads again.
    var history: Any? { get set }

    /// Runs `source` as the body of an async function in `frame`, the page itself when nil, with `arguments` as its
    /// variables, answering with its JSON value. A script's own error is thrown in its own words.
    func run(_ source: String, arguments: [String: Any], in frame: BrowserFrame?, world: BrowserScriptWorld, limit: Duration) async throws -> Any?

    /// Real input in the page, without the host's own pointer or keyboard. Points are from the viewport's top left.
    var pointerState: BrowserPointerState { get }
    func movePointer(to point: CGPoint) throws
    func pressPointer(count: Int) throws
    func releasePointer(count: Int) throws
    /// Takes the pointer off the page, releasing its button. Call `resetPointer` rather than this.
    func clearPointer()
    /// A key by its name, such as Enter or ArrowDown.
    func press(_ key: String) throws
    /// What a person watching live did.
    func apply(_ input: SurfaceInput) throws

    /// The page as a PNG, with the pointer on it.
    func snapshot() async throws -> Data
    /// A small JPEG of a snapshot, for a card in a conversation.
    func preview(of snapshot: Data) throws -> Data?

    /// The dialog the page waits on.
    var dialog: BrowserDialog? { get }
    func answerDialog(accept: Bool, text: String?)
    /// Gives files to the page's file input that `target` selects.
    func attach(_ files: [URL], target: String, frame: String?) async throws
    func mute(_ muted: Bool)

    /// The page draws as if seen, for someone watching live.
    var watched: Bool { get set }
    /// A bot used the tab lately, so the page draws as if seen.
    var attended: Bool { get }
    func attend(for span: Duration)
    func endAttention()
    /// Nobody used the page for a while, so its video and audio are suspended where they are.
    var mediaResting: Bool { get set }
    /// Waiting on a dialog, an upload or a script, or being watched; stopping the page would lose that.
    var mustKeepRunning: Bool { get }

    // A host whose windows show the tab adds these.

    /// Whether a person at the host sees it now.
    var isShown: Bool { get }
    /// How many times larger than its own points the page is drawn.
    var zoom: Double { get }
    /// A bot takes over from whoever used the page last.
    func beginAgentInteraction()
    /// Around finding a target and sending input to it, which must reach the same drawn page.
    func beginInput()
    func endInput()
}

extension BrowserEngineTab {
    public var isShown: Bool { false }
    public var zoom: Double { 1 }
    public func beginAgentInteraction() {}
    public func beginInput() {}
    public func endInput() {}
}

/// What the shared rules know of the page in a tab.
@MainActor public struct BrowserPageState {
    /// When a person, a bot or someone watching live last used the page, to the moment.
    public var lastActive = Date()
    /// A bot ran its own script in this page, which could have left listeners behind to read what a person
    /// types; nobody is offered to sign in to it until it loads again.
    public var botScripted = false
    /// The sign-in form last found for someone watching live: the token a fill must name, and the frame
    /// and origin it is in, nil being the main frame. Its fields stay in the control world of that frame,
    /// where the page cannot reach them.
    var signIn: (token: UUID, frame: BrowserFrame?, origin: String)?
    /// Frames where a person's password went in, by their key, emptied when the last viewer leaves.
    var signInFilled: [String: BrowserFrame?] = [:]
    /// Counts what took the pointer off the page, so input found for the page before it is not sent.
    var inputGeneration = 0
    private(set) var webMCPAllowed = true
    private(set) var webMCPFramePolicies: [String: Bool] = [:]
    private var finished = false
    private var visit: (id: UUID?, url: String, title: String)?

    public init() {}

    /// A response a document is made from says whether it may offer website tools.
    public mutating func received(_ response: URLResponse, isMain: Bool) {
        let permitted = BrowserWebMCP.permits(response)
        if isMain { webMCPAllowed = permitted }
        if let url = response.url, webMCPFramePolicies.count < 512 {
            webMCPFramePolicies[url.absoluteString.components(separatedBy: "#")[0]] = permitted
        }
    }
    /// The page left; what a person filled in it is gone, and a fill meant for it must not land on the next.
    public mutating func committed() { signIn = nil; signInFilled = [:]; botScripted = false }
    public mutating func finishedLoading() { finished = true }

    fileprivate mutating func started() {
        webMCPAllowed = false; webMCPFramePolicies.removeAll()
        finished = false; visit = nil
    }
    /// URL and title changes also come from the History API after the document finishes; a title change
    /// updates that visit, not a new one.
    fileprivate mutating func record(_ info: BrowserTabInfo, of browserID: UUID, in library: BrowserLibrary) throws {
        guard finished, !info.loading else { return }
        if visit?.url != info.url {
            visit = (try library.recordVisit(browserID, url: info.url, title: info.title), info.url, info.title)
        } else if let last = visit, last.title != info.title, let id = last.id {
            try library.updateHistoryTitle(browserID, visit: id, title: info.title)
            visit?.title = info.title
        }
    }
}

extension BrowserEngineTab {
    public var lastActive: Date { get { page.lastActive } set { page.lastActive = newValue } }

    /// Page-initiated loads never reach local files or other applications.
    public nonisolated static func permitsNavigation(_ url: URL) -> Bool {
        ["http", "https", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "")
    }
    /// Whether a response becomes a download rather than a page.
    public nonisolated static func downloads(_ response: URLResponse, canShow: Bool) -> Bool {
        let disposition = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        return !canShow || disposition.lowercased().hasPrefix("attachment")
    }

    /// An engine says a new document starts loading, before it tells the tab's new address.
    public func pageStarted() {
        page.started()
        resetPointer()
        info.error = nil
    }
    /// An engine says the address, title or loading state in `info` changed.
    public func pageChanged() {
        guard !isStopped, let dispatcher else { return }
        dispatcher.saveTab(self)
        // On a copy, as recording tells whoever watches the library, who may look at the page.
        var state = page
        do { try state.record(info, of: browserID, in: dispatcher.library) } catch { dispatcher.failed?(error.localizedDescription) }
        page = state
    }

    public func resetPointer() { page.inputGeneration += 1; clearPointer() }

    public func evaluate(_ source: String, arguments: [String: Any] = [:], frame: String? = nil,
                         world: BrowserScriptWorld = .page) async throws -> Any? {
        if dialog != nil { throw BrowserError("A page dialog is pending. Use dialog before continuing.") }
        var selected: BrowserFrame?
        if let frame, frame != "main" {
            guard let value = pageFrames[frame] else { throw BrowserError("Frame is no longer available. Inspect the page again.") }
            selected = value
        }
        return try await run(source, arguments: arguments, in: selected, world: world, limit: .seconds(20))
    }

    public func inspect(frame: String?) async throws -> String {
        let value = try await evaluate(try BrowserResources.script("Inspect"), frame: frame, world: .control)
        var result = value as? [String: Any] ?? [:]
        result["frames"] = pageFrames.map { ["id": $0.key, "url": $0.value.url, "main": $0.value.isMain] as [String: Any] }
        return String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self)
    }

    public func move(target: String?, x: Double?, y: Double?, frame: String?) async throws {
        beginInput(); defer { endInput() }
        let generation = page.inputGeneration
        let point: CGPoint
        if let target {
            guard let result = try await evaluate(try BrowserResources.script("PointerTarget"), arguments: ["target": target], frame: frame,
                                                  world: .control) as? [String: Any],
                  let px = jsonNumber(result["x"]), let py = jsonNumber(result["y"]) else { throw BrowserError("Could not resolve the mouse target.") }
            point = CGPoint(x: px * zoom, y: py * zoom)
        } else if let x, let y { point = CGPoint(x: x, y: y) }
        else if pointerState.visible { point = CGPoint(x: pointerState.x, y: pointerState.y) }
        else { throw BrowserError("Specify --target or --x and --y, or move the mouse first.") }
        guard !isStopped, generation == page.inputGeneration else { throw BrowserError("Page or pointer control changed. Inspect the page before retrying.") }
        guard (try dispatcher?.library.profile(browserID).paused) == false else { throw BrowserError("Agent control is paused for this browser.") }
        if dialog != nil { throw BrowserError("A page dialog is pending. Use dialog before continuing.") }
        try movePointer(to: point)
    }

    public func click(target: String?, x: Double?, y: Double?, frame: String?, count: Int = 1) async throws {
        beginInput(); defer { endInput() }
        guard !pointerState.pressed else { throw BrowserError("Mouse is already pressed.") }
        try await move(target: target, x: x, y: y, frame: frame)
        for number in 1...count { try pressPointer(count: number); try releasePointer(count: number) }
    }

    func fill(_ target: String, with text: String, frame: String?) async throws {
        _ = try await evaluate("const e=document.querySelector(target); if(!e) throw Error('Element not found'); if(e.type==='file') throw Error('Use upload for file inputs'); e.focus(); if(e.isContentEditable){e.textContent=text;} else {const p=e.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:e.tagName==='SELECT'?HTMLSelectElement.prototype:HTMLInputElement.prototype; Object.getOwnPropertyDescriptor(p,'value').set.call(e,text);} e.dispatchEvent(new Event('input',{bubbles:true})); e.dispatchEvent(new Event('change',{bubbles:true})); return true;", arguments: ["target": target, "text": text], frame: frame)
    }

    func scroll(_ target: String?, x: Double, y: Double, frame: String?) async throws {
        _ = try await evaluate("const e=target?document.querySelector(target):window; if(!e) throw Error('Element not found'); e.scrollBy(x,y); return true;", arguments: ["target": target ?? "", "x": x, "y": y], frame: frame)
    }

    /// Runs a bot's own script, answering with its value as JSON.
    func evaluateForBot(_ script: String, frame: String?) async throws -> String {
        // The bot's script may leave listeners behind in the page; a person is not offered to sign in to it.
        page.botScripted = true
        let result = try await evaluate("return JSON.stringify(await (async()=>{\n\(script)\n})());", frame: frame)
        let text = result as? String ?? "null"
        guard text.utf8.count <= 2 * 1_048_576 else { throw BrowserError("JavaScript result exceeds 2 MiB. Return less data.") }
        return text
    }
}

/// A number in a script's answer, however the engine carries it.
func jsonNumber(_ value: Any?) -> Double? {
    (value as? Double) ?? (value as? Int).map(Double.init) ?? (value as? NSNumber)?.doubleValue
}
