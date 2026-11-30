import Foundation
import NoodleCore

/// Each login `noodled.yaml` names, as `noodlectl harnesses list` shows it: a harness's own, then its profiles,
/// whether it is signed in, which plans lend it and, from the running server, how much of its subscription it has
/// used and when one that ran out comes back.
public struct ServerLoginStatus: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        /// How long the window is, in minutes, such as 300 for five hours; nil when the harness does not say.
        public var minutes: Int?
        /// The model the window counts, where it counts one alone.
        public var model: String?
        public var usedPercent: Double?
        public var resetsAt: Date?
    }

    public var harness: String
    public var profile: String?
    public var signedIn: Bool
    public var plans: [String]
    /// Nil without the running server, which alone knows; empty when its harness has reported nothing yet.
    public var windows: [Window]?
    /// When a login that ran out of usage can be used again; nil while it has usage left, or without the server.
    public var usableAgain: Date?

    /// As the file writes it: `claude-code`, or `claude-code/Work`.
    public var name: String { profile.map { "\(harness)/\($0)" } ?? harness }
}

public enum ServerHarnesses {
    /// What the running server knows of a login's usage.
    public struct Usage {
        public var windows: (HarnessProvider, UUID?) -> [SubscriptionUsageWindow]
        public var returns: (HarnessProvider, UUID?) -> Date?
        public init(windows: @escaping (HarnessProvider, UUID?) -> [SubscriptionUsageWindow],
                    returns: @escaping (HarnessProvider, UUID?) -> Date?) {
            self.windows = windows
            self.returns = returns
        }
    }

    /// Every login in the file, in the file's order of harnesses by name; usage only where `usage` is given.
    public static func statuses(configuration: ServerConfiguration, logins: ServerLogins, usage: Usage?) throws -> [ServerLoginStatus] {
        var statuses: [ServerLoginStatus] = []
        for provider in configuration.harnesses.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            for name in [nil] + (configuration.profiles[provider] ?? []).map(Optional.some) {
                let login = try logins.login(provider, profile: name)
                // The default login's usage is kept under no profile, as the runtime keeps it.
                let profile = name == nil ? nil : login.id
                let plans = configuration.plans.filter { plan in
                    name.map { (plan.profiles[provider] ?? []).contains($0) } ?? plan.harnesses.contains(provider)
                }.map(\.name).sorted()
                statuses.append(ServerLoginStatus(
                    harness: provider.rawValue, profile: name, signedIn: logins.isSignedIn(login), plans: plans,
                    windows: usage.map { $0.windows(provider, profile).map { .init(minutes: $0.minutes, model: $0.model, usedPercent: $0.usedPercent, resetsAt: $0.resetsAt) } },
                    usableAgain: usage?.returns(provider, profile)))
            }
        }
        return statuses
    }

    /// A line for each login: whether it is signed in or how to sign it in, the plans lending it, and how much of
    /// each usage window it has used and when that resets, or when one that ran out comes back.
    public static func text(_ statuses: [ServerLoginStatus], now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let nameWidth = statuses.map(\.name.count).max() ?? 0
        let planWidth = statuses.filter(\.signedIn).map { $0.plans.joined(separator: ", ").count }.max() ?? 0
        return statuses.map { status in
            let name = status.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
            guard status.signedIn else {
                return "\(name)  not signed in: noodlectl harnesses login \(status.harness)" + (status.profile.map { " --profile \($0)" } ?? "")
            }
            let plans = status.plans.joined(separator: ", ").padding(toLength: planWidth, withPad: " ", startingAt: 0)
            let usage: String
            if let back = status.usableAgain {
                usage = "out of usage until \(time(back, now: now, timeZone: timeZone))"
            } else if let windows = status.windows {
                usage = windows.map { window in
                    var line = (window.model.map { "\($0) " } ?? "") + length(window.minutes)
                    if let used = window.usedPercent { line += " \(Int(used.rounded()))%" }
                    if let resets = window.resetsAt { line += ", resets \(time(resets, now: now, timeZone: timeZone))" }
                    return line
                }.joined(separator: " · ")
            } else {
                usage = "usage: noodled is not running"
            }
            return "\(name)  signed in  \(plans)  \(usage)".replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        }.joined(separator: "\n")
    }

    /// A window's length as people say it: 5 hours, week.
    private static func length(_ minutes: Int?) -> String {
        guard let minutes else { return "window" }
        if minutes == 10080 { return "week" }
        if minutes % 1440 == 0 { return minutes == 1440 ? "day" : "\(minutes / 1440) days" }
        if minutes % 60 == 0 { return minutes == 60 ? "hour" : "\(minutes / 60) hours" }
        return "\(minutes) minutes"
    }

    /// The time alone today, with the date otherwise.
    private static func time(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "MMM d HH:mm"
        return formatter.string(from: date)
    }
}
