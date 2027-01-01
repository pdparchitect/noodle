// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubLink
import HubWire
import NoodleCore
import Testing

@MainActor struct HubAddressSaveTests {
    private struct MissingSlot: LinkPushTransport {
        func post(_ body: Data, to url: URL, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
            (404, Data())
        }
    }

    @Test func replacesReaderAndRestoresMissedLookup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = LinkIdentity().publicKey
        let reader = try LinkAddressPublisher().reader
        func load() -> HubAddressLookup {
            HubAddressLookup(directory: directory, transport: MissingSlot(), save: AtomicFile.write)
        }
        let lookup = load()
        lookup.install(reader, for: hub)
        try #require(load().enabled(for: hub))
        // A missing slot updates an existing reader file. Remember it until a direct check-in.
        _ = await lookup.hints(for: hub)
        let restored = load()
        #expect(restored.missed)
        restored.install(reader, for: hub)
        let refreshed = load()
        #expect(refreshed.enabled(for: hub))
        #expect(!refreshed.missed)
    }
}
