// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient

/// Where Noodle Terminal keeps its Hubs and what it calls itself to them.
extension HubList {
    /// Where this terminal keeps each Hub's folder and key, readable only by this user.
    public static var terminalDirectory: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Noodle Terminal/Hubs", isDirectory: true)
        #elseif os(Windows)
        // Where Windows keeps an app's own data for this computer, under the person's profile.
        (ProcessInfo.processInfo.environment["LOCALAPPDATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("AppData/Local", isDirectory: true))
            .appendingPathComponent("Noodle Terminal/Hubs", isDirectory: true)
        #else
        // Where Linux keeps an app's own data.
        (ProcessInfo.processInfo.environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share", isDirectory: true))
            .appendingPathComponent("noodle-terminal/Hubs", isDirectory: true)
        #endif
    }

    /// What the Hub lists this terminal as among the person's devices.
    public static var terminalDeviceName: String {
        #if os(macOS)
        let computer = Host.current().localizedName ?? "Mac"
        #else
        let computer = ProcessInfo.processInfo.hostName
        #endif
        return "\(computer) Terminal"
    }

    /// What files this terminal saves are marked as downloaded by.
    public static let terminalAppName = "Noodle Terminal"
}
