// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import AppKit
import NoodleLaunchChecks
import NoodleRuntimeSettings
import ServiceManagement
import SwiftUI
import UserNotifications

/// Agents and alerts stop when Pion does. While its switch is on, Pion opens at login and its helper opens it again when
/// it ends without quitting. For the times it stays closed, or stops responding, a notice waits with macOS a few minutes
/// ahead, which Pion moves on every minute it runs.
@MainActor @Observable final class KeepRunning {
    private(set) var state = AppKeeper.State.off
    private var started = false
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private let note = AppRunningNote()
    @ObservationIgnored private let read: () -> AppKeeper.State
    @ObservationIgnored private let turn: (Bool) throws -> Void
    @ObservationIgnored private let schedule: ([UNNotificationRequest]) -> Void

    private static let keeper = AppKeeper(plistName: "\(Bundle.main.bundleIdentifier ?? "com.pdparchitect.pion").keeper.plist")

    init(read: @escaping () -> AppKeeper.State = { KeepRunning.keeper.state },
         turn: @escaping (Bool) throws -> Void = { try KeepRunning.keeper.turn($0) },
         schedule: @escaping ([UNNotificationRequest]) -> Void = KeepRunning.schedule) {
        (self.read, self.turn, self.schedule) = (read, turn, schedule)
    }

    /// Off, for whatever reason. Never in a scenario, which does not start this.
    var needsAttention: Bool { started && state != .on }

    func start() {
        guard !started else { return }
        started = true
        note?.start()
        // App Nap would hold back the beat, and Pion's watches with it.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Watching for alerts")
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleep() }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wake() }
        }
        // Common modes: an open alert or menu must not look like Pion stopped.
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.beat() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        beat()
    }

    /// The person quit, so the helper leaves Pion closed. The notice stays, to say so.
    func quit() { note?.quit() }

    func set(_ on: Bool) throws {
        defer { beat() }
        try turn(on)
    }

    /// Reads the switch again, as Login Items can change it too, and moves the notice on.
    func beat() {
        let now = read()
        if now != state { state = now }
        schedule(state == .on && !asleep ? Self.notices : [])
    }

    /// The notice would come due while the Mac sleeps and show as it wakes.
    func sleep() { asleep = true; beat() }
    func wake() { asleep = false; beat() }

    private static let identifiers = ["not-running", "not-running-hourly"]

    private static var notices: [UNNotificationRequest] {
        let content = UNMutableNotificationContent()
        content.title = "Pion isn’t running"
        content.body = "Your agents and alerts are stopped until you open it."
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        return zip(identifiers, [UNTimeIntervalNotificationTrigger(timeInterval: 300, repeats: false),
                                 UNTimeIntervalNotificationTrigger(timeInterval: 3600, repeats: true)])
            .map { UNNotificationRequest(identifier: $0, content: content, trigger: $1) }
    }

    nonisolated private static func schedule(_ notices: [UNNotificationRequest]) {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ["not-running", "not-running-hourly"])
        if notices.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ["not-running", "not-running-hourly"]) }
        // One with the same identifier replaces the one waiting.
        for notice in notices { center.add(notice) }
    }
}

extension PionModel {
    /// Turns it on or off, or opens Login Items when only the person can.
    func setKeepRunning(_ on: Bool) {
        if on, keepRunning.state == .needsApproval { return SMAppService.openSystemSettingsLoginItems() }
        do { try keepRunning.set(on) } catch {
            problem = "Pion could not change whether it is kept running: \(error.localizedDescription)"
        }
    }
}

/// Settings › General: the switch.
struct KeepRunningSection: View {
    let model: PionModel

    var body: some View {
        let keeping = model.keepRunning
        Section {
            Toggle("Keep Pion running", isOn: Binding(get: { keeping.state != .off }, set: { model.setKeepRunning($0) }))
            if keeping.state == .needsApproval {
                LabeledContent("Needs approval in Login Items") {
                    Button("Open System Settings") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
        } footer: {
            Text("Opens Pion at login, and again if it stops unexpectedly. If it stays closed, a notification tells you.")
        }
        // Login Items can be changed in System Settings while this is open.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in keeping.beat() }
    }
}

/// The top of the sidebar, until Pion is kept running or the person dismisses it. Settings › General stays marked.
struct KeepRunningNotice: View {
    let model: PionModel
    @AppStorage("PionKeepRunningNoticeDismissed") private var dismissed = false

    var body: some View {
        if model.keepRunning.needsAttention, !dismissed {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Pion may stop without you knowing").lineLimit(2)
                Spacer(minLength: 4)
                Button("Turn On") { model.setKeepRunning(true) }.buttonStyle(.accentLink)
                Button("Dismiss", systemImage: "xmark") { dismissed = true }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss")
            }
            .font(.callout)
            .padding(.vertical, 4)
            .selectionDisabled()
            .help("Opens Pion at login, and again if it stops unexpectedly")
        }
    }
}
