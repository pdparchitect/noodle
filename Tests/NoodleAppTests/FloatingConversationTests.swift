// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import XCTest
import NoodleCore
@testable import Noodle

@MainActor final class FloatingConversationTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let suite = "noodle-floating-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testFloatingConversationsPersistAcrossLaunches() {
        let defaults = defaults()
        let id = UUID()
        let floating = FloatingConversations(defaults: defaults)
        XCTAssertFalse(floating.contains(id))
        floating.set(true, for: id)
        XCTAssertTrue(FloatingConversations(defaults: defaults).contains(id))
        floating.set(false, for: id)
        XCTAssertFalse(FloatingConversations(defaults: defaults).contains(id))
    }

    func testRetainDropsDeletedConversations() {
        let defaults = defaults()
        let kept = UUID(), deleted = UUID()
        let floating = FloatingConversations(defaults: defaults)
        floating.set(true, for: kept); floating.set(true, for: deleted)
        floating.retain([kept])
        let restored = FloatingConversations(defaults: defaults)
        XCTAssertTrue(restored.contains(kept))
        XCTAssertFalse(restored.contains(deleted))
    }

    func testPresentingWithoutAnOpenWindowOpensASeparateWindow() {
        let registry = ConversationWindowRegistry()
        var opened: [UUID] = []
        registry.restoreWindows { opened.append($0) }
        let id = UUID()
        registry.present(id)
        XCTAssertEqual(opened, [id])
    }

    func testMenuCommandsResolveTheConversationShownInAWindow() {
        let registry = ConversationWindowRegistry()
        let id = UUID()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = ConversationWindowHost.Probe(registry: registry)
        host.conversationID = id
        window.contentView = host
        let other = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        XCTAssertEqual(registry.conversationID(in: window), id)
        XCTAssertNil(registry.conversationID(in: other))
        XCTAssertNil(registry.conversationID(in: nil))
        window.close()
        XCTAssertNil(registry.conversationID(in: window))
    }

    func testFloatingPanelCanShowOverFullScreenAppsWithoutActivatingNoodle() {
        let panel = FloatingConversationPanel.make(frame: NSRect(x: 0, y: 0, width: 420, height: 560))
        // Only a non-activating panel may join another app's full-screen Space.
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        XCTAssertEqual(panel.level, .floating)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertTrue(panel.canBecomeKey)
        // An attachment preview makes its host window main; AppKit throws if the host refuses,
        // and that exception leaves every click in the app dead.
        XCTAssertTrue(panel.canBecomeMain)
        // See-through, with the close button as its only window control.
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        XCTAssertEqual(panel.standardWindowButton(.closeButton)?.isHidden, false)
        XCTAssertEqual(panel.standardWindowButton(.miniaturizeButton)?.isHidden, true)
        XCTAssertEqual(panel.standardWindowButton(.zoomButton)?.isHidden, true)
        XCTAssertEqual(panel.contentMinSize, FloatingConversationPanel.minimumSize)
        // The chat view draws the centred title, so the native one would repeat it.
        XCTAssertEqual(panel.titleVisibility, .hidden)
    }

    func testFloatingPanelRunsTheVoiceShortcutItselfBecauseItIsNotAScene() throws {
        let bindings = KeyboardBindings(defaults: defaults())
        let panel = FloatingConversationPanel.make(frame: NSRect(x: 0, y: 0, width: 420, height: 560))
        panel.bindings = bindings
        var toggles = 0, enabled = true
        func press(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code))
            return panel.performKeyEquivalent(with: event)
        }
        // Nothing mounted yet: the shortcut is not the panel's to take.
        XCTAssertFalse(try press("d", code: 2, flags: [.command, .shift]))
        panel.commands.voiceRecording = VoiceRecordingCommand(phase: { .idle }, isSending: { !enabled }, toggle: { toggles += 1 })
        XCTAssertTrue(try press("d", code: 2, flags: [.command, .shift]))
        XCTAssertEqual(toggles, 1)
        // A rebound shortcut is honoured, and the old one is released.
        try bindings.set(KeyBinding("d", modifiers: [.command, .control]), for: .recordVoice)
        XCTAssertTrue(try press("d", code: 2, flags: [.command, .control]))
        XCTAssertEqual(toggles, 2)
        XCTAssertFalse(try press("d", code: 2, flags: [.command, .shift]))
        enabled = false
        _ = try press("d", code: 2, flags: [.command, .control])
        XCTAssertEqual(toggles, 2, "A disabled command must not run")
    }

    func testKeepingOneFloatReplacesTheOpenOneInItsExactPlaceAndIsOffByDefault() {
        let defaults = defaults()
        let floating = FloatingConversations(defaults: defaults)
        XCTAssertFalse(floating.keepsOne, "Several floats stay allowed unless the user asks for one")
        let panels = FloatingConversationPanels(floating: floating, isTerminating: { false }) { _, _ in NSView() }
        let first = UUID(), second = UUID(), third = UUID()
        let opened = panels.show(first, frame: NSRect(x: 100, y: 100, width: 420, height: 560), present: { _ in })
        // The user moves and resizes it; the next float must land exactly there.
        let placed = NSRect(x: 310, y: 220, width: 500, height: 640)
        opened.setFrame(placed, display: false)
        defaults.set(true, forKey: FloatingConversations.keepsOneDefaultsKey)
        XCTAssertTrue(floating.keepsOne)
        let replacement = panels.show(second, frame: NSRect(x: 900, y: 50, width: 420, height: 560), present: { _ in })
        XCTAssertEqual(replacement.frame, placed)
        XCTAssertEqual(panels.openIDs, [second])
        XCTAssertFalse(floating.contains(first))
        XCTAssertTrue(floating.contains(second))
        // Asking for the one that is open keeps it where it is.
        XCTAssertTrue(panels.show(second, frame: nil, present: { _ in }) === replacement)
        XCTAssertEqual(replacement.frame, placed)
        // Turning the setting off allows several again.
        defaults.set(false, forKey: FloatingConversations.keepsOneDefaultsKey)
        panels.show(third, frame: NSRect(x: 900, y: 50, width: 420, height: 560), present: { _ in })
        XCTAssertEqual(panels.openIDs, [second, third])
    }

    func testOnePanelPerConversationAndClosingReturnsItToNormalMode() {
        let floating = FloatingConversations(defaults: defaults())
        var terminating = false
        let panels = FloatingConversationPanels(floating: floating, isTerminating: { terminating }) { _, _ in NSView() }
        let id = UUID(), kept = UUID()
        let panel = panels.show(id, frame: NSRect(x: 0, y: 0, width: 420, height: 560), present: { _ in })
        XCTAssertTrue(floating.contains(id))
        XCTAssertTrue(panels.show(id, frame: nil, present: { _ in }) === panel)
        panel.close()
        XCTAssertFalse(floating.contains(id))
        XCTAssertNil(panels.panel(for: id))
        // Quitting closes panels too; those float again on the next launch.
        let quitting = panels.show(kept, frame: nil, present: { _ in })
        terminating = true
        quitting.close()
        XCTAssertTrue(floating.contains(kept))
    }

    func testThePanelsCallShortcutGoesToTheAppForItsConversation() throws {
        var called: [UUID?] = []
        let panels = FloatingConversationPanels(floating: FloatingConversations(defaults: defaults()), isTerminating: { false },
                                                toggleCall: { called.append($0) }) { _, _ in NSView() }
        let id = UUID()
        let panel = try XCTUnwrap(panels.show(id, frame: nil, present: { _ in }) as? FloatingConversationPanel)
        let bindings = KeyboardBindings(defaults: defaults())
        try bindings.set(KeyBinding("k", modifiers: [.command, .control]), for: .call)
        panel.bindings = bindings
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .control], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "k", charactersIgnoringModifiers: "k",
            isARepeat: false, keyCode: 40))
        XCTAssertTrue(panel.performKeyEquivalent(with: event))
        XCTAssertEqual(called, [id])
        panel.close()
    }

    func testPanelCannotBeResizedBelowItsMinimumWhateverTheHostedViewAllows() {
        let panels = FloatingConversationPanels(floating: FloatingConversations(defaults: defaults()), isTerminating: { false }) { _, _ in NSView() }
        let panel = panels.show(UUID(), frame: nil, present: { _ in })
        // A hosted SwiftUI view can reset the window's own minimum, so the delegate holds it.
        panel.contentMinSize = .zero; panel.minSize = .zero
        let minimum = panel.frameRect(forContentRect: NSRect(origin: .zero, size: FloatingConversationPanel.minimumSize)).size
        XCTAssertEqual(panels.windowWillResize(panel, to: NSSize(width: 40, height: 30)), minimum)
        XCTAssertEqual(panels.windowWillResize(panel, to: NSSize(width: 900, height: 30)), NSSize(width: 900, height: minimum.height))
        XCTAssertEqual(panels.windowWillResize(panel, to: NSSize(width: 900, height: 700)), NSSize(width: 900, height: 700))
    }

    func testCompactFrameKeepsTopRightCornerOnScreen() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = FloatingConversationPanel.compactFrame(from: NSRect(x: 600, y: 50, width: 760, height: 810), visible: visible)
        XCTAssertEqual(frame.size, FloatingConversationPanel.compactSize)
        XCTAssertEqual(frame.maxX, 1360)
        XCTAssertEqual(frame.maxY, 860)
        let landed = FloatingConversationPanel.landingFrame(near: NSPoint(x: 1430, y: 5), visible: visible)
        XCTAssertTrue(visible.contains(landed))
    }

    func testPickerListsOpenFloatsFirstThenRecentActivityAndFiltersByTitle() {
        let old = AgentPickerItem(id: UUID(), title: "Designer", lastActivity: Date(timeIntervalSince1970: 10), isFloating: false)
        let recent = AgentPickerItem(id: UUID(), title: "Coder", lastActivity: Date(timeIntervalSince1970: 20), isFloating: false)
        let open = AgentPickerItem(id: UUID(), title: "Writer", lastActivity: Date(timeIntervalSince1970: 1), isFloating: true)
        XCTAssertEqual(AgentPickerItem.visible([old, recent, open], filter: "").map(\.title), ["Writer", "Coder", "Designer"])
        XCTAssertEqual(AgentPickerItem.visible([old, recent, open], filter: "des").map(\.title), ["Designer"])
    }

    /// As the sidebar's search: a bot is found by its description, and a group by a bot in it.
    func testPickerFindsBotsByDescriptionAndGroupsByTheirBots() {
        let lawyer = AgentPickerItem(id: UUID(), title: "Ines", lastActivity: Date(timeIntervalSince1970: 10), isFloating: false,
                                     about: "Head of contracts")
        let legal = AgentPickerItem(id: UUID(), title: "Legal", lastActivity: Date(timeIntervalSince1970: 20), isFloating: false,
                                    isGroup: true, members: ["Ines", "Marco"])
        let coder = AgentPickerItem(id: UUID(), title: "Coder", lastActivity: Date(timeIntervalSince1970: 30), isFloating: false)
        XCTAssertEqual(AgentPickerItem.visible([lawyer, legal, coder], filter: "contract").map(\.title), ["Ines"])
        XCTAssertEqual(AgentPickerItem.visible([lawyer, legal, coder], filter: "marco").map(\.title), ["Legal"])
    }

    /// Edit Bot keeps a bot's description with the bot, not with its conversation.
    func testPickerFindsABotByTheDescriptionItWasGiven() throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        XCTAssertTrue(f.store.updateAgent(f.a, name: f.a.displayName, harnessIdentifier: HarnessProvider.codex.rawValue,
            modelIdentifier: nil, reasoningEffort: nil, avatarSymbolName: nil, avatarColorIndex: 0, avatarImageData: nil,
            publicDescription: "Head of contracts", backstory: "Backstory"), f.store.errorMessage ?? "")
        let items = AgentPickerItem.items(in: f.store, floating: [])
        XCTAssertEqual(items.first { $0.id == f.directA.id }?.about, "Head of contracts")
        XCTAssertEqual(AgentPickerItem.visible(items, filter: "contracts").map(\.id), [f.directA.id])
    }

    func testDesktopPickerShowsOnlyBotsAndNeverParsesMessagesOrContext() throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        _ = try f.group()
        let model = AgentPickerModel()
        let items = AgentPickerItem.items(in: f.store, floating: [])
        model.present(items, context: .init(name: "Editor", icon: nil))
        model.presentCircles(in: f.store)
        XCTAssertNil(model.context)
        XCTAssertEqual(Set(model.visible.map(\.id)), [f.directA.id, f.directB.id])
        XCTAssertEqual(model.columns, 1)
        model.move(.down)
        XCTAssertEqual(model.selection, 1)
        model.filter = "Ada"
        XCTAssertEqual(model.visible.map(\.id), [f.directA.id])
        model.filter = "@Ad"
        XCTAssertNil(model.acceptCompletion())
        model.filter = "@Ada send this"
        XCTAssertNil(model.message)
        model.present(items)
        XCTAssertFalse(model.circles)
        XCTAssertTrue(model.visible.contains(where: \.isGroup))
        model.filter = "@Ada send this"
        XCTAssertEqual(model.message, "send this")
    }

    /// As in the command palette: @ lists bots, # groups, and a whole name with more words is a message to it.
    func testPickerReadsPrefixesAndMessagesAsTheCommandPaletteDoes() {
        let ines = AgentPickerItem(id: UUID(), title: "Ines", lastActivity: Date(timeIntervalSince1970: 10), isFloating: false, about: "Legal advice")
        let legal = AgentPickerItem(id: UUID(), title: "Legal", lastActivity: Date(timeIntervalSince1970: 20), isFloating: false,
                                    isGroup: true, members: ["Ines"])
        let closed = AgentPickerItem(id: UUID(), title: "Coder", lastActivity: Date(timeIntervalSince1970: 5), isFloating: false, takesMessages: false)
        let model = AgentPickerModel()
        model.present([ines, legal, closed])
        for (typed, found, message) in [
            ("@", ["Ines", "Coder"], nil), ("#", ["Legal"], nil), ("@legal", ["Ines"], nil), ("#ines", ["Legal"], nil),
            ("@Ines", ["Ines"], nil), ("@ines check the lease", ["Ines"], "check the lease"), ("#legal: meet at 3", ["Legal"], "meet at 3"),
            ("@coder have a look", [], nil), ("ines check the lease", [], nil),
        ] as [(String, [String], String?)] {
            model.filter = typed
            XCTAssertEqual(model.visible.map(\.title), found, typed)
            XCTAssertEqual(model.message, message, typed)
        }
    }

    func testPickerOffersTheSelectedNameWithoutChangingTheFilter() throws {
        let first = AgentPickerItem(id: UUID(), title: "Emma", lastActivity: .now, isFloating: true)
        let other = AgentPickerItem(id: UUID(), title: "Émma", lastActivity: .now, isFloating: false)
        let model = AgentPickerModel()
        model.present([first, other])
        model.filter = "@emm"
        XCTAssertEqual(model.completion?.replacement, "@Emma ")
        model.move(.right)
        XCTAssertEqual(model.completion?.replacement, "@Émma ")
        XCTAssertEqual(model.filter, "@emm")
        XCTAssertNil(model.message)
        model.filter = try XCTUnwrap(model.acceptCompletion())
        XCTAssertEqual(model.filter, "@Émma ")
        XCTAssertEqual(model.visible[model.selection].id, other.id)
        XCTAssertNil(model.acceptCompletion())
        model.filter += "hello"
        XCTAssertEqual(model.message, "hello")
        XCTAssertEqual(model.visible[model.selection].id, other.id)
        XCTAssertNil(model.completion)
        model.filter = "em"
        XCTAssertEqual(model.completion?.replacement, "Emma")
        model.filter = "x"
        XCTAssertNil(model.completion)
    }

    /// Sent from the picker, a message goes at once and no window opens; with context it waits beside it, after any draft.
    func testPickerSendsAMessageWithoutOpeningTheConversation() throws {
        let f = try StoreFixture()
        addTeardownBlock { @MainActor in f.cleanUp() }
        let id = f.directA.id
        XCTAssertTrue(AgentPickerController.shared.send("Check the lease", to: id, in: f.store))
        XCTAssertEqual(f.store.messages(for: f.directA).last?.body, "Check the lease")
        XCTAssertFalse(FloatingConversationPanels.shared.openIDs.contains(id))
        XCTAssertFalse(AgentPickerController.shared.send("Hello", to: UUID(), in: f.store))
        XCTAssertNotNil(f.store.errorMessage)
    }

    /// The arrows move the caret while a message to one conversation is written, and Return finishes a word still being composed.
    func testPickerLeavesTextKeysToTheFieldWhileAMessageIsWritten() throws {
        let panel = AgentPickerController.shared.makePanel()
        var keys: [String] = []
        panel.onKey = { keys.append("\($0)") }
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        panel.contentView = field
        panel.makeFirstResponder(field)
        func press(_ code: UInt16, _ characters: String) throws {
            panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code)))
        }
        try press(123, "\u{F702}")
        XCTAssertEqual(keys, ["move(Noodle.AgentPickerItem.Direction.left)"])
        panel.writesMessage = { true }
        try press(123, "\u{F702}")
        XCTAssertEqual(keys.count, 1)
        try press(36, "\r")
        XCTAssertEqual(keys.last, "pick")
        field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try press(36, "\r")
        XCTAssertEqual(keys.count, 2)
    }

    func testPickerAcceptsOnlyPlainTabAtTheEndOfAnUnmarkedName() throws {
        let panel = AgentPickerPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        panel.contentView = field
        var calls = 0
        panel.complete = { calls += 1; return "@Emma " }
        func tab(_ flags: NSEvent.ModifierFlags = []) throws {
            panel.makeFirstResponder(field)
            panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)))
        }
        field.string = "emm"
        field.setSelectedRange(NSRange(location: 3, length: 0))
        try tab()
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(field.string, "@Emma ")
        XCTAssertEqual(field.selectedRange(), NSRange(location: 6, length: 0))
        try tab(.shift)
        field.setSelectedRange(NSRange(location: 1, length: 1))
        try tab()
        field.setSelectedRange(NSRange(location: 1, length: 0))
        try tab()
        field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try tab()
        XCTAssertEqual(calls, 1)
    }

    func testPickerCallsOrRecordsInThePickedConversationWithTheirShortcuts() throws {
        let bindings = KeyboardBindings(defaults: defaults())
        let panel = AgentPickerController.shared.makePanel()
        panel.bindings = bindings
        var keys: [String] = []
        panel.onKey = { keys.append("\($0)") }
        func press(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code))
            return panel.performKeyEquivalent(with: event)
        }
        XCTAssertTrue(try press("c", code: 8, flags: [.command, .shift]))
        try bindings.set(KeyBinding("k", modifiers: [.command, .control]), for: .call)
        XCTAssertFalse(try press("c", code: 8, flags: [.command, .shift]))
        XCTAssertTrue(try press("k", code: 40, flags: [.command, .control]))
        XCTAssertTrue(try press("d", code: 2, flags: [.command, .shift]))
        XCTAssertEqual(keys, ["call", "call", "record"])
        panel.circles = true
        XCTAssertTrue(try press("k", code: 40, flags: [.command, .control]))
        XCTAssertTrue(try press("d", code: 2, flags: [.command, .shift]))
        XCTAssertEqual(keys, ["call", "call", "record"], "No voice actions from the desktop bot picker")
    }

    func testFloatingPanelStartsARequestedVoiceMessageOnceItsChatIsReady() {
        let panel = FloatingConversationPanel.make(frame: NSRect(x: 0, y: 0, width: 420, height: 560))
        panel.bindings = KeyboardBindings(defaults: defaults())
        var toggles = 0
        let command = VoiceRecordingCommand(phase: { .idle }, isSending: { false }, toggle: { toggles += 1 })
        panel.recordVoiceMessage()
        XCTAssertEqual(toggles, 0)
        panel.commands.voiceRecording = command
        XCTAssertEqual(toggles, 1)
        // A remount does not start another recording.
        panel.commands.voiceRecording = nil
        panel.commands.voiceRecording = command
        XCTAssertEqual(toggles, 1)
        // A chat that is already showing records at once.
        panel.recordVoiceMessage()
        XCTAssertEqual(toggles, 2)
    }

    func testNewFloatingPanelsAreStaggeredSoTheyDoNotHideEachOther() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let first = NSRect(x: 500, y: 200, width: 420, height: 560)
        XCTAssertEqual(FloatingConversationPanel.staggered(first, avoiding: [], visible: visible), first)
        let second = FloatingConversationPanel.staggered(first, avoiding: [first], visible: visible)
        XCTAssertNotEqual(second.origin, first.origin)
        let third = FloatingConversationPanel.staggered(first, avoiding: [first, second], visible: visible)
        XCTAssertEqual(Set([first.origin.x, second.origin.x, third.origin.x]).count, 3)
        XCTAssertTrue(visible.contains(third))
        // The controller applies it: two panels asked for the same spot end up apart.
        let panels = FloatingConversationPanels(floating: FloatingConversations(defaults: defaults()), isTerminating: { false }) { _, _ in NSView() }
        let a = panels.show(UUID(), frame: first, present: { _ in })
        let b = panels.show(UUID(), frame: first, present: { _ in })
        XCTAssertNotEqual(a.frame.origin, b.frame.origin)
    }

    func testSystemWideHotKeyTranslatesABindingForCarbon() {
        XCTAssertEqual(GlobalHotKey.keyCode(for: " "), 49)
        XCTAssertEqual(GlobalHotKey.keyCode(for: "\r"), 36)
        XCTAssertEqual(GlobalHotKey.modifiers(for: [.control, .option]), 0x1000 | 0x0800)
        XCTAssertEqual(GlobalHotKey.modifiers(for: [.command, .shift, .control]), 0x0100 | 0x0200 | 0x1000)
        // Letters depend on the keyboard layout; whatever code is found must type that letter.
        if let code = GlobalHotKey.keyCode(for: "a") { XCTAssertEqual(GlobalHotKey.character(for: code), "a") }
    }

    func testPickerFitsItsRowsExactlyUpToThree() {
        let one = AgentPickerLayout.height(items: 1)
        XCTAssertEqual(AgentPickerLayout.height(items: 4), one)
        // An empty result keeps one row for its message.
        XCTAssertEqual(AgentPickerLayout.height(items: 0), one)
        let step = AgentPickerLayout.tileHeight + AgentPickerLayout.spacing
        XCTAssertEqual(AgentPickerLayout.height(items: 5), one + step)
        XCTAssertEqual(AgentPickerLayout.height(items: 9), one + 2 * step)
        // More than three rows scroll; the panel never shows part of a fourth.
        XCTAssertEqual(AgentPickerLayout.height(items: 13), one + 2 * step)
        XCTAssertEqual(AgentPickerLayout.height(items: 200), one + 2 * step)
        // Rows that fit must not scroll at all, or the grid rubber-bands when it appears.
        XCTAssertFalse(AgentPickerLayout.scrolls(items: 0))
        XCTAssertFalse(AgentPickerLayout.scrolls(items: 12))
        XCTAssertTrue(AgentPickerLayout.scrolls(items: 13))
        // The panel hangs from a fixed top edge, so the search field opens in the same place.
        let frame = AgentPickerLayout.frame(NSRect(x: 100, y: 300, width: 560, height: one), items: 9)
        XCTAssertEqual(frame.maxY, 300 + one)
        XCTAssertEqual(frame.height, one + 2 * step)
    }

    func testPickerAppearsWithoutTheModalPanelPopAnimation() {
        // Left to AppKit, a modal-level panel pops in with an overshoot that reads as a wobble.
        XCTAssertEqual(AgentPickerController.shared.makePanel().animationBehavior, .none)
    }

    func testPickerHeightIsChosenOnceWhenItOpensAndNeverChangesWhileFiltering() {
        let model = AgentPickerModel()
        let items = (0..<9).map { AgentPickerItem(id: UUID(), title: "Bot \($0)", lastActivity: Date(timeIntervalSince1970: Double($0)), isFloating: false) }
        model.filter = "stale"
        model.selection = 3
        model.present(items)
        XCTAssertEqual(model.filter, "")
        XCTAssertEqual(model.selection, 0)
        XCTAssertEqual(model.height, AgentPickerLayout.height(items: 9))
        model.filter = "Bot 1"
        XCTAssertEqual(model.visible.count, 1)
        XCTAssertEqual(model.height, AgentPickerLayout.height(items: 9), "Filtering must not resize the panel")
        model.present(Array(items.prefix(2)))
        XCTAssertEqual(model.height, AgentPickerLayout.height(items: 2))
    }

    func testPickerSelectionMovesWithinGrid() {
        XCTAssertEqual(AgentPickerItem.move(0, by: .right, count: 5, columns: 4), 1)
        XCTAssertEqual(AgentPickerItem.move(3, by: .right, count: 5, columns: 4), 4)
        XCTAssertEqual(AgentPickerItem.move(4, by: .right, count: 5, columns: 4), 4)
        XCTAssertEqual(AgentPickerItem.move(0, by: .down, count: 5, columns: 4), 4)
        XCTAssertEqual(AgentPickerItem.move(1, by: .down, count: 5, columns: 4), 1)
        XCTAssertEqual(AgentPickerItem.move(4, by: .up, count: 5, columns: 4), 0)
        XCTAssertEqual(AgentPickerItem.move(0, by: .left, count: 5, columns: 4), 0)
    }
}
