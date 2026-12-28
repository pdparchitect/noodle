// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import UWP
import WindowsFoundation

/// A file's picture as Explorer shows it, such as a PDF's first page or a video's frame, from whatever makes thumbnails
/// on this PC; none for a file Windows has only an icon for.
@MainActor enum FileThumbnail {
    /// Under the temporary folder's full name: Windows can give it in its short one, such as RUNNER~1.
    private static let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("NoodleThumbnails", isDirectory: true)
    /// This launch's own, so those of earlier ones can go while it runs.
    private static let folder = base.appendingPathComponent(Foundation.UUID().uuidString, isDirectory: true)
    /// Share work and cache the result, including an icon. A failed request can be tried again.
    private static var made: [Foundation.UUID: Task<URL?, Never>] = [:]

    /// Deletes the thumbnails earlier launches made, which may be of files gone since.
    static func clearEarlier() {
        let base = base, folder = folder
        Task.detached(priority: .utility) { clear(base, keeping: folder) }
    }

    nonisolated static func clear(_ base: URL, keeping folder: URL) {
        for old in (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent != folder.lastPathComponent {
            try? FileManager.default.removeItem(at: old)
        }
    }

    static func picture(of file: URL, id: Foundation.UUID) async -> URL? {
        if let task = made[id] { return await task.value }
        let task = Task { @MainActor () -> URL? in
            do { return try await make(file, id: id) } catch {
                made[id] = nil
                NoodleApp.log.info("No thumbnail for \(file.pathExtension, privacy: .public): \(String(describing: error), privacy: .public)")
                return nil
            }
        }
        made[id] = task
        return await task.value
    }

    /// A picture a Hub made of a file it keeps.
    static func keep(_ data: Data, id: Foundation.UUID) -> URL? {
        let kept = folder.appendingPathComponent("\(id.uuidString).png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try AtomicFile.write(data, to: kept)
        } catch { return nil }
        return kept
    }

    private static func path(of url: URL) -> String { url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path }

    private static func make(_ file: URL, id: Foundation.UUID) async throws -> URL? {
        guard let input = try await StorageFile.getFileFromPathAsync(path(of: file)).get(),
              let thumbnail = try await input.getThumbnailAsync(.singleItem, 560).get() else { return nil }
        defer { try? thumbnail.close() }
        guard thumbnail.type == .image, let decoder = try await BitmapDecoder.createAsync(thumbnail).get(),
              let bitmap = try await decoder.getSoftwareBitmapAsync(.bgra8, .premultiplied).get() else { return nil }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let place = try await StorageFolder.getFolderFromPathAsync(path(of: folder)).get(),
              let output = try await place.createFileAsync("\(id.uuidString).png", .replaceExisting).get(),
              let writing = try await output.openAsync(.readWrite).get() else { return nil }
        defer { try? writing.close() }
        guard let encoder = try await BitmapEncoder.createAsync(BitmapEncoder.pngEncoderId, writing).get() else { return nil }
        try encoder.setSoftwareBitmap(bitmap)
        try await encoder.flushAsync().get()
        return folder.appendingPathComponent("\(id.uuidString).png")
    }
}
