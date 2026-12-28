// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation

/// An app-owned Computer library. Requests arrive through the host app's tool broker.
@MainActor public final class EmbeddedComputerHost {
    public let store: ComputerStore
    public let stagingRoot: URL
    private let provider: ComputerProvider
    private let peer: String
    private var imageUpdates: Task<Void, Never>?

    public init(root: URL, desktopWallpaper: URL? = nil) throws {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("ComputerTransfers", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        stagingRoot = staging
        let store = try ComputerStore(root: root)
        store.desktopWallpaper = desktopWallpaper
        self.store = store
        provider = try ComputerProvider(store: store, socket: staging.appendingPathComponent("computer.sock"), listens: false)
        store.provider = provider
        peer = Bundle.main.bundleIdentifier ?? "embedded-computer"
        imageUpdates = Task { await store.watchImageUpdates() }
    }

    public func call(_ request: ComputerRequest) async throws -> ComputerResponse {
        try await provider.handle(request, peer: peer, stagingRoot: stagingRoot)
    }

    public func shutdown() async {
        imageUpdates?.cancel()
        await imageUpdates?.value
        await store.shutdown()
    }

    deinit { imageUpdates?.cancel() }
}
