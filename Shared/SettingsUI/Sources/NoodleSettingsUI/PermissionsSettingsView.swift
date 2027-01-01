// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import ApplicationServices
import AVFoundation
import CoreBluetooth
import CoreGraphics
import Observation
import Speech
import SwiftUI
import UserNotifications

/// A macOS privacy permission a Noodle feature depends on.
public enum AppPermission: String, CaseIterable, Identifiable, Sendable {
    case microphone, screenRecording = "screen-capture", accessibility, notifications
    case bluetooth, camera, speechRecognition = "speech-recognition", localNetwork = "local-network"

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .bluetooth: return "Bluetooth"
        case .camera: return "Camera"
        case .speechRecognition: return "Speech Recognition"
        case .localNetwork: return "Local Network"
        case .microphone: return "Microphone"
        case .screenRecording: return "Screen Recording"
        // System Settings renamed the list in macOS 27.
        case .accessibility:
            return ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0))
                ? "Device Control and Data Access" : "Accessibility"
        case .notifications: return "Notifications"
        }
    }

    var summary: String {
        switch self {
        case .bluetooth: return "Connect to Bluetooth devices you choose."
        case .camera: return "Use the camera."
        case .speechRecognition: return "Turn speech into text."
        case .localNetwork: return "Connect to nearby devices. Check access in System Settings."
        case .microphone: return "Record voice messages."
        case .screenRecording: return "Preview and capture screens and windows for a message."
        case .accessibility: return "Attach the field you are typing in from another app, and hear a modifier tapped twice."
        case .notifications: return "Announce bot replies and show the unread count on the Dock icon."
        }
    }

    var systemImage: String {
        switch self {
        case .bluetooth: return "antenna.radiowaves.left.and.right"
        case .camera: return "camera"
        case .speechRecognition: return "waveform"
        case .localNetwork: return "network"
        case .microphone: return "mic"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .accessibility: return "accessibility"
        case .notifications: return "bell.badge"
        }
    }

    /// The System Settings pane where this permission is changed.
    public var settingsURL: URL? {
        switch self {
        case .bluetooth:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")
        case .camera:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
        case .speechRecognition:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
        case .localNetwork:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")
        case .microphone:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .screenRecording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        case .notifications:
            let app = Bundle.main.bundleIdentifier.map { "?id=\($0)" } ?? ""
            return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension\(app)")
        }
    }
}

public enum AppPermissionStatus: Equatable, Sendable {
    case allowed
    /// macOS has not asked yet; requesting shows the system prompt.
    case notRequested
    /// Only System Settings can change it now.
    case denied
    /// Local Network has no public status query or prompt API.
    case unknown

    public static func bluetooth(_ status: CBManagerAuthorization) -> Self {
        switch status {
        case .allowedAlways: return .allowed
        case .notDetermined: return .notRequested
        default: return .denied
        }
    }
}

/// macOS reports Screen Recording only as allowed or not, so Noodle remembers
/// asking to tell a refusal from a permission that was never requested.
public enum ScreenRecordingAccess {
    static let requestedDefaultsKey = "screenRecordingAccessRequested"

    public static var status: AppPermissionStatus {
        if CGPreflightScreenCaptureAccess() { return .allowed }
        return UserDefaults.standard.bool(forKey: requestedDefaultsKey) ? .denied : .notRequested
    }

    public static func request() {
        UserDefaults.standard.set(true, forKey: requestedDefaultsKey)
        CGRequestScreenCaptureAccess()
    }
}

/// macOS reports Accessibility only as allowed or not, so Noodle remembers asking, as for Screen Recording.
public enum AccessibilityAccess {
    static let requestedDefaultsKey = "accessibilityAccessRequested"

    public static var status: AppPermissionStatus {
        if AXIsProcessTrusted() { return .allowed }
        return UserDefaults.standard.bool(forKey: requestedDefaultsKey) ? .denied : .notRequested
    }

    public static func request() {
        UserDefaults.standard.set(true, forKey: requestedDefaultsKey)
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
    }
}

/// Reports which of Noodle's macOS permissions are allowed, as of the last refresh.
@MainActor @Observable public final class AppPermissionChecker {
    public static let shared = AppPermissionChecker()
    public let permissions: [AppPermission]
    public private(set) var requesting: AppPermission?
    public private(set) var statuses: [AppPermission: AppPermissionStatus] = [:]
    @ObservationIgnored private let status: @MainActor (AppPermission) async -> AppPermissionStatus
    @ObservationIgnored private let ask: @MainActor (AppPermission) async -> Void
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    public init(permissions: [AppPermission] = [.microphone, .screenRecording, .accessibility, .notifications],
                status: (@MainActor (AppPermission) async -> AppPermissionStatus)? = nil,
                ask: (@MainActor (AppPermission) async -> Void)? = nil) {
        self.permissions = permissions
        self.status = status ?? { await Self.systemStatus(of: $0) }
        self.ask = ask ?? { await Self.askSystem(for: $0) }
    }

    /// Permissions the user refused. One never requested is not counted; its
    /// feature asks on first use.
    public var needingAttention: Int { statuses.values.filter { $0 == .denied }.count }

    /// A feature starting now needs a fresh answer even when Settings is refreshing.
    public func currentStatus(of permission: AppPermission) async -> AppPermissionStatus {
        await status(permission)
    }

    /// Replaces any refresh still in flight. Await the returned task for the result.
    @discardableResult
    public func refresh() -> Task<Void, Never> {
        refreshTask?.cancel()
        let task = Task { @MainActor in
            var found: [AppPermission: AppPermissionStatus] = [:]
            for permission in permissions { found[permission] = await status(permission) }
            guard !Task.isCancelled else { return }
            if found != statuses { statuses = found }
        }
        refreshTask = task
        return task
    }

    /// Recheck just before each prompt. Settings may have changed while an earlier prompt was open.
    public func request(_ permission: AppPermission? = nil) async {
        guard requesting == nil else { return }
        defer { requesting = nil }
        for next in permissions where permission == nil || next == permission {
            guard !Task.isCancelled else { break }
            requesting = next
            if await status(next) == .notRequested { await ask(next) }
        }
        await refresh().value
    }

    /// Synchronous privacy checks also used when a device feature starts.
    public static func privacyStatus(of permission: AppPermission) -> AppPermissionStatus {
        switch permission {
        case .camera, .microphone:
            switch AVCaptureDevice.authorizationStatus(for: permission == .camera ? .video : .audio) {
            case .authorized: return .allowed
            case .notDetermined: return .notRequested
            default: return .denied
            }
        case .bluetooth: return .bluetooth(CBManager.authorization)
        case .speechRecognition:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: return .allowed
            case .notDetermined: return .notRequested
            default: return .denied
            }
        case .screenRecording: return ScreenRecordingAccess.status
        case .accessibility: return AccessibilityAccess.status
        case .localNetwork, .notifications: return .unknown
        }
    }

    private static func systemStatus(of permission: AppPermission) async -> AppPermissionStatus {
        guard permission == .notifications else { return privacyStatus(of: permission) }
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional: return .allowed
        case .notDetermined: return .notRequested
        default: return .denied
        }
    }

    private static func askSystem(for permission: AppPermission) async {
        switch permission {
        case .camera, .microphone:
            _ = await AVCaptureDevice.requestAccess(for: permission == .camera ? .video : .audio)
        case .bluetooth:
            await BluetoothRequest().request()
        case .speechRecognition:
            await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
            }
        case .localNetwork: break
        case .screenRecording: ScreenRecordingAccess.request()
        case .accessibility: AccessibilityAccess.request()
        case .notifications:
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        }
    }
}

/// Creating a central manager can prompt. Only create it on request, without scanning for devices.
@MainActor private final class BluetoothRequest: NSObject, @preconcurrency CBCentralManagerDelegate {
    private var central: CBCentralManager?
    private var answer: CheckedContinuation<Void, Never>?

    func request() async {
        await withCheckedContinuation { continuation in
            answer = continuation
            central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
        central = nil
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state != .unknown, central.state != .resetting else { return }
        answer?.resume()
        answer = nil
    }
}

/// The permissions an app asks for, each with its state and a way to grant it. An app adds sections of
/// its own below them.
public struct PermissionsSettingsView<Extra: View>: View {
    private let title: String?
    private let explanation: String?
    private let allowAll: Bool
    private let summaries: [AppPermission: String]
    private let checker: AppPermissionChecker
    private let openSettings: @MainActor (URL) -> Void
    private let extra: Extra

    @MainActor public init(checker: AppPermissionChecker? = nil, title: String? = nil, explanation: String? = nil,
                           allowAll: Bool = false, summaries: [AppPermission: String] = [:],
                           openSettings: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
                           @ViewBuilder extra: () -> Extra) {
        self.title = title
        self.explanation = explanation
        self.allowAll = allowAll
        self.summaries = summaries
        self.checker = checker ?? .shared
        self.openSettings = openSettings
        self.extra = extra()
    }

    public var body: some View {
        Form {
            Section {
                if let explanation { Text(explanation).foregroundStyle(.secondary) }
                ForEach(checker.permissions) { permission in
                    permissionRow(permission)
                }
                if allowAll {
                    Button("Allow All") { Task { await checker.request() } }
                        .disabled(checker.requesting != nil || !checker.statuses.values.contains(.notRequested))
                }
            } header: {
                if let title { Text(title) }
            }
            extra
        }
        .formStyle(.grouped)
        .onAppear { checker.refresh() }
        // Returning from System Settings is when a permission most likely changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            checker.refresh()
        }
    }

    private static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Noodle"
    }

    private func permissionRow(_ permission: AppPermission) -> some View {
        let status = checker.statuses[permission]
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: permission.systemImage)
                .font(.system(size: 24))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(permission.name).fontWeight(.semibold)
                    Spacer()
                    statusLabel(status)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(summaries[permission] ?? permission.summary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    action(for: permission, status: status)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func statusLabel(_ status: AppPermissionStatus?) -> some View {
        switch status {
        case .allowed:
            SettingsStatusLabel(title: "Allowed", systemImage: "checkmark.circle.fill", color: .green)
        case .notRequested:
            SettingsStatusLabel(title: "Not requested", systemImage: "questionmark.circle", color: .secondary)
        case .denied:
            SettingsStatusLabel(title: "Not allowed", systemImage: "exclamationmark.triangle.fill", color: .orange)
        case .unknown:
            SettingsStatusLabel(title: "Unknown", systemImage: "questionmark.circle", color: .secondary)
        case nil:
            SettingsStatusLabel(title: "Checking…", systemImage: "circle.dotted", color: .secondary)
        }
    }

    @ViewBuilder private func action(for permission: AppPermission, status: AppPermissionStatus?) -> some View {
        switch status {
        case .notRequested:
            let action = allowAll ? "Allow" : "Request"
            Button(checker.requesting == permission ? "Requesting…" : action) {
                Task { await checker.request(permission) }
            }
            .disabled(checker.requesting != nil)
            .accessibilityLabel("\(action) \(permission.name) access")
        case .denied, .unknown:
            Button("Open System Settings") {
                if let url = permission.settingsURL { openSettings(url) }
            }
            .accessibilityLabel("Open \(permission.name) in System Settings")
            .help(permission == .screenRecording
                  ? "Turn on \(Self.appName) under Screen Recording. macOS may ask to reopen \(Self.appName)."
                  : "Turn on \(Self.appName) under \(permission.name)")
        case .allowed, nil:
            EmptyView()
        }
    }
}

extension PermissionsSettingsView where Extra == EmptyView {
    @MainActor public init(checker: AppPermissionChecker) {
        self.init(checker: checker) { EmptyView() }
    }
}
