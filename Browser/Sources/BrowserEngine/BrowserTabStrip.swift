// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import BrowserBridge
import SwiftUI

private let browserTabCornerRadius: CGFloat = 7
private let browserTabInset: CGFloat = 8

/// What can be clicked in a tab strip, and in the navigation row a live view adds below it.
public enum BrowserTabStripTarget: Hashable {
    case tab(UUID), close(UUID), newTab
    case back, forward, reload, address
}

/// A browser's tabs, as its window shows them above the page and as a live view of it does.
/// `layout` hears where each target sits, for a strip drawn somewhere nobody clicks it directly.
public struct BrowserTabStrip: View {
    static let height: CGFloat = 32 + 2 * browserTabInset
    /// Tabs share the strip evenly within these widths, whatever their titles, and scroll past the narrowest.
    static let tabWidths: ClosedRange<CGFloat> = 120...230

    let tabs: [BrowserTabInfo]
    var icons: [UUID: NSImage] = [:]
    let selectedTabID: UUID?
    let select: (UUID) -> Void
    let close: (UUID) -> Void
    let newTab: () -> Void
    var layout: (([BrowserTabStripTarget: CGRect]) -> Void)?
    @State private var width: CGFloat = 0
    /// After a click closes a tab, the rest keep their width until the pointer leaves the strip,
    /// so the next close button comes under it.
    @State private var closingWidth: CGFloat?
    @State private var targets: [BrowserTabStripTarget: CGRect] = [:]

    public init(tabs: [BrowserTabInfo], icons: [UUID: NSImage] = [:], selectedTabID: UUID?, select: @escaping (UUID) -> Void,
                close: @escaping (UUID) -> Void, newTab: @escaping () -> Void, layout: (([BrowserTabStripTarget: CGRect]) -> Void)? = nil) {
        self.tabs = tabs; self.icons = icons; self.selectedTabID = selectedTabID
        self.select = select; self.close = close; self.newTab = newTab; self.layout = layout
    }

    private var tabWidth: CGFloat {
        let shared = (width - 3 * CGFloat(tabs.count)) / CGFloat(max(1, tabs.count))
        return closingWidth.map { min($0, Self.tabWidths.upperBound) }
            ?? min(Self.tabWidths.upperBound, max(Self.tabWidths.lowerBound, shared))
    }

    /// The tab that opened between two lists of tabs, the last if several did.
    static func opened(from old: [UUID], to new: [UUID]) -> UUID? {
        new.last { !old.contains($0) }
    }

    public var body: some View {
        HStack(spacing: 4) {
            ScrollViewReader { scroller in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(tabs) { tab in
                            ZStack(alignment: .trailing) {
                                Button { select(tab.id) } label: {
                                    HStack(spacing: 7) {
                                        BrowserTabIcon(image: icons[tab.id], loading: tab.loading)
                                        Text(tab.title).font(.system(size: 12.5)).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.leading, 10).padding(.trailing, 30).frame(width: tabWidth, height: 32)
                                    .contentShape(Rectangle())
                                }
                                .accessibilityIdentifier("browser.tab.\(tab.id)")
                                .located(.tab(tab.id), in: $targets)
                                Button { closingWidth = tabWidth; close(tab.id) } label: {
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                                        .frame(width: 24, height: 32).contentShape(Rectangle())
                                }.padding(.trailing, 4).help("Close Tab")
                                    .accessibilityIdentifier("browser.tab.close.\(tab.id)")
                                    .located(.close(tab.id), in: $targets)
                            }.buttonStyle(.plain)
                                .background(selectedTabID == tab.id ? Color.primary.opacity(0.10) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: browserTabCornerRadius, style: .continuous))
                        }
                        // Only the space after the last tab opens a tab; the tabs are
                        // siblings, so double-clicking one never reaches this gesture.
                        Color.clear.frame(height: 32).contentShape(Rectangle())
                            .onTapGesture(count: 2) { closingWidth = nil; newTab() }
                            .accessibilityHidden(true)
                    }.frame(minWidth: width, alignment: .leading)
                }.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                    // A new or newly selected tab comes into sight, wherever in a long strip it opened.
                    .onChange(of: tabs.map(\.id)) { old, new in
                        if let id = Self.opened(from: old, to: new) { withAnimation { scroller.scrollTo(id) } }
                    }
                    .onChange(of: selectedTabID) { _, id in
                        if let id { withAnimation { scroller.scrollTo(id) } }
                    }
            }
            Button { closingWidth = nil; newTab() } label: { Image(systemName: "plus") }.buttonStyle(.borderless).help("New Tab").padding(.horizontal, 8)
                .accessibilityIdentifier("browser.tab.new")
                .located(.newTab, in: $targets)
        }.padding(browserTabInset)
            .onHover { if !$0 { closingWidth = nil } }
            .coordinateSpace(.named(BrowserTabStripSpace.name))
            .onChange(of: targets) { layout?(targets) }
    }
}

/// A spinner while the tab loads, then the page's icon, or a globe for a page without one.
private struct BrowserTabIcon: View {
    let image: NSImage?
    let loading: Bool
    var body: some View {
        Group {
            if loading { ProgressView().controlSize(.small) }
            else if let image { Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
            else { Image(systemName: "globe").font(.caption).foregroundStyle(.secondary) }
        }.frame(width: 16, height: 16)
    }
}

enum BrowserTabStripSpace { static let name = "BrowserTabStrip" }

extension View {
    func located(_ target: BrowserTabStripTarget, in targets: Binding<[BrowserTabStripTarget: CGRect]>) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BrowserTabStripSpace.name)) } action: { targets.wrappedValue[target] = $0 }
    }
}
