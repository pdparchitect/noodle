// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Each signed app pair owns one connection group. Never discover or authenticate
/// a provider from the other channel, even when both are installed or running.
public enum ComputerBuildIdentity: String, CaseIterable, Sendable {
    case production, development, testing

    public var providerID: String {
        switch self {
        case .production: "com.pdparchitect.noodle.computer"
        case .development: "com.pdparchitect.noodle.computer.local"
        case .testing: "com.pdparchitect.noodle.computer.tests"
        }
    }
    /// Noodle, then its bundled Computer tool extension. The extension forwards calls the
    /// Noodle broker already authorized; assignment decisions never move into it.
    public var noodleIDs: [String] {
        let noodle = switch self {
        case .production: "com.pdparchitect.noodle"
        case .development: "com.pdparchitect.noodle.local"
        case .testing: "com.pdparchitect.noodle.integration"
        }
        return [noodle, noodle + ".tools.computer"]
    }
    /// Noodle Hub, which runs the computers of the bots people keep on it.
    public var hubID: String {
        switch self {
        case .production: "com.pdparchitect.noodle.hub"
        case .development: "com.pdparchitect.noodle.hub.local"
        case .testing: "com.pdparchitect.noodle.hub.tests"
        }
    }
    public var clientIDs: [String] { noodleIDs + [hubID] }
    /// Every Noodle client of one channel is the same owner of a bot's terminals, so
    /// Noodle can revoke what its tool extension opened. The Hub owns its own.
    public static func principal(for clientID: String) -> String {
        allCases.first { $0.noodleIDs.contains(clientID) }?.noodleIDs[0] ?? clientID
    }
    public var appName: String {
        switch self {
        case .production: "Noodle Computer"
        case .development: "Noodle Computer Dev"
        case .testing: "Noodle Computer Tests"
        }
    }
    public var groupSuffix: String {
        "com.pdparchitect.noodle.computers" + (self == .production ? "" : self == .development ? ".local" : ".tests")
    }
    /// The command-line tool inside the app, for apps outside Noodle. It never uses the
    /// companion socket.
    public var cliID: String { providerID + ".cli" }
    /// The app group only the app and its command-line tool hold, where the external socket is.
    /// Noodle and Noodle Hub must never hold it.
    public var externalGroupSuffix: String {
        "com.pdparchitect.noodle.external-computers" + (self == .production ? "" : self == .development ? ".local" : ".tests")
    }
    /// Computer links, as Noodle shares them: noodlecomputer://COMPUTER.
    public var urlScheme: String {
        "noodlecomputer" + (self == .production ? "" : self == .development ? "-dev" : "-tests")
    }
    /// Storage identity predates the visible Dev label. Never derive persisted
    /// account records from a display name or relocate them during an app rename.
    public var storageName: String {
        self == .development ? "Noodle Computer Local" : appName
    }
    public static func identify(_ bundleIdentifier: String?) -> Self? {
        allCases.first {
            $0.providerID == bundleIdentifier
                || $0.clientIDs.contains(bundleIdentifier ?? "")
        }
    }
    public static var current: Self { identify(Bundle.main.bundleIdentifier) ?? .production }
    /// The channel whose provider this app is, if it is a Noodle Computer build at all.
    public static func provider(_ bundleIdentifier: String?) -> Self? { allCases.first { $0.providerID == bundleIdentifier } }
}
