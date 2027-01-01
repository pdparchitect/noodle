// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import Foundation

/// What can be clicked in a tab strip, and in the navigation row a live view adds below it.
public enum BrowserTabStripTarget: Hashable {
    case tab(UUID), close(UUID), newTab
    case back, forward, reload, address
}

/// What is typed into a live view's address bar. The first key replaces the address, as
/// selecting it first would; Return goes to what is there and Escape leaves it.
public struct BrowserAddressDraft: Equatable {
    public enum Outcome: Equatable { case go(String), cancel }

    public private(set) var text: String
    private var untouched = true

    public init(address: String) { text = address == "about:blank" ? "" : address }

    public mutating func take(_ input: SurfaceInput) -> Outcome? {
        switch input {
        case .text(let typed), .paste(let typed):
            text = untouched ? typed : text + typed
        case .key(.space):
            text = untouched ? " " : text + " "
        case .key(.backspace):
            text = untouched ? "" : String(text.dropLast())
        case .key(.enter):
            return .go(text)
        case .key(.escape):
            return .cancel
        default:
            return nil
        }
        untouched = false
        return nil
    }
}

/// What someone watching a browser live does to it. Its host draws the tabs, navigation and address above the
/// selected tab: clicks there select, close and open tabs, go back, forward and reload, and start typing an
/// address, as a browser window's do. Everything else reaches the page.
@MainActor public final class BrowserLiveControls {
    private let browserID: UUID
    private weak var dispatcher: BrowserDispatcher?
    private let searchEngine: () -> String
    /// Whether the button went down on the chrome, so its drag and release go there too.
    private var pressedOnStrip: Bool?
    /// What is being typed into the address bar, while it has the keyboard.
    public private(set) var draft: BrowserAddressDraft?
    /// Where the page starts in the picture last shown, below the chrome.
    public var top: CGFloat

    public init(browserID: UUID, dispatcher: BrowserDispatcher, top: CGFloat, searchEngine: @escaping () -> String) {
        self.browserID = browserID; self.dispatcher = dispatcher; self.top = top; self.searchEngine = searchEngine
    }

    /// The address to draw, including any edits that have yet to be submitted.
    public func address(in profile: BrowserProfile) -> String {
        if let draft { return draft.text }
        let url = profile.tabs.first { $0.id == profile.selectedTabID }?.url ?? ""
        return BrowserAddressDraft(address: url).text
    }

    /// `target` says what of the host's own drawing is under a point.
    public func apply(_ input: SurfaceInput, target: (CGPoint) -> BrowserTabStripTarget?) throws {
        if let id = try profile().selectedTabID { dispatcher?.touch(browserID: browserID, tabID: id) }
        switch input {
        case .pointer(let phase, let x, let y, let count):
            if phase == .down { pressedOnStrip = y < top; draft = nil }
            let onStrip = pressedOnStrip ?? (y < top)
            if phase == .up { pressedOnStrip = nil }
            if onStrip {
                if phase == .up, let target = target(CGPoint(x: x, y: y)) { try act(on: target) }
                return
            }
            try selectedTab(profile()).apply(.pointer(phase, x: x, y: y - top, clickCount: count))
        // A web page's context menu would open over the Browser's own windows, which nobody watching sees.
        case .secondary:
            return
        case .scroll(let x, let y, let dx, let dy):
            guard y >= top else { return }
            try selectedTab(profile()).apply(.scroll(x: x, y: y - top, dx: dx, dy: dy))
        case .key, .text, .hold, .paste:
            if case .paste(let text) = input, let reason = SurfacePaste.rejection(for: text) { throw BrowserError(reason) }
            guard var typing = draft else { return try selectedTab(profile()).apply(input) }
            switch typing.take(input) {
            case .go(let value)?:
                draft = nil
                let url = try BrowserDispatcher.addressURL(value, searchEngine: searchEngine())
                try selectedTab(profile()).navigate(url)
            case .cancel?:
                draft = nil
            case nil:
                draft = typing
            }
        }
    }

    private func act(on target: BrowserTabStripTarget) throws {
        guard let dispatcher else { return }
        switch target {
        case .tab(let id): try dispatcher.selectTab(browserID: browserID, tabID: id)
        case .close(let id): try dispatcher.closeTab(browserID: browserID, tabID: id)
        case .newTab:
            _ = try dispatcher.makeTab(browserID: browserID)
            draft = BrowserAddressDraft(address: "")
        case .back: try selectedTab(profile()).goBack()
        case .forward: try selectedTab(profile()).goForward()
        case .reload:
            let tab = try selectedTab(profile())
            if tab.info.loading { tab.stopLoading() } else { tab.reload() }
        case .address:
            let profile = try profile()
            draft = BrowserAddressDraft(address: profile.tabs.first { $0.id == profile.selectedTabID }?.url ?? "")
        }
    }

    public func profile() throws -> BrowserProfile {
        guard let dispatcher else { throw BrowserError("Browser stopped.") }
        return try dispatcher.library.profile(browserID)
    }

    public func selectedTab(_ profile: BrowserProfile) throws -> any BrowserEngineTab {
        guard let dispatcher, let id = profile.selectedTabID ?? profile.tabs.first?.id else { throw BrowserError("This browser has no tabs.") }
        return try dispatcher.tab(browserID: browserID, tabID: id)
    }
}
