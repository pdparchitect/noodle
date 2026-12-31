// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A note an app keeps while it runs and takes away when it quits, so its helper can tell a quit from macOS, a crash
/// or Force Quit ending it. macOS tells a sandboxed helper that an app ended, never how.
public struct AppRunningNote: Sendable {
    /// An app the helper opened that lasted less than this is left closed, so one that cannot start is not opened forever.
    public static let shortest: TimeInterval = 60
    private static let opened = "opened again"

    private let url: URL

    public init(folder: URL) { url = folder.appendingPathComponent("Running") }

    /// In the app group that the app and its helper both name in their Info.plist; nil in a build signed without it.
    public init?(bundle: Bundle = .main) {
        guard let group = bundle.object(forInfoDictionaryKey: "NoodleKeeperGroup") as? String,
              let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        self.init(folder: folder)
    }

    /// The app is up. Returns whether its helper opened it again, rather than a person.
    @discardableResult public func start() -> Bool {
        let byHelper = (try? String(contentsOf: url, encoding: .utf8)) == Self.opened
        write("running")
        return byHelper
    }

    /// The app is quitting, for a person, an update or logging out: it stays closed.
    public func quit() { try? FileManager.default.removeItem(at: url) }

    /// Whether the helper should open the app again, having last done so at `last`. Saying yes leaves word for the app.
    public func takesOver(isRunning: Bool, last: Date?, now: Date = Date()) -> Bool {
        guard !isRunning, FileManager.default.fileExists(atPath: url.path),
              last.map({ now.timeIntervalSince($0) >= Self.shortest }) ?? true else { return false }
        write(Self.opened)
        return true
    }

    private func write(_ text: String) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url, options: .atomic)
    }
}
