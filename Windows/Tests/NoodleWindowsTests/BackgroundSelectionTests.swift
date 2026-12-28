// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import Testing
@testable import NoodleWindowsApp

/// A background chooser's choice while a picture is made a JPEG, which can take a while for a large photo. Each test
/// makes the picture itself, when it says so, rather than with Windows' imaging.
@MainActor
struct BackgroundSelectionTests {
    /// Stands in for BackgroundPicture.prepare: hands out the picture it is given once the test says so.
    @MainActor private final class Maker {
        private var waiting: CheckedContinuation<URL, Error>?

        func prepare(_ source: URL) async throws -> URL {
            try await withCheckedThrowingContinuation { waiting = $0 }
        }

        func finish(_ result: Result<URL, Error>) async {
            while waiting == nil { await Task.yield() }
            waiting?.resume(with: result)
            waiting = nil
        }
    }

    /// A made picture in a folder of its own, as BackgroundPicture.prepare leaves it.
    private func madePicture() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = folder.appendingPathComponent("wallpaper.jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: picture)
        return picture
    }

    /// Create or Save pressed while the picture is still being made keeps the picture, not the background from before.
    @Test func savingWaitsForAPictureStillBeingMade() async throws {
        let maker = Maker()
        let selection = BackgroundSelection(.preset(.ocean), prepare: maker.prepare)
        let picture = try madePicture()
        defer { selection.finish() }

        selection.pick(URL(fileURLWithPath: "C:/photo.jpg"))
        #expect(selection.isPreparing)
        let saved = Task { await selection.settled() }
        await maker.finish(.success(picture))

        #expect(await saved.value == .picture(picture))
        #expect(!selection.isPreparing)
    }

    /// A picture Windows cannot read, or one too large, says why to whoever shows the chooser: the bot and group editors
    /// show it in their own Problem line, as their flyout has closed by then. The choice stays as it was.
    @Test func aRefusedPictureSaysWhy() async {
        let maker = Maker()
        let selection = BackgroundSelection(.preset(.ocean), prepare: maker.prepare)
        var told: [String?] = []
        selection.changed = { told.append(selection.problem) }

        selection.pick(URL(fileURLWithPath: "C:/photo.heic"))
        await maker.finish(.failure(ConversationBackgroundError.invalidImage))

        #expect(await selection.settled() == .preset(.ocean))
        #expect(selection.problem == ConversationBackgroundError.invalidImage.localizedDescription)
        #expect(told.last == selection.problem)
        selection.choose(.none)
        #expect(selection.problem == nil)
    }

    /// A picture made after the editor was closed, or after another choice, is removed rather than left in the temporary
    /// folder, and does not replace the later choice.
    @Test func aPictureMadeTooLateIsRemoved() async throws {
        let maker = Maker()
        let selection = BackgroundSelection(.none, prepare: maker.prepare)
        let late = try madePicture()
        selection.pick(URL(fileURLWithPath: "C:/photo.jpg"))
        selection.choose(.preset(.ocean))
        await maker.finish(.success(late))
        #expect(await selection.settled() == .preset(.ocean))
        for _ in 0..<10 { await Task.yield() }
        #expect(!FileManager.default.fileExists(atPath: late.path))

        let closed = try madePicture()
        selection.pick(URL(fileURLWithPath: "C:/photo.jpg"))
        selection.finish()
        await maker.finish(.success(closed))
        _ = await selection.settled()
        for _ in 0..<10 { await Task.yield() }
        #expect(!FileManager.default.fileExists(atPath: closed.path))
    }

    /// A phone photo is stored on its side with an EXIF orientation: the background made of it is upright. This one is
    /// 40 by 20 pixels as stored, with orientation 6, so it is 20 wide and 40 high as seen.
    @Test func aPhotoStoredOnItsSideComesOutUpright() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let photo = folder.appendingPathComponent("photo.jpg")
        try #require(Data(base64Encoded: "/9j/4QAiRXhpZgAATU0AKgAAAAgAAQESAAMAAAABAAYAAAAAAAD/2wBDABALDA4MChAODQ4SERATGCgaGBYWGDEjJR0oOjM9PDkzODdASFxOQERXRTc4UG1RV19iZ2hnPk1xeXBkeFxlZ2P/2wBDARESEhgVGC8aGi9jQjhCY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2NjY2P/wAARCAAUACgDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAX/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFgEBAQEAAAAAAAAAAAAAAAAAAAUG/8QAFBEBAAAAAAAAAAAAAAAAAAAAAP/aAAwDAQACEQMRAD8AigJbeAAAAAAAAAAP/9k=")).write(to: photo)

        let picture = try await BackgroundPicture.prepare(photo)
        defer { BackgroundPicture.discard(picture) }

        let size = try #require(Self.size(of: try Data(contentsOf: picture)))
        #expect(size.width == 20 && size.height == 40)
    }

    /// A JPEG's size, from its frame header.
    private static func size(of jpeg: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](jpeg)
        var index = 2
        while index + 9 < bytes.count, bytes[index] == 0xFF {
            let marker = bytes[index + 1], length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            if (0xC0...0xC3).contains(marker) {
                return (Int(bytes[index + 7]) << 8 | Int(bytes[index + 8]), Int(bytes[index + 5]) << 8 | Int(bytes[index + 6]))
            }
            index += 2 + length
        }
        return nil
    }
}
