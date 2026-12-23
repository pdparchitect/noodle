import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import Testing
@testable import NoodleWindowsApp

@MainActor
struct LocalRuntimeTests {
    /// A runtime in a folder of its own, with a stand-in Messenger, which each bot's workspace gets a copy of.
    private func runtime(in folder: URL) throws -> LocalRuntime {
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("MZ".utf8).write(to: messenger)
        return try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                                credentialKey: { Data(repeating: 7, count: 32) })
    }

    /// A suspended bot on this PC is held, as Noodle holds one on a Mac: it takes no new turn, and what it failed on
    /// before, such as a harness sign-in, no longer shows. Its pause is the suspension, offering Unsuspend, not Sign in….
    /// The runtime is never started and Ben has no harness, so nothing here starts one.
    @Test func aSuspendedBotIsHeldAndOffersUnsuspend() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let created = try runtime.repository.createAgent(named: "Ben")
        let ben = try #require(runtime.bots.first { $0.id == created.agent.id })

        try await runtime.setSuspended(until: .distantFuture, ben)

        #expect(runtime.coordinator.heldAgents[ben.id] != nil)
        let pause = try #require(runtime.pause(of: created.conversation.id))
        #expect(!pause.needsSignIn)
        #expect(!pause.isProblem)
        #expect(pause.unsuspend == ben.id)

        try await runtime.setSuspended(until: nil, ben)

        #expect(runtime.coordinator.heldAgents[ben.id] == nil)
        #expect(runtime.pause(of: created.conversation.id) == nil)
    }

    /// Files sent without words say how many went, as the Mac's do, and words still go as they were typed.
    /// Nothing here can start a harness, even on a PC signed in to Claude Code or Codex: Ada has no harness, and the
    /// runtime is never started, so its Hub wakes no bot for a message, as `HubBots.send` only does once running.
    @Test func filesWithoutWordsAreSentAsTheMacSendsThem() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        let conversation = try runtime.repository.createAgent(named: "Ada").conversation
        let files = try ["floor-plan-v2.pdf", "floor-plan-v3.pdf"].map { name in
            let file = folder.appendingPathComponent(name)
            try Data("%PDF-1.4\n".utf8).write(to: file)
            return file
        }

        try runtime.send("  ", files: files, to: conversation.id, interrupt: false)
        try runtime.send("", files: [files[0]], to: conversation.id, interrupt: false)
        try runtime.send("Floor plans", files: files, to: conversation.id, interrupt: false)

        let sent = try runtime.repository.loadMessages(conversationID: conversation.id).filter { $0.author == .user }
        #expect(sent.map(\.body) == ["Sent 2 attachments", "Sent 1 attachment", "Floor plans"])
        #expect(sent.map { $0.attachmentIDs?.count ?? 0 } == [2, 1, 2])
    }

    /// New Group waits for a bot, as on the Mac: it is offered once this PC or a joined Hub has one.
    @Test func newGroupIsOfferedOnceThereIsABot() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        #expect(!GroupEditor.canStart(in: [CreationPlace(name: "This PC", chats: runtime)]))
        _ = try runtime.repository.createAgent(named: "Ada")
        #expect(GroupEditor.canStart(in: [CreationPlace(name: "This PC", chats: runtime)]))
    }

    /// With no harness, New Bot says why Create waits, and says it under the form, not inside a tab: the General tab is
    /// the one open when New Bot opens, and the Harness tab is hidden.
    @Test func newBotSaysWhyCreateWaitsWhicheverTabIsOpen() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let runtime = try runtime(in: folder)
        #expect(runtime.creationHint(for: "") == "Install a harness in Settings to create a bot on this PC.")

        /// The names of each named element's named ancestors, nearest first.
        final class Ancestry: NSObject, XMLParserDelegate {
            var open: [String?] = []
            var ancestors: [String: [String]] = [:]
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                        attributes: [String: String]) {
                let own = attributes["x:Name"]
                if let own { ancestors[own] = open.reversed().compactMap { $0 } }
                open.append(own)
            }
            func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
                open.removeLast()
            }
        }
        let ancestry = Ancestry()
        let parser = XMLParser(data: Data(BotEditor.layout(title: "New Bot", save: "Create").utf8))
        parser.delegate = ancestry
        #expect(parser.parse())
        let hint = try #require(ancestry.ancestors["SignInHint"])
        #expect(!hint.contains("General") && !hint.contains("HarnessTab"))
        #expect(hint == ancestry.ancestors["Problem"])
    }
}
