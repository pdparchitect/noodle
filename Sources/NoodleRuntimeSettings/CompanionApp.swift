// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import ComputerBridge
import AppletBridge
import BrowserBridge
import NoodleComputerTools

/// Separately installed apps that extend Noodle. Bundled helpers and harnesses
/// are managed elsewhere and are not companion apps.
public enum CompanionApp: String, CaseIterable, Identifiable {
    case applet, computer, browser

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .computer: ComputerBuildIdentity.current.appName
        case .applet: AppletBuildIdentity.current.appName
        case .browser: BrowserBuildIdentity.current.appName
        }
    }

    var summary: String {
        switch self {
        case .browser: "Give your bots persistent browsers for websites, signed-in accounts, and file transfers."
        case .computer: "Give your bots Linux desktops and terminals to run tools and work on files."
        case .applet: "Create and enjoy little tools, websites, games, and native experiments."
        }
    }

    var requirements: String {
        switch self {
        case .browser: "Requires macOS 26 or later."
        case .computer: "Requires Apple silicon and macOS 26 or later."
        case .applet: "Requires macOS 15 or later."
        }
    }

    var systemImage: String {
        switch self {
        case .browser: "globe"
        case .computer: "desktopcomputer"
        case .applet: "square.grid.2x2"
        }
    }

    var bundleIdentifier: String {
        switch self {
        case .browser: BrowserConnection.providerID
        case .computer: ComputerConnection.providerID
        case .applet: AppletConnection.providerID
        }
    }

    public var documentationURL: URL {
        switch self {
        case .browser: URL(string: "https://github.com/pdparchitect/noodle/tree/main/Browser")!
        case .computer: ComputerDistribution.documentation
        case .applet: URL(string: "https://github.com/pdparchitect/noodle/tree/main/Applet")!
        }
    }

    /// The latest release's installer, the same one README.md links.
    var downloadURL: URL {
        switch self {
        case .browser: URL(string: "https://github.com/pdparchitect/noodle/releases/download/browser-latest/Noodle-Browser-arm64.dmg")!
        case .computer: URL(string: "https://github.com/pdparchitect/noodle/releases/download/computer-latest/Noodle-Computer-arm64.dmg")!
        case .applet: URL(string: "https://github.com/pdparchitect/noodle/releases/download/applet-latest/Noodle-Applet-arm64.dmg")!
        }
    }

    /// Development builds pair with development companions, which are built rather than downloaded.
    public var installURL: URL {
        let released = switch self {
        case .browser: BrowserBuildIdentity.current == .production
        case .computer: ComputerBuildIdentity.current == .production
        case .applet: AppletBuildIdentity.current == .production
        }
        return released ? downloadURL : documentationURL
    }

    /// The URL that opens a companion which is behind and has it check for updates.
    func updateCheckURL(for installation: CompanionAppInstallation?, update: CompanionRelease?) -> URL? {
        guard update != nil, installation?.acceptsUpdateCheck == true else { return nil }
        switch self {
        case .browser: return BrowserLaunch.updateCheckURL()
        case .computer: return ComputerLaunch.updateCheckURL()
        case .applet: return AppletLaunch.updateCheckURL()
        }
    }

    @MainActor public static func installedApps() -> [Self: CompanionAppInstallation] {
        var result: [Self: CompanionAppInstallation] = [:]
        for app in allCases {
            let url: URL?
            switch app {
            case .computer: url = ComputerApplication.locate()
            case .applet: url = AppletApplication.locate()
            case .browser: url = BrowserApplication.locate()
            }
            if let url {
                result[app] = CompanionAppInstallation(applicationURL: url)
            }
        }
        return result
    }
}

public struct CompanionAppInstallation: Equatable {
    public let applicationURL: URL
    let version: String?
    /// What Sparkle compares with a feed's `sparkle:version`.
    let buildVersion: String?
    let feedURL: URL?
    let updatesEnabled: Bool
    /// Whether the companion handles its update check URL.
    let acceptsUpdateCheck: Bool

    init?(applicationURL: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: applicationURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        self.applicationURL = applicationURL
        // Read afresh because Bundle caches metadata across an app replacement.
        let infoURL = applicationURL.appendingPathComponent("Contents/Info.plist")
        let info = (try? Data(contentsOf: infoURL)).flatMap {
            (try? PropertyListSerialization.propertyList(from: $0, format: nil)) as? [String: Any]
        }
        let string: (String) -> String? = { key in
            let value = (info?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.flatMap { $0.isEmpty ? nil : $0 }
        }
        version = string("CFBundleShortVersionString")
        buildVersion = string("CFBundleVersion")
        feedURL = string("SUFeedURL").flatMap(URL.init(string:))
        updatesEnabled = info?["NoodleUpdatesEnabled"] as? Bool == true
        acceptsUpdateCheck = info?["NoodleAcceptsUpdateCheck"] as? Bool == true
    }
}
