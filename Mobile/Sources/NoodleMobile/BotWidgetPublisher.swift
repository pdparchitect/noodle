// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import ImageIO
import NoodletRuntime
import ProductIdentity
import SwiftUI
import WidgetKit

/// Keeps the Home Screen widgets' bots current while the app runs. Widgets reload only when what they show changes.
@MainActor final class BotWidgetPublisher {
    static let shared = BotWidgetPublisher()

    lazy var observer = WidgetObserver(publisher: self)

    struct Source: Equatable, Sendable {
        struct Bot: Equatable, Sendable {
            var hub: String
            var hubName: String
            var conversationID: UUID
            var face: BotFace
            /// Whether it takes voice calls, as the chat's Call button shows.
            var canCall = false

            var id: String { WidgetBot.id(hub: hub, conversationID: conversationID) }
        }

        var bots: [Bot] = []
        var spaces: [WidgetSpace] = []
        var folders: [String: String] = [:]
        var pins: [String: [String]] = [:]
        var artwork: [Art] = []

        struct Art: Equatable, Sendable {
            let item: WidgetNoodlet
            let library: HubLibrary
            let manifest: Data
            let cache: URL
            let pictureRevision: String?
            let previewFolder: String

            static func == (a: Self, b: Self) -> Bool { a.item == b.item && a.library === b.library && a.cache == b.cache }

            var cachedPicture: URL? {
                guard let pictureRevision else { return nil }
                let folder = NoodletPreview.folder.appendingPathComponent(previewFolder, isDirectory: true)
                return NoodletPreview.cachedFile(item.uuid, revision: pictureRevision, kind: "png", in: folder)
            }
        }
        var connected: [String: [LinkWidgetBot]] = [:]
    }

    nonisolated static let pictureSize: CGFloat = 64

    private let output: WidgetOutput
    private var writing: Task<Bool, Never>?
    private var hasWidgets = false
    private var lastReload = Date.distantPast
    private var pendingReload: Task<Void, Never>?

    private init() { output = WidgetOutput() }
    init(shelf: BotWidgetShelf?) { output = WidgetOutput(shelf: shelf) }

    func cancel() {
        writing?.cancel()
        hasWidgets = false
    }

    func publish(_ source: Source, hasWidgets: Bool = true, background: Bool = false) async {
        guard !Task.isCancelled else { return }
        writing?.cancel()
        self.hasWidgets = hasWidgets
        let job = Task { [output] in await output.publish(source, hasWidgets: hasWidgets) }
        writing = job
        let changed = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        if changed || (background && pendingReload != nil) { reloadWidgets(immediately: background) }
    }

    /// A preview downloaded for Library can fill a widget without another list change.
    func previewReady(_ file: URL, in library: HubLibrary, id: UUID) {
        guard hasWidgets, !library.streamsOnly(id) else { return }
        Task {
            // A Library download can finish just after preparation checked that entry.
            _ = await writing?.value
            guard hasWidgets else { return }
            if await output.previewReady(file, in: library, id: id) { reloadWidgets() }
        }
    }

    private func reloadWidgets(immediately: Bool = false) {
        let wait = 5 - Date().timeIntervalSince(lastReload)
        if immediately || wait <= 0 {
            pendingReload?.cancel()
            pendingReload = nil
            lastReload = Date()
            WidgetCenter.shared.reloadAllTimelines()
        } else if pendingReload == nil {
            pendingReload = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                if !Task.isCancelled { self?.reloadWidgets(immediately: true) }
            }
        }
    }
}

/// Serializes file writes, including late Library previews. Only rendering a SwiftUI view
/// needs the main actor. Each such hop is followed by a cancellation check before committing.
private actor WidgetOutput {
    typealias Source = BotWidgetPublisher.Source
    private let configured: @Sendable () -> BotWidgetShelf?
    private lazy var shelf = configured()
    private var published: Source?
    private var hasWidgets = false
    private var pictures: [String: (face: BotFace, png: Data?)] = [:]
    private var items: [WidgetNoodlet] = []

    init() { configured = { .configured() } }
    init(shelf: BotWidgetShelf?) { configured = { shelf } }

    func publish(_ source: Source, hasWidgets: Bool) async -> Bool {
        guard !Task.isCancelled, let shelf, source != published || hasWidgets != self.hasWidgets else { return false }
        let launching = published == nil
        var bots = [WidgetBot]()
        for bot in source.bots {
            guard !Task.isCancelled else { return false }
            if pictures[bot.id]?.face != bot.face {
                if let data = bot.face.picture { _ = DecodedImages.picture(data) }
                let image = await Self.avatar(bot.face)
                guard !Task.isCancelled else { return false }
                pictures[bot.id] = (bot.face, image.flatMap { UIImage(cgImage: $0).pngData() })
            }
            bots.append(WidgetBot(hub: bot.hub, conversationID: bot.conversationID, name: bot.face.name,
                                  hubName: bot.hubName, image: pictures[bot.id]?.png, callable: bot.canCall))
        }
        let shown = Set(bots.map(\.id))
        pictures = pictures.filter { shown.contains($0.key) }
        let artworkChanged = source.artwork != published?.artwork || hasWidgets != self.hasWidgets
        do {
            let games = artworkChanged ? try await prepare(source.artwork, shelf: shelf, draw: hasWidgets) : items
            try Task.checkCancellation()
            let changed = try shelf.save(WidgetShelf(bots: bots, spaces: source.spaces, folders: source.folders,
                                                     pins: source.pins, games: games))
            let updates = source.connected.filter { published?.connected[$0.key] != $0.value }
            for (key, rows) in updates {
                guard let name = source.folders[key], let folder = shelf.folder(name) else { continue }
                try shelf.publish(rows, in: folder, now: Date())
            }
            // Never remove a picture while a previously committed shelf still points to it.
            if artworkChanged { prune(source.artwork, shelf: shelf) }
            items = games
            published = source
            self.hasWidgets = hasWidgets
            return changed || launching || !updates.isEmpty || (hasWidgets && artworkChanged)
        } catch is CancellationError {
            return false
        } catch {
            ReplyNotification.log.error("The widgets' bots could not be saved: \(error.localizedDescription)")
            return false
        }
    }

    @MainActor private static func avatar(_ face: BotFace) -> CGImage? {
        let renderer = ImageRenderer(content: AgentAvatar(face: face, size: BotWidgetPublisher.pictureSize))
        renderer.scale = 3
        return renderer.cgImage
    }

    private func prepare(_ entries: [Source.Art], shelf: BotWidgetShelf, draw: Bool) async throws -> [WidgetNoodlet] {
        let files = FileManager.default
        if draw && !entries.isEmpty { try? files.createDirectory(at: shelf.art, withIntermediateDirectories: true) }
        var games = [WidgetNoodlet]()
        for entry in entries {
            try Task.checkCancellation()
            var item = entry.item
            defer { games.append(item) }
            guard let manifest = try? JSONDecoder().decode(NoodletManifest.self, from: entry.manifest) else { continue }
            item.detail = manifest.summary
            item.tint = await MainActor.run {
                let color = NoodletIcon.colour(of: manifest).resolve(in: EnvironmentValues())
                return [Double(color.red), Double(color.green), Double(color.blue)]
            }
            guard draw else { continue }
            try Task.checkCancellation()
            let icon = shelf.art.appendingPathComponent(item.artwork + ".png")
            if !files.fileExists(atPath: icon.path) {
                let package = NoodletCache(root: entry.cache).revisions(item.uuid).first
                let picture = package.flatMap(NoodletIcon.picture(in:))
                let image = await MainActor.run {
                    ImageRenderer(content: NoodletIcon(manifest, picture: picture, size: 256)).cgImage
                }
                try Task.checkCancellation()
                if let image, let png = UIImage(cgImage: image).pngData() {
                    try? png.write(to: icon, options: .atomic)
                }
            }
            if let file = entry.cachedPicture { _ = cover(file, entry: entry, shelf: shelf) }
        }
        return games
    }

    private func prune(_ entries: [Source.Art], shelf: BotWidgetShelf) {
        let files = FileManager.default
        let keep = Set(entries.map { $0.item.artwork })
        for url in (try? files.contentsOfDirectory(at: shelf.art, includingPropertiesForKeys: nil)) ?? []
            where !keep.contains(url.deletingPathExtension().lastPathComponent) {
            try? files.removeItem(at: url)
        }
    }

    func previewReady(_ file: URL, in library: HubLibrary, id: UUID) -> Bool {
        guard hasWidgets, let shelf,
              let entry = published?.artwork.first(where: { $0.library === library && $0.item.uuid == id }),
              file == entry.cachedPicture else { return false }
        return cover(file, entry: entry, shelf: shelf)
    }

    private func cover(_ file: URL, entry: Source.Art, shelf: BotWidgetShelf) -> Bool {
        let cover = shelf.art.appendingPathComponent(entry.item.artwork + ".jpg")
        guard !FileManager.default.fileExists(atPath: cover.path), !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 960] as CFDictionary), min(image.width, image.height) >= 300,
              let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.88) else { return false }
        do { try data.write(to: cover, options: .atomic); return true } catch { return false }
    }
}
