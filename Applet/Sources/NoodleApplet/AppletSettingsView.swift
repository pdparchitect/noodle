// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletCore
import SwiftUI
import NoodleSettingsUI

enum AppletSettingsTab: Hashable { case general, permissions, secrets, publishing, storage, updates }

struct AppletSettingsView: View {
    @ObservedObject var background: AppletBackgroundStore
    @ObservedObject var library: AppletLibrary
    @ObservedObject var runtime: AppletRuntime
    @State private var selection: AppletSettingsTab = .general
    @ObservedObject private var updater = AppletUpdater.shared

    var body: some View {
        SettingsTabView(selection: $selection) {
            AppletGeneralSettingsView(background: background)
                .settingsContentSize(width: 580)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(AppletSettingsTab.general)
            AppletPermissionsSettingsView(library: library)
                .settingsContentSize(width: 580)
                .tabItem { Label("Permissions", systemImage: "hand.raised") }
                .tag(AppletSettingsTab.permissions)
            AppletSecretsSettingsView(library: library)
                .settingsContentSize(width: 580)
                .tabItem { Label("Secrets", systemImage: "key") }
                .tag(AppletSettingsTab.secrets)
            AppletPublishingSettingsView(github: .shared)
                .settingsContentSize(width: 580)
                .tabItem { Label("Publishing", systemImage: "square.and.arrow.up") }
                .tag(AppletSettingsTab.publishing)
            AppletStorageSettingsView(library: library, runtime: runtime)
                .settingsContentSize(width: 580)
                .tabItem { Label("Storage", systemImage: "internaldrive") }
                .tag(AppletSettingsTab.storage)
            AppletUpdatesSettingsView()
                .settingsContentSize(width: 580)
                .tabItem { Label("Update", systemImage: "arrow.triangle.2.circlepath") }
                .tag(AppletSettingsTab.updates)
        }
        .background(SettingsTabBadge(counts: ["Update": updater.availableVersion == nil ? 0 : 1]))
        // Check on opening Settings so the tab is badged before it is selected.
        .onAppear { updater.probeForUpdate() }
    }
}

private struct AppletGeneralSettingsView: View {
    @ObservedObject var background: AppletBackgroundStore
    @State private var changingBackground = false

    var body: some View {
        Form {
            CompanionVisibilitySettings()
            Section {
                LabeledContent("Library background") {
                    Button("Change Background…") { changingBackground = true }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $changingBackground) {
            AppletBackgroundSheet(store: background)
        }
    }
}

private struct AppletPermissionsSettingsView: View {
    @ObservedObject var library: AppletLibrary
    @State private var grants: [String: [String]] = [:]

    var body: some View {
        let entries = noodletEntries(library)
        let rows = AppletPermissions.rows(grants: grants, embeds: entries.mapValues(\.package.manifest.embeddedSites))
        let keys = rows.keys.sorted { noodletTitle($0, in: entries) < noodletTitle($1, in: entries) }
        SettingsListPanel(empty: "No noodlets have permissions.", isEmpty: keys.isEmpty) {
            ForEach(keys, id: \.self) { key in
                SettingsListRow(
                    title: noodletTitle(key, in: entries),
                    detail: rows[key],
                    location: noodletLocation(key, in: entries),
                    divider: key != keys.last
                ) {
                    // The sites it embeds come with it; only what the user allowed can be taken back.
                    if grants[key] != nil {
                        Button("Remove") {
                            AppletPermissions.revoke(packageKey: key, defaults: .standard)
                            grants = AppletPermissions.grants(defaults: .standard)
                        }
                    }
                }
            }
        }
        .onAppear { grants = AppletPermissions.grants(defaults: .standard) }
    }
}

private struct AppletSecretsSettingsView: View {
    private struct Secret: Identifiable, Equatable {
        let account: String, name: String
        var id: String { account + "\0" + name }
    }
    @ObservedObject var library: AppletLibrary
    @State private var names: [String: [String]]?
    @State private var removing: Secret?

    /// Reads the Keychain off the main thread, one item per noodlet; the last list stays meanwhile.
    private func load(deleting secret: Secret? = nil) {
        Task {
            names = await Task.detached(priority: .userInitiated) {
                if let secret {
                    _ = try? AppletSecrets.shared.perform("delete", name: secret.name, value: nil, account: secret.account)
                }
                return AppletSecrets.shared.names()
            }.value
        }
    }

    /// Accounts are a package key followed by .user or .test.
    private func title(_ account: String, in entries: [String: LibraryEntry]) -> String {
        let key = account.split(separator: ".").dropLast().joined(separator: ".")
        return noodletTitle(key, in: entries) + (account.hasSuffix(".test") ? " (Test)" : "")
    }
    var body: some View {
        let entries = noodletEntries(library)
        let names = self.names ?? [:]
        let secrets = names.keys.sorted { title($0, in: entries) < title($1, in: entries) }
            .flatMap { account in (names[account] ?? []).map { Secret(account: account, name: $0) } }
        SettingsListPanel(
            empty: self.names == nil ? "Loading…" : "No noodlets have secrets.", isEmpty: secrets.isEmpty
        ) {
            ForEach(secrets) { secret in
                SettingsListRow(title: secret.name, detail: title(secret.account, in: entries), divider: secret != secrets.last) {
                    Button("Remove") { removing = secret }
                }
            }
        }
        .onAppear { load() }
        .confirmationDialog(
            "Remove Secret?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove Secret", role: .destructive) { load(deleting: removing) }
        } message: {
            Text("“\(removing.map { title($0.account, in: entries) } ?? "")” will need “\(removing?.name ?? "")” entered again.")
        }
    }
}
