// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import CryptoKit
import NoodletRuntime
import ProductIdentity
import SwiftUI
import WidgetKit

/// Keeps the Home Screen widgets' bots current while the app runs. Widgets reload only when what they show changes.
@MainActor final class BotWidgetPublisher {
    static let shared = BotWidgetPublisher(shelf: .configured())

    /// What the widgets show, before the pictures are drawn, so it is cheap to compare whenever the list changes.
    struct Source: Equatable {
        struct Bot: Equatable {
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

        struct Art: Equatable {
            let item: WidgetNoodlet
            let library: HubLibrary
            let manifest: Data
            let cache: URL
            let hasPicture: Bool

            static func == (a: Self, b: Self) -> Bool { a.item == b.item && a.library === b.library && a.cache == b.cache }
        }
        var connected: [String: [LinkWidgetBot]] = [:]
    }

    /// The bots as the list shows them: All in its order, each Hub's space with the Hub's pins, then the spaces the
    /// person made. Groups and archived bots are left out.
    static func source(chats: [HubChats], spaces: [CustomSpace]) -> Source {
        func bots(_ threads: [(HubChats, HubThread)]) -> [Source.Bot] {
            threads.compactMap { hub, thread in
                thread.bot.map { Source.Bot(hub: CurrentHub.space(of: hub.pairing), hubName: hub.pairing.hubName,
                                            conversationID: $0.conversationID, face: BotFace($0), canCall: $0.canCall) }
            }
        }
        let all = bots(HubChats.sorted(chats.flatMap { hub in hub.listedThreads.map { (hub, $0) } }))
        let hubs = chats.map { hub in
            WidgetSpace(id: CurrentHub.space(of: hub.pairing), name: hub.pairing.hubName,
                        bots: bots(HubChats.sorted(hub.listedThreads.map { (hub, $0) }, pins: hub.hubPins)).map(\.id))
        }
        let made = spaces.map { space in
            WidgetSpace(id: space.id.uuidString, name: space.name, bots: bots(HubChats.threads(in: space, of: chats)).map(\.id))
        }
        var source = Source(bots: all, spaces: hubs + made)
        for hub in chats {
            let key = CurrentHub.space(of: hub.pairing)
            source.folders[key] = CurrentHub.name(of: hub.pairing)
            // A cold launch with an offline Hub is not news. Keep its previous update time.
            if hub.isConnected {
                source.connected[key] = hub.listedThreads.compactMap { thread in
                    guard let bot = thread.bot else { return nil }
                    return LinkWidgetBot(bot: bot, latest: hub.latestMessage(of: thread)?.createdAt, unread: hub.isUnread(thread))
                }
            }
        }
        let library = HubChats.library(of: chats).filter { $0.listing.kind == .noodlet }
        var membership: [CustomSpace.Member: [String]] = [:]
        for id in [WidgetSpace.allID] + source.spaces.map(\.id) {
            let shown = HubChats.spaces(id, of: chats, custom: spaces)
            source.pins[id] = HubChats.pins(in: shown, of: chats).compactMap { pin in
                pin.hub.map { WidgetBot.id(hub: $0, conversationID: pin.id) }
            }
            let botIDs = HubChats.threads(in: shown, of: chats).flatMap { _, thread in
                thread.group?.draft.botIDs ?? thread.bot.map { [$0.id] } ?? []
            }
            for item in shown.library(library.map(\.listing), bots: Set(botIDs)) {
                membership[item.pin, default: []].append(id)
            }
        }
        let manifests = Dictionary(chats.map { hub in
            (ObjectIdentifier(hub), Dictionary(hub.library.noodlets.map { ($0.id, $0) }) { a, _ in a })
        }) { a, _ in a }
        source.artwork = library.compactMap { entry in
            let listing = entry.listing
            guard listing.kind == .noodlet, let key = listing.hub,
                  let kept = manifests[ObjectIdentifier(entry.chats)]?[listing.id], kept.streamOnly != true else { return nil }
            let digest = SHA256.hash(data: kept.manifest + Data((key + listing.id.uuidString + (kept.pictureRevision ?? "")).utf8))
            let art = digest.map { String(format: "%02x", $0) }.joined()
            let item = WidgetNoodlet(hub: key, uuid: listing.id, title: listing.title, category: listing.category,
                                     isPrivate: listing.isPrivate, spaces: membership[entry.id] ?? [], artwork: art)
            return Source.Art(item: item, library: entry.chats.library, manifest: kept.manifest,
                              cache: entry.chats.noodletCache,
                              hasPicture: kept.pictureRevision != nil)
        }
        return source
    }

    /// Big enough for a small widget's picture.
    static let pictureSize: CGFloat = 64

    private let shelf: BotWidgetShelf?
    private var published: Source?
    private var drawing: Task<Void, Never>?
    private var items: [WidgetNoodlet] = []
    /// Drawn once per avatar, as the widgets' image budget is small.
    private var pictures: [String: (face: BotFace, png: Data?)] = [:]
    private var lastReload = Date.distantPast
    private var pendingReload: Task<Void, Never>?

    init(shelf: BotWidgetShelf?) { self.shelf = shelf }

    func publish(_ source: Source) {
        guard let shelf, source != published else { return }
        // Once a launch whatever changed, so widgets drawn by an earlier version redraw.
        let launching = published == nil
        let bots = source.bots.map { bot in
            WidgetBot(hub: bot.hub, conversationID: bot.conversationID, name: bot.face.name, hubName: bot.hubName,
                      image: picture(of: bot), callable: bot.canCall)
        }
        let shown = Set(bots.map(\.id))
        pictures = pictures.filter { shown.contains($0.key) }
        do {
            if source.artwork != published?.artwork {
                drawing?.cancel()
                items = prepare(source.artwork, shelf: shelf)
            }
            let changed = try shelf.save(WidgetShelf(bots: bots, spaces: source.spaces, folders: source.folders,
                                                     pins: source.pins, games: items))
            let updates = source.connected.filter { published?.connected[$0.key] != $0.value }
            for (key, rows) in updates {
                guard let name = source.folders[key], let folder = shelf.folder(name) else { continue }
                try shelf.publish(rows, in: folder, now: Date())
            }
            published = source
            if changed || launching || !updates.isEmpty { reloadWidgets() }
        } catch {
            ReplyNotification.log.error("The widgets' bots could not be saved: \(error.localizedDescription)")
        }
    }

    /// The avatar as the app draws it, for a widget can only show a finished picture faithfully.
    private func picture(of bot: Source.Bot) -> Data? {
        if let kept = pictures[bot.id], kept.face == bot.face { return kept.png }
        let renderer = ImageRenderer(content: AgentAvatar(face: bot.face, size: Self.pictureSize))
        renderer.scale = 3
        let png = renderer.uiImage?.pngData()
        pictures[bot.id] = (bot.face, png)
        return png
    }

    /// At most one reload every few seconds, as iOS limits how often a widget redraws.
    private func reloadWidgets() {
        guard pendingReload == nil else { return }
        let wait = max(0, 5 - Date().timeIntervalSince(lastReload))
        pendingReload = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            WidgetCenter.shared.reloadAllTimelines()
            self?.lastReload = Date()
            self?.pendingReload = nil
        }
    }
}

extension BotWidgetPublisher {
    /// Publishing widgets never starts a download. Pick up a still as soon
    /// as the Library has it, even if the list itself did not change.
    func previewReady(_ file: URL, in library: HubLibrary, id: UUID) {
        guard !library.streamsOnly(id), let shelf, let entry = published?.artwork.first(where: { $0.library === library && $0.item.uuid == id }) else { return }
        let cover = shelf.art.appendingPathComponent(entry.item.artwork + ".jpg")
        guard !FileManager.default.fileExists(atPath: cover.path), !Task.isCancelled,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 960] as CFDictionary), min(image.width, image.height) >= 300 else { return }
        try? UIImage(cgImage: image).jpegData(compressionQuality: 0.88)?.write(to: cover, options: .atomic)
        reloadWidgets()
    }

    private func prepare(_ entries: [Source.Art], shelf: BotWidgetShelf) -> [WidgetNoodlet] {
        let files = FileManager.default
        try? files.createDirectory(at: shelf.art, withIntermediateDirectories: true)
        let keep = Set(entries.map { $0.item.artwork })
        for url in (try? files.contentsOfDirectory(at: shelf.art, includingPropertiesForKeys: nil)) ?? []
            where !keep.contains(url.deletingPathExtension().lastPathComponent) {
            try? files.removeItem(at: url)
        }
        drawing = Task {
            for entry in entries {
                guard !Task.isCancelled else { return }
                let icon = shelf.art.appendingPathComponent(entry.item.artwork + ".png")
                if !files.fileExists(atPath: icon.path),
                   let manifest = try? JSONDecoder().decode(NoodletManifest.self, from: entry.manifest),
                   let image = NoodletIcon.image(manifest, package: NoodletCache(root: entry.cache).revisions(entry.item.uuid).first, pixels: 256) {
                    try? UIImage(cgImage: image).pngData()?.write(to: icon, options: .atomic)
                    reloadWidgets()
                }
                await Task.yield()
            }
            for entry in entries where entry.hasPicture {
                guard !Task.isCancelled else { return }
                guard let file = await entry.library.pictureFile(of: entry.item.uuid, allowDownload: false) else { continue }
                previewReady(file, in: entry.library, id: entry.item.uuid)
            }
        }
        return entries.map { entry in
            var item = entry.item
            if let manifest = try? JSONDecoder().decode(NoodletManifest.self, from: entry.manifest) {
                item.detail = manifest.summary
                let color = NoodletIcon.colour(of: manifest).resolve(in: EnvironmentValues())
                item.tint = [Double(color.red), Double(color.green), Double(color.blue)]
            }
            return item
        }
    }
}
