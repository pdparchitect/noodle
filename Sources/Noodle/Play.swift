// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import HubLink
import NoodleRuntime
import NoodleRuntimeSettings
import NoodletRuntime
import SwiftUI

extension LibraryListing {
    var playID: String { "\(hub ?? "")/\(id)" }
}

/// A missing or old companion only affects this Mac's titles. Keep Hub games
/// playable and put the action at the end of each available shelf.
enum PlayShelf {
    static func entries(_ listings: [LibraryListing], offer: AppletController.PlayOffer?,
                        title: (LibraryListing, String) -> PlayTitle) -> [PlayTitle] {
        var titles = listings.compactMap { item -> PlayTitle? in
            guard let category = item.playCategory, offer == nil || item.hub != nil else { return nil }
            return title(item, category)
        }
        guard let offer else { return titles }
        // With no playable Hub titles, Games still offers a way to enable local play.
        let categories = PlayCategories(titles.map(\.category)).ordered
        for category in categories.isEmpty ? ["games"] : categories {
            let action = offer == .install ? "Install Noodle Applet" : "Update Noodle Applet"
            titles.append(PlayTitle(id: "applet-\(offer.rawValue)-\(category)", name: action, category: category,
                opened: nil, picture: { nil }, clip: { nil }, offer: offer == .install
                    ? "Noodle Applet isn’t installed on this Mac."
                    : "This Mac’s Noodle Applet is too old for Play."))
        }
        return titles
    }

    static func isOffer(_ title: PlayTitle) -> Bool { title.id.hasPrefix("applet-") }
}

extension NoodleStore {
    private var playRefreshes: [PlayWindow.Refresh] {
        var sources: [PlayWindow.Refresh] = []
        if connectsServices { sources.append { _ = try await self.applets.listedNoodlets() } }
        for mirror in hubMirrors { sources.append { try await mirror.library.refresh() } }
        return sources
    }

    func showPlay(openLibrary: @escaping @MainActor () -> Void) {
        PlayWindow.show(local: false, openLibrary: openLibrary, refresh: { self.playRefreshes }) {
            PlayShelf.entries(self.everyLibraryListing, offer: self.applets.playOffer) { item, category in
                let source = item.hub.map { self.mirror(withSpaceKey: $0)?.pairing.hub?.name ?? "Noodle Hub" }
                return PlayTitle(id: item.playID, name: item.title, source: source ?? "This Mac",
                                 category: category, opened: item.openedAt, picture: {
                    await self.libraryPicture(of: item).map(Image.init(nsImage:))
                }, clip: { await self.libraryClip(of: item) })
            }
        } launch: { window, title, id in
            if PlayShelf.isOffer(title) {
                guard NSWorkspace.shared.open(CompanionApp.applet.installURL) else {
                    throw AppletError("Open Settings → Companion Apps to get Noodle Applet.")
                }
                window.close()
                return
            }
            guard let item = self.everyLibraryListing.first(where: { $0.playCategory != nil && $0.playID == title.id }) else {
                throw AppletError("This noodlet is no longer in the Library.")
            }
            if let hub = item.hub {
                let target = HubSurfaceTarget(.noodlet(item.id), hub: hub, title: item.title)
                let game = HubPlayGame { [weak window] in window?.finish(id, problem: $0) }
                window.showGame(HubNoodletView(run: HubNoodletRun(target: target))
                    .environment(self).environment(\.playGame, game)
                    .overlay(alignment: .top) { HubPlayHint(game: game) }, for: id)
            } else {
                let display = window.display
                window.waitForApplet(id)
                guard let response = try await self.noodletAnnotations.open(NoodletLink.url(for: item.id), from: nil,
                        region: nil, selection: nil, play: (id, display)) else { return window.finish(id) }
                guard let pid = response.playProcessID else { throw AppletError("Update Noodle Applet to play full screen.") }
                window.watch(NSRunningApplication(processIdentifier: pid), for: id)
            }
        }
    }
}

/// Follows the controller as a Hub game changes from loading to its local page or live stream.
@MainActor @Observable final class HubPlayGame {
    var pad: HardwareGamepad?
    let finish: (String?) -> Void
    init(finish: @escaping (String?) -> Void) { self.finish = finish }
}

extension EnvironmentValues {
    @Entry var playGame: HubPlayGame?
}

private struct HubPlayHint: View {
    let game: HubPlayGame

    var body: some View {
        if let pad = game.pad { PlayReturnHint(pad).padding() }
    }
}
