// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import Testing
@testable import NoodleWindowsApp
import WinSDK

/// Choose Conversation from any app: its key, and what it lists.
@MainActor @Suite(.serialized) struct QuickLauncherTests {
    private let space = Shortcuts.Key(code: 32, control: true, shift: false, alt: true)

    /// Runs `test` with stand-ins for what Windows says of a key; everything is put back after.
    private func with(taken: Bool = false, types: String? = nil, _ test: (GlobalShortcut, () -> [String]) throws -> Void) rethrows {
        let (reserve, release, typed, preferences) = (GlobalShortcut.reserve, GlobalShortcut.release, GlobalShortcut.typed, Shortcuts.preferences)
        defer {
            Shortcuts.global = nil
            Shortcuts.isRecording = false
            (GlobalShortcut.reserve, GlobalShortcut.release, GlobalShortcut.typed, Shortcuts.preferences) = (reserve, release, typed, preferences)
        }
        var log: [String] = []
        GlobalShortcut.reserve = { _, key in log.append("take " + Shortcuts.text(key)); return !taken }
        GlobalShortcut.release = { _ in log.append("let go") }
        GlobalShortcut.typed = { _ in types }
        Shortcuts.preferences = KeyboardShortcutPreferences(data: nil, catalog: Shortcuts.offered.map(\.definition))
        let global = GlobalShortcut(window: HWND(bitPattern: 1))
        Shortcuts.global = global
        global.update()
        try test(global) { defer { log = [] }; return log }
    }

    @Test func theShortcutIsTheMacsKey() {
        #expect(Shortcuts.key(for: NoodleShortcut.chooseConversation.defaultBinding) == space)
        #expect(Shortcuts.text(space) == "Ctrl+Alt+Space")
    }

    /// Settings has to see the key itself, so Windows lets go of it while one is recorded.
    @Test func itIsLetGoWhileSettingsWaitsForAKey() {
        with { global, log in
            #expect(log() == ["take Ctrl+Alt+Space"])
            #expect(global.problem == nil)
            Shortcuts.isRecording = true
            #expect(log() == ["let go"])
            Shortcuts.isRecording = false
            #expect(log() == ["take Ctrl+Alt+Space"])
        }
    }

    @Test func aKeyAnotherProgramHasSaysSo() {
        with(taken: true) { global, _ in
            #expect(global.problem == .taken)
            #expect(GlobalShortcut.words(.taken, "Ctrl+Alt+Space") == "Another program uses Ctrl+Alt+Space. Choose another shortcut.")
        }
    }

    /// BÉPO types _ with it, and the French standard a no-break space.
    @Test func aKeyThatTypesSomethingIsLeftAlone() {
        with(types: "_") { global, log in
            #expect(log().isEmpty)
            #expect(global.problem == .types("_"))
        }
        #expect(GlobalShortcut.words(.types("_"), "Ctrl+Alt+Space").hasPrefix("Ctrl+Alt+Space types “_” on a keyboard of this PC."))
        #expect(GlobalShortcut.words(.types("\u{A0}"), "Ctrl+Alt+Space").contains("a space that keeps words together"))
    }

    /// What Windows' own keyboards type: nothing with Ctrl+Alt+Space in German, but @ with Ctrl+Alt+Q.
    @Test func keyboardsSayWhatAKeyTypes() throws {
        let q = Shortcuts.Key(code: 0x51, control: true, shift: false, alt: true)
        func typed(_ key: Shortcuts.Key, _ layout: String) throws -> String? {
            let before = GlobalShortcut.keyboards()
            let keyboard = try #require(LoadKeyboardLayoutW(layout.wide, UINT(KLF_NOTELLSHELL)))
            defer { if !before.contains(keyboard) { UnloadKeyboardLayout(keyboard) } }
            return GlobalShortcut.typed(by: key, on: [keyboard])
        }
        #expect(try typed(space, "00000407") == nil)
        #expect(try typed(q, "00000407") == "@")
        #expect(try typed(space, "0000040C") == nil)
        #expect(try typed(space, "0002040C") == "_")
        #expect(try typed(Shortcuts.Key(code: 0x51, control: true, shift: true, alt: false), "00000407") == nil)
    }

    /// A message goes without opening the conversation, and never to another bot for want of one that is left out.
    @Test func aMessageOnlyGoesToWhomItNames() {
        var opened: [String] = [], sent: [String] = []
        func item(_ name: String, leftOut: Bool = false) -> PaletteItem {
            var item = PaletteItem(id: name, kind: .bot, title: name, run: { opened.append(name) }, send: { sent.append(name + ": " + $0) })
            item.isLeftOut = leftOut
            return item
        }
        let items = [item("Ann"), item("Ann Lee", leftOut: true)]
        #expect(PaletteItem.results(items, for: "").map(\.title) == ["Ann"])
        let found = PaletteItem.results(items, for: "@Ann hello", opensAfterSending: false)
        #expect(found.map(\.title) == ["Ann"] && found.allSatisfy(\.sendsOnly))
        found.first?.run()
        #expect(opened.isEmpty && sent == ["Ann: hello"])
        #expect(PaletteItem.results(items, for: "@Ann Lee hello", opensAfterSending: false).isEmpty)
        PaletteItem.results(items, for: "@Ann hello").first?.run()
        #expect(opened == ["Ann"] && sent.count == 2)
    }

    @Test func itFitsTheDisplay() {
        let wide = QuickLauncher.frame(in: RECT(left: 1920, top: 0, right: 3840, bottom: 1040), scale: 1.5)
        #expect(wide.right - wide.left == 810 && wide.bottom - wide.top == 660)
        #expect(wide.left == 1920 + (1920 - 810) / 2 && wide.top == 208)
        let small = QuickLauncher.frame(in: RECT(left: 0, top: 0, right: 600, bottom: 400), scale: 2)
        #expect(small.left == 0 && small.top == 0 && small.right == 600 && small.bottom == 400)
    }
}
