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
    /// What each browser's live view does with what its viewers do, while it is watched.
    private var controls: [UUID: BrowserLiveControls] = [:]

    /// `transfers` is where files pass between nbrowserd and noodled, which both read; `webkit` is the WebKit beside
    /// nbrowserd, if it carries one.
    public init(data: URL, transfers: URL, engine: (any BrowserEngine)? = nil, webkit: URL? = nil, localNetwork: Bool = false,
                openH264: OpenH264? = nil) throws {
        let library = BrowserLibrary(root: data.appendingPathComponent("Library", isDirectory: true))
        if let failure = library.failure { throw BrowserError(failure) }
        dispatcher = BrowserDispatcher(library: library, hub: Self.hub, transferRoot: { transfers })
        let wpe = engine == nil ? WPEBrowserEngine(data: data.appendingPathComponent("Engine", isDirectory: true), webkit: webkit,
                                                   localNetwork: localNetwork) : nil
        self.engine = engine ?? wpe!
        self.openH264 = openH264
        wpe?.dispatcher = dispatcher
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

    /// A browser's live view: its selected tab's pictures, encoded once for every viewer, and what viewers do sent on as
    /// the shared live controls send it. A server draws no tabs or address bar above the page.
    private func liveView(of browserID: UUID) -> any BrowserLiveViewing {
        let controls = BrowserLiveControls(browserID: browserID, dispatcher: dispatcher, top: 0, searchEngine: { "duckduckgo" })
        var last: [UInt8] = []
        let streamer = SurfaceStreamer(capture: { [weak controls] in
            guard let controls, let tab = try controls.selectedTab(controls.profile()) as? WPETab else { return nil }
            let picture = try await tab.picture()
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
        }, apply: { [weak controls] input in try controls?.apply(input, target: { _ in nil }) })
        self.controls[browserID] = controls
        return streamer
    }
}

extension SurfaceStreamer: @retroactive BrowserLiveViewing {}
