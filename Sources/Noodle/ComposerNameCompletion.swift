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
    private static let recentKey = "Noodle.composer.recentEmoji"
    private let defaults: UserDefaults
    private var panel: NSPanel?
    private var agents: [AgentRecord] = []
    private var preferredIDs: Set<UUID> = []
    private var separatesPreferredAgents = false
    private var people: [String] = []
    private var showDescriptions = true
    private var observers: [NSObjectProtocol] = []
    private var monitor: Any?
    private var editKey: NSEvent?
    private var selection = NSRange()
    private var draft = ""
    private var range = NSRange()
    private var choices: [Choice] = []
    private var selected = 0
    private let avatar: ((AgentRecord) -> AnyView)?

    init(defaults: UserDefaults = .standard, avatar: ((AgentRecord) -> AnyView)? = nil) {
        self.defaults = defaults
        self.avatar = avatar
    }

    func attach(to editor: NSTextView, agents: [AgentRecord] = [], preferredIDs: Set<UUID> = [], separatesPreferredAgents: Bool = false,
                people: [String] = [], showDescriptions: Bool = true) {
        self.agents = agents
        self.people = people
        self.preferredIDs = preferredIDs
        self.separatesPreferredAgents = separatesPreferredAgents
        self.showDescriptions = showDescriptions
        guard self.editor !== editor else { return }
        detach()
        self.editor = editor
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type != .keyDown {
                if event.window !== self.panel { self.dismiss() }
                return event
            }
            guard let editor = self.editor, editor.window === event.window,
                  editor.window?.firstResponder === editor else { return event }
            return self.handle(event) || Self.insertLineBreak(for: event, in: editor) ? nil : event
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSText.didChangeNotification, object: editor, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        })
        observers.append(center.addObserver(forName: NSTextView.didChangeSelectionNotification, object: editor, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, self.editor?.selectedRange() != self.selection { self.dismiss() }
            }
        })
        let end: [(Notification.Name, Any?)] = [(NSText.didEndEditingNotification, editor),
                                               (NSWindow.didResignKeyNotification, editor.window)]
        for (name, owner) in end {
            observers.append(center.addObserver(forName: name, object: owner, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            })
        }
    }

    func detach() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        editKey = nil
        dismiss()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        editor = nil
    }

    private func dismiss() {
        if let panel { panel.parent?.removeChildWindow(panel) }
        panel?.orderOut(nil)
        panel = nil
        choices.removeAll()
        draft = ""
    }

    static func insertLineBreak(for event: NSEvent, in editor: NSTextView) -> Bool {
        guard event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
              event.modifierFlags.intersection([.shift, .control, .option, .command]) == .shift,
              !editor.hasMarkedText(), editor.isEditable else { return false }
        editor.insertText("\n", replacementRange: editor.selectedRange())
        return true
    }

    /// Only the next edit from a typing or deletion key can offer completions.
    /// Paste, undo, an IME commit and changes from a second window stay literal.
    func handle(_ event: NSEvent) -> Bool {
        editKey = nil
        guard let editor, editor.isEditable, !editor.hasMarkedText() else { dismiss(); return false }
        let modifiers = event.modifierFlags.intersection([.shift, .command, .control, .option])
        if panel != nil && modifiers.isEmpty {
            switch event.keyCode {
            case 53: dismiss(); return true
            case 36, 76, 48: choose(selected); return true
            case 125, 126:
                selected = max(0, min(choices.count - 1, selected + (event.keyCode == 125 ? 1 : -1)))
                present()
                return true
            default: break
            }
        }
        // Some keyboard layouts use Option to type @.
        guard modifiers.intersection([.command, .control]).isEmpty, event.characters?.count == 1 else { return false }
        editKey = event
        DispatchQueue.main.async { [weak self] in
            if self?.editKey === event { self?.editKey = nil }
        }
        return false
    }

    private func changed() {
        defer { editKey = nil }
        guard let editor, let key = editKey, !editor.hasMarkedText(), editor.window?.firstResponder === editor,
              editor.undoManager?.isUndoing != true, editor.undoManager?.isRedoing != true else { dismiss(); return }
        selection = editor.selectedRange()
        draft = editor.string
        selected = 0
        if let request = EmojiCompletion.request(in: draft, selection: selection, recent: defaults.stringArray(forKey: Self.recentKey) ?? []) {
            range = request.range
            choices = request.matches.map { Choice(title: ":\($0.name):", value: $0.emoji, emoji: true) }
            if request.isComplete {
                if key.characters == ":" { choose(0) } else { dismiss() }
                return
            }
        } else if let request = AgentNameCompletion.request(in: draft, selection: selection) {
            range = request.range
            let entries = Self.entries(for: request, agents: agents, preferredIDs: preferredIDs,
                                       separatesPreferredAgents: separatesPreferredAgents, people: people)
            choices = []
            var divider = false
            for entry in entries {
                let name: String
                let agent: AgentRecord?
                switch entry {
                case .separator: divider = true; continue
                case .person(let person): name = person; agent = nil
                case .bot(let bot): name = bot.displayName; agent = bot
                }
                choices.append(Choice(title: name, value: request.replacement(name: name, in: draft), agent: agent, divider: divider))
                divider = false
            }
        } else { dismiss(); return }
        guard !choices.isEmpty else { dismiss(); return }
        present()
    }

    private func choose(_ index: Int) {
        guard let editor, editor.window?.firstResponder === editor, editor.isEditable, !editor.hasMarkedText(),
              editor.string == draft, editor.selectedRange() == selection, choices.indices.contains(index) else { dismiss(); return }
        let choice = choices[index]
        editKey = nil
        dismiss()
        editor.breakUndoCoalescing()
        // A closing colon and its expansion happen in the same key event.
        // Split the automatic group here so one Undo restores both colons.
        if let undo = editor.undoManager, undo.groupsByEvent, undo.groupingLevel == 1 {
            undo.endUndoGrouping()
            undo.beginUndoGrouping()
        }
        editor.insertText(choice.value, replacementRange: range)
        editor.breakUndoCoalescing()
        if choice.emoji {
            let recent = defaults.stringArray(forKey: Self.recentKey) ?? []
            defaults.set([choice.value] + recent.filter { $0 != choice.value }.prefix(19), forKey: Self.recentKey)
        }
    }

    private struct Choice {
        let title: String
        let value: String
        var emoji = false
        var agent: AgentRecord?
        var divider = false
    }

    /// NSMenu tracks its own keys. A child panel lets the text view keep editing.
    private func present() {
        guard let editor, let window = editor.window, let screen = window.screen else { dismiss(); return }
        let caret = editor.firstRect(forCharacterRange: selection, actualRange: nil)
        let visible = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let width = min(visible.width, choices[0].emoji ? 310 : showDescriptions ? 390 : 240)
        let height = CGFloat(min(choices.count, 5) * 29 + 10)
        let x = min(max(caret.minX - 12, visible.minX), visible.maxX - width)
        let y = caret.maxY + 14 + height <= visible.maxY ? caret.maxY + 14 : caret.minY - 14 - height
        let frame = NSRect(x: x, y: max(visible.minY, y), width: width, height: height)
        let list = Suggestions(choices: choices, selected: selected, descriptions: showDescriptions,
                               portrait: { [weak self] in self?.menuImage(for: $0) }, choose: { [weak self] in self?.choose($0) })
        if let panel, let host = panel.contentView as? NSHostingView<Suggestions> {
            panel.setFrame(frame, display: true)
            host.rootView = list
        } else {
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = window.level
            panel.appearance = window.effectiveAppearance
            let host = NSHostingView(rootView: list)
            host.sizingOptions = []
            panel.contentView = host
            self.panel = panel
            window.addChildWindow(panel, ordered: .above)
        }
        let spoken = choices[selected].title.trimmingCharacters(in: CharacterSet(charactersIn: ":")).replacingOccurrences(of: "_", with: " ")
        NSAccessibility.post(element: editor, notification: .announcementRequested,
                             userInfo: [.announcement: spoken, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private struct Suggestions: View {
        let choices: [Choice]
        let selected: Int
        let descriptions: Bool
        let portrait: (AgentRecord) -> NSImage?
        let choose: (Int) -> Void
        @State private var hovered: Int?

        var body: some View {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(choices.indices, id: \.self) { index in
                            row(choices[index], index: index).id(index)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: selected) { reader.scrollTo(selected) }
                .onChange(of: choices.first?.title) { reader.scrollTo(selected) }
            }
            .padding(5)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color(nsColor: .separatorColor)))
        }

        private func row(_ choice: Choice, index: Int) -> some View {
            let active = index == selected
            return Button { choose(index) } label: {
                HStack(spacing: 9) {
                    if choice.emoji {
                        Text(choice.value).font(.system(size: 17)).frame(width: 21)
                    } else if let bot = choice.agent, let picture = portrait(bot) {
                        Image(nsImage: picture).resizable().frame(width: 17, height: 17)
                    } else {
                        Image(systemName: "person.crop.circle").frame(width: 17)
                    }
                    Text(choice.title).layoutPriority(1)
                    if descriptions, let bot = choice.agent {
                        Text(ComposerNameCompletion.menuTitle(for: bot, showDescriptions: true).dropFirst(choice.title.count + 2))
                            .opacity(0.72)
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 13)).lineLimit(1)
                .foregroundStyle(active ? Color.white : .primary)
                .padding(.horizontal, 9).frame(height: 29)
                .background(active ? Color(nsColor: .selectedContentBackgroundColor) :
                            Color.primary.opacity(hovered == index ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { if $0 { hovered = index } else if hovered == index { hovered = nil } }
            .overlay(alignment: .top) { if choice.divider { Divider() } }
            .help(descriptions ? choice.agent?.publicDescription ?? choice.title : choice.title)
            .accessibilityLabel(choice.title)
            .accessibilityAddTraits(active ? .isSelected : [])
        }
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
}

/// SwiftUI supplies the native editor when a comment field gains focus.
/// Use that editor, so Return, Escape, undo and text input methods keep their normal behaviour.
struct CommentCompletion: ViewModifier {
    let focused: Bool
    @StateObject private var completion = ComposerNameCompletion()

    func body(content: Content) -> some View {
        content
            .task(id: focused) {
                guard focused else { completion.detach(); return }
                await Task.yield()
                if !Task.isCancelled, let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                    completion.attach(to: editor)
                }
            }
            .onDisappear { completion.detach() }
    }
}
