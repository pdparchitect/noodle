// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import NoodleRuntime
import QuickLookThumbnailing
import SwiftUI

struct NoodletAttachmentCard: View {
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
                if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFit() }
                else { Image(systemName: unavailable ? "questionmark.square.dashed" : "square.grid.2x2")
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
        .task(id: shouldLoad) {
            guard shouldLoad else { return }
            do {
                let preview = try await Self.load(url, from: store.applets, policy: embedded ? .embedded : .conversation)
                guard !Task.isCancelled else { return }
                title = preview.title
                thumbnail = preview.image
                unavailable = false
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
    }

    /// What each noodlet's card last showed, so the Shared popover shows the same without asking again.
    @MainActor private static var loaded: [URL: (title: String, image: NSImage?)] = [:]

    @MainActor static func shown(_ url: URL) -> (title: String, image: NSImage?)? { loaded[url] }

    enum PreviewPolicy { case conversation, library, embedded }

    /// Only conversation cards may ask another app's renderer. Keep the bookmark active until it answers.
    @MainActor static func load(_ url: URL, from applets: AppletController, policy: PreviewPolicy,
                                quickLook: @MainActor (URL) async -> NSImage? = thumbnail) async throws -> (title: String, image: NSImage?) {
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
        if image == nil, policy != .embedded { image = access.packagePicture().flatMap(decode) }
        if image == nil, policy == .conversation { image = await quickLook(access.url) }
        // Browsing Play or Library must not replace the card remembered for Shared.
        if policy != .library { loaded[url] = (access.title, image) }
        return (access.title, image)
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
