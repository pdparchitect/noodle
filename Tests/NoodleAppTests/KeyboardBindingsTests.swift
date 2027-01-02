// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import XCTest
import NoodleCore
@testable import Noodle

@MainActor final class KeyboardBindingsTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "com.pdparchitect.noodle.keybindings-tests.\(UUID())"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func key(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: code)!
    }

    /// Menus and preview windows read the same bindings: a rebind takes over at once, persists, pauses
    /// while a shortcut is being recorded, and a cleared or reset binding stops matching.
    func testBindingsFollowRebindsRecordingAndResets() throws {
        let bindings = KeyboardBindings(defaults: defaults)
        let original = key(0, "A", flags: [.command, .shift, .capsLock])
        XCTAssertTrue(bindings.matches(.annotateSelection, event: original), "Caps Lock is ignored")
        let changed = key(40, "k", flags: [.command, .option])
        let custom = try XCTUnwrap(KeyboardBindings.binding(from: changed))
        try bindings.set(custom, for: .annotateSelection)
        XCTAssertTrue(bindings.matches(.annotateSelection, event: changed))
        XCTAssertFalse(bindings.matches(.annotateSelection, event: original))
        XCTAssertEqual(bindings.shortcut(for: .annotateSelection)?.key, KeyEquivalent(Character(custom.key)))
        XCTAssertEqual(bindings.shortcut(for: .annotateSelection)?.modifiers, [.command, .option])
        XCTAssertEqual(KeyboardBindings(defaults: defaults).binding(for: .annotateSelection), custom)

        bindings.recordingAction = .newBot
        XCTAssertFalse(bindings.matches(.annotateSelection, event: changed))
        XCTAssertNil(bindings.shortcut(for: .annotateSelection))
        bindings.recordingAction = nil

        try bindings.set(nil, for: .annotateSelection)
        XCTAssertFalse(bindings.matches(.annotateSelection, event: changed))
        XCTAssertNil(bindings.shortcut(for: .annotateSelection))
        let mouse = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        XCTAssertFalse(bindings.matches(.annotateSelection, event: mouse), "Two missing bindings are not a match")
        bindings.resetAll()
        XCTAssertNil(defaults.object(forKey: KeyboardBindings.defaultsKey))
    }

    /// The recorder saves a new key, refuses a conflicting one and keeps the old binding, cancels on Escape,
    /// clears on Delete, and lets keys through once its window is no longer key.
    func testShortcutRecorderSavesRefusesCancelsAndClears() throws {
        let bindings = KeyboardBindings(defaults: defaults)
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80), styleMask: [.titled],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var error: String?
        let recorder = ShortcutRecorderButton(action: .newBot, bindings: bindings) { error = $0 }
        window.contentView = recorder
        defer { recorder.stopRecording(); window.close() }
        let changed = key(40, "k", flags: [.command, .option])
        let custom = try XCTUnwrap(KeyboardBindings.binding(from: changed))

        recorder.startRecording()
        XCTAssertEqual(bindings.recordingAction, .newBot)
        XCTAssertNil(recorder.captureKey(changed), "A recorded key is consumed")
        XCTAssertEqual(bindings.binding(for: .newBot), custom)
        XCTAssertNil(bindings.recordingAction)
        XCTAssertNil(error)

        recorder.startRecording()
        XCTAssertNil(recorder.captureKey(key(3, "f", flags: .command)))
        XCTAssertNotNil(error, "A conflict is explained")
        XCTAssertEqual(bindings.recordingAction, .newBot, "and recording continues")
        XCTAssertEqual(bindings.binding(for: .newBot), custom)
        XCTAssertNil(recorder.captureKey(key(53, "\u{1b}", flags: [])))
        XCTAssertNil(bindings.recordingAction, "Escape cancels")

        recorder.startRecording()
        XCTAssertNil(recorder.captureKey(key(51, "\u{8}", flags: [])))
        XCTAssertNil(bindings.binding(for: .newBot), "Delete clears")

        recorder.startRecording()
        let passing = key(0, "a", flags: [])
        XCTAssertTrue(recorder.eventMonitorHandler()(passing) === passing)
        XCTAssertNil(bindings.recordingAction, "Recording stops when its window is not key")
    }

    /// A shortcut that works from any app records a double tap of a modifier; a menu command ignores it.
    func testTheRecorderTakesADoubleTapOnlyWhereOneIsAllowed() throws {
        let bindings = KeyboardBindings(defaults: defaults)
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80), styleMask: [.titled],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        func flags(_ flags: NSEvent.ModifierFlags, at time: TimeInterval) -> NSEvent {
            NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: 0,
                             context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58)!
        }
        func tapOptionTwice(_ recorder: ShortcutRecorderButton) {
            for (state, time) in [(NSEvent.ModifierFlags.option, 0.0), ([], 0.1), (.option, 0.2), ([], 0.3)] {
                XCTAssertNil(recorder.captureKey(flags(state, at: 10 + time)), "Modifier changes are consumed while recording")
            }
        }

        let menu = ShortcutRecorderButton(action: .newBot, bindings: bindings) { _ in }
        window.contentView = menu
        menu.startRecording()
        tapOptionTwice(menu)
        XCTAssertEqual(bindings.binding(for: .newBot), NoodleShortcut.newBot.defaultBinding)
        XCTAssertEqual(bindings.recordingAction, .newBot, "Still waiting for a key")
        menu.stopRecording()

        try bindings.set(nil, for: .chooseDesktopBot)
        let anyApp = ShortcutRecorderButton(action: .chooseConversation, bindings: bindings) { _ in }
        window.contentView = anyApp
        defer { anyApp.stopRecording(); window.close() }
        anyApp.startRecording()
        tapOptionTwice(anyApp)
        XCTAssertEqual(bindings.binding(for: .chooseConversation), .doubleTap(.option))
        XCTAssertNil(bindings.recordingAction)
        XCTAssertNil(bindings.shortcut(for: .chooseConversation), "A double tap is no menu key equivalent")
    }

    /// ⌘C then ⌘V, as quick as a double tap, is not one: a key was pressed with the modifier.
    func testTwoShortcutsInARowAreNoDoubleTap() throws {
        var opened = 0
        let monitor = ModifierDoubleTapMonitor(actions: [.command: { opened += 1 }])
        defer { monitor.stop() }
        let start = ProcessInfo.processInfo.systemUptime
        func send(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, _ code: UInt16, _ time: TimeInterval) throws {
            monitor.handle(try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: start + time,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
        }
        for (key, time) in [(UInt16(8), 0.0), (9, 0.2)] {
            try send(.flagsChanged, .command, 55, time)
            try send(.keyDown, .command, key, time + 0.05)
            try send(.flagsChanged, [], 55, time + 0.1)
        }
        XCTAssertEqual(opened, 0)
    }

    /// Any modifier chosen in Settings opens on two taps alone, not with a key pressed that only the system's count shows.
    func testEachModifierOpensOnlyWhenTappedAlone() throws {
        for (modifier, flags) in [(KeyBinding.Modifiers.command, NSEvent.ModifierFlags.command), (.option, .option),
                                  (.control, .control), (.shift, .shift)] {
            for keys in [0, 1] {
                var opened = 0, count = 0
                let monitor = ModifierDoubleTapMonitor(actions: [modifier: { opened += 1 }], inputCount: { count })
                defer { monitor.stop() }
                for (held, time) in [(flags, 1.0), ([], 1.1), (flags, 1.2), ([], 1.3)] {
                    if held.isEmpty { count += keys }
                    monitor.handle(try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: held,
                        timestamp: time, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                        isARepeat: false, keyCode: 55)))
                }
                XCTAssertEqual(opened, keys == 0 ? 1 : 0)
            }
        }
    }
}
