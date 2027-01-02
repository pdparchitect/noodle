// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleSettingsUI
import ApplicationServices
import Carbon.HIToolbox
import HubLink
import SwiftUI
import Observation
import NoodleContextFieldsTools
import NoodleCore

struct AgentPickerItem: Identifiable, Equatable {
    enum Direction { case left, right, up, down }
    let id: UUID
    let title: String
    let lastActivity: Date
    /// Already open as a floating window.
    let isFloating: Bool
    var hasUnread = false
    var isGroup = false
    /// The bot's or group's description, which the search also finds it by, as the sidebar's does.
    var about = ""
    /// A group's bots, which find it too.
    var members: [String] = []
    /// Whether a message can be sent there now.
    var takesMessages = true

    var entry: CommandPaletteEntry<UUID> {
        CommandPaletteEntry(id: id, kind: isGroup ? .group : .bot, title: title, takesMessages: takesMessages)
    }

    var accessibilityValue: String {
        [hasUnread ? "Unread" : nil, isFloating ? "Floating" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    /// Archived conversations are left out, and so are those suspended until someone unsuspends them.
    @MainActor static func items(in store: NoodleStore, floating: Set<UUID>) -> [Self] {
        store.conversations.filter { !store.isArchived($0) && !$0.isSuspendedIndefinitely(bot: store.agent(withID:)) }.map {
            Self(id: $0.id, title: store.title(for: $0), lastActivity: $0.updatedAt, isFloating: floating.contains($0.id),
                hasUnread: store.hasUnreadMessages(in: $0), isGroup: $0.kind == .group,
                about: store.publicDescription(for: $0),
                members: $0.kind == .group ? store.participants(for: $0).map(\.displayName) : [],
                takesMessages: store.composerUnavailableReason(for: $0) == nil)
        }
    }

    /// The names of those left out, so `@Ann Lee hello` never goes to Ann while Ann Lee is archived.
    @MainActor static func namesLeftOut(of items: [Self], in store: NoodleStore) -> [CommandPaletteEntry<UUID>] {
        let shown = Set(items.map(\.id))
        return store.conversations.filter { !shown.contains($0.id) }.map {
            CommandPaletteEntry(id: $0.id, kind: $0.kind == .group ? .group : .bot, title: store.title(for: $0), takesMessages: false)
        }
    }

    /// What the sidebar's search finds, by name, description or a group's bots. Open floats come first, so the grid
    /// doubles as a switcher between them.
    static func visible(_ items: [Self], filter: String) -> [Self] {
        var found = items
        if let search = ConversationSearch(filter) {
            let sections = search.sections(items.map {
                ConversationSearch.Candidate(id: $0.id, isGroup: $0.isGroup, name: $0.title, about: $0.about, members: $0.members)
            })
            let matched = Set(sections.bots + sections.groups)
            found = items.filter { matched.contains($0.id) }
        }
        return found.sorted { $0.isFloating != $1.isFloating ? $0.isFloating : $0.lastActivity > $1.lastActivity }
    }

    /// A move that would leave the grid keeps the selection where it is.
    static func move(_ index: Int, by direction: Direction, count: Int, columns: Int) -> Int {
        let target: Int
        switch direction {
        case .left: target = index - 1
        case .right: target = index + 1
        case .up: target = index - columns
        case .down: target = index + columns
        }
        return (0..<count).contains(target) ? target : index
    }
}

/// The panel is exactly as tall as its rows, up to three; more rows scroll.
enum AgentPickerLayout {
    static let columns = 4
    static let width: CGFloat = 560
    static let tileHeight: CGFloat = 104
    static let spacing: CGFloat = 10
    static let maximumRows = 3
    static let padding: CGFloat = 18
    static let searchHeight: CGFloat = 24
    static let sectionSpacing: CGFloat = 14
    private static let gridInset: CGFloat = 2

    static let circleRowHeight: CGFloat = 44
    static let circleRows = 6

    static func gridHeight(items: Int, circles: Bool = false) -> CGFloat {
        if circles {
            let rows = CGFloat(min(max(items, 1), circleRows))
            return rows * circleRowHeight + (rows - 1) * spacing + 2 * gridInset
        }
        let rows = CGFloat(min(max((items + columns - 1) / columns, 1), maximumRows))
        return rows * tileHeight + (rows - 1) * spacing + 2 * gridInset
    }

    /// Rows that fit never scroll, so the grid cannot rubber-band as it appears.
    static func scrolls(items: Int, circles: Bool = false) -> Bool { items > (circles ? circleRows : columns * maximumRows) }

    static func height(items: Int, circles: Bool = false) -> CGFloat {
        padding + searchHeight + sectionSpacing + 1 + sectionSpacing + gridHeight(items: items, circles: circles) + padding
    }

    /// Hangs from the top edge, so the search field opens in the same place however many rows follow.
    static func frame(_ frame: NSRect, items: Int, circles: Bool = false) -> NSRect {
        let height = height(items: items, circles: circles)
        return NSRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)
    }
}

@MainActor @Observable final class AgentPickerModel {
    /// The app Choose Conversation with Context caught, shown beside the search field.
    struct ContextSource { let name: String; let icon: NSImage? }
    private(set) var circles = false
    var columns: Int { circles ? 1 : AgentPickerLayout.columns }
    var scrolls: Bool { AgentPickerLayout.scrolls(items: visible.count, circles: circles) }
    private(set) var items: [AgentPickerItem] = []
    private(set) var context: ContextSource?
    private var namesLeftOut: [CommandPaletteEntry<UUID>] = []
    // The name alone may match several conversations. Keep the one chosen with Tab while writing.
    private var accepted: (prefix: String, id: UUID)?
    var filter = "" {
        didSet {
            if let accepted, filter.hasPrefix(accepted.prefix), let index = visible.firstIndex(where: { $0.id == accepted.id }) {
                selection = index
            } else {
                accepted = nil
                selection = 0
            }
        }
    }
    var selection = 0
    var visible: [AgentPickerItem] { found.items }
    /// What Return sends to the selected conversation instead of opening it, as `@James have a look` in the command palette.
    var message: String? { found.message }

    var completion: CommandPalette.Completion? {
        let items = visible
        guard !circles, items.indices.contains(selection) else { return nil }
        return CommandPalette.completion(in: filter, for: items[selection].entry)
    }

    func acceptCompletion() -> String? {
        guard let completion else { return nil }
        accepted = (completion.replacement, visible[selection].id)
        return completion.replacement
    }

    /// @ and # narrow and send as they do in the command palette; the rest is searched as the sidebar's is.
    private var found: (items: [AgentPickerItem], message: String?) {
        if circles { return (AgentPickerItem.visible(items, filter: filter), nil) }
        let entries = items.map(\.entry) + namesLeftOut
        if let message = CommandPalette.message(in: filter, to: entries) {
            let recipients = Set(message.recipients.map(\.id))
            return (AgentPickerItem.visible(items.filter { recipients.contains($0.id) }, filter: ""), message.body)
        }
        let query = CommandPaletteQuery(filter)
        guard query.scope == .bots || query.scope == .groups else { return (AgentPickerItem.visible(items, filter: filter), nil) }
        return (AgentPickerItem.visible(items.filter { $0.isGroup == (query.scope == .groups) }, filter: query.term), nil)
    }

    /// Chosen once when the panel opens. Resizing while filtering moves the window
    /// and its content a frame apart, which reads as a wobble.
    var height: CGFloat { AgentPickerLayout.height(items: items.count, circles: circles) }
    var gridHeight: CGFloat { AgentPickerLayout.gridHeight(items: items.count, circles: circles) }

    func presentCircles(in store: NoodleStore) {
        present(AgentPickerItem.items(in: store, floating: []).filter { DesktopCircles.eligible($0.id, store: store) })
        circles = true
    }

    func present(_ items: [AgentPickerItem], namesLeftOut: [CommandPaletteEntry<UUID>] = [], context: ContextSource? = nil) {
        circles = false
        self.items = items
        self.namesLeftOut = namesLeftOut
        self.context = context
        filter = ""
        selection = 0
    }

    func move(_ direction: AgentPickerItem.Direction) {
        let items = visible
        selection = AgentPickerItem.move(selection, by: direction, count: items.count, columns: columns)
        if accepted != nil, items.indices.contains(selection) { accepted?.id = items[selection].id }
    }
}

/// A system-wide shortcut. Carbon hot keys need no Input Monitoring permission
/// and are allowed in the sandbox.
@MainActor final class GlobalHotKey {
    private static var actions: [UInt32: @MainActor () -> Void] = [:]
    private static var handler: EventHandlerRef?
    private var ref: EventHotKeyRef?
    private let id: UInt32

    init?(keyCode: Int, modifiers: Int, id: UInt32, action: @escaping @MainActor () -> Void) {
        self.id = id
        if Self.handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
                var hotKey = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
                let id = hotKey.id
                DispatchQueue.main.async { MainActor.assumeIsolated { GlobalHotKey.actions[id]?() } }
                return noErr
            }, 1, &spec, nil, &Self.handler)
        }
        let signature = OSType(0x4e_44_4c_45) // NDLE
        guard RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), EventHotKeyID(signature: signature, id: id),
            GetEventDispatcherTarget(), 0, &ref) == noErr else { return nil }
        Self.actions[id] = action
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.actions[id] = nil
    }

    static func modifiers(for modifiers: KeyBinding.Modifiers) -> Int {
        var carbon = 0
        if modifiers.contains(.command) { carbon |= cmdKey }
        if modifiers.contains(.shift) { carbon |= shiftKey }
        if modifiers.contains(.option) { carbon |= optionKey }
        if modifiers.contains(.control) { carbon |= controlKey }
        return carbon
    }

    /// Carbon registers a physical key, so a letter is looked up in the current keyboard layout.
    static func keyCode(for key: String) -> Int? {
        let fixed: [String: Int] = [" ": kVK_Space, "\r": kVK_Return, "\t": kVK_Tab, "\u{8}": kVK_Delete, "\u{1b}": kVK_Escape]
        if let code = fixed[key] { return code }
        return (0..<128).first { character(for: $0) == key }
    }

    static func character(for keyCode: Int) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0, length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress, UInt16(keyCode), UInt16(kUCKeyActionDown), 0,
                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count, &length, &characters)
        }
        guard status == noErr, length == 1 else { return nil }
        return String(utf16CodeUnits: characters, count: 1).lowercased()
    }
}

/// Hears one modifier tapped twice in any app. Another app's modifier keys reach Noodle only with
/// Accessibility; until then only Noodle's own windows are heard, and allowing it takes effect without a relaunch.
@MainActor final class ModifierDoubleTapMonitor {
    private var detector = ModifierDoubleTap()
    private var monitors: [Any] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let actions: [KeyBinding.Modifiers: @MainActor () -> Void]
    private let inputCount: @MainActor () -> Int
    private static let presses: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]

    init(actions: [KeyBinding.Modifiers: @MainActor () -> Void], inputCount: (@MainActor () -> Int)? = nil) {
        self.actions = actions
        self.inputCount = inputCount ?? { Self.systemInputCount() }
        install()
        let reinstall: @Sendable (Notification) -> Void = { [weak self] _ in
            // A new grant takes a moment to apply.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { self?.install() } }
        }
        observers = [
            (DistributedNotificationCenter.default(), DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main, using: reinstall)),
            (NotificationCenter.default, NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: reinstall)),
        ]
    }

    private func install() {
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        let events: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if AXIsProcessTrusted(), let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] in self?.handle($0) }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] in self?.handle($0); return $0 }) {
            monitors.append(local)
        }
    }

    func handle(_ event: NSEvent) {
        guard event.type == .flagsChanged else { detector.input(); return }
        guard let modifier = detector.update(held: KeyBinding.Modifiers(event.modifierFlags), inputCount: inputCount(),
                                             at: event.timestamp) else { return }
        actions[modifier]?()
    }

    /// How many keys and mouse buttons have been pressed in any app: only how many, never which. The system also says how
    /// long ago the last was, but half a second too long, which puts the C of ⌘C before its ⌘.
    /// Hardware and session together, as a key a system shortcut or another app took may reach only one.
    private static func systemInputCount() -> Int {
        [CGEventSourceStateID.hidSystemState, .combinedSessionState].reduce(0) { total, state in
            presses.reduce(total) { $0 + Int(CGEventSource.counterForEventType(state, eventType: $1)) }
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
    }
}

/// The grid of conversations summoned over any app. Picking one lands it as a
/// floating conversation window; with context, the field and window it was summoned from wait in its message field.
@MainActor final class AgentPickerController: NSObject, NSWindowDelegate {
    static let shared = AgentPickerController()
    private let model = AgentPickerModel()
    private var panel: AgentPickerPanel?
    private var hotKeys: [GlobalHotKey] = []
    private var doubleTaps: ModifierDoubleTapMonitor?
    /// Being read while the grid is open, so it opens at once.
    private var pending: (context: Task<(FocusedContext, ContextFieldCapture?), Never>, screenshot: Task<CGImage?, Never>)?
    private var activationObserver: NSObjectProtocol?
    /// Chromium apps asked to keep their pages ready for reading; handed back when no longer needed.
    private var preparedApps: Set<pid_t> = []

    private var started = false

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(self, selector: #selector(showRequested), name: .floatConversation, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(releasePreparedApps), name: NSApplication.willTerminateNotification, object: nil)
        registerHotKeys()
    }

    /// Follows Settings > Keybindings. The shortcuts are released while one is being
    /// recorded, or the recorder would never see the current combination.
    private func registerHotKeys() {
        hotKeys.forEach { $0.unregister() }; hotKeys = []
        doubleTaps?.stop(); doubleTaps = nil
        let bindings = KeyboardBindings.shared
        let chosen = withObservationTracking {
            bindings.recordingAction == nil
                ? (plain: bindings.binding(for: .chooseConversation), context: bindings.binding(for: .chooseConversationWithContext),
                   circles: bindings.binding(for: .chooseDesktopBot))
                : (plain: nil, context: nil, circles: nil)
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.registerHotKeys() } }
        }
        var taps: [KeyBinding.Modifiers: @MainActor () -> Void] = [:]
        let shortcuts: [(KeyBinding?, UInt32, @MainActor () -> Void)] = [
            (chosen.plain, 1, { [weak self] in self?.toggle() }),
            (chosen.context, 2, { [weak self] in self?.toggleWithContext() }),
            (chosen.circles, 3, { [weak self] in self?.toggle(circles: true) }),
        ]
        for (binding, id, action) in shortcuts {
            guard let binding else { continue }
            if binding.isDoubleTap { taps[binding.modifiers] = action; continue }
            guard let keyCode = GlobalHotKey.keyCode(for: binding.key),
                  let hotKey = GlobalHotKey(keyCode: keyCode, modifiers: GlobalHotKey.modifiers(for: binding.modifiers), id: id, action: action) else {
                NSLog("Could not register the agent picker shortcut %@", binding.displayName)
                continue
            }
            hotKeys.append(hotKey)
        }
        if !taps.isEmpty { doubleTaps = ModifierDoubleTapMonitor(actions: taps) }
        prepareApps(chosen.context != nil)
    }

    /// Chromium pages take two seconds to become readable, so they are asked for when the app comes to the front.
    private func prepareApps(_ wanted: Bool) {
        if !wanted {
            if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
            activationObserver = nil
            releasePreparedApps()
            return
        }
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.prepare(app) }
        }
        if let front = NSWorkspace.shared.frontmostApplication { prepare(front) }
    }

    private func prepare(_ app: NSRunningApplication) {
        let pid = app.processIdentifier, bundle = app.bundleIdentifier
        guard pid != getpid() else { return }
        Task.detached {
            guard FocusedContextReader.prepare(pid: pid, bundleIdentifier: bundle) else { return }
            await MainActor.run { _ = AgentPickerController.shared.preparedApps.insert(pid) }
        }
    }

    @objc private func releasePreparedApps() {
        for pid in preparedApps { FocusedContextReader.release(pid: pid) }
        preparedApps = []
    }

    @objc private func showRequested() { show() }

    func toggle(circles: Bool = false) {
        if panel?.isVisible == true { close() } else { show(circles: circles) }
    }

    /// The grid opens at once over the app in front. It does not take that app's focus, so the field and window
    /// are read while the grid is open. Noodle's own windows carry no context.
    func toggleWithContext() {
        if panel?.isVisible == true { close(); return }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { show(); return }
        let pid = app.processIdentifier, name = app.localizedName ?? "App", bundle = app.bundleIdentifier
        show(context: .init(name: name, icon: app.icon))
        guard panel?.isVisible == true else { return }
        pending = (Task.detached {
                       let context = FocusedContextReader.read(pid: pid, appName: name, bundleIdentifier: bundle)
                       return (context, ContextFieldReader.capture(pid: pid, context: context))
                   },
                   Task { await WindowSnapshot.capture(pid: pid) })
    }

    func show(context: AgentPickerModel.ContextSource? = nil, circles: Bool = false) {
        pending = nil
        guard let store = NoodleStore.active, store.storageReady else { return }
        if circles {
            model.presentCircles(in: store)
        } else {
            FloatingConversations.shared.retain(Set(store.conversations.map(\.id)))
            let items = AgentPickerItem.items(in: store, floating: FloatingConversationPanels.shared.openIDs)
            model.present(items, namesLeftOut: AgentPickerItem.namesLeftOut(of: items, in: store), context: context)
        }
        let panel = self.panel ?? makePanel()
        panel.circles = circles
        panel.title = circles ? "Choose Desktop Bot" : "Conversations"
        self.panel = panel
        // A fresh view is laid out for these items before it is shown, so no frame of the previous grid appears.
        let content = NSHostingView(rootView: AgentPickerView(model: model, pick: { [weak self] in self?.pick($0, sending: self?.model.message) })
            .environment(store))
        content.sizingOptions = []
        panel.contentView = content
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            // Anchor the top edge, so the search field appears in the same place however many rows follow.
            let top = visible.minY + visible.height * 0.72
            panel.setFrame(AgentPickerLayout.frame(NSRect(x: visible.midX - AgentPickerLayout.width / 2, y: top, width: AgentPickerLayout.width, height: 0),
                items: model.items.count, circles: circles), display: false)
        }
        content.layoutSubtreeIfNeeded()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        pending = nil
        panel?.orderOut(nil)
    }

    private func pick(_ id: UUID, sending message: String? = nil) {
        let pending = self.pending
        close()
        guard let store = NoodleStore.active else { return }
        if model.circles {
            DesktopCircles.shared.showFromPicker(id)
            return
        }
        if let message {
            if pending == nil, send(message, to: id, in: store) { return }
            // Context is sent only once the person has seen it, so the message waits beside it, as does one that could not go.
            let draft = store.draft(for: id)
            store.setDraft(draft.isEmpty ? message : draft + "\n" + message, for: id)
        }
        store.floatConversation(id)
        guard let pending else { return }
        Task {
            let (context, fields) = await pending.context.value, screenshot = await pending.screenshot.value
            do { try store.stageContext(context, screenshot: screenshot, fields: fields, into: id) }
            catch { store.errorMessage = error.localizedDescription }
            // Each permission is asked for once, by the feature that needs it.
            if screenshot == nil, ScreenRecordingAccess.status == .notRequested { ScreenRecordingAccess.request() }
            if AccessibilityAccess.status == .notRequested { AccessibilityAccess.request() }
        }
    }

    /// Whether it went; the store says why not.
    func send(_ message: String, to id: UUID, in store: NoodleStore) -> Bool {
        do { _ = try store.sendCommand(message, to: id); return true }
        catch { store.errorMessage = error.localizedDescription; return false }
    }

    private enum Then { case nothing, call, record }

    private func pickSelection(then: Then = .nothing) {
        let visible = model.visible
        guard visible.indices.contains(model.selection) else { return }
        let id = visible[model.selection].id
        pick(id, sending: then == .nothing ? model.message : nil)
        switch then {
        case .nothing: break
        // A call in progress elsewhere is not ended by picking another conversation.
        case .call: if let store = NoodleStore.active, store.voiceCalls.call == nil { store.toggleVoiceCall(in: id) }
        case .record: (FloatingConversationPanels.shared.panel(for: id) as? FloatingConversationPanel)?.recordVoiceMessage()
        }
    }

    func makePanel() -> AgentPickerPanel {
        let panel = AgentPickerPanel(contentRect: NSRect(x: 0, y: 0, width: AgentPickerLayout.width, height: AgentPickerLayout.height(items: 1)),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = "Conversations"
        panel.level = .modalPanel
        // AppKit would pop a modal-level panel in with an overshoot, which reads as a wobble.
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.delegate = self
        panel.complete = { [weak self] in self?.model.acceptCompletion() }
        panel.writesMessage = { [weak self] in self.map { $0.model.message != nil && $0.model.visible.count == 1 } ?? false }
        panel.onKey = { [weak self] key in
            guard let self else { return }
            switch key {
            case .move(let direction): model.move(direction)
            case .pick: pickSelection()
            case .call: pickSelection(then: .call)
            case .record: pickSelection(then: .record)
            case .cancel: close()
            }
        }
        return panel
    }

    func windowDidResignKey(_ notification: Notification) { close() }
}

final class AgentPickerPanel: NSPanel {
    enum Key { case move(AgentPickerItem.Direction), pick, call, record, cancel }
    var onKey: ((Key) -> Void)?
    var complete: () -> String? = { nil }
    /// A message to one conversation is being written, so left and right move through its text.
    var writesMessage: () -> Bool = { false }
    var circles = false
    var bindings = KeyboardBindings.shared
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onKey?(.cancel) }

    /// The call and voice message shortcuts open the selected conversation and act in it, ahead of the menu.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, bindings.matches(.call, event: event) {
            if !circles && !event.isARepeat { onKey?(.call) }
            return true
        }
        if event.type == .keyDown, bindings.matches(.recordVoice, event: event) {
            if !circles && !event.isARepeat { onKey?(.record) }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // The filter field is first responder, so grid keys are taken before it sees them.
    override func sendEvent(_ event: NSEvent) {
        // Keys belong to an input method while it composes: its Return finishes the word.
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            switch Int(event.keyCode) {
            case kVK_Tab where !event.modifierFlags.contains(.shift):
                if let field = firstResponder as? NSTextView,
                   field.selectedRange() == NSRange(location: field.string.utf16.count, length: 0), let replacement = complete() {
                    // Editing through the field moves the caret past the space and keeps Undo working.
                    field.insertText(replacement, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
                    return
                }
            case kVK_LeftArrow where circles || writesMessage(), kVK_RightArrow where circles || writesMessage(): break
            case kVK_LeftArrow: onKey?(.move(.left)); return
            case kVK_RightArrow: onKey?(.move(.right)); return
            case kVK_UpArrow: onKey?(.move(.up)); return
            case kVK_DownArrow: onKey?(.move(.down)); return
            case kVK_Return, kVK_ANSI_KeypadEnter: onKey?(.pick); return
            case kVK_Escape: onKey?(.cancel); return
            default: break
            }
        }
        super.sendEvent(event)
    }
}

private struct AgentPickerView: View {
    @Environment(NoodleStore.self) private var store
    @Bindable var model: AgentPickerModel
    let pick: (UUID) -> Void
    @FocusState private var filterFocused: Bool
    @State private var caret: TextSelection?

    private var offer: CommandPalette.Completion? {
        guard filterFocused, let caret, case .selection(let range) = caret.indices,
              range.isEmpty, range.lowerBound == model.filter.endIndex else { return nil }
        return model.completion
    }

    var body: some View {
        VStack(spacing: AgentPickerLayout.sectionSpacing) {
            HStack(spacing: 8) {
                if model.circles { Image(systemName: "magnifyingglass").foregroundStyle(.secondary) }
                TextField(model.circles ? "Choose a bot" : "Search", text: $model.filter, selection: $caret)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .font(.system(size: 18))
                    .focused($filterFocused)
                    .overlay(alignment: .leading) {
                        if let offer {
                            HStack(spacing: 0) {
                                Text(verbatim: model.filter).hidden()
                                Text(verbatim: offer.suffix).foregroundStyle(.secondary)
                            }
                            .font(.system(size: 18))
                            .fixedSize()
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                    .clipped()
                    .accessibilityHint(offer.map { "Tab to complete as \($0.replacement)" } ?? "")
                    .onChange(of: offer) { _, offer in
                        if let offer { AccessibilityNotification.Announcement("Tab to complete as \(offer.replacement)").post() }
                    }
                if let context = model.context {
                    HStack(spacing: 5) {
                        if let icon = context.icon {
                            Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                        }
                        Text(context.name)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: AgentPickerLayout.searchHeight)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                    .help("The field and window from \(context.name) are attached to the conversation you pick.")
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Context from \(context.name)")
                }
            }
            .padding(.horizontal, 6)
            .frame(height: AgentPickerLayout.searchHeight)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: AgentPickerLayout.spacing), count: model.columns),
                              spacing: AgentPickerLayout.spacing) {
                        ForEach(Array(model.visible.enumerated()), id: \.element.id) { index, item in
                            Group {
                                if model.circles { circleRow(item, selected: index == model.selection) }
                                else { tile(item, selected: index == model.selection) }
                            }
                            .id(item.id)
                            .onTapGesture { pick(item.id) }
                        }
                    }
                    .padding(2)
                }
                .frame(height: model.gridHeight, alignment: .top)
                .scrollDisabled(!model.scrolls)
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.never)
                .onChange(of: model.selection) { _, selection in
                    let visible = model.visible
                    guard model.scrolls, visible.indices.contains(selection) else { return }
                    proxy.scrollTo(visible[selection].id)
                }
            }
            .overlay {
                if model.visible.isEmpty {
                    Text(model.circles ? "No Bots" : "No Conversations").foregroundStyle(.secondary)
                }
            }
        }
        .padding(AgentPickerLayout.padding)
        .frame(width: AgentPickerLayout.width, height: model.height, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onAppear { filterFocused = true }
    }

    @ViewBuilder private func circleRow(_ item: AgentPickerItem, selected: Bool) -> some View {
        if let conversation = store.conversation(withID: item.id),
           let agent = store.shownParticipants(for: conversation).first {
            HStack(spacing: 10) {
                ConversationAvatar(participants: [agent], isGroup: false, size: 32)
                Text(item.title).font(.headline)
                Spacer()
                Text(store.place(of: agent.id)).font(.callout)
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: AgentPickerLayout.circleRowHeight)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityHint("Show on Desktop")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        }
    }

    @ViewBuilder private func tile(_ item: AgentPickerItem, selected: Bool) -> some View {
        let conversation = store.conversations.first { $0.id == item.id }
        VStack(spacing: 8) {
            ConversationAvatar(participants: conversation.map { store.shownParticipants(for: $0) } ?? [],
                isGroup: conversation?.kind == .group, size: 56)
                .overlay(alignment: .bottomTrailing) {
                    if model.message != nil {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(Color.accentColor, in: Circle())
                            .offset(x: 6, y: 4)
                            .help("Send")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if item.isFloating {
                        Image(systemName: "pip.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(Color.accentColor, in: Circle())
                            .offset(x: 6, y: -4)
                            .help("Floating")
                    }
                }
            HStack(spacing: 5) {
                if item.hasUnread {
                    // The sidebar's unread dot.
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 8, height: 8)
                        .help("Unread")
                }
                Text(item.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .frame(height: AgentPickerLayout.tileHeight)
        .background(selected ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint(model.message == nil ? "" : "Send")
        .accessibilityValue(item.accessibilityValue)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
