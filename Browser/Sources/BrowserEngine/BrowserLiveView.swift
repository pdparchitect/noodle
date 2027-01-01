// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import BrowserBridge
import BrowserService
import SwiftUI

/// What a live view shows above the page: the browser's tabs, and below them the back, forward
/// and reload buttons and the address, which its window keeps in the toolbar instead, then the
/// line its window shows above a page whose tab has something to say.
struct BrowserLiveChrome: View {
    static let height = BrowserTabStrip.height + 36
    private static let noteHeight: CGFloat = 30
    static func height(note: String?) -> CGFloat { height + (note == nil ? 0 : noteHeight) }

    let tabs: [BrowserTabInfo]
    var icons: [UUID: NSImage] = [:]
    let selectedTabID: UUID?
    let address: String
    let editing: Bool
    var note: String?
    let layout: ([BrowserTabStripTarget: CGRect]) -> Void
    @State private var tabTargets: [BrowserTabStripTarget: CGRect] = [:]
    @State private var navigation: [BrowserTabStripTarget: CGRect] = [:]

    var body: some View {
        VStack(spacing: 0) {
            BrowserTabStrip(tabs: tabs, icons: icons, selectedTabID: selectedTabID, select: { _ in }, close: { _ in }, newTab: {},
                            layout: { tabTargets = $0; layout($0.merging(navigation) { $1 }) })
            HStack(spacing: 4) {
                ForEach([(BrowserTabStripTarget.back, "chevron.left"), (.forward, "chevron.right"), (.reload, "arrow.clockwise")],
                        id: \.0) { target, symbol in
                    Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 28, height: 26).located(target, in: $navigation)
                }
                HStack(spacing: 0) {
                    Text(address.isEmpty && !editing ? "Search or enter address" : address)
                        .font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(address.isEmpty ? .secondary : .primary)
                    if editing { Rectangle().fill(Color.accentColor).frame(width: 1.5, height: 15).padding(.leading, 1) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).frame(height: 26)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(editing ? Color.accentColor : .clear, lineWidth: 1.5))
                .located(.address, in: $navigation)
            }.padding(.horizontal, 8).frame(height: 36)
            if let note {
                Label(note, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail).padding(.horizontal, 8)
                    .frame(maxWidth: .infinity).frame(height: Self.noteHeight).background(.quaternary.opacity(0.35))
            }
        }
        .coordinateSpace(.named(BrowserTabStripSpace.name))
        .onChange(of: navigation) { layout(tabTargets.merging(navigation) { $1 }) }
    }
}

/// A live view's chrome drawn where nobody clicks it directly: the picture, and which of its
/// targets a point falls on.
@MainActor final class BrowserTabStripPicture {
    private let panel: NSPanel
    private let host: NSHostingView<AnyView>
    private var targets: [BrowserTabStripTarget: CGRect] = [:]

    init() {
        host = NSHostingView(rootView: AnyView(EmptyView()))
        panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 800, height: BrowserLiveChrome.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = host
    }

    /// The chrome at `width` points, `scale` pixels to a point.
    func render(tabs: [BrowserTabInfo], icons: [UUID: NSImage] = [:], selected: UUID?, address: String, editing: Bool, note: String? = nil,
                width: CGFloat, scale: CGFloat) -> CGImage? {
        let height = BrowserLiveChrome.height(note: note)
        host.rootView = AnyView(BrowserLiveChrome(tabs: tabs, icons: icons, selectedTabID: selected, address: address, editing: editing,
                                                  note: note, layout: { [weak self] in self?.targets = $0 })
            .frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor)))
        panel.setContentSize(CGSize(width: width, height: height))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let drawn = rep.cgImage else { return nil }
        let pixels = (width: Int((width * scale).rounded()), height: Int((height * scale).rounded()))
        guard let context = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(drawn, in: CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
        return context.makeImage()
    }

    /// What is under `point`, in the strip's points from its top-left; a close button wins over its tab.
    func target(at point: CGPoint) -> BrowserTabStripTarget? {
        let hits = targets.filter { $0.value.contains(point) }.map(\.key)
        return hits.first { if case .close = $0 { true } else { false } } ?? hits.first
    }
}

/// A browser as someone watching it live sees it: its tabs, navigation and address above the
/// selected tab. What they do there is `BrowserLiveControls`'.
@MainActor final class BrowserLiveView {
    private weak var runtime: BrowserRuntime?
    private let strip = BrowserTabStripPicture()
    private let controls: BrowserLiveControls

    init(browserID: UUID, runtime: BrowserRuntime) {
        self.runtime = runtime
        controls = BrowserLiveControls(browserID: browserID, dispatcher: runtime.dispatcher, top: BrowserLiveChrome.height,
                                       searchEngine: { UserDefaults.standard.string(forKey: "BrowserSearchEngine") ?? "duckduckgo" })
    }

    func apply(_ input: SurfaceInput) async throws {
        if case .paste(let text) = input, controls.draft == nil {
            guard let tab = try controls.selectedTab(controls.profile()) as? BrowserTab else { throw BrowserError("No selected tab.") }
            return try await SurfaceEditor.paste(text, in: tab.web)
        }
        try controls.apply(input, target: strip.target(at:))
    }

    func picture() async throws -> (image: CGImage, size: CGSize) {
        let profile = try controls.profile()
        guard let tab = try controls.selectedTab(profile) as? BrowserTab else { throw BrowserError("The browser cannot be shown.") }
        let note = tab.failure == nil ? tab.info.error : nil
        let page = try await tab.surfacePicture()
        let scale = CGFloat(page.image.width) / max(1, page.size.width)
        let chrome = BrowserLiveChrome.height(note: note)
        let stripHeight = Int((chrome * scale).rounded())
        let address = controls.address(in: profile)
        guard let tabs = strip.render(tabs: profile.tabs, icons: runtime?.favicons ?? [:], selected: profile.selectedTabID,
                                      address: address, editing: controls.draft != nil, note: note,
                                      width: page.size.width, scale: scale),
              let context = CGContext(data: nil, width: page.image.width, height: page.image.height + stripHeight, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw BrowserError("The browser cannot be shown.") }
        context.draw(page.image, in: CGRect(x: 0, y: 0, width: page.image.width, height: page.image.height))
        context.draw(tabs, in: CGRect(x: 0, y: page.image.height, width: page.image.width, height: stripHeight))
        guard let image = context.makeImage() else { throw BrowserError("The browser cannot be shown.") }
        controls.top = chrome
        return (image, CGSize(width: page.size.width, height: page.size.height + chrome))
    }
}
