// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import BrowserService
import CPangoCairo
import Foundation
import SurfaceEncoding

/// Only the live picture has a toolbar. A bot's viewport, pointer and screenshots stay in page coordinates.
@MainActor final class BrowserLiveView {
    let controls: BrowserLiveControls
    private var last: [UInt8] = []
    private var toolbar: BrowserToolbar?
    private var strip: [UInt8] = []

    init(browserID: UUID, dispatcher: BrowserDispatcher) {
        controls = BrowserLiveControls(browserID: browserID, dispatcher: dispatcher, top: BrowserToolbar.height,
                                       searchEngine: { "duckduckgo" })
    }

    func deliver(_ input: SurfaceInput) async throws {
        if case .paste(let text) = input, controls.draft == nil {
            guard let tab = try controls.selectedTab(controls.profile()) as? WPETab else { throw BrowserError("No tab selected.") }
            try await tab.paste(text)
        } else {
            try apply(input)
        }
    }

    func apply(_ input: SurfaceInput) throws {
        try controls.apply(input) { toolbar?.target(at: $0) }
    }

    func picture() async throws -> SurfaceFrame? {
        let before = try controls.profile()
        let tab = before.tabs.isEmpty ? nil : try controls.selectedTab(before) as? WPETab
        // A new blank tab has no WebKit snapshot yet. Keep its controls usable while the page is unavailable.
        let page = try? await tab?.picture()
        let profile = try controls.profile()
        // A click may have switched tabs while WebKit was drawing. Never label the old page with the new address.
        guard tab?.id == (profile.selectedTabID ?? profile.tabs.first?.id) else { return nil }
        let width = page?.width ?? WPEBrowserEngine.width, height = page?.height ?? WPEBrowserEngine.height
        let bar = BrowserToolbar(width: width, tabs: profile.tabs, selected: tab?.id, address: controls.address(in: profile),
                                 editing: controls.draft != nil, note: tab?.info.error)
        if toolbar != bar {
            strip = try bar.render()
            toolbar = bar
            controls.top = CGFloat(bar.rows)
        }
        let row = width * 4
        var pixels = [UInt8](repeating: 255, count: row * (bar.rows + height))
        pixels.replaceSubrange(0..<strip.count, with: strip)
        if let page {
            page.pixels.withUnsafeBytes { from in
                pixels.withUnsafeMutableBytes { to in
                    for y in 0..<height {
                        to.baseAddress!.advanced(by: strip.count + y * row)
                            .copyMemory(from: from.baseAddress!.advanced(by: y * page.stride), byteCount: row)
                    }
                }
            }
        }
        defer { last = pixels }
        return SurfaceFrame(width: width, height: height + bar.rows, pixels: pixels, changed: pixels != last)
    }
}

/// A headless Linux browser draws into the same little-endian BGRA rows as WebKit. Drawing and hit testing
/// both use this snapshot so a click names the tab that was shown, even if other tabs have since closed.
struct BrowserToolbar: Equatable {
    static let height: CGFloat = 84
    let width: Int
    let tabs: [BrowserTabInfo]
    let selected: UUID?
    let address: String
    let editing: Bool
    let note: String?
    var rows: Int { Int(Self.height) + (note == nil ? 0 : 30) }

    // Keep the origin and the end being typed, as Pango does with middle ellipsis. Bound the
    // shaping work even for a single character with many combining marks. Navigation uses the full address.
    var addressLabel: String {
        if address.isEmpty && !editing { return "Search or enter address" }
        let scalars = address.unicodeScalars
        guard address.utf8.count > 2_000,
              scalars.index(scalars.startIndex, offsetBy: 2_001, limitedBy: scalars.endIndex) != nil else { return address }
        return String(scalars.prefix(1_000)) + "…" + String(scalars.suffix(999))
    }

    private var items: [(BrowserTabStripTarget, CGRect)] {
        let end = CGFloat(width) - 8
        var items: [(BrowserTabStripTarget, CGRect)] = [
            (.newTab, CGRect(x: end - 32, y: 6, width: 32, height: 32)),
            (.back, CGRect(x: 8, y: 46, width: 32, height: 32)),
            (.forward, CGRect(x: 42, y: 46, width: 32, height: 32)),
            (.reload, CGRect(x: 76, y: 46, width: 32, height: 32)),
            (.address, CGRect(x: 118, y: 46, width: end - 118, height: 32))
        ]
        // Group a crowded strip into pages. The outer arrows select the adjacent group's nearest tab.
        let overflow = CGFloat(tabs.count) * 124 > end - 48
        let available = end - 48 - (overflow ? 64 : 0)
        let count = max(1, Int(available / 124))
        let selectedIndex = tabs.firstIndex { $0.id == selected } ?? 0
        let start = selectedIndex / count * count
        let stop = min(start + count, tabs.count)
        let step = min(234, floor(available / CGFloat(max(1, min(count, tabs.count)))))
        if start > 0 { items.append((.tab(tabs[start - 1].id), CGRect(x: 8, y: 6, width: 30, height: 32))) }
        if stop < tabs.count { items.append((.tab(tabs[stop].id), CGRect(x: end - 70, y: 6, width: 30, height: 32))) }
        for i in start..<stop {
            let x = (overflow ? 40 : 8) + CGFloat(i - start) * step
            let rect = CGRect(x: x, y: 6, width: step - 4, height: 32)
            items.append((.tab(tabs[i].id), rect))
            items.append((.close(tabs[i].id), CGRect(x: rect.maxX - 28, y: 6, width: 28, height: 32)))
        }
        return items
    }

    func target(at point: CGPoint) -> BrowserTabStripTarget? {
        items.last { $0.1.contains(point) }?.0
    }

    func render() throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * rows * 4)
        try pixels.withUnsafeMutableBufferPointer { bytes in
            let surface = cairo_image_surface_create_for_data(bytes.baseAddress, CAIRO_FORMAT_ARGB32, Int32(width),
                                                              Int32(rows), Int32(width * 4))
            defer { cairo_surface_destroy(surface) }
            let pen = cairo_create(surface)
            defer { cairo_destroy(pen) }
            draw(pen!)
            cairo_surface_flush(surface)
            guard cairo_status(pen) == CAIRO_STATUS_SUCCESS, cairo_surface_status(surface) == CAIRO_STATUS_SUCCESS else {
                throw BrowserError("The browser toolbar could not be drawn.")
            }
        }
        return pixels
    }

    private func draw(_ pen: OpaquePointer) {
        func colour(_ rgb: Int) {
            cairo_set_source_rgb(pen, Double(rgb >> 16) / 255, Double((rgb >> 8) & 255) / 255, Double(rgb & 255) / 255)
        }
        func box(_ rect: CGRect, _ fill: Int) {
            colour(fill)
            let r = 8.0
            cairo_new_sub_path(pen)
            cairo_arc(pen, rect.maxX - r, rect.minY + r, r, -.pi / 2, 0)
            cairo_arc(pen, rect.maxX - r, rect.maxY - r, r, 0, .pi / 2)
            cairo_arc(pen, rect.minX + r, rect.maxY - r, r, .pi / 2, .pi)
            cairo_arc(pen, rect.minX + r, rect.minY + r, r, .pi, 1.5 * .pi)
            cairo_fill(pen)
        }
        func chevron(_ x: Double, _ y: Double, right: Bool) {
            let offset = right ? 3.0 : -3.0
            cairo_move_to(pen, x - offset, y - 6)
            cairo_line_to(pen, x + offset, y)
            cairo_line_to(pen, x - offset, y + 6)
            cairo_stroke(pen)
        }
        func cross(_ x: Double, _ y: Double, plus: Bool) {
            cairo_save(pen)
            cairo_translate(pen, x, y)
            if !plus { cairo_rotate(pen, .pi / 4) }
            let size = plus ? 7.0 : 5.5
            cairo_move_to(pen, -size, 0); cairo_line_to(pen, size, 0)
            cairo_move_to(pen, 0, -size); cairo_line_to(pen, 0, size)
            cairo_stroke(pen)
            cairo_restore(pen)
        }

        let text = 0xf3f5f8, secondary = 0xb9c3cf, accent = 0x77baff
        colour(0x1d2128)
        cairo_paint(pen)
        cairo_set_line_cap(pen, CAIRO_LINE_CAP_ROUND)
        cairo_set_line_join(pen, CAIRO_LINE_JOIN_ROUND)
        cairo_set_line_width(pen, 1.8)
        let loading = tabs.first { $0.id == selected }?.loading == true
        for (target, rect) in items {
            let x = rect.midX, y = rect.midY
            colour(secondary)
            switch target {
            case .newTab: cross(x, y, plus: true)
            case .close: cross(x, y, plus: false)
            case .back, .forward: chevron(x, y, right: target == .forward)
            case .reload:
                if loading { cross(x, y, plus: false) }
                else {
                    cairo_arc(pen, x, y, 7, 0.25, 1.8 * .pi)
                    cairo_line_to(pen, x + 5.7, y - 9)
                    cairo_move_to(pen, x + 5.7, y - 4.1)
                    cairo_line_to(pen, x + 1, y - 4.1)
                    cairo_stroke(pen)
                }
            case .address:
                if editing { box(rect, accent) }
                box(rect.insetBy(dx: 2, dy: 2), 0x303640)
                colour(address.isEmpty ? secondary : text)
                let end = browser_label(pen, addressLabel, rect.minX + 14, y, rect.width - 30, true)
                if editing {
                    colour(accent)
                    cairo_rectangle(pen, end + 1, y - 9, 2, 18)
                    cairo_fill(pen)
                }
            case .tab(let id):
                if rect.width == 30 { chevron(x, y, right: x > CGFloat(width) / 2); continue }
                guard let tab = tabs.first(where: { $0.id == id }) else { continue }
                if id == selected { box(rect, 0x394451) }
                colour(id == selected || tab.loading ? accent : 0x778495)
                cairo_arc(pen, rect.minX + 15, y, 4, 0, tab.loading ? 1.5 * .pi : 2 * .pi)
                if id == selected && !tab.loading { cairo_fill(pen) } else { cairo_stroke(pen) }
                colour(id == selected ? text : secondary)
                browser_label(pen, tab.title, rect.minX + 28, y, rect.width - 60, false)
            }
        }
        if let note {
            colour(0xffce89)
            browser_label(pen, note, 16, Double(rows - 16), Double(width - 32), false)
        }
    }
}
