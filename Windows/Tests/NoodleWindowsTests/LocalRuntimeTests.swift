import Foundation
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
}
