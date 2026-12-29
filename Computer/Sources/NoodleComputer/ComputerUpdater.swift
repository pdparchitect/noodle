// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import Combine
import ComputerBridge
import ComputerEngine
import Sparkle
import SwiftUI
import NoodleSettingsUI

@MainActor final class ComputerUpdater: NSObject, ObservableObject {
    static let shared = ComputerUpdater()
    @Published private(set) var canCheck = false
    @Published private(set) var automaticallyChecks = false
    @Published private(set) var automaticallyDownloads = false
    @Published private(set) var allowsAutomaticUpdates = false
    /// The newer version Sparkle last found, from any check. Skipped versions are not found.
    @Published private(set) var availableVersion: String?
    var enabled: Bool { Bundle.main.object(forInfoDictionaryKey: "NoodleUpdatesEnabled") as? Bool == true }
    private var started = false
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)

    func start() {
        guard !started, enabled else { return }
        started = true
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticallyChecks)
        controller.updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$automaticallyDownloads)
        controller.updater.publisher(for: \.allowsAutomaticUpdates).assign(to: &$allowsAutomaticUpdates)
        controller.startUpdater()
    }
    func check() { if started { controller.checkForUpdates(nil) } }
    /// Asks Sparkle whether an update exists without offering it.
    func probeForUpdate() {
        if started, controller.updater.canCheckForUpdates { controller.updater.checkForUpdateInformation() }
    }
    func setAutomaticChecks(_ enabled: Bool) {
        if started { controller.updater.automaticallyChecksForUpdates = enabled }
    }
    func setAutomaticDownloads(_ enabled: Bool) {
        if started { controller.updater.automaticallyDownloadsUpdates = enabled }
    }
}

extension ComputerUpdater: SPUUpdaterDelegate {
    // Sparkle calls its delegate on the main thread.
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        MainActor.assumeIsolated { availableVersion = version }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        MainActor.assumeIsolated { availableVersion = nil }
    }
}

struct ComputerCheckForUpdatesButton: View {
    @ObservedObject private var updater = ComputerUpdater.shared
    var body: some View {
        Button("Check for Updates") { updater.check() }.disabled(!updater.canCheck)
    }
}

enum ComputerSettingsTab: Hashable { case general, storage, external, companions, updates }

struct ComputerSettingsView: View {
    @State private var selection: ComputerSettingsTab = .general
    @ObservedObject private var updater = ComputerUpdater.shared
    var body: some View {
        SettingsTabView(selection: $selection) {
            ComputerGeneralSettingsView()
                .settingsContentSize(width: 580)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(ComputerSettingsTab.general)
            StorageSettingsView()
                .tabItem { Label("Storage", systemImage: "internaldrive") }
                .tag(ComputerSettingsTab.storage)
            ComputerExternalSettingsView()
                .tabItem { Label("Agents", systemImage: "point.3.connected.trianglepath.dotted") }
                .tag(ComputerSettingsTab.external)
            ParentAppsSettingsView(noodle: ComputerBuildIdentity.current.noodleIDs[0], hub: ComputerBuildIdentity.current.hubID,
                                   noodleSummary: "Bots that work on your computers for you, and get more done on your Mac.")
                .settingsContentSize(width: 580)
                .tabItem { Label("Companions", systemImage: "square.stack.3d.up") }
                .tag(ComputerSettingsTab.companions)
            ComputerUpdatesSettingsView()
                .settingsContentSize(width: 580)
                .tabItem { Label("Update", systemImage: "arrow.triangle.2.circlepath") }
                .tag(ComputerSettingsTab.updates)
        }
        .background(SettingsTabBadge(counts: ["Update": updater.availableVersion == nil ? 0 : 1]))
        // Check on opening Settings so the tab is badged before it is selected.
        .onAppear { updater.probeForUpdate() }
    }
}

/// Settings › Storage: the library this app keeps open, once it has loaded.
struct StorageSettingsView: View {
    @State private var model: ComputerStore?
    @State private var error: String?

    var body: some View {
        Group {
            if let model { StorageView(model: model) }
            else {
                Form {
                    if let error { Text(error).foregroundStyle(.secondary).textSelection(.enabled) }
                    Button("Refresh") { load() }
                }.formStyle(.grouped)
            }
        }
        .settingsContentSize(width: 580)
        .task { load() }
    }

    private func load() {
        do { model = try ComputerAppDelegate.loadLibrary(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

struct ComputerGeneralSettingsView: View {
    @AppStorage("StartNewComputersAutomatically") private var startNewComputersAutomatically = true

    var body: some View {
        Form {
            CompanionVisibilitySettings()
            Section {
                Toggle("Start new computers automatically", isOn: $startNewComputersAutomatically)
            }
        }
        .formStyle(.grouped)
    }
}

struct ComputerUpdatesSettingsView: View {
    @ObservedObject private var updater = ComputerUpdater.shared

    var body: some View {
        Form {
            Section {
                LabeledContent("Installed Version") {
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")
                }
                if let version = updater.availableVersion {
                    Text("Update available — \(version)").font(.caption).foregroundStyle(.orange)
                }
                UpdateSettingsButton(availableVersion: updater.availableVersion, canCheck: updater.canCheck,
                                     action: updater.check)
            }
            Section {
                Toggle("Automatically check for updates", isOn: Binding(
                    get: { updater.automaticallyChecks }, set: updater.setAutomaticChecks
                ))
                .disabled(!updater.enabled)
                Toggle("Automatically download and install updates", isOn: Binding(
                    get: { updater.automaticallyDownloads }, set: updater.setAutomaticDownloads
                ))
                .disabled(!updater.allowsAutomaticUpdates)
            }
        }
        .formStyle(.grouped)
        .onAppear { updater.start() }
    }
}
