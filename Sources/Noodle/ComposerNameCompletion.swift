// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import NoodleCore
import NoodleRuntimeSettings

@MainActor
final class ComposerNameCompletion: NSObject, ObservableObject {
    static let descriptionsDefaultsKey = "Noodle.composer.showBotDescriptions"
    private weak var editor: NSTextView?
    private weak var anchor: NSView?
    private var menu: NSMenu?
    private var agents: [AgentRecord] = []
    private var preferredIDs: Set<UUID> = []
    private var separatesPreferredAgents = false
    private var people: [String] = []
    private var showDescriptions = true
    private var dismissedRequest: AgentNameCompletion?
    private var observers: [NSObjectProtocol] = []
    private var returnKeyMonitor: Any?
    private var presentationScheduled = false
    /// The app's own agent picture, for an app that draws agents its own way; Noodle's avatar when nil.
    private let avatar: ((AgentRecord) -> AnyView)?

    init(avatar: ((AgentRecord) -> AnyView)? = nil) {
        self.avatar = avatar
    }

    func attach(to editor: NSTextView, anchor: NSView, agents: [AgentRecord], preferredIDs: Set<UUID>, separatesPreferredAgents: Bool = false,
                people: [String] = [], showDescriptions: Bool) {
        self.agents = agents
        self.people = people
        self.preferredIDs = preferredIDs
        self.separatesPreferredAgents = separatesPreferredAgents
        self.showDescriptions = showDescriptions
        if self.editor !== editor {
            detach()
            self.editor = editor
            returnKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.menu == nil, let editor = self.editor,
                      event.window === editor.window, editor.window?.firstResponder === editor else { return event }
                return Self.insertLineBreak(for: event, in: editor) ? nil : event
            }
            for notification in [NSText.didChangeNotification, NSTextView.didChangeSelectionNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: notification, object: editor, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.scheduleMenu() }
                })
            }
        }
        self.anchor = anchor
        editor.isContinuousSpellCheckingEnabled = true
        editor.isGrammarCheckingEnabled = true
        editor.isAutomaticSpellingCorrectionEnabled = true
        scheduleMenu()
    }

    func detach() {
        if let returnKeyMonitor { NSEvent.removeMonitor(returnKeyMonitor) }
        returnKeyMonitor = nil
        menu?.cancelTracking()
        menu = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        editor = nil
        anchor = nil
        dismissedRequest = nil
    }

    /// Preserve native editing, selection replacement and undo. Plain Return is
    /// left to SwiftUI's onSubmit; marked text and menu tracking keep native keys.
    static func insertLineBreak(for event: NSEvent, in editor: NSTextView) -> Bool {
        guard event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
              event.modifierFlags.intersection([.shift, .control, .option, .command]) == .shift,
              !editor.hasMarkedText(), editor.isEditable else { return false }
        editor.insertText("\n", replacementRange: editor.selectedRange())
        return true
    }

    private func scheduleMenu() {
        guard menu == nil, !presentationScheduled else { return }
        presentationScheduled = true
        // Finish the text edit and SwiftUI binding update before entering native
        // menu tracking. AppKit owns drawing, selection and keyboard handling.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.presentationScheduled = false
            self.showMenu()
        }
    }

    private func showMenu() {
        guard menu == nil, let editor, let anchor, let window = anchor.window,
              editor.window === window, window.firstResponder === editor,
              !editor.hasMarkedText() else { return }
        guard let request = AgentNameCompletion.request(in: editor.string, selection: editor.selectedRange()) else {
            dismissedRequest = nil
            return
        }
        guard request != dismissedRequest else { return }
        let entries = Self.entries(for: request, agents: agents, preferredIDs: preferredIDs,
                                   separatesPreferredAgents: separatesPreferredAgents, people: people)
        guard !entries.isEmpty else { return }

        let picker = NSMenu(title: "Bot names")
        picker.autoenablesItems = false
        picker.minimumWidth = showDescriptions ? 360 : 220
        for entry in entries {
            let agent: AgentRecord
            switch entry {
            case .separator:
                picker.addItem(.separator())
                continue
            case .person(let name):
                let item = NSMenuItem(title: name, action: #selector(selectName(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = name
                item.image = NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: nil)
                picker.addItem(item)
                continue
            case .bot(let bot):
                agent = bot
            }
            let item = NSMenuItem(title: Self.menuTitle(for: agent, showDescriptions: showDescriptions),
                                  action: #selector(selectName(_:)), keyEquivalent: "")
            if showDescriptions {
                let title = NSMutableAttributedString(string: item.title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
                let descriptionStart = (agent.displayName as NSString).length
                if title.length > descriptionStart {
                    title.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                                       range: NSRange(location: descriptionStart, length: title.length - descriptionStart))
                }
                item.attributedTitle = title
            }
            item.target = self
            item.representedObject = agent.displayName
            if showDescriptions { item.toolTip = agent.publicDescription }
            item.image = menuImage(for: agent)
            #if canImport(AppKit, _version: 2775)
            if #available(macOS 27, *) {
                item.preferredImageVisibility = .visible
            }
            #endif
            picker.addItem(item)
        }

        let glyph = editor.firstRect(forCharacterRange: NSRange(location: request.range.location, length: 1), actualRange: nil)
        // Screen coordinates increase upwards. Place the native menu above @;
        // AppKit adjusts it to fit the screen, including outside the app window.
        let position = NSPoint(x: glyph.minX, y: glyph.maxY + picker.size.height + 4)
        menu = picker
        dismissedRequest = request
        let localPosition = anchor.convert(window.convertPoint(fromScreen: position), from: nil)
        picker.popUp(positioning: nil, at: localPosition, in: anchor)
        if menu === picker { menu = nil }
    }

    enum MenuEntry: Equatable {
        case bot(AgentRecord), separator, person(String)
    }

    static func entries(for request: AgentNameCompletion, agents: [AgentRecord], preferredIDs: Set<UUID>,
                        separatesPreferredAgents: Bool, people: [String]) -> [MenuEntry] {
        let candidates = request.matches(agents, preferredIDs: preferredIDs)
        let separatorIndex = separatesPreferredAgents ? candidates.firstIndex { !preferredIDs.contains($0.id) } : nil
        var entries: [MenuEntry] = []
        for (index, agent) in candidates.enumerated() {
            if index > 0, index == separatorIndex { entries.append(.separator) }
            entries.append(.bot(agent))
        }
        // People the conversation's bots are shared with on a Hub, whom a bot can write to.
        let named = request.matches(people: people)
        if !entries.isEmpty, !named.isEmpty { entries.append(.separator) }
        return entries + named.map(MenuEntry.person)
    }

    static func menuTitle(for agent: AgentRecord, showDescriptions: Bool) -> String {
        guard showDescriptions, let description = agent.publicDescription else { return agent.displayName }
        let summary = description.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !summary.isEmpty else { return agent.displayName }
        let shortened = summary.count > 72 ? String(summary.prefix(72)) + "…" : summary
        return "\(agent.displayName)  \(shortened)"
    }

    static func menuAvatar(for agent: AgentRecord) -> NSImage? {
        BotAvatar.menuImage(for: agent)
    }

    /// The picture beside an agent's name: the app's own, drawn in the app's appearance as the menu is, or Noodle's.
    func menuImage(for agent: AgentRecord) -> NSImage? {
        guard let avatar else { return Self.menuAvatar(for: agent) }
        let size: CGFloat = 16
        var image: CGImage?
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: avatar(agent).frame(width: size, height: size).environment(\.displayScale, 2))
            renderer.scale = 2
            image = renderer.cgImage
        }
        return image.map { NSImage(cgImage: $0, size: NSSize(width: size, height: size)) }
    }

    @objc private func selectName(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String,
              let editor, !editor.hasMarkedText(), let request = dismissedRequest,
              AgentNameCompletion.request(in: editor.string, selection: editor.selectedRange()) == request else { return }
        editor.window?.makeFirstResponder(editor)
        editor.breakUndoCoalescing()
        editor.insertText(request.replacement(name: name, in: editor.string), replacementRange: request.range)
        editor.breakUndoCoalescing()
    }
}
