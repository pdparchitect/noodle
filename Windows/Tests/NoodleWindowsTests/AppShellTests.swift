// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import ProductIdentity
import Testing
import WinSDK
@testable import NoodleWindowsApp

/// The app around the conversations: where its window comes back, its log, and what Help › About Noodle says.
struct AppShellTests {
    private func placement(_ left: Int32, _ top: Int32, _ right: Int32, _ bottom: Int32, show: Int32, flags: Int32 = 0) -> WINDOWPLACEMENT {
        var placement = WINDOWPLACEMENT()
        placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
        placement.showCmd = UINT(show)
        placement.flags = UINT(flags)
        placement.rcNormalPosition = RECT(left: left, top: top, right: right, bottom: bottom)
        return placement
    }

    /// Ctrl+K opens the command palette, as Command-K does on the Mac. It lists the sidebar's bots and groups, the most
    /// recent first and each once, but not its held calls, tasks or found messages; with words typed, NoodleCore's ranking
    /// orders them and the commands, and a prefix narrows them, > to commands, @ to bots and # to groups.
    @MainActor @Test func theCommandPaletteListsConversationsThenCommands() {
        #expect(Shortcuts.shortcut(for: .init(code: 0x4B, control: true, shift: false, alt: false)) == .commandPalette)
        func row(_ id: String, _ title: String, _ age: Double, group: Bool = false) -> ChatRow {
            ChatRow(id: id, title: title, lastActivity: Date(timeIntervalSince1970: 1000 - age),
                    picture: group ? .group(UUID()) : .person(title), isUnread: false, isWorking: false, isPinned: false,
                    isArchived: false, isOwned: true, tip: "About \(title)\nWorking")
        }
        var opened: [String] = []
        let sections = [ChatSection(title: "Pinned", rows: [row("ada", "Ada", 50)]),
                        ChatSection(title: "Approvals", rows: [row("approval/1", "Run tests", 0)]),
                        ChatSection(title: "Tasks", rows: [row("task/1", "Ship", 0)]),
                        ChatSection(title: "Bots", rows: [row("team", "Team", 10, group: true), row("ada", "Ada", 50), row("bob", "Bob", 90)])]
        let conversations = PaletteItem.conversations(in: sections) { opened.append($0) }
        #expect(conversations.map(\.id) == ["team", "ada", "bob"])
        #expect(conversations.map(\.kind) == [.group, .bot, .bot])
        #expect(conversations[1].detail == "About Ada")
        conversations[1].run()
        #expect(opened == ["ada"])

        let items = conversations + [.command("New Bot", glyph: "", shortcut: .newBot) {}, .command("Pin", glyph: "", on: "Ada") {}]
        #expect(PaletteItem.results(items, for: "").map(\.title) == ["Team", "Ada", "Bob"])
        #expect(PaletteItem.results(items, for: "ada").map(\.title) == ["Ada", "Pin"])
        #expect(PaletteItem.results(items, for: ">").map(\.title) == ["New Bot", "Pin"])
        #expect(PaletteItem.results(items, for: "#").map(\.title) == ["Team"])
        #expect(PaletteItem.results(items, for: "@bob").map(\.title) == ["Bob"])

        // A name and more words open the conversation and send them there.
        var sent: [String] = []
        let messaged = PaletteItem.conversations(in: sections, open: { opened.append($0) }, send: { sent.append("\($1): \($0)") })
        let found = PaletteItem.results(messaged, for: "@bob have a look")
        #expect(found.map(\.detail) == ["Send “have a look”"])
        found.first?.run()
        #expect(opened.last == "bob")
        #expect(sent == ["bob: have a look"])
    }

    @MainActor @Test func tabKeepsTheChosenRecipientUntilThePrefixChanges() throws {
        var sent: [String] = []
        let items = ["local", "remote"].map { id in
            PaletteItem(id: id, kind: .bot, title: "Renée", run: {}, send: { sent.append(id + " " + $0) })
        }
        let bot = items[1]
        let offer = try #require(PaletteSelection.completion("@re", for: bot, caret: 3, length: 0, composing: false))
        #expect(offer.replacement == "@Renée ")
        #expect(PaletteSelection.completion("@re", for: bot, caret: 2, length: 0, composing: false) == nil)
        #expect(PaletteSelection.completion("@re", for: bot, caret: 2, length: 1, composing: false) == nil)
        #expect(PaletteSelection.completion("@re", for: bot, caret: 3, length: 0, composing: true) == nil)
        let group = PaletteItem(id: "team", kind: .group, title: "Team", run: {})
        #expect(PaletteSelection.completion("#te", for: group, caret: 3, length: 0, composing: false)?.replacement == "#Team ")
        #expect(PaletteSelection.completion("Te", for: group, caret: 2, length: 0, composing: false)?.replacement == "Team")
        var selection = PaletteSelection()
        selection.accept(offer, for: bot)
        let text = offer.replacement + "hello"
        let rows = PaletteItem.results(items, for: text)
        let selected = selection.index(in: rows, for: text)
        #expect(selected == 1)
        rows[Int(selected)].run()
        #expect(sent == ["remote hello"])
        selection.move(to: items[0])
        #expect(selection.index(in: rows, for: text + "!") == 0)
        selection.move(to: items[1])
        #expect(selection.index(in: items, for: "@R") == 0)
        #expect(selection.index(in: items, for: text) == 0)
    }

    /// A shortcut pressed in a conversation's own window acts on that window's conversation, never on the one the main
    /// window has selected: Stop there, the palette on it in the main window; the rest are the app's own.
    @MainActor @Test func shortcutsInAConversationsWindowActOnItsConversation() {
        for shortcut in Shortcuts.offered {
            let target = MainWindow.target(of: shortcut, from: "window")
            switch shortcut {
            case .stopBot: #expect(target.inWindow && target.conversation == "window")
            case .commandPalette: #expect(!target.inWindow && target.conversation == "window")
            default: #expect(!target.inWindow && target.conversation == nil, "\(shortcut)")
            }
        }
    }

    /// From a conversation's own window, the palette acts on that conversation once the main window shows it; one the main
    /// window could not show, such as one deleted meanwhile, gets no conversation commands rather than the shown one's.
    @MainActor @Test func thePaletteFromAWindowNeverActsOnAnotherConversation() {
        #expect(MainWindow.paletteConversation(asked: nil, selected: "main") == "main")
        #expect(MainWindow.paletteConversation(asked: "window", selected: "window") == "window")
        #expect(MainWindow.paletteConversation(asked: "window", selected: "main") == nil)
        #expect(MainWindow.paletteConversation(asked: "window", selected: nil) == nil)
    }

    /// The palette's commands for a conversation name it and act on it, whichever the window shows.
    @MainActor @Test func thePalettesCommandsActOnTheConversationTheyName() {
        let row = ChatRow(id: "ada", title: "Ada", lastActivity: Date(), picture: .person("Ada"), isUnread: false, isWorking: false,
                          isPinned: false, isArchived: false, isOwned: true, tip: "")
        var acted: [(PaletteItem.Action, String)] = []
        let items = PaletteItem.commands(on: row, canStop: true, edit: [], delete: nil) { acted.append(($0, $1)) }
        #expect(items.map(\.title) == ["Open in New Window", "Float on Top", "Pin", "Stop", "Archive Bot"])
        #expect(items.allSatisfy { $0.detail == "Ada" })
        for item in items { item.run() }
        #expect(acted.map(\.1) == ["ada", "ada", "ada", "ada", "ada"])
        #expect(acted.map(\.0) == [.openInNewWindow, .floatOnTop, .pin(true), .stop, .archive])
    }

    /// A box ticked or cleared in New Bot's Tools tab stays so when the place's tools arrive.
    @MainActor @Test func toolsTickedWhileLoadingAreKept() {
        let a = Foundation.UUID(), b = Foundation.UUID(), c = Foundation.UUID()
        #expect(BotEditor.ticked(assigned: [a, b], changes: [c: true, a: false]) == [b, c])
        #expect(BotEditor.ticked(assigned: [a], changes: [:]) == [a])
    }

    /// A double click on a task opens its conversation: its first click opens the card in place, the second soon after opens
    /// the conversation.
    @MainActor @Test func aSecondClickOnTheSameTaskSoonAfterIsADoubleClick() {
        let start = Date()
        #expect(TasksPage.isDoubleClick(after: ("a", start), on: "a", at: start.addingTimeInterval(0.2), limit: 0.5))
        #expect(!TasksPage.isDoubleClick(after: ("a", start), on: "b", at: start.addingTimeInterval(0.2), limit: 0.5))
        #expect(!TasksPage.isDoubleClick(after: ("a", start), on: "a", at: start.addingTimeInterval(0.8), limit: 0.5))
        #expect(!TasksPage.isDoubleClick(after: nil, on: "a", at: start, limit: 0.5))
    }

    /// Settings changes a shortcut as the Mac's Keybindings do, through NoodleCore's preferences kept under the Mac's
    /// name: the new key acts and shows, the old one no longer does, a key another shortcut has or one without Ctrl or
    /// Alt is refused with why, and Restore Defaults brings every key back.
    @MainActor @Test func shortcutsCanBeChangedAndRestored() throws {
        let kept = Shortcuts.preferences
        defer { try? Shortcuts.change { $0 = kept } }
        try Shortcuts.change { $0.resetAll() }
        let ctrlJ = Shortcuts.Key(code: 0x4A, control: true, shift: false, alt: false)
        let ctrlK = Shortcuts.Key(code: 0x4B, control: true, shift: false, alt: false)
        let binding = try #require(Shortcuts.binding(for: ctrlJ))
        #expect(binding == KeyBinding("j"))
        #expect(Shortcuts.binding(for: .init(code: 0x70, control: true, shift: false, alt: false)) == nil)

        try Shortcuts.change { try $0.set(binding, for: NoodleShortcut.commandPalette.definition) }

        #expect(Shortcuts.shortcut(for: ctrlJ) == .commandPalette)
        #expect(Shortcuts.shortcut(for: ctrlK) == nil)
        #expect(Shortcuts.text(.commandPalette) == "Ctrl+J")
        #expect(UserDefaults.standard.data(forKey: Shortcuts.defaultsKey) != nil)
        #expect(throws: ShortcutError.self) {
            try Shortcuts.change { try $0.set(KeyBinding("n"), for: NoodleShortcut.commandPalette.definition) }
        }
        do {
            try Shortcuts.change { try $0.set(Shortcuts.binding(for: .init(code: 0x4A, control: false, shift: true, alt: false)),
                                               for: NoodleShortcut.commandPalette.definition) }
            Issue.record("Shift+J was taken")
        } catch {
            #expect(Shortcuts.problem(error) == "Use Ctrl or Alt with a key.")
        }
        #expect(Shortcuts.takenOnWindows(try #require(Shortcuts.binding(for: .init(code: 13, control: true, shift: false, alt: false)))) == "Send Immediately")
        #expect(Shortcuts.takenOnWindows(try #require(Shortcuts.binding(for: .init(code: 0x56, control: true, shift: false, alt: true)))) == "Paste as Attachment")
        #expect(Shortcuts.takenOnWindows(binding) == nil)
        try Shortcuts.change { try $0.set(nil, for: NoodleShortcut.stopBot.definition) }
        #expect(Shortcuts.text(.stopBot) == nil)

        try Shortcuts.change { $0.resetAll() }

        #expect(Shortcuts.shortcut(for: ctrlK) == .commandPalette)
        #expect(Shortcuts.text(.stopBot) == "Ctrl+.")
        #expect(UserDefaults.standard.data(forKey: Shortcuts.defaultsKey) == nil)
    }

    /// The window comes back where it was and as big, maximized if it was, and one closed minimized as it was before.
    @Test func theWindowComesBackWhereItWas() throws {
        let normal = WindowPlacement.saved(placement(100, 80, 1300, 900, show: SW_SHOWNORMAL))
        #expect(normal == [100, 80, 1300, 900, 0])
        let restored = try #require(WindowPlacement.placement(normal))
        #expect(restored.showCmd == UINT(SW_SHOWNORMAL))
        #expect(restored.rcNormalPosition.left == 100 && restored.rcNormalPosition.bottom == 900)

        let maximized = WindowPlacement.saved(placement(100, 80, 1300, 900, show: SW_SHOWMAXIMIZED))
        #expect(try #require(WindowPlacement.placement(maximized)).showCmd == UINT(SW_SHOWMAXIMIZED))
        let minimizedFromMaximized = WindowPlacement.saved(placement(0, 0, 800, 600, show: SW_SHOWMINIMIZED, flags: WPF_RESTORETOMAXIMIZED))
        #expect(minimizedFromMaximized.last == 1)
        let minimized = WindowPlacement.saved(placement(0, 0, 800, 600, show: SW_SHOWMINIMIZED))
        #expect(try #require(WindowPlacement.placement(minimized)).showCmd == UINT(SW_SHOWNORMAL))

        // Anything else is not a saved place.
        #expect(WindowPlacement.placement([]) == nil)
        #expect(WindowPlacement.placement([100, 80, 50, 900, 0]) == nil)
        #expect(WindowPlacement.placement([0, 0, 800, 600]) == nil)
    }

    /// The log carries on in Noodle.log across launches and starts again past its limit, keeping the files before it,
    /// the oldest going.
    @Test func theLogRollsOverKeepingTheFilesBefore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(Foundation.UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let line = String(repeating: "x", count: 60)
        var log: LogFile? = LogFile(folder: folder, limit: 200, kept: 2)
        log?.write("first")
        log = nil
        // Another launch adds to what the last one wrote.
        log = LogFile(folder: folder, limit: 200, kept: 2)
        log?.write("second")
        let text = { (name: String) in (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        #expect(text("Noodle.log").contains("first") && text("Noodle.log").contains("second"))
        for index in 1...12 { log?.write("\(index) \(line)") }
        log = nil
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        #expect(names == ["Noodle.log", "Noodle.1.log", "Noodle.2.log"])
        #expect(text("Noodle.log").contains("12 \(line)"))
        #expect(!text("Noodle.log").contains("first") && !text("Noodle.1.log").contains("first") && !text("Noodle.2.log").contains("first"))
        for name in names { #expect(try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? Int ?? 0 <= 200) }
    }

    /// About Noodle reads the version and copyright from the program's resources, as Windows' own Properties shows them.
    @Test func aboutReadsTheProgramsVersionResource() throws {
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let kernel = system + #"\System32\kernel32.dll"#
        let version = try #require(Help.versionValue("ProductVersion", of: kernel))
        #expect(version.hasPrefix("10.0."))
        #expect(Help.versionValue("LegalCopyright", of: kernel)?.contains("Microsoft") == true)
        #expect(Help.versionValue("NoSuchValue", of: kernel) == nil)
        #expect(Help.versionValue("ProductVersion", of: system + #"\no-such-program.exe"#) == nil)
    }

    /// Report a Bug and Request a Feature open the project's issue forms with Noodle chosen, as the Mac's Help menu does.
    @Test func helpOpensTheIssueFormsForNoodle() {
        #expect(IssueReport.url(.bug, area: Help.area).absoluteString
            == "https://github.com/pdparchitect/noodle/issues/new?template=bug_report.yml&area=Noodle")
    }

    /// The taskbar says it is back after the main display's scaling changed too, while the icon is still there, where
    /// adding it again fails. The icon is taken out first, so it stays shown: closing the window still keeps Noodle
    /// running. The shell is a stand-in that holds one icon, as Windows does.
    @MainActor @Test func theIconStaysShownWhenTheTaskbarComesBackOverIt() {
        let shell = Notifier.shell
        var present = false, calls: [DWORD] = []
        Notifier.shell = { message, _ in
            calls.append(message)
            switch message {
            case DWORD(NIM_ADD): if present { return false }; present = true; return true
            case DWORD(NIM_DELETE): defer { present = false }; return present
            default: return true
            }
        }
        defer { Notifier.shell = shell }
        let notifier = Notifier()
        #expect(notifier.isShown)

        notifier.taskbarCreated()
        #expect(notifier.isShown)
        #expect(calls.filter { $0 != DWORD(NIM_SETVERSION) } == [DWORD(NIM_ADD), DWORD(NIM_DELETE), DWORD(NIM_ADD)])

        // After Explorer started again, which dropped the icon.
        present = false
        notifier.taskbarCreated()
        #expect(notifier.isShown)
        notifier.remove()
        #expect(!present)
    }
}
