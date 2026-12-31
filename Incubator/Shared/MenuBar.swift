// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import AppKit
import HubLink
import NoodleCore
import NoodleRuntime
import Observation
import SwiftUI

/// An open case as the menu bar item shows it.
struct MenuBarCase: Identifiable {
    let id: UUID
    let title: String
    let reference: String
    /// 0 while unassessed, then higher the more severe.
    let severity: Int
    let severityTitle: String
    /// The colour its severity gives the app's icon; nil follows the menu bar, so colour always means attention.
    let color: NSColor?
    /// Its severity as the app's lists show it.
    let glyph: AnyView
}

/// A computer as the menu lists it.
struct MenuBarComputer {
    let id: UUID
    let name: String
    let status: String
    let symbol: String
}

/// What the menu bar item needs of an app's model: Pion's Investigations and Rook's Missions.
@MainActor protocol MenuBarModel: AnyObject, Observable {
    /// What the app calls a case.
    static var caseNoun: String { get }
    /// Off until turned on in Settings › General.
    var showsMenuBar: Bool { get set }
    var agents: [AgentRecord] { get }
    var conversations: [BotConversation] { get }
    func phase(of agent: AgentRecord) -> AgentRuntimePhase
    func lastActivity(of conversation: BotConversation) -> Date
    /// The case a conversation is, while it is open.
    func openCase(_ id: UUID) -> MenuBarCase?
}

extension MenuBarModel {
    /// Open cases, the one with the newest message first.
    var recentOpenCases: [MenuBarCase] {
        conversations.compactMap { conversation in openCase(conversation.id).map { (shown: $0, at: lastActivity(of: conversation)) } }
            .sorted { $0.at > $1.at }.map(\.shown)
    }

    /// The most severe open case; nil while none is assessed.
    var worstOpenCase: MenuBarCase? {
        conversations.compactMap { openCase($0.id) }.filter { $0.severity > 0 }.max { $0.severity < $1.severity }
    }

    /// Open cases an agent is working on. An agent's harness does not say which conversation a turn is for, so
    /// a working agent counts for the one, of all its conversations, with the newest message.
    var workingCases: Set<UUID> {
        Set(agents.filter { phase(of: $0) == .working }.compactMap { agent in
            let latest = conversations.filter { $0.participantIDs.contains(agent.id) }.max { lastActivity(of: $0) < lastActivity(of: $1) }
            return latest.flatMap { openCase($0.id) }?.id
        })
    }
}

private let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ProcessInfo.processInfo.processName

/// The app in the menu bar, the same in Pion and Rook: its mark in the colour of the most severe open case, over a menu
/// of the recent ones and the computers. What agents are working on pulses, in both. An NSStatusItem, as a
/// MenuBarExtra's menu cannot be drawn again while open.
@MainActor final class CaseMenuBar: NSObject, NSMenuDelegate {
    private static let shown = 8
    /// One pulse, in ten steps a second.
    private static let steps = 20

    /// Where the menu's items lead.
    struct Actions {
        let open: (UUID) -> Void
        let openMain: () -> Void
        let newCase: () -> Void
        /// Read each time the menu opens.
        let computers: () -> [MenuBarComputer]
        let openComputer: (UUID) -> Void
    }

    private let model: any MenuBarModel
    private let noun: String
    private let actions: Actions
    private var item: NSStatusItem?
    private var timer: Timer?
    private var step = 0
    private var worst: MenuBarCase?
    private var working: Set<UUID> = []
    /// The rows of the open menu, with their bars at rest.
    private var rows: [(id: UUID, item: NSMenuItem, bars: NSImage)] = []

    init<Model: MenuBarModel>(model: Model, actions: Actions) {
        (self.model, noun, self.actions) = (model, Model.caseNoun, actions)
        super.init()
        observe()
    }

    private func observe() {
        let shows = withObservationTracking {
            worst = model.worstOpenCase
            working = model.showsMenuBar ? model.workingCases : []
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
        var label = appName
        if let worst { label += ", \(worst.severityTitle.lowercased()) severity" }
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
        item?.button?.image = MenuBarMark.icon(worst?.color, opacity: working.isEmpty ? 1 : opacity,
                                               dot: !working.isEmpty && Self.reducesMotion)
        for row in rows {
            let works = working.contains(row.id)
            row.item.image = MenuBarMark.faded(row.bars, opacity: works ? opacity : 1, dot: works && Self.reducesMotion)
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let recent = model.recentOpenCases.prefix(Self.shown)
        menu.addItem(.sectionHeader(title: "\(noun)s"))
        rows = recent.map { shown in
            let item = add(shown.title, #selector(openCase), to: menu)
            item.representedObject = shown.id
            item.toolTip = "\(shown.reference), \(shown.severityTitle.lowercased()) severity"
            if let conversation = model.conversations.first(where: { $0.id == shown.id }) {
                item.badge = NSMenuItemBadge(string: SidebarTimestamp.text(for: model.lastActivity(of: conversation)))
            }
            return (shown.id, item, MenuBarMark.picture(shown.glyph))
        }
        if recent.isEmpty { add("No Open \(noun)s", nil, to: menu).isEnabled = false }
        let computers = actions.computers()
        if !computers.isEmpty {
            menu.addItem(.sectionHeader(title: "Computers"))
            for computer in computers {
                let item = add(computer.name, #selector(openComputer), to: menu)
                item.representedObject = computer.id
                item.image = NSImage(systemSymbolName: computer.symbol, accessibilityDescription: nil)
                item.badge = NSMenuItemBadge(string: computer.status)
            }
        }
        menu.addItem(.separator())
        add("New \(noun)", #selector(createCase), to: menu).isEnabled = !model.agents.isEmpty
        add("Open \(appName)", #selector(openApp), to: menu)
        menu.addItem(.separator())
        add("Quit \(appName)", #selector(quit), to: menu)
        draw()
    }

    func menuDidClose(_ menu: NSMenu) { rows = [] }

    @discardableResult private func add(_ title: String, _ action: Selector?, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func openCase(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        NSApp.activate(ignoringOtherApps: true)
        actions.open(id)
    }

    @objc private func openComputer(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        openApp()
        actions.openComputer(id)
    }

    @objc private func openApp() {
        NSApp.activate(ignoringOtherApps: true)
        actions.openMain()
    }

    @objc private func createCase() {
        openApp()
        actions.newCase()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

/// The pictures of the menu bar item.
@MainActor enum MenuBarMark {
    private static let symbol = Bundle.main.url(forResource: "AppSymbol", withExtension: "svg").flatMap { NSImage(contentsOf: $0) }

    /// From full to a third and back over one pulse, `phase` running from 0 to 1.
    static func opacity(at phase: Double) -> Double { 0.675 + 0.325 * cos(phase * 2 * .pi) }

    /// Sized as the other apps' menu bar items.
    static func icon(_ color: NSColor?, opacity: Double, dot: Bool) -> NSImage? {
        guard let symbol else { return nil }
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

    static func picture(_ glyph: AnyView) -> NSImage {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let renderer = ImageRenderer(content: glyph.environment(\.colorScheme, dark ? .dark : .light))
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
struct MenuBarSection<Model: MenuBarModel>: View {
    @Bindable var model: Model

    var body: some View {
        Section {
            Toggle("Show \(appName) in the menu bar", isOn: $model.showsMenuBar)
                .help("The icon takes the color of your most severe open \(Model.caseNoun), and pulses while agents work on one")
        }
    }
}
