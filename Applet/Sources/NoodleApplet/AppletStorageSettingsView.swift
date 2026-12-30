// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import NoodleSettingsUI
import SwiftUI

/// The list panel Noodle's Tools settings use: fits a short list, scrolls a long one.
struct SettingsListPanel<Content: View>: View {
    let empty: String
    let isEmpty: Bool
    @ViewBuilder var content: Content
    @State private var contentHeight: CGFloat = 80

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if isEmpty {
                    Text(empty).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
                }
                content
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .frame(height: min(430, contentHeight))
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
        .padding(20)
    }
}

struct SettingsListRow<Accessory: View>: View {
    var icon: Image?
    let title: String
    var detail: String?
    /// Shown when the pointer rests on the title.
    var hint: String?
    var divider = true
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                icon.resizable().scaledToFit().frame(width: 32, height: 32).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).lineLimit(1).help(hint ?? "")
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 8)
            accessory.controlSize(.small).buttonStyle(.accentLink)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        if divider { Divider().padding(.leading, 14) }
    }
}

/// A noodlet's row: its icon, Open, and what `accessory` adds, with the rest in a menu that a right-click opens too.
struct NoodletSettingsRow<Accessory: View>: View {
    @ObservedObject var library: AppletLibrary
    let runtime: AppletRuntime
    /// Nil for one that is gone from the library, which has only what is left of it to remove.
    let entry: LibraryEntry?
    let title: String
    var detail: String?
    let divider: Bool
    @ViewBuilder var accessory: Accessory

    var body: some View {
        SettingsListRow(icon: icon, title: title, detail: detail, hint: entry.map(noodletLocation), divider: divider) {
            HStack(spacing: 12) {
                if let entry { Button("Open") { runtime.open(entry.package) } }
                accessory
                if let entry {
                    Menu { actions(entry) } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("\(entry.title) Actions")
                }
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if let entry {
                Button("Open") { runtime.open(entry.package) }
                actions(entry)
            }
        }
    }

    /// One that is gone has no icon left to draw.
    private var icon: Image {
        entry.flatMap(library.icon).map { Image(nsImage: $0) } ?? Image(systemName: "app.dashed")
    }
    @ViewBuilder private func actions(_ entry: LibraryEntry) -> some View {
        if let openWindow = library.openWindow, library.entries.contains(where: { $0.id == entry.id }) {
            Button("Show in Library") {
                library.showing = entry.id
                openWindow()
            }
        }
        Button("Reveal Package") { NSWorkspace.shared.activateFileViewerSelecting([entry.package.url]) }
    }
}

@MainActor func noodletTitle(_ key: String, in entries: [String: LibraryEntry]) -> String {
    entries[key]?.title ?? "Removed \(AppletFormat.title)"
}

/// The library by key, so a long list looks each noodlet up once instead of scanning per row,
/// with those bots have only tested, which the library does not list.
@MainActor func noodletEntries(_ library: AppletLibrary) -> [String: LibraryEntry] {
    Dictionary(library.entries.map { ($0.id, $0) }) { first, _ in first }.merging(library.unlistedEntries) { listed, _ in listed }
}

/// Where the noodlet lives, so noodlets with the same title can be told apart.
@MainActor func noodletLocation(_ entry: LibraryEntry) -> String {
    let path = entry.package.url.path
    // The sandbox's own home is the container, so abbreviate against the real one.
    let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}

struct AppletStorageSettingsView: View {
    @ObservedObject var library: AppletLibrary
    @ObservedObject var runtime: AppletRuntime
    @ObservedObject private var usage = AppletStorageUsage.shared
    @State private var removing: String?
    @AppStorage(AppletStorage.cacheLimitKey) private var cacheLimit = AppletStorage.defaultCacheLimit

    private func running(_ key: String) -> Bool {
        runtime.sessions.values.contains { $0.package.key == key && $0.isActive }
    }
    private func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
    private func measure() { usage.refresh(root: library.root, packages: Dictionary(library.entries.map { ($0.id, $0.package.url) }) { first, _ in first }) }

    /// All of it, then what it is made of, when that is more than one thing.
    private func detail(_ key: String) -> String {
        let parts = [("files", usage.files[key]), ("saved data", usage.sizes?[key]), ("cache", usage.cached[key])]
            .compactMap { name, bytes in bytes.flatMap { $0 > 0 ? "\(size($0)) \(name)" : nil } }
        return parts.count == 1 ? parts[0] : "\(size(usage.total(key))) · \(parts.joined(separator: ", "))"
    }
    private var overview: some View {
        let cached = usage.cached.values.reduce(0, +)
        return SettingsListPanel(empty: "", isEmpty: false) {
            SettingsListRow(title: "All \(AppletFormat.title)s") {
                Text(usage.sizes == nil ? "Calculating…" : size(usage.largest.reduce(0) { $0 + usage.total($1) })).foregroundStyle(.secondary)
            }
            SettingsListRow(title: "Cached Downloads", detail: size(cached)) {
                Button("Clear") {
                    Task {
                        await AppletStorage.clearCaches(
                            root: library.root, keeping: Set(runtime.sessions.values.filter(\.isActive).map(\.package.key)))
                        measure()
                    }
                }
                .disabled(cached == 0)
                .help("Open \(AppletFormat.noun)s keep theirs.")
            }
            SettingsListRow(title: "Cache Limit for Each \(AppletFormat.title)", divider: false) {
                Picker("Cache Limit", selection: $cacheLimit) {
                    ForEach(AppletStorage.cacheLimits, id: \.self) { limit in
                        Text(limit == 0 ? "Off" : limit < 1024 ? "\(limit) MB" : "\(limit / 1024) GB").tag(limit)
                    }
                }
                .labelsHidden().fixedSize()
                .help("Applies the next time a \(AppletFormat.noun) opens.")
            }
        }
    }
    var body: some View {
        let entries = noodletEntries(library)
        let keys = usage.largest
        // Each panel pads itself; together they are one panel's padding apart.
        VStack(spacing: -20) {
            overview
            SettingsListPanel(empty: usage.sizes == nil ? "Calculating…" : "No \(AppletFormat.noun)s.", isEmpty: keys.isEmpty) {
                ForEach(keys, id: \.self) { key in
                    NoodletSettingsRow(
                        library: library, runtime: runtime, entry: entries[key],
                        title: noodletTitle(key, in: entries), detail: detail(key),
                        divider: key != keys.last
                    ) {
                        if usage.sizes?[key] != nil || usage.cached[key] != nil {
                            Button("Remove Data") { removing = key }
                                .disabled(running(key))
                                .help(running(key) ? "Close this \(AppletFormat.noun) before removing its data." : "")
                        }
                    }
                }
            }
        }
        .onAppear(perform: measure)
        .task {
            await library.readUnlisted()
            await library.removeOrphanedData { Set(runtime.sessions.values.map(\.package.key)) }
            measure()
        }
        .confirmationDialog(
            "Remove Saved Data?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove Data", role: .destructive) {
                guard let key = removing, !running(key) else { return }
                Task {
                    await AppletStorage.remove(key, root: library.root, defaults: .standard)
                    measure()
                }
            }
        } message: {
            Text("Everything “\(removing.map { noodletTitle($0, in: entries) } ?? "")” has saved or cached will be deleted. Its own files stay.")
        }
    }
}
