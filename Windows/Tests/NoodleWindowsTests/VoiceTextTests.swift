// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
@testable import NoodleWindowsApp

struct VoiceTextTests {
    @Test func declined() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await VoiceText.model(at: file, allowed: false, fetch: { _ in
                Issue.record("Unexpected download")
                return Data()
            })
            Issue.record("Unexpected model")
        } catch { #expect(error is CancellationError) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func invalidDownloadPreservesCache() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let previous = Data([1])
        try previous.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            _ = try await VoiceText.model(at: file, allowed: true, fetch: { _ in Data([2]) })
            Issue.record("Accepted invalid model")
        } catch { #expect(try Data(contentsOf: file) == previous) }
    }

    @Test func interruptedDownloadResumesAndRemovalInvalidatesPendingWrite() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let partial = file.appendingPathExtension("part")
        defer { try? FileManager.default.removeItem(at: partial) }
        try Data([1, 2, 3]).write(to: partial)
        do {
            _ = try await VoiceText.model(at: file, allowed: true, fetch: { range in
                #expect(range.lowerBound == 3)
                throw URLError(.networkConnectionLost)
            })
            Issue.record("Unexpected success")
        } catch { #expect(try Data(contentsOf: partial) == Data([1, 2, 3])) }
        do {
            _ = try await VoiceText.model(at: file, allowed: true, fetch: { range in
                #expect(range.lowerBound == 3)
                try VoiceText.remove(at: file)
                return Data(count: range.count)
            })
            Issue.record("Removed model returned")
        } catch { #expect(error is CancellationError) }
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }
}
