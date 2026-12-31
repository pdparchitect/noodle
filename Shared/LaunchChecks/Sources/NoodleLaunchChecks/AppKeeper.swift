// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ServiceManagement

/// Keeps an app running: a login item opens it when the person logs in, and its helper, a login agent, opens it again
/// when macOS, a crash or Force Quit ends it; see AppRunningNote. The helper is Hub/Sources/HubKeeper in every app.
public struct AppKeeper: Sendable {
    public enum State: Sendable {
        case on, off
        /// Turned off in Login Items, where only the person can turn it on again.
        case needsApproval

        init(app: SMAppService.Status, helper: SMAppService.Status) {
            let both = [app, helper]
            self = both.contains(.requiresApproval) ? .needsApproval : both.allSatisfy { $0 == .enabled } ? .on : .off
        }
    }

    private let plistName: String

    /// `plistName` is the helper's, in the app's Contents/Library/LaunchAgents.
    public init(plistName: String) { self.plistName = plistName }

    private var app: SMAppService { .mainApp }
    private var helper: SMAppService { .agent(plistName: plistName) }

    public var state: State { State(app: app.status, helper: helper.status) }

    /// Turns both on or off.
    public func turn(_ on: Bool) throws {
        if on, app.status != .enabled { try app.register() }
        if !on, app.status == .enabled || app.status == .requiresApproval { try app.unregister() }
        try follow(opensAtLogin: on)
    }

    /// The helper goes with opening at login. One turned off in Login Items stays off.
    public func follow(opensAtLogin: Bool) throws {
        switch Self.registers(helper: helper.status, opensAtLogin: opensAtLogin) {
        case true?: try helper.register()
        case false?: try helper.unregister()
        case nil: break
        }
    }

    /// Whether to register the helper or remove it; nil leaves it as it is.
    static func registers(helper: SMAppService.Status, opensAtLogin: Bool) -> Bool? {
        switch helper {
        case .notRegistered, .notFound: opensAtLogin ? true : nil
        default: opensAtLogin ? nil : false
        }
    }
}
