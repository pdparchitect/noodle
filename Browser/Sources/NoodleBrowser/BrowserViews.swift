// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import BrowserBridge
import BrowserService
import BrowserEngine
import BrowserExternal
import NoodleSettingsUI
import NoodleWallpaper
import SwiftUI
import WebKit

struct BrowserProfileIcon: View {
    let profile: BrowserProfile
    var size: CGFloat = 42
    var body: some View {
        BrowserIcon(appearance: .init(symbol: profile.symbol, colour: profile.colour, image: profile.iconImage), symbol: "globe", size: size)
    }
}

struct BrowserLibraryView: View {
    @ObservedObject var presentation: BrowserPresentation
    @ObservedObject private var library: BrowserLibrary
    @ObservedObject private var runtime: BrowserRuntime
    @State private var search = ""
    @State private var deleting: BrowserProfile?
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @AppStorage("BrowserSidebarVisible") private var sidebarVisible = true
    @State private var dismissedLibraryFailure = false
    @Environment(\.colorScheme) private var colorScheme

    @ObservedObject private var external: ExternalGate

    init(presentation: BrowserPresentation) {
        self.presentation = presentation; library = presentation.library; runtime = presentation.runtime
        external = presentation.runtime.external ?? ExternalGate(url: nil, prompter: nil)
    }
    /// This Mac's own browsers, including any lent to an outside app, then those an outside app made. The Hub's
    /// space lists the browsers it keeps for each person, then those it keeps for no one.
    static func sidebar(_ profiles: [BrowserProfile], created: Set<UUID>, space: CompanionSpace) -> [(title: String, profiles: [BrowserProfile])] {
        guard space == .personal else {
            let hub = BrowserLibrary.hubGroups(profiles.filter { $0.hub == true })
            return hub.people.map { ($0.owner.name, $0.profiles) } + (hub.unowned.isEmpty ? [] : [("Other", hub.unowned)])
        }
        let local = profiles.filter { $0.hub != true }, made = local.filter { created.contains($0.id) }
        return [("Browsers", local.filter { !created.contains($0.id) })] + (made.isEmpty ? [] : [("Agents", made)])
    }
    @AppStorage(CompanionSpace.key) private var chosenSpace = CompanionSpace.personal
    private var space: CompanionSpace { chosenSpace.shown(hasHub: library.profiles.contains { $0.hub == true }) }
    private var shown: [BrowserProfile] { library.profiles.filter { ($0.hub == true) == (space == .hub) } }
    private var filtered: [BrowserProfile] {
        shown.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.description?.localizedCaseInsensitiveContains(search) == true
        }
    }
    private func rows(_ profiles: [BrowserProfile]) -> some View {
        ForEach(profiles) { profile in
            BrowserSidebarRow(profile: profile)
                .tag(profile.id)
                .contextMenu {
                    Button("Edit Browser…", systemImage: "slider.horizontal.3") { presentation.editing = profile }
                    Button("Change Background…", systemImage: "photo") { presentation.backgroundEditing = profile }
                    Divider()
                    Button(profile.paused ? "Resume Agents" : "Pause Agents", systemImage: profile.paused ? "play.fill" : "pause.fill") {
                        do { try runtime.setPaused(!profile.paused, browserID: profile.id) } catch { runtime.failure = error.localizedDescription }
                    }
                    Divider()
                    Button("Delete Browser", systemImage: "trash", role: .destructive) { deleting = profile }
                }
        }
    }
    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: $presentation.selection) {
                let created = Set(external.grants.callers.flatMap { $0.resources.filter(\.created).map(\.id) })
                ForEach(Array(Self.sidebar(filtered, created: created, space: space).enumerated()), id: \.offset) { _, section in
                    Section(section.title) { rows(section.profiles) }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background(Color.black.opacity(colorScheme == .dark ? 0.24 : 0.04).ignoresSafeArea())
            .searchable(text: $search, placement: .sidebar, prompt: "Search")
            .controlSize(.large)
            .navigationSplitViewColumnWidth(min: 280, ideal: 326, max: 380)
            .overlay {
                if !library.profiles.isEmpty && filtered.isEmpty { ContentUnavailableView.search(text: search) }
            }
            // SwiftUI places its own sidebar toggle last in the sidebar's toolbar
            // section, so while the sidebar is open the column declares the toggle
            // itself to let Create follow it, apart from Back and Forward. Column
            // items are hidden with the sidebar; the system toggle returns then.
            .toolbar(removing: columnVisibility == .detailOnly ? nil : .sidebarToggle)
            .toolbar {
                if columnVisibility != .detailOnly {
                    ToolbarSpacer(.flexible)
                    ToolbarItem {
                        Button { withAnimation { columnVisibility = .detailOnly } } label: { Label("Hide Sidebar", systemImage: "sidebar.leading") }
                            .help("Hide Sidebar")
                    }
                    ToolbarSpacer(.fixed)
                    ToolbarItem {
                        Button { presentation.showingNew = true } label: { Label("Create", systemImage: "plus") }.help("Create Browser")
                    }
                }
            }
        } detail: {
            if let profile = presentation.profile {
                BrowserDetailView(presentation: presentation, profile: profile, sidebarCollapsed: columnVisibility == .detailOnly)
                    .id(profile.id)
            } else {
                ContentUnavailableView {
                    Label("Browsers", systemImage: "globe")
                }
                .toolbar { CompanionSettingsToolbarItem(spacing: .flexible) }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .navigationTitle(presentation.profile?.name ?? BrowserBuildIdentity.current.appName)
        .background {
            ConversationWallpaper(background: presentation.profile?.background ?? .init(),
                imageURL: presentation.profile.flatMap { library.backgroundURL(for: $0) })
                .ignoresSafeArea()
        }
        .background(ConversationWindowCompositing())
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onAppear { columnVisibility = sidebarVisible ? .all : .detailOnly }
        .onChange(of: columnVisibility) { _, value in sidebarVisible = value != .detailOnly }
        .onChange(of: shown.map(\.id)) { _, ids in
            if !ids.contains(presentation.selection ?? UUID()) { presentation.selection = ids.first }
        }
        // A browser opened from elsewhere brings its space along.
        .onChange(of: presentation.selection, initial: true) {
            if let profile = presentation.profile, (profile.hub == true) != (space == .hub) {
                chosenSpace = profile.hub == true ? .hub : .personal
            }
        }
        .task(id: presentation.selection) {
            guard let id = presentation.selection else { return }
            do { try runtime.openBrowser(id) } catch { runtime.failure = error.localizedDescription }
        }
        .sheet(isPresented: $presentation.showingNew) { BrowserProfileEditor(presentation: presentation) }
        .sheet(item: $presentation.editing) { BrowserProfileEditor(presentation: presentation, profile: $0) }
        .sheet(item: $presentation.backgroundEditing) { profile in
            BrowserBackgroundSheet(background: profile.background, imageURL: library.backgroundURL(for: profile)) { background, file in
                var current = try library.profile(profile.id)
                current.background = background
                try library.update(current, backgroundFile: file)
            }
        }
        .sheet(item: $presentation.bookmarkDraft) { draft in
            if let id = draft.browserID { BookmarkEditor(browserID: id, library: library, draft: draft) }
        }
        .alert("Delete \(deleting?.name ?? "Browser")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Cancel", role: .cancel) { deleting = nil }
            Button("Delete", role: .destructive) {
                if let id = deleting?.id { Task { do { try await runtime.removeBrowser(id) } catch { runtime.failure = error.localizedDescription } } }
                deleting = nil
            }
        } message: { Text("This deletes its tabs, history, bookmarks, website data and transferred files.") }
        .alert(BrowserBuildIdentity.current.appName, isPresented: Binding(
            get: { runtime.failure != nil || (library.failure != nil && !dismissedLibraryFailure) },
            set: { if !$0 { runtime.failure = nil; dismissedLibraryFailure = true } }
        )) { Button("OK") { runtime.failure = nil; dismissedLibraryFailure = true } }
        message: { Text(runtime.failure ?? library.failure ?? "") }
    }
}

private struct BrowserSidebarRow: View {
    let profile: BrowserProfile
    var body: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                BrowserProfileIcon(profile: profile)
                Circle().fill(profile.paused ? Color.orange : Color.green).frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                    .help(profile.paused ? "Agent control paused" : "Ready")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                Text(profile.paused ? "Agents paused" : (profile.tabs.count == 1 ? "1 tab" : "\(profile.tabs.count) tabs"))
                    .font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading).help(profile.description ?? "")
        }.frame(height: 66).contentShape(Rectangle())
            .listRowInsets(EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10))
            .listRowSeparator(.visible, edges: .bottom).listRowSeparatorTint(Color.primary.opacity(0.12))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(profile.name), \(profile.tabs.count) tabs, \(profile.paused ? "Agents paused" : "Ready")")
    }
}

/// One browser: its tabs and page, or its history, bookmarks or downloads. Apps that host browsers show it too.
struct BrowserDetailView: View {
    @ObservedObject var presentation: BrowserPresentation
    let profile: BrowserProfile
    let sidebarCollapsed: Bool
    private var selected: BrowserTab? { presentation.currentTab }

    var body: some View {
        VStack(spacing: 0) {
            switch presentation.mode {
            case .browser:
                tabStrip
                if let selected, selected.info.url != "about:blank" {
                    BrowserTabView(tab: selected)
                } else {
                    BrowserStartPage(profile: profile, presentation: presentation)
                }
            case .history, .bookmarks, .downloads:
                BrowserRecordsView(kind: BrowserRecordsKind(rawValue: presentation.mode.rawValue) ?? .history,
                    browserID: profile.id, library: presentation.library,
                    currentURL: selected?.info.url ?? "", currentTitle: selected?.info.title ?? "", embedded: true,
                    runtime: presentation.runtime) {
                        presentation.navigate($0, newTab: $1)
                    }.id(presentation.mode)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.76))
        .companionContentPanel(sidebarCollapsed: sidebarCollapsed)
        .task(id: profile.selectedTabID) {
            if let id = profile.selectedTabID {
                do { _ = try presentation.runtime.tab(browserID: profile.id, tabID: id) } catch { presentation.runtime.failure = error.localizedDescription }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { selected?.web.goBack() } label: { Label("Back", systemImage: "chevron.left") }.disabled(selected?.web.canGoBack != true).help("Back")
                Button { selected?.web.goForward() } label: { Label("Forward", systemImage: "chevron.right") }.disabled(selected?.web.canGoForward != true).help("Forward")
            }
            ToolbarSpacer(.flexible, placement: .automatic)
            ToolbarItem(id: "browser-address", placement: .automatic) {
                BrowserAddressField(presentation: presentation, url: selected?.info.url ?? "", loading: selected?.info.loading ?? false)
            }
            ToolbarSpacer(.flexible, placement: .automatic)
            ToolbarItem(placement: .primaryAction) {
                Picker("Browser View", selection: $presentation.mode) {
                    ForEach(BrowserDetailMode.allCases) { mode in
                        Image(systemName: mode.symbol).tag(mode).help(mode.rawValue).accessibilityLabel(mode.rawValue)
                    }
                }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityValue(presentation.mode.rawValue)
            }
            ToolbarItem(id: "browser-edit", placement: .primaryAction) {
                Button { presentation.editing = profile } label: { Label("Edit Browser", systemImage: "pencil") }.help("Edit Browser")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    do { try presentation.runtime.setPaused(!profile.paused, browserID: profile.id) } catch { presentation.runtime.failure = error.localizedDescription }
                } label: { Label(profile.paused ? "Resume Agents" : "Pause Agents", systemImage: profile.paused ? "play.fill" : "pause.fill") }
                    .help(profile.paused ? "Resume Agents" : "Pause Agents")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { do { try await presentation.runtime.setMuted(!profile.muted, browserID: profile.id) } catch { presentation.runtime.failure = error.localizedDescription } }
                } label: { Label(profile.muted ? "Unmute" : "Mute", systemImage: profile.muted ? "speaker.slash" : "speaker.wave.2") }
                    .help(profile.muted ? "Unmute" : "Mute")
            }
            CompanionSettingsToolbarItem()
        }
    }

    private var tabStrip: some View {
        BrowserWindowTabStrip(runtime: presentation.runtime, profile: profile, presentation: presentation)
    }
}

/// The window's tab strip, redrawn when a tab's icon arrives.
private struct BrowserWindowTabStrip: View {
    @ObservedObject var runtime: BrowserRuntime
    let profile: BrowserProfile
    let presentation: BrowserPresentation
    var body: some View {
        BrowserTabStrip(tabs: profile.tabs, icons: runtime.favicons, selectedTabID: profile.selectedTabID, select: presentation.selectTab, close: { id in
            do { try runtime.closeTab(browserID: profile.id, tabID: id) } catch { runtime.failure = error.localizedDescription }
        }, newTab: presentation.newTab)
    }
}

private struct BrowserAddressField: View {
    @ObservedObject var presentation: BrowserPresentation
    let url: String
    let loading: Bool
    @State private var showingPageInfo = false
    private var host: String {
        guard let host = URL(string: url)?.host(), !host.isEmpty else { return url == "about:blank" ? "" : url }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    var body: some View {
        HStack(spacing: 8) {
            Button { showingPageInfo = true } label: { Image(systemName: "text.alignleft").font(.body).frame(width: 18, height: 18) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Page Information").disabled(host.isEmpty)
                .popover(isPresented: $showingPageInfo, arrowEdge: .bottom) {
                    BrowserPageInfo(host: host, secure: url.hasPrefix("https://") && presentation.currentTab?.web.hasOnlySecureContent == true)
                }
            BrowserAddressText(host: host, address: url == "about:blank" ? "" : url, focusRequest: presentation.addressFocusRequest) { presentation.navigate($0) }
            Button {
                if loading { presentation.currentTab?.web.stopLoading() } else { presentation.currentTab?.web.reload() }
            } label: { Image(systemName: loading ? "xmark" : "arrow.clockwise").font(.body).frame(width: 18, height: 18) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help(loading ? "Stop Loading" : "Reload")
        }.padding(.horizontal, 12).padding(.vertical, 9)
            .frame(minWidth: 120, idealWidth: 360, maxWidth: 560)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))
    }
}

/// Like Safari's, the field shows only the site's domain, centred, until it is edited; editing starts with the
/// full address selected. AppKit, because SwiftUI focus state misses clicks into a toolbar text field.
private struct BrowserAddressText: NSViewRepresentable {
    let host: String
    let address: String
    let focusRequest: Int
    let submit: (String) -> Void

    final class Field: NSTextField {
        var address = ""
        private var clicks: Any?
        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            alignment = .natural
            font = .systemFont(ofSize: NSFont.systemFontSize)
            stringValue = address
            currentEditor()?.selectAll(nil)
            // A click on something that takes no focus, like the tab strip or a toolbar button, leaves the field
            // editing. Like Safari, any click outside ends it: focus goes to what was clicked, or to nothing.
            clicks = clicks ?? NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, let window, event.window === window, currentEditor() != nil,
                      let hit = window.contentView?.superview?.hitTest(event.locationInWindow),
                      hit !== self, !hit.isDescendant(of: self) else { return event }
                window.makeFirstResponder(hit.acceptsFirstResponder ? hit : nil)
                return event
            }
            return true
        }
        override func textDidEndEditing(_ notification: Notification) {
            if let clicks { NSEvent.removeMonitor(clicks); self.clicks = nil }
            super.textDidEndEditing(notification)
        }
        override func mouseDown(with event: NSEvent) {
            let editing = currentEditor() != nil
            super.mouseDown(with: event)
            // The first click selects the whole address instead of placing the caret where it landed.
            if !editing { currentEditor()?.selectAll(nil) }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: BrowserAddressText
        var focusRequest: Int
        init(_ parent: BrowserAddressText) { self.parent = parent; focusRequest = parent.focusRequest }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): parent.submit(control.stringValue)
            case #selector(NSResponder.cancelOperation(_:)): break
            default: return false
            }
            control.window?.makeFirstResponder(nil)
            return true
        }
        func controlTextDidEndEditing(_ notification: Notification) {
            if let field = notification.object as? Field { parent.showHost(field) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingMiddle
        field.cell?.isScrollable = true
        field.placeholderString = "Search or enter address"
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel("Address")
        field.setAccessibilityIdentifier("browser.address")
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.address = address
        if field.currentEditor() == nil { showHost(field) }
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            field.window?.makeFirstResponder(field)
        }
    }

    func showHost(_ field: Field) {
        field.alignment = .center
        field.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        field.stringValue = host
    }
}

private struct BrowserPageInfo: View {
    let host: String
    let secure: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(host).font(.headline)
            Label(secure ? "Connection is secure" : "Connection is not secure", systemImage: secure ? "lock.fill" : "lock.open")
                .foregroundStyle(secure ? Color.secondary : Color.orange)
        }.padding(14).frame(width: 280, alignment: .leading)
    }
}

private struct BrowserStartPage: View {
    let profile: BrowserProfile
    @ObservedObject var presentation: BrowserPresentation
    @State private var search = ""
    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            BrowserProfileIcon(profile: profile, size: 72)
            Text(profile.name).font(.system(size: 25, weight: .semibold))
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search or enter address", text: $search).textFieldStyle(.plain).onSubmit { presentation.navigate(search) }
            }.padding(14).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12)).frame(maxWidth: 420)
            if let bookmarks = try? presentation.library.bookmarks(profile.id, limit: 6).entries, !bookmarks.isEmpty {
                HStack(spacing: 18) {
                    ForEach(bookmarks) { bookmark in
                        Button { presentation.navigate(bookmark.url) } label: {
                            VStack(spacing: 8) {
                                Image(systemName: "bookmark").font(.title3).frame(width: 42, height: 42)
                                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                                Text(bookmark.title).font(.caption).lineLimit(1).frame(width: 70)
                            }
                        }.buttonStyle(.plain).help(bookmark.url)
                    }
                }.padding(.top, 8)
            }
            Spacer(); Spacer()
        }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct BrowserTabView: View {
    @ObservedObject var tab: BrowserTab
    @State private var dialogText = ""
    var body: some View {
        VStack(spacing: 0) {
            if tab.failure == nil, let error = tab.info.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(8).background(.quaternary.opacity(0.35))
            }
            if let dialog = tab.dialog {
                HStack {
                    VStack(alignment: .leading) { Text(dialog.origin).font(.caption.weight(.semibold)); Text(dialog.message).lineLimit(4) }
                    if dialog.kind == "prompt" { TextField(dialog.defaultText ?? "", text: $dialogText).textFieldStyle(.roundedBorder) }
                    Spacer()
                    if dialog.kind != "alert" { Button("Cancel") { tab.answerDialog(accept: false, text: nil) } }
                    Button("OK") { tab.answerDialog(accept: true, text: dialogText) }
                }.padding(12)
            }
            BrowserWebView(tab: tab).id(tab.id)
                .overlay { if let failure = tab.failure { BrowserFailureView(failure: failure) { tab.web.reload() } } }
        }
    }
}
/// Laid out as Chrome's error pages: a left-aligned column a little above the middle.
private struct BrowserFailureView: View {
    let failure: BrowserPageFailure
    let reload: () -> Void
    var body: some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: failure.symbol).font(.system(size: 44, weight: .light)).foregroundStyle(.secondary).padding(.bottom, 10)
                Text(failure.title).font(.title.weight(.semibold))
                Text(failure.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Reload", action: reload).buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 14)
            }.frame(maxWidth: 520, alignment: .leading)
            Spacer(); Spacer()
        }.padding(40).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
    }
}
struct BrowserWebView: NSViewRepresentable {
    let tab: BrowserTab
    func makeCoordinator() -> BrowserTab { tab }
    func makeNSView(context: Context) -> BrowserWebContainer {
        tab.detachSurface()
        return BrowserWebContainer(web: tab.web)
    }
    func updateNSView(_ view: BrowserWebContainer, context: Context) {}
    static func dismantleNSView(_ view: BrowserWebContainer, coordinator: BrowserTab) {
        // Switching browsers can tear this view down after the returning one took the page.
        guard view.web.superview === view else { return }
        coordinator.detachSurface(); coordinator.restoreSurface()
    }
}

final class BrowserWebContainer: NSView {
    let web: WKWebView
    init(web: WKWebView) {
        self.web = web
        super.init(frame: .zero)
        clipsToBounds = true
        web.autoresizingMask = []
        addSubview(web)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout()
        // SwiftUI briefly gives a newly mounted native view a zero frame. Keep
        // that measurement pass from resizing the live page or moving its scroll.
        guard web.superview === self, bounds.width > 0, bounds.height > 0 else { return }
        if web.frame != bounds { web.frame = bounds }
    }
}
