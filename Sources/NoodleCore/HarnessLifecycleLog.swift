// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity

/// One bot's harness starting, being stopped and exiting, as the host that runs it sees it, so whoever looks
/// after the machine can tell a bot Noodle stopped from one whose harness ended by itself. Bots go by ID and
/// name, and profiles by ID; a profile's name, which anyone may have typed, stays private. Never a login, a
/// path or anything the bot said.
public struct HarnessLifecycleLog: Sendable {
    static let logger = ProductLog(.runtime, .lifecycle)

    /// Why the host ends a harness that is still running.
    public enum Stop: String, Sendable {
        /// The app asked, as when the person stops or edits the bot, or Noodle quits.
        case requested
        /// The app closed its connection to the host, or went away.
        case disconnected = "connection-closed"
        /// The harness stopped taking what the app sends it.
        case inputClosed = "input-closed"
    }

    private let bot: String

    public init(bot: String, name: String?, harness: HarnessProvider) {
        // A name read from the bot's folder must not start a line of its own.
        let name = name.map { " name=" + $0.components(separatedBy: .newlines).joined(separator: " ") } ?? ""
        self.bot = "bot=\(bot)\(name) harness=\(harness.rawValue)"
    }

    public func started(profile: HarnessProfile?, restricted: Bool, process: Int32) {
        let access = restricted ? "restricted" : "extended"
        if let profile {
            Self.logger.notice("harness-started \(bot, privacy: .public) profile=\(profile.id.uuidString, privacy: .public) profile-name=\(profile.displayName) access=\(access, privacy: .public) pid=\(process)")
        } else {
            Self.logger.notice("harness-started \(bot, privacy: .public) access=\(access, privacy: .public) pid=\(process)")
        }
    }

    public func stopping(_ reason: Stop) {
        Self.logger.notice("harness-stopping \(bot, privacy: .public) reason=\(reason.rawValue, privacy: .public)")
    }

    /// `stopped` is why the host was ending it, if it was. A harness that stopped taking input ended by itself.
    public func exited(status: Int32, signaled: Bool, stopped: Stop?) {
        let end = signaled ? "signal=\(status)" : "status=\(status)"
        let reason = stopped.map { " reason=\($0.rawValue)" } ?? ""
        if let stopped, stopped != .inputClosed {
            Self.logger.notice("harness-exited \(bot, privacy: .public) \(end, privacy: .public) ended=requested\(reason, privacy: .public)")
        } else {
            Self.logger.warning("harness-exited \(bot, privacy: .public) \(end, privacy: .public) ended=unexpectedly\(reason, privacy: .public)")
        }
    }
}
