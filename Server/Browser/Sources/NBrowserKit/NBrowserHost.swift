// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import BrowserService
import Foundation
import SurfaceEncoding

/// nbrowserd's own part: where it keeps its browsers, their pages' data and the files passing to and from them, and its
/// live views, around the dispatcher and its WPE engine. What a request does is the dispatcher's, the same on every host.
@MainActor public final class NBrowserHost {
    /// Who every allowed caller is to the dispatcher: noodled, acting for the Hub's people.
    public nonisolated static let hub = "hub"
    /// How long a tab may go unused before it closes, as a Mac's browser closes them by default.
    static let tabExpiry: TimeInterval = 7 * 86_400

    public let dispatcher: BrowserDispatcher
    private let engine: any BrowserEngine
    /// What live views are encoded with; nil shows none.
    private let openH264: OpenH264?

    /// `transfers` is nbrowserd's own folder, where files its clients hand over with transfers wait; `webkit` is the WebKit beside
    /// nbrowserd, if it carries one.
    public init(data: URL, transfers: URL, engine: (any BrowserEngine)? = nil, webkit: URL? = nil, localNetwork: Bool = false,
                openH264: OpenH264? = nil) throws {
        let library = BrowserLibrary(root: data.appendingPathComponent("Library", isDirectory: true))
        if let failure = library.failure { throw BrowserError(failure) }
        dispatcher = BrowserDispatcher(library: library, hub: Self.hub, transferRoot: { transfers })
        self.engine = engine ?? WPEBrowserEngine(data: data.appendingPathComponent("Engine", isDirectory: true), webkit: webkit,
                                                 localNetwork: localNetwork)
        self.openH264 = openH264
        (self.engine as? WPEBrowserEngine)?.dispatcher = dispatcher
        dispatcher.engine = self.engine
        dispatcher.failed = { print("nbrowserd: \($0)") }
        if openH264 != nil { dispatcher.liveView = { [unowned self] in self.liveView(of: $0) } }
        dispatcher.startUpkeep(tabExpiry: { Self.tabExpiry })
    }

    /// Answers `request` from `caller`, showing a browser live to whoever reads `surface` when it comes with one.
    public func respond(_ request: BrowserRequest, caller: String, surface: SurfaceSocket? = nil) async -> BrowserResponse {
        do {
            if surface != nil {
                guard let openH264 else { throw BrowserError("This browser provider cannot show browsers live.") }
                // Downloaded the first time.
                try await openH264.ready()
            }
            return try await dispatcher.perform(request, caller: caller, surface: surface)
        } catch { return BrowserResponse(error: error.localizedDescription) }
    }

    public func shutdown() {
        dispatcher.shutdown()
        (engine as? WPEBrowserEngine)?.shutdown()
    }

    private func liveView(of browserID: UUID) -> any BrowserLiveViewing {
        let view = BrowserLiveView(browserID: browserID, dispatcher: dispatcher)
        return SurfaceStreamer(capture: view.picture, canPaste: { true }, apply: view.deliver)
    }
}

extension SurfaceStreamer: @retroactive BrowserLiveViewing {}
