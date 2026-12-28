// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Combine
import NoodleSettingsUI
import Sparkle
import SwiftUI

/// Sparkle updates for released builds. Local builds leave it off.
@MainActor final class HubUpdater: NSObject, ObservableObject {
    static let shared = HubUpdater()
    @Published private(set) var canCheck = false
    @Published private(set) var automaticallyChecks = false
    @Published private(set) var automaticallyDownloads = false
    @Published private(set) var allowsAutomaticUpdates = false
    /// The newer version Sparkle last found, from any check. Skipped versions are not found.
    @Published private(set) var availableVersion: String?
    var enabled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NoodleUpdatesEnabled") as? Bool == true
    }
    /// Asks the person before an update restarts the Hub; nil goes ahead.
    var confirmsRelaunch: (() -> Bool)?
    /// The person agreed to restart for an update, so quitting for it asks nothing more.
    private(set) var isRelaunching = false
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
        // Straight after an update, as through each migration milestone, the next step is looked for at once.
        if UpdateFollowUp.justUpdated(to: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String),
           controller.updater.automaticallyChecksForUpdates {
            controller.updater.checkForUpdatesInBackground()
        }
    }

    func check() { if started { controller.checkForUpdates(nil) } }
    /// Asks Sparkle whether an update exists without offering it.
    func probeForUpdate() {
        if started, controller.updater.canCheckForUpdates { controller.updater.checkForUpdateInformation() }
    }
    func setAutomaticChecks(_ enabled: Bool) { if started { controller.updater.automaticallyChecksForUpdates = enabled } }
    func setAutomaticDownloads(_ enabled: Bool) { if started { controller.updater.automaticallyDownloadsUpdates = enabled } }
}

extension HubUpdater: SPUUpdaterDelegate {
    // Sparkle calls its delegate on the main thread.
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        MainActor.assumeIsolated { availableVersion = version }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        MainActor.assumeIsolated { availableVersion = nil }
    }

    /// Asks before restarting, since that cuts off devices and stops bots. Declined, the Hub keeps
    /// running with the update downloaded.
    nonisolated func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                             untilInvoking installHandler: @escaping () -> Void) -> Bool {
        MainActor.assumeIsolated {
            guard confirmsRelaunch?() ?? true else { return true }
            isRelaunching = true
            return false
        }
    }

    nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        MainActor.assumeIsolated { isRelaunching = true }
    }
}

struct HubUpdatesSettingsView: View {
    @ObservedObject private var updater = HubUpdater.shared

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
                Toggle("Automatically check for updates",
                       isOn: Binding(get: { updater.automaticallyChecks }, set: updater.setAutomaticChecks))
                    .disabled(!updater.enabled)
                Toggle("Automatically download and install updates",
                       isOn: Binding(get: { updater.automaticallyDownloads }, set: updater.setAutomaticDownloads))
                    .disabled(!updater.allowsAutomaticUpdates)
            }
        }
        .formStyle(.grouped)
    }
}
