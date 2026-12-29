// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import BrowserBridge
import BrowserService
import BrowserEngine
import HubLink
import NoodleRuntimeSettings
import SwiftUI

/// Pion's own browsers, run in its process, as Noodle Browser shows one: its tabs and page, or its
/// history, bookmarks and downloads.
struct PionSelectedBrowser: View {
    @ObservedObject var presentation: BrowserPresentation
    @ObservedObject var library: BrowserLibrary
    @ObservedObject var runtime: BrowserRuntime
    let id: UUID
    /// False in a scenario, which shows the browser without loading any page.
    let opensPages: Bool
    let report: (String) -> Void
    let removed: () -> Void

    init(presentation: BrowserPresentation, id: UUID, opensPages: Bool = true, report: @escaping (String) -> Void,
         removed: @escaping () -> Void) {
        self.presentation = presentation; library = presentation.library; runtime = presentation.runtime
        self.id = id; self.opensPages = opensPages; self.report = report; self.removed = removed
    }

    var body: some View {
        let profile = library.profiles.first { $0.id == id }
        Group {
            if let profile, presentation.selection == id {
                BrowserDetailView(presentation: presentation, profile: profile, sidebarCollapsed: false).id(id)
            }
        }
        .onChange(of: id, initial: true) {
            presentation.selection = id
            guard opensPages else { return }
            do { try runtime.openBrowser(id) } catch { report(error.localizedDescription) }
        }
        .onChange(of: profile == nil) { _, gone in if gone { removed() } }
        .onChange(of: runtime.failure) { _, failure in
            guard let failure else { return }
            runtime.failure = nil
            report(failure)
        }
        .sheet(item: $presentation.editing) { BrowserProfileEditor(presentation: presentation, profile: $0) }
        .sheet(item: $presentation.bookmarkDraft) { draft in
            if let id = draft.browserID { BookmarkEditor(browserID: id, library: library, draft: draft) }
        }
    }
}

struct PionBrowserSidebar: View {
    let presentation: BrowserPresentation
    @ObservedObject var library: BrowserLibrary
    let icons: Bool
    let selected: UUID?
    var interactive = true
    let select: (UUID) -> Void

    init(presentation: BrowserPresentation, icons: Bool, selected: UUID?, interactive: Bool = true, select: @escaping (UUID) -> Void) {
        self.presentation = presentation; library = presentation.library
        self.icons = icons; self.selected = selected; self.interactive = interactive; self.select = select
    }

    var body: some View {
        if !library.profiles.isEmpty {
            if icons {
                SidebarGridHeading(title: "Browsers")
                ConversationIconGrid { items }.padding(.vertical, 4)
            } else {
                Section("Browsers") { items }
            }
        }
    }

    private var items: some View {
        ForEach(library.profiles) { profile in
            PionBrowserSidebarItem(presentation: presentation, profile: profile, icons: icons, selected: selected == profile.id,
                                   interactive: interactive) { select(profile.id) }
                .tag(WindowState.SidebarItem.browser(profile.id))
        }
    }
}

private struct PionBrowserSidebarItem: View {
    let presentation: BrowserPresentation
    let profile: BrowserProfile
    let icons: Bool
    let selected: Bool
    let interactive: Bool
    let select: () -> Void
    @State private var deleting = false

    private var detail: String {
        profile.paused ? "Agents paused" : (profile.tabs.count == 1 ? "1 tab" : "\(profile.tabs.count) tabs")
    }

    var body: some View {
        if interactive {
            item
                .contextMenu {
                    Button("Edit Browser…") { presentation.editing = profile }
                    Button(profile.paused ? "Resume Agents" : "Pause Agents") {
                        do { try presentation.runtime.setPaused(!profile.paused, browserID: profile.id) }
                        catch { presentation.runtime.failure = error.localizedDescription }
                    }
                    Divider()
                    Button("Delete Browser", role: .destructive) { deleting = true }
                }
                .alert("Delete \(profile.name)?", isPresented: $deleting) {
                    Button("Cancel", role: .cancel) {}
                    Button("Delete", role: .destructive) {
                        Task {
                            do { try await presentation.runtime.removeBrowser(profile.id) }
                            catch { presentation.runtime.failure = error.localizedDescription }
                        }
                    }
                } message: { Text("This deletes its tabs, history, bookmarks, website data and transferred files.") }
        } else {
            item
        }
    }

    private var item: some View {
        Group {
            if icons {
                Button(action: select) {
                    SidebarItemTile(title: profile.name, detail: detail, tone: AnyShapeStyle(.secondary),
                                    emphasized: false, selected: selected) { size in BrowserProfileIcon(profile: profile, size: size) }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(profile.name)
            } else {
                SidebarItemRow(title: profile.name, detail: detail, timestamp: "") { size in
                    BrowserProfileIcon(profile: profile, size: size)
                }
                .sidebarItemInsets()
            }
        }
    }
}

func pionBrowserAvatar(_ item: CompanionAssignmentItem, size: CGFloat) -> AnyView {
    AnyView(BrowserIcon(appearance: .init(symbol: item.symbol, colour: item.colour, image: item.icon), symbol: "globe", size: size))
}
