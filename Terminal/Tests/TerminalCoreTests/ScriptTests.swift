// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import Testing
@testable import TerminalCore

struct ScriptTests {
    @Test func commandsDoNotGrantPermissionsOrMakeDecisions() {
        for words in [["approvals", "allow", "id"], ["approvals", "deny", "id"], ["join", "code"], ["bots", "create"],
                      ["groups", "add", "id"], ["assign", "bot"], ["--yes", "approvals", "ls"], ["share"], ["invite"]] {
            #expect(throws: ScriptFailure.self) { try Script(words) }
        }
    }

    @Test func pageAndCommandOptions() throws {
        let page = try Script(["--hub", "Home", "messages", "One", "--after", "45", "--json", "--limit", "7"])
        #expect(page.target == "One")
        #expect(page.options["--hub"] == "Home")
        #expect(page.limit == 7 && page.after == 45 && page.before == nil && page.json)
        for words in [["messages", "a", "--limit", "0"], ["messages", "a", "--after", "-1"],
                      ["messages", "a", "--before", "2", "--after", "1"], ["hubs", "--bot", "B"],
                      ["status", "a", "--hub", "1", "--hub", "2"], ["watch", "a", "--kind", "unknown"]] {
            #expect(throws: ScriptFailure.self) { try Script(words) }
        }
    }

    @Test func ambiguousNamesListEveryCandidateAndIdsWin() throws {
        let items = [("A", "Bot"), ("B", "bot"), ("C", "A")]
        func choose(_ name: String) throws -> String {
            try Script.choose(items, named: name, kind: "bot", id: { $0.0 }, name: { $0.1 }).0
        }
        #expect(try choose("a") == "A")
        do {
            _ = try choose("bot")
            Issue.record("Expected ambiguity")
        } catch let failure as ScriptFailure {
            #expect(failure.message.contains("Bot (A)") && failure.message.contains("bot (B)"))
        }
        #expect(throws: ScriptFailure.self) { try choose("Bo") }
    }

    @Test func exactJsonAndVisibleTerminalText() throws {
        let raw = "\u{1B}[2J\u{202E}\u{2067}👩‍💻\u{E0001}a\n\u{0000}"
        #expect(ScriptOutput.visible(raw) == "<U+001B>[2J<U+202E><U+2067>👩<U+200D>💻<U+E0001>a<U+000A><U+0000>")
        let json = try JSONEncoder().encode([raw])
        let safe = ScriptOutput.visible(String(decoding: json, as: UTF8.self), json: true)
        #expect(!safe.contains("\u{202E}"))
        #expect(try JSONDecoder().decode([String].self, from: Data(safe.utf8)) == [raw])
    }

    @Test func watchCombinesFiltersAndRestrictsPhaseEvents() throws {
        let id = UUID(), chat = UUID()
        let bot = LinkBot(id: id, conversationID: chat, draft: LinkBotDraft(name: "Sam", provider: "codex"), createdAt: Date())
        let script = try Script(["watch", "Team", "--bot", "sam", "--mention", "Ada", "--match", "FINISHED"])
        let filter = try WatchFilter(script: script, members: [bot])
        var message = LinkMessage(id: UUID(), conversationID: chat, author: .bot(id), body: "Ada, finished!", createdAt: Date(), delivered: true)
        #expect(filter.accepts(message))
        message.author = .you
        #expect(!filter.accepts(message))
        message.author = .bot(id)
        message.body = "Ada, almost."
        #expect(!filter.accepts(message))
        message.body = "Madam finished"
        #expect(!filter.accepts(message))
        #expect(!filter.accepts(phaseOf: id))
        let phases = try WatchFilter(script: Script(["watch", "Team", "--kind", "phase", "--bot", id.uuidString]), members: [bot])
        #expect(phases.accepts(phaseOf: id))
        #expect(!phases.accepts(phaseOf: UUID()))
        #expect(!phases.accepts(message))
    }

    @Test func errorsHaveDistinctExitCodes() {
        #expect(ScriptFailure.failure(LinkError("No")).code == 2)
        #expect(ScriptFailure.missing("Missing").code == 3)
        #expect(ScriptFailure.unpaired.code == 4)
        #expect(ScriptFailure.failure(LinkError("Offline", isUnreachable: true)).code == 5)
        #expect(ScriptFailure.usage("Usage").code == 64)
    }

    @Test func sendOnlyReadsStdinWithoutExplicitText() throws {
        let message = try Script(["send", "Team", "--", "--literal"])
        #expect(try message.body { Issue.record("Unexpected stdin read"); return nil } == "--literal")
        let pipe = try Script(["send", "Team"])
        #expect(try pipe.body { Data("a\nb\n".utf8) } == "a\nb\n")
        #expect(throws: ScriptFailure.self) { try pipe.body { nil } }
        #expect(throws: ScriptFailure.self) { try pipe.body { Data([0xff]) } }
        #expect(throws: ScriptFailure.self) { try Script(["send", "Team", "one", "two"]) }
    }

    @Test func attachmentsLeaveAnOpenPipeUntouchedUnlessDashRequestsIt() throws {
        let pipe = Pipe()
        let bytes = Data("next command\n".utf8)
        try pipe.fileHandleForWriting.write(contentsOf: bytes)
        defer { try? pipe.fileHandleForWriting.close() }
        let files = try Script(["send", "Team", "--attach", "report.txt"])
        #expect(try files.body {
            Issue.record("Attachment-only sends must not touch stdin")
            return nil
        } == "Sent 1 attachment")
        let dash = try Script(["send", "Team", "-", "--attach", "report.txt"])
        #expect(try dash.body { try pipe.fileHandleForReading.read(upToCount: bytes.count) } == "next command\n")
        let plain = try Script(["send", "Team", "-"])
        #expect(try plain.body { Data("from stdin".utf8) } == "from stdin")
    }

    @Test func filesAreExplicitAndMustBeRegular() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("my file.sh")
        try Data("#!/bin/sh\n".utf8).write(to: file)
        let plain = try Script(["send", "Team", file.path])
        #expect(try plain.attachmentURLs().isEmpty)
        let attached = try Script(["send", "Team", "--attach", file.path, "--attach", file.path])
        #expect(try attached.attachmentURLs().map(\.path) == [file.path, file.path])
        #expect(try attached.body { nil } == "Sent 2 attachments")
        let directory = try Script(["send", "Team", "--attach", folder.path])
        #expect(throws: ScriptFailure.self) { try directory.attachmentURLs() }
        #if !os(Windows)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let alias = try Script(["send", "Team", "--attach", link.path])
        #expect(throws: ScriptFailure.self) { try alias.attachmentURLs() }
        #endif
    }

    @Test func actionsCannotBypassConfirmation() throws {
        #expect(try Script(["kick", "Blake"]).target == "Blake")
        for words in [["kick", "Blake", "--yes"], ["kick", "Blake", "confirm"], ["kick", "Blake", "--attach", "path"],
                      ["send", "Team", "--attach"], ["send", "Team", "--yes"], ["send", "Team", "--attach", "--json"]] {
            #expect(throws: ScriptFailure.self) { try Script(words) }
        }
    }
}
