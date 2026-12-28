// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletService
import Foundation

/// nappletd's own part: where it keeps its library, noodlets and secrets, and the noodlets noodled sends, around the
/// dispatcher and its WPE engine. What a request does is the dispatcher's, the same on every host.
@MainActor public final class NAppletHost {
    /// Who every allowed caller is to the dispatcher: noodled, acting for the Hub's people.
    public nonisolated static let hub = "hub"
    /// What a session offers here: the Mac's, less silent video and file dialogs, which need someone at the screen.
    static let capabilities = ["inspect", "eval", "synthetic-input", "screenshot", "storage"]

    private let dispatcher: AppletDispatcher
    private let received: ReceivedNoodlets

    public init(data: URL, engine: (any NoodletEngine)? = nil) throws {
        let bots = data.appendingPathComponent("Bots", isDirectory: true)
        try FileManager.default.createDirectory(at: bots, withIntermediateDirectories: true)
        let library = try BotLibrary(root: data.appendingPathComponent("Library", isDirectory: true), folders: [BotFolder(url: bots, isHub: true)],
                                     secrets: AppletSecrets(storage: FileSecretStorage(file: data.appendingPathComponent("secrets.json"))))
        received = ReceivedNoodlets(folder: bots)
        dispatcher = AppletDispatcher(
            library: library, engine: engine ?? WPEEngine(data: data.appendingPathComponent("Engine", isDirectory: true)),
            callers: .init(hub: Self.hub),
            // Nobody at a server can grant a camera, a microphone or this machine's network.
            authorize: { package in
                package.manifest.permissions?.isEmpty == false
                    ? "Noodle Server runs \(AppletFormat.noun)s without permissions. Remove \"permissions\" from its manifest to run it here."
                    : nil
            },
            permissions: { package in package.manifest.permissions.map { Dictionary(uniqueKeysWithValues: $0.map { ($0, "denied") }) } },
            capabilities: Self.capabilities)
    }

    /// Answers `request` from `caller`, with the noodlet noodled sent along with it, if any.
    public func respond(_ request: AppletRequest, caller: String, file: FileHandle?) async -> AppletResponse {
        var request = request
        do { try received.take(&request, file: file) } catch { return AppletResponse(error: error.localizedDescription) }
        var response = await dispatcher.perform(request, caller: caller)
        received.answer(&response)
        return response
    }

    public func shutdown() { dispatcher.shutdown() }
}
