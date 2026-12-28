// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// The companion apps run on a Mac.
#if os(macOS)
import AppKit

public enum AppletLaunch {
    /// Launch Services preserves URLs from sandboxed callers, unlike launch arguments.
    /// This URL starts the provider without opening a creation.
    public static var backgroundURL: URL { URL(string: AppletBuildIdentity.current.urlScheme + "://provider/start")! }
    /// Opens the catalogue and has the app check for updates.
    public static func updateCheckURL(for build: AppletBuildIdentity = .current) -> URL {
        URL(string: build.urlScheme + "://updates/check")!
    }

    @discardableResult
    public static func openInBackground(at applicationURL: URL) async throws -> NSRunningApplication {
        guard AppletBuildIdentity.processIdentity != nil,
              AppletApplication.isInstalled(at: applicationURL) else {
            throw AppletError("Open the matching signed Applet build for this environment.")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        return try await NSWorkspace.shared.open([backgroundURL],
            withApplicationAt: applicationURL, configuration: configuration)
    }
}

/// Noodle Applet as its clients on this Mac reach it: started when it is not running.
@MainActor public final class AppletProvider {
    private let missing: String
    private var launching: Task<Void, Error>?
    /// `missing` is what a person is told when Noodle Applet is not on this Mac.
    public init(missing: String) { self.missing = missing }

    public func call(_ request: AppletRequest) async throws -> AppletResponse {
        let socket = try AppletConnection.socketURL()
        let team = try AppletConnection.signingTeam()
        do { return try await AppletConnection.call(request, socket: socket, team: team) } catch let error as AppletError where error.unavailable {
            if let launching {
                try await launching.value
            } else {
                let task = Task { @MainActor [missing] in
                    guard let url = AppletApplication.locate() else { throw AppletError(missing) }
                    _ = try await AppletLaunch.openInBackground(at: url)
                }
                launching = task
                defer { launching = nil }
                try await task.value
            }
            for _ in 0..<40 {
                do {
                    return try await AppletConnection.call(request, socket: socket, team: team)
                } catch let error as AppletError where error.unavailable {
                    try await Task.sleep(for: .milliseconds(250))
                }
            }
            throw AppletError("Noodle Applet did not become ready.")
        }
    }
}
#endif
