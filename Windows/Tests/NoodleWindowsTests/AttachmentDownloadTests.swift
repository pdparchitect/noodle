// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
@testable import NoodleWindowsApp

@MainActor struct AttachmentDownloadTests {
    @Test func cancellingLastReaderStopsTransferAndAllowsRetry() async throws {
        let downloads = AttachmentDownloads(), id = UUID()
        let file = URL(fileURLWithPath: "C:/fixture/report.pdf")
        let (started, signal) = AsyncStream<Void>.makeStream()
        let attempt = Task {
            try await downloads.file(id) {
                signal.yield()
                try await Task.sleep(for: .seconds(5))
                return file
            }
        }
        for await _ in started { break }
        attempt.cancel()
        await #expect(throws: CancellationError.self) { try await attempt.value }
        let retried = try await downloads.file(id) { file }
        #expect(retried == file)
    }

    @Test func closingPreviewPreservesAnotherReader() async throws {
        let downloads = AttachmentDownloads(), id = UUID()
        let file = URL(fileURLWithPath: "C:/fixture/photo.jpg")
        let (ready, signal) = AsyncStream<Void>.makeStream()
        let (finish, release) = AsyncStream<Void>.makeStream()
        let preview = Task {
            try await downloads.file(id) {
                signal.yield()
                for await _ in finish { break }
                try Task.checkCancellation()
                return file
            }
        }
        for await _ in ready { break }
        let save = Task {
            signal.yield()
            return try await downloads.file(id) {
                Issue.record("Started a second transfer")
                return file
            }
        }
        for await _ in ready { break }
        preview.cancel()
        release.yield()
        let result = try await save.value
        #expect(result == file)
        await #expect(throws: CancellationError.self) { try await preview.value }
    }
}
