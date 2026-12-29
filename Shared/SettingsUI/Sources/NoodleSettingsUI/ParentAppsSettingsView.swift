// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import ProductIdentity
import SwiftUI

/// The apps Applet, Browser and Computer are companions of.
enum ParentApp: CaseIterable, Identifiable {
    case noodle, hub

    var id: Self { self }
    var name: String { self == .noodle ? "Noodle" : "Noodle Hub" }
    var systemImage: String { self == .noodle ? "bubble.left.and.bubble.right" : "server.rack" }

    /// The installer the website offers. Development builds pair with development apps, which are built rather than
    /// downloaded.
    func installURL(for identifier: String) -> URL {
        let released = identifier == (self == .noodle ? ProductIdentity.noodle.identifier : ProductIdentity.noodle.identifier("hub"))
        guard released else { return URL(string: "https://github.com/pdparchitect/noodle")! }
        let installer = self == .noodle ? "Noodle-Installer.pkg" : "Noodle-Hub-Installer.pkg"
        return URL(string: "https://github.com/pdparchitect/noodle/releases/download/suite-latest/\(installer)")!
    }

    static func installed(among urls: [URL]) -> URL? {
        urls.first { !$0.pathComponents.contains(".Trash") && !$0.pathComponents.contains(".Trashes") }
    }
}

/// Settings › Companions in an app that extends Noodle: Noodle and Noodle Hub, which list this app in theirs.
public struct ParentAppsSettingsView: View {
    private let identifiers: [ParentApp: String]
    private let noodleSummary: String
    @State private var installed: [ParentApp: URL] = [:]
    @State private var opening: ParentApp?
    @State private var failure: (app: ParentApp, message: String)?

    /// The Bundle IDs are those of the apps this build works with. `noodleSummary` says what Noodle adds to this app.
    public init(noodle: String, hub: String, noodleSummary: String) {
        identifiers = [.noodle: noodle, .hub: hub]
        self.noodleSummary = noodleSummary
    }

    public var body: some View {
        Form {
            Section {
                ForEach(ParentApp.allCases) { app in row(app) }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .alert(failure?.app.name ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure?.message ?? "")
        }
    }

    private func row(_ app: ParentApp) -> some View {
        let url = installed[app]
        let version = url.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }
        return CompanionAppRow(
            name: app.name, systemImage: app.systemImage,
            summary: app == .noodle ? noodleSummary : "Share your AI with the people you choose, from an always-on Mac.",
            isInstalled: url != nil,
            detail: url == nil ? "Requires macOS 26 or later." : version.map { "Version \($0)" } ?? "Version unavailable",
            action: url == nil ? "Install" : "Open",
            help: url == nil ? "Download \(app.name)" : "Open \(app.name)",
            isOpening: opening == app, isDisabled: opening != nil) { open(app) }
    }

    private func refresh() {
        installed = identifiers.compactMapValues {
            ParentApp.installed(among: NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0))
        }
    }

    private func open(_ app: ParentApp) {
        refresh()
        guard let url = installed[app] else {
            NSWorkspace.shared.open(app.installURL(for: identifiers[app] ?? ""))
            return
        }
        opening = app
        Task { @MainActor in
            defer { opening = nil }
            do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
            catch { failure = (app, error.localizedDescription) }
        }
    }
}
