// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import HubLink
import NoodletRuntime
import NoodleRuntime
import QuickLookThumbnailing
import SwiftUI

struct HubNoodletCard {
    let pairing: HubPairing
    let library: HubLibrary
    let conversation: UUID?
    let attachment: UUID
}

extension EnvironmentValues {
    @Entry var hubNoodletCard: HubNoodletCard?
}

struct NoodletAttachmentCard: View {
    @Environment(\.hubNoodletCard) private var hub
    @State private var revision: String?
    @State private var hovering = false
    @Environment(CompanionStore.self) private var store
    @Environment(\.embeddedCompanions) private var embedded
    let url: URL
    let shouldLoad: Bool
    @State private var title = AppletFormat.title
    @State private var thumbnail: NSImage?
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                        .overlay {
                            if let revision {
                                CardClip(revision: revision, active: shouldLoad && hovering, fetch: clip).id(revision)
                            }
                        }
                } else { Image(systemName: unavailable ? "questionmark.square.dashed" : "square.grid.2x2")
                    .font(.system(size: 42)).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity).frame(height: 150)
            Text(title).font(.headline).lineLimit(1)
            Text(unavailable ? "\(AppletFormat.title) unavailable" : "\(AppletFormat.title) · Click to open")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(idealWidth: 304, maxWidth: 304)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 13))
        .onHover { hovering = $0 }
        .task(id: shouldLoad) {
            guard shouldLoad else { return }
            do {
                let preview: (title: String, image: NSImage?, revision: String?)
                if let hub {
                    guard let conversation = hub.conversation,
                          case .linkCard(let card?) = try await hub.pairing.request(.linkCard(
                            conversationID: conversation, attachmentID: hub.attachment)) else { throw LinkError("No preview.") }
                    preview = (card.title, card.image.flatMap { NSImage(data: $0) }, card.previewRevision)
                } else {
                    preview = try await Self.load(url, from: store.applets, policy: embedded ? .embedded : .conversation)
                }
                guard !Task.isCancelled else { return }
                title = preview.title
                thumbnail = preview.image
                revision = preview.revision
                unavailable = false
            } catch {
                if !Task.isCancelled { unavailable = true; revision = nil }
            }
        }
    }

    private func clip(_ revision: String) async throws -> URL? {
        if let hub {
            guard let conversation = hub.conversation else { return nil }
            return try await hub.library.cardClip(conversationID: conversation, attachmentID: hub.attachment, revision: revision)
        }
        guard let id = NoodletLink.id(in: url) else { return nil }
        return try await NoodletPreview.cardFile(id, revision: revision) { [applets = store.applets] offset in
            await applets.cardClip(of: id, revision: revision, offset: offset)
        }
    }

    /// What each noodlet's card last showed, so the Shared popover shows the same without asking again.
    @MainActor private static var loaded: [URL: (title: String, image: NSImage?)] = [:]

    @MainActor static func shown(_ url: URL) -> (title: String, image: NSImage?)? { loaded[url] }

    enum PreviewPolicy { case conversation, library, embedded }

    /// Only conversation cards may ask another app's renderer. Keep the bookmark active until it answers.
    @MainActor static func load(_ url: URL, from applets: AppletController, policy: PreviewPolicy,
                                quickLook: @MainActor (URL) async -> NSImage? = thumbnail) async throws -> (title: String, image: NSImage?, revision: String?) {
        let access: NoodletPreviewAccess
        do { access = try await oneOfFew { try await applets.resolvePreview(url) } }
        catch {
            if !Task.isCancelled {
                NSLog("Cannot resolve local noodlet preview (%@ %ld)", (error as NSError).domain, (error as NSError).code)
            }
            throw error
        }
        defer { withExtendedLifetime(access) {} }
        func decode(_ data: Data) -> NSImage? {
            let image = NSImage(data: data)
            if image == nil { NSLog("Cannot decode local noodlet preview") }
            return image
        }
        var image = access.imageData.flatMap(decode)
        let revision = image == nil ? nil : access.previewRevision
        if image == nil, policy != .embedded { image = access.packagePicture().flatMap(decode) }
        if image == nil, policy == .conversation { image = await quickLook(access.url) }
        // Browsing Play or Library must not replace the card remembered for Shared.
        if policy != .library { loaded[url] = (access.title, image) }
        return (access.title, image, revision)
    }

    @MainActor private static func thumbnail(_ package: URL) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: package,
            size: CGSize(width: 560, height: 300), scale: 1, representationTypes: .all)
        return (try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request))?.nsImage
    }

    @MainActor private static var asking = 0
    @MainActor private static var waiting: [CheckedContinuation<Void, Never>] = []

    /// Applet answers only a few requests at once, and the Shared popover asks for every noodlet
    /// together, so they take turns and leave room for bots.
    @MainActor private static func oneOfFew<T>(_ body: () async throws -> T) async throws -> T {
        if asking < 2 { asking += 1 } else { await withCheckedContinuation { waiting.append($0) } }
        defer { if waiting.isEmpty { asking -= 1 } else { waiting.removeFirst().resume() } }
        return try await body()
    }
}
