// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import AppKit
import HubLink
import NoodleRuntimeSettings
import PionCore
import SwiftUI

/// Pion in the menu bar: its mark in the colour of the most severe open Investigation, over a menu of the recent ones.
/// What agents are working on pulses, in both. An NSStatusItem, as a MenuBarExtra's menu cannot be drawn again while open.
@MainActor final class PionMenuBar: NSObject, NSMenuDelegate {
    private static let shown = 8
    /// One pulse, in ten steps a second.
    private static let steps = 20

    private let model: PionModel
    private let open: (UUID) -> Void
    private let openMain: () -> Void
    private let newInvestigation: () -> Void
    private var item: NSStatusItem?
    private var timer: Timer?
    private var step = 0
    private var severity: Investigation.Severity?
    private var working: Set<UUID> = []
    /// The rows of the open menu, with their bars at rest.
    private var rows: [(id: UUID, item: NSMenuItem, bars: NSImage)] = []

    init(model: PionModel, open: @escaping (UUID) -> Void, openMain: @escaping () -> Void, newInvestigation: @escaping () -> Void) {
        (self.model, self.open, self.openMain, self.newInvestigation) = (model, open, openMain, newInvestigation)
        super.init()
        observe()
    }

    private func observe() {
        let shows = withObservationTracking {
            severity = model.worstOpenSeverity
            working = model.showsMenuBar ? model.workingInvestigations : []
            return model.showsMenuBar
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        guard shows else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return animate(false)
        }
        if item == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            item.menu = menu
            self.item = item
        }
        var label = pionAppName
        if let severity { label += ", \(severity.title.lowercased()) severity" }
        if !working.isEmpty { label += ", working" }
        item?.button?.toolTip = label
        item?.button?.setAccessibilityLabel(label)
        animate(!working.isEmpty && !Self.reducesMotion)
        draw()
    }

    private static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func animate(_ on: Bool) {
        guard on != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        step = 0
        guard on else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.step = (self.step + 1) % Self.steps
                self.draw()
            }
        }
        // Common modes: an open menu keeps pulsing.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func draw() {
        let opacity = MenuBarMark.opacity(at: Double(step) / Double(Self.steps))
        item?.button?.image = MenuBarMark.icon(severity, opacity: working.isEmpty ? 1 : opacity,
                                               dot: !working.isEmpty && Self.reducesMotion)
        for row in rows {
            let works = working.contains(row.id)
            row.item.image = MenuBarMark.faded(row.bars, opacity: works ? opacity : 1, dot: works && Self.reducesMotion)
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let recent = model.recentOpenInvestigations.prefix(Self.shown)
        rows = recent.map { investigation in
            let item = add(investigation.title, #selector(openInvestigation), to: menu)
            item.representedObject = investigation.id
            item.toolTip = "\(investigation.reference), \(investigation.severityTitle.lowercased()) severity"
            if let conversation = model.conversation(investigation.id) {
                item.badge = NSMenuItemBadge(string: SidebarTimestamp.text(for: model.lastActivity(of: conversation)))
            }
            return (investigation.id, item, MenuBarMark.bars(investigation.severity))
        }
        if recent.isEmpty { add("No Open Investigations", nil, to: menu).isEnabled = false }
        menu.addItem(.separator())
        add("New Investigation", #selector(createInvestigation), to: menu).isEnabled = !model.agents.isEmpty
        add("Open \(pionAppName)", #selector(openPion), to: menu)
        menu.addItem(.separator())
        add("Quit \(pionAppName)", #selector(quit), to: menu)
        draw()
    }

    func menuDidClose(_ menu: NSMenu) { rows = [] }

    @discardableResult private func add(_ title: String, _ action: Selector?, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func openInvestigation(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        NSApp.activate(ignoringOtherApps: true)
        open(id)
    }

    @objc private func openPion() {
        NSApp.activate(ignoringOtherApps: true)
        openMain()
    }

    @objc private func createInvestigation() {
        openPion()
        newInvestigation()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

/// The pictures of the menu bar item.
@MainActor enum MenuBarMark {
    private static let symbol = Bundle.main.url(forResource: "AppSymbol", withExtension: "svg").flatMap { NSImage(contentsOf: $0) }

    /// From full to a third and back over one pulse, `phase` running from 0 to 1.
    static func opacity(at phase: Double) -> Double { 0.675 + 0.325 * cos(phase * 2 * .pi) }

    /// Red or orange as the severity bars are; anything less severe follows the menu bar, so colour always means attention.
    static func color(_ severity: Investigation.Severity?) -> NSColor? {
        switch severity {
        case .critical, .high: NSColor(SeverityGlyph(severity: severity).barColor)
        default: nil
        }
    }

    /// Sized as the other apps' menu bar items.
    static func icon(_ severity: Investigation.Severity?, opacity: Double, dot: Bool) -> NSImage? {
        guard let symbol else { return nil }
        let color = color(severity)
        let mark = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
            symbol.draw(in: rect)
            (color ?? .black).set()
            rect.fill(using: .sourceAtop)
            return true
        }
        let image = faded(mark, opacity: opacity, dot: dot, dotColor: color ?? .black)
        image.isTemplate = color == nil
        return image
    }

    static func bars(_ severity: Investigation.Severity?) -> NSImage {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let renderer = ImageRenderer(content: SeverityGlyph(severity: severity).environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 2
        return renderer.nsImage ?? NSImage()
    }

    /// The picture at an opacity, or with a small dot at its top left, clear of the bars, where motion is reduced.
    static func faded(_ image: NSImage, opacity: Double, dot: Bool, dotColor: NSColor = .labelColor) -> NSImage {
        guard opacity < 1 || dot else { return image }
        return NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: opacity)
            if dot {
                dotColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.minX, y: rect.maxY - 4, width: 4, height: 4)).fill()
            }
            return true
        }
    }
}

/// Settings › General: the switch.
struct MenuBarSection: View {
    @Bindable var model: PionModel

    var body: some View {
        Section {
            Toggle("Show Pion in the menu bar", isOn: $model.showsMenuBar)
                .help("The icon takes the color of your most severe open Investigation, and pulses while agents work on one")
        }
    }
}
