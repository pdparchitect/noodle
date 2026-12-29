// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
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
    let title: String
    var detail: String?
    var location: String?
    var divider = true
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).lineLimit(1)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                if let location {
                    Text(location).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(location)
                }
            }
            Spacer(minLength: 8)
            accessory.controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        if divider { Divider().padding(.leading, 14) }
    }
}

@MainActor func noodletTitle(_ key: String, in entries: [String: LibraryEntry]) -> String {
    entries[key]?.title ?? "Removed \(AppletFormat.title)"
}

/// The library by key, so a long list looks each noodlet up once instead of scanning per row.
@MainActor func noodletEntries(_ library: AppletLibrary) -> [String: LibraryEntry] {
    Dictionary(library.entries.map { ($0.id, $0) }) { first, _ in first }
}

/// Where the noodlet lives, so noodlets with the same title can be told apart.
@MainActor func noodletLocation(_ key: String, in entries: [String: LibraryEntry]) -> String? {
    guard let path = entries[key]?.package.url.path else { return nil }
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
    /// What noodlets downloaded and can download again.
    private var caches: some View {
        SettingsListPanel(empty: "", isEmpty: false) {
            SettingsListRow(title: "Cache Limit for Each \(AppletFormat.title)") {
                Picker("Cache Limit", selection: $cacheLimit) {
                    ForEach(AppletStorage.cacheLimits, id: \.self) { limit in
                        Text(limit == 0 ? "Off" : limit < 1024 ? "\(limit) MB" : "\(limit / 1024) GB").tag(limit)
                    }
                }
                .labelsHidden().fixedSize()
                .help("Applies the next time a \(AppletFormat.noun) opens.")
            }
            SettingsListRow(
                title: "Cached Downloads", detail: ByteCountFormatter.string(fromByteCount: Int64(usage.cached), countStyle: .file), divider: false
            ) {
                Button("Clear") {
                    Task {
                        await AppletStorage.clearCaches(
                            root: library.root, keeping: Set(runtime.sessions.values.filter(\.isActive).map(\.package.key)))
                        usage.refresh(root: library.root)
                    }
                }
                .disabled(usage.cached == 0)
                .help("Open \(AppletFormat.noun)s keep theirs.")
            }
        }
    }
    var body: some View {
        let entries = noodletEntries(library)
        let sizes = usage.sizes ?? [:]
        let keys = sizes.keys.sorted { noodletTitle($0, in: entries) < noodletTitle($1, in: entries) }
        // Each panel pads itself; together they are one panel's padding apart.
        VStack(spacing: -20) {
            caches
            SettingsListPanel(
                empty: usage.sizes == nil ? "Calculating…" : "No \(AppletFormat.noun)s have saved data.", isEmpty: keys.isEmpty
            ) {
                ForEach(keys, id: \.self) { key in
                    SettingsListRow(
                        title: noodletTitle(key, in: entries),
                        detail: ByteCountFormatter.string(fromByteCount: Int64(sizes[key] ?? 0), countStyle: .file),
                        location: noodletLocation(key, in: entries),
                        divider: key != keys.last
                    ) {
                        Button("Remove") { removing = key }
                            .disabled(running(key))
                            .help(running(key) ? "Close this \(AppletFormat.noun) before removing its data." : "")
                    }
                }
            }
        }
        .onAppear { usage.refresh(root: library.root) }
        .confirmationDialog(
            "Remove Saved Data?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove Data", role: .destructive) {
                guard let key = removing, !running(key) else { return }
                Task {
                    await AppletStorage.remove(key, root: library.root, defaults: .standard)
                    usage.refresh(root: library.root)
                }
            }
        } message: {
            Text("Everything “\(removing.map { noodletTitle($0, in: entries) } ?? "")” has saved will be deleted.")
        }
    }
}
