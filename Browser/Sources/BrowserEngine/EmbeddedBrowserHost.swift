// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import BrowserService
import Foundation

/// An app-owned browser library, run in the app's own process. Requests arrive through the host
/// app's tool broker, never a socket, so nothing outside the app reaches these browsers.
@MainActor public final class EmbeddedBrowserHost {
    public let library: BrowserLibrary
    public let runtime: BrowserRuntime
    public let stagingRoot: URL
    private let peer: String

    public init(root: URL) throws {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("BrowserTransfers", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        stagingRoot = staging
        library = BrowserLibrary(root: root)
        if let failure = library.failure { throw BrowserError(failure) }
        runtime = BrowserRuntime(library: library, transferRoot: staging)
        peer = Bundle.main.bundleIdentifier ?? "embedded-browser"
        runtime.startMemoryPressureMonitoring()
        runtime.startTabExpiry()
    }

    public func call(_ request: BrowserRequest) async throws -> BrowserResponse {
        try await runtime.perform(request, caller: peer, stagingRoot: stagingRoot)
    }

    public func shutdown() { runtime.shutdown() }
}
