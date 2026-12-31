// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import SwiftUI
import NoodleSettingsUI

enum AppletSettingsTab: Hashable { case general, publishing, permissions, secrets, storage, companions, updates }

struct AppletSettingsView: View {
    @ObservedObject var background: AppletBackgroundStore
    @ObservedObject var library: AppletLibrary
    @ObservedObject var runtime: AppletRuntime
    @State private var selection: AppletSettingsTab = .general
    private let permissions = AppletPermissions.checker
    @ObservedObject private var updater = AppletUpdater.shared

    var body: some View {
        SettingsTabView(selection: $selection) {
            AppletGeneralSettingsView(background: background)
                .settingsContentSize(width: 580)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(AppletSettingsTab.general)
            AppletPublishingSettingsView(github: .shared)
                .settingsContentSize(width: 580)
                .tabItem { Label("Publishing", systemImage: "square.and.arrow.up") }
                .tag(AppletSettingsTab.publishing)
            AppletPermissionsSettingsView(library: library, runtime: runtime)
                .settingsContentSize(width: 580)
                .tabItem { Label("Permissions", systemImage: "hand.raised") }
                .tag(AppletSettingsTab.permissions)
            AppletSecretsSettingsView(library: library, runtime: runtime)
                .settingsContentSize(width: 580)
                .tabItem { Label("Secrets", systemImage: "key") }
                .tag(AppletSettingsTab.secrets)
            AppletStorageSettingsView(library: library, runtime: runtime)
                .settingsContentSize(width: 580)
                .tabItem { Label("Storage", systemImage: "internaldrive") }
                .tag(AppletSettingsTab.storage)
            ParentAppsSettingsView(noodle: AppletBuildIdentity.current.noodleID, hub: AppletBuildIdentity.current.hubID,
                                   noodleSummary: "Bots that make noodlets for you, and get more done on your Mac.")
                .settingsContentSize(width: 580)
                .tabItem { Label("Companions", systemImage: "square.stack.3d.up") }
                .tag(AppletSettingsTab.companions)
            AppletUpdatesSettingsView()
                .settingsContentSize(width: 580)
                .tabItem { Label("Update", systemImage: "arrow.triangle.2.circlepath") }
                .tag(AppletSettingsTab.updates)
        }
        .background(SettingsTabBadge(counts: ["Permissions": permissions.needingAttention,
                                              "Update": updater.availableVersion == nil ? 0 : 1]))
        // Check on opening Settings so the tab is badged before it is selected.
        .onAppear {
            updater.probeForUpdate()
            permissions.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if selection != .permissions { permissions.refresh() }
        }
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
    let runtime: AppletRuntime
    @State private var grants: [String: [String]] = [:]

    var body: some View {
        let entries = noodletEntries(library)
        let embeds = Dictionary(library.entries.map { ($0.id, $0.package.manifest.embeddedSites) }) { first, _ in first }
        let rows = AppletPermissions.rows(grants: grants, embeds: embeds)
        let keys = rows.keys.sorted { noodletTitle($0, in: entries) < noodletTitle($1, in: entries) }
        PermissionsSettingsView(
            checker: AppletPermissions.checker, title: "Noodle Applet",
            explanation: "Each noodlet needs your permission too. Noodlets added to Applications ask macOS separately.",
            allowAll: true, summaries: [
                .microphone: "Listen and record through the microphone.",
                .screenRecording: "Capture the screen. Quit and reopen Applet after allowing access."
            ]
        ) {
            Section("Noodlets") {
                if keys.isEmpty { Text("No noodlets have permissions.").foregroundStyle(.secondary) }
                ForEach(keys, id: \.self) { key in
                    NoodletSettingsRow(
                        library: library, runtime: runtime, entry: entries[key],
                        title: noodletTitle(key, in: entries),
                        detail: rows[key],
                        divider: false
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
        }
        .buttonStyle(.accentLink)
        .onAppear { grants = AppletPermissions.grants(defaults: .standard) }
        .task { await library.readUnlisted() }
    }
}

private struct AppletSecretsSettingsView: View {
    private struct Secret {
        let account: String, name: String
    }
    @ObservedObject var library: AppletLibrary
    let runtime: AppletRuntime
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
    private func key(_ account: String) -> String { account.split(separator: ".").dropLast().joined(separator: ".") }
    private func title(_ account: String, in entries: [String: LibraryEntry]) -> String {
        noodletTitle(key(account), in: entries) + (account.hasSuffix(".test") ? " (Test)" : "")
    }
    var body: some View {
        let entries = noodletEntries(library)
        let names = self.names ?? [:]
        let accounts = names.keys.sorted { title($0, in: entries) < title($1, in: entries) }
        SettingsListPanel(
            empty: self.names == nil ? "Loading…" : "No noodlets have secrets.", isEmpty: accounts.isEmpty
        ) {
            ForEach(accounts, id: \.self) { account in
                NoodletSettingsRow(
                    library: library, runtime: runtime, entry: entries[key(account)],
                    title: title(account, in: entries), divider: false
                ) {}
                // Its secrets, in line with its name.
                VStack(spacing: 8) {
                    ForEach(names[account] ?? [], id: \.self) { name in
                        HStack {
                            Label(name, systemImage: "key").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(name)
                            Spacer(minLength: 8)
                            Button("Remove") { removing = Secret(account: account, name: name) }
                                .buttonStyle(.accentLink).controlSize(.small).accessibilityLabel("Remove \(name)")
                        }
                    }
                }
                .padding(.leading, 58).padding(.trailing, 14).padding(.bottom, 12)
                if account != accounts.last { Divider().padding(.leading, 14) }
            }
        }
        .onAppear { load() }
        .task { await library.readUnlisted() }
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
