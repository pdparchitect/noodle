// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletService
import Foundation
import SurfaceEncoding
import SurfaceWire

/// nappletd's own part: where it keeps its library, noodlets and secrets, and the noodlets noodled sends, around the
/// dispatcher and its WPE engine. What a request does is the dispatcher's, the same on every host.
@MainActor public final class NAppletHost {
    /// Who every allowed caller is to the dispatcher: noodled, acting for the Hub's people.
    public nonisolated static let hub = "hub"
    /// What a session offers here: the Mac's, less silent video and file dialogs, which need someone at the screen.
    static let capabilities = ["inspect", "eval", "synthetic-input", "screenshot", "storage"]

    private let dispatcher: AppletDispatcher
    private let received: ReceivedNoodlets
    /// What live views are encoded with; nil shows none.
    private let openH264: OpenH264?

    /// `webkit` is the WebKit beside nappletd, if it carries one.
    public init(data: URL, engine: (any NoodletEngine)? = nil, webkit: URL? = nil, openH264: OpenH264? = nil) throws {
        let bots = data.appendingPathComponent("Bots", isDirectory: true)
        try FileManager.default.createDirectory(at: bots, withIntermediateDirectories: true)
        let library = try BotLibrary(root: data.appendingPathComponent("Library", isDirectory: true), folders: [BotFolder(url: bots, isHub: true)],
                                     secrets: AppletSecrets(storage: FileSecretStorage(file: data.appendingPathComponent("secrets.json"))))
        received = ReceivedNoodlets(folder: bots)
        self.openH264 = openH264
        dispatcher = AppletDispatcher(
            library: library, engine: engine ?? WPEEngine(data: data.appendingPathComponent("Engine", isDirectory: true), webkit: webkit),
            callers: .init(hub: Self.hub),
            // Nobody at a server can grant a camera, a microphone or this machine's network.
            authorize: { package in
                package.manifest.permissions?.isEmpty == false
                    ? "Noodle Server runs \(AppletFormat.noun)s without permissions. Remove \"permissions\" from its manifest to run it here."
                    : nil
            },
            permissions: { package in package.manifest.permissions.map { Dictionary(uniqueKeysWithValues: $0.map { ($0, "denied") }) } },
            liveView: openH264 == nil ? nil : { Self.liveView(of: $0, in: $1) },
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

    /// Starts showing a session live to whoever reads `socket`, once OpenH264 is ready, downloading it the first time.
    public func watch(_ request: AppletRequest, caller: String, socket: SurfaceSocket) async -> AppletResponse {
        guard let openH264 else { return AppletResponse(error: "This applet provider cannot show \(AppletFormat.noun)s live.") }
        var request = request
        do {
            try await openH264.ready()
            try received.take(&request, file: nil)
        } catch { return AppletResponse(error: error.localizedDescription) }
        var response = await dispatcher.perform(request, caller: caller, surface: socket)
        received.answer(&response)
        return response
    }

    public func shutdown() { dispatcher.shutdown() }

    /// A session's live view: its page's pictures, encoded once for every viewer, and what viewers do delivered as the
    /// dispatcher delivers it on every host.
    private static func liveView(of session: NoodletSession, in dispatcher: AppletDispatcher) -> any NoodletLiveView {
        var last: [UInt8] = []
        let streamer = SurfaceStreamer(capture: { [weak session] in
            guard let session else { return nil }
            let picture = try await session.picture()
            let row = picture.width * 4
            var pixels = [UInt8](repeating: 0, count: row * picture.height)
            picture.pixels.withUnsafeBytes { from in
                pixels.withUnsafeMutableBytes { to in
                    for y in 0..<picture.height {
                        to.baseAddress!.advanced(by: y * row).copyMemory(from: from.baseAddress!.advanced(by: y * picture.stride), byteCount: row)
                    }
                }
            }
            defer { last = pixels }
            return SurfaceFrame(width: picture.width, height: picture.height, pixels: pixels, changed: pixels != last)
        }, apply: { [weak session, weak dispatcher] input in
            guard let session, let dispatcher else { return }
            try await dispatcher.deliver(input, to: session)
        })
        streamer.watchingChanged = { [weak session] _ in session?.watchingChanged() }
        return streamer
    }
}

extension SurfaceStreamer: @retroactive NoodletLiveView {}
