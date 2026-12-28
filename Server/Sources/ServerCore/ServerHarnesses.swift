// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore

/// Each login `noodled.yaml` names, as `noodlectl harness` shows it: a harness's own, then its profiles. Whether
/// its harness accepts it, whose it is and how much of its subscription is used come from the harness itself, as on
/// the Mac; when one that ran out comes back, from the running server.
public struct ServerLoginStatus: Codable, Equatable, Sendable {
    public var harness: String
    public var profile: String?
    public var signedIn: Bool
    /// Older control clients require a boolean. A failed check carries this extra field alongside signedIn=false.
    public var statusUnavailable: Bool?
    /// The account's email address, where the harness says.
    public var account: String?
    public var plans: [String]
    /// Each usage limit, where the harness or the running server knows it; nil where nothing does.
    public var windows: [SubscriptionUsageWindow]?
    /// When a login that ran out of usage can be used again; nil while it has usage left, or without the server.
    public var usableAgain: Date?

    /// As the file writes it: `claude-code`, or `claude-code/Work`.
    public var name: String { profile.map { "\(harness)/\($0)" } ?? harness }
}

public enum ServerHarnesses {
    /// Every login in the file, by harness name, read from each harness. `returns` is the running server's word on
    /// when a login that ran out comes back, and `reported` its readings where the harness gives none; both nil
    /// without the server.
    @MainActor public static func statuses(configuration: ServerConfiguration, logins: ServerLogins,
                                           returns: ((HarnessProvider, UUID?) -> Date?)?,
                                           reported: ((HarnessProvider, UUID?) -> [SubscriptionUsageWindow])? = nil) async throws -> [ServerLoginStatus] {
        var statuses: [ServerLoginStatus] = []
        for provider in configuration.harnesses.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            for name in [nil] + (configuration.profiles[provider] ?? []).map(Optional.some) {
                let login = try logins.login(provider, profile: name)
                // The default login's usage is kept under no profile, as the runtime keeps it.
                let profile = name == nil ? nil : login.id
                let plans = configuration.plans.filter { plan in
                    name.map { (plan.profiles[provider] ?? []).contains($0) } ?? plan.harnesses.contains(provider)
                }.map(\.name).sorted()
                let reading = await logins.status(login)
                let heard = reported?(provider, profile) ?? []
                statuses.append(ServerLoginStatus(
                    harness: provider.rawValue, profile: name, signedIn: reading.signedIn == true,
                    statusUnavailable: reading.signedIn == nil ? true : nil, account: reading.account, plans: plans,
                    windows: reading.usage?.windows ?? (heard.isEmpty ? nil : heard), usableAgain: returns?(provider, profile)))
            }
        }
        return statuses
    }

    /// A line for each login: whose it is, or how to sign it in; the plans lending it; and each usage limit in the
    /// words Noodle uses on the Mac, or when one that ran out comes back.
    public static func text(_ statuses: [ServerLoginStatus], now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let nameWidth = statuses.map(\.name.count).max() ?? 0
        let signedIn = statuses.filter(\.signedIn)
        let whoWidth = signedIn.map { ($0.account ?? "signed in").count }.max() ?? 0
        let planWidth = signedIn.map { $0.plans.joined(separator: ", ").count }.max() ?? 0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return statuses.map { status in
            let name = status.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
            if status.statusUnavailable == true { return "\(name)  sign-in status unavailable" }
            guard status.signedIn else { return "\(name)  not signed in: noodlectl harness login \(status.name)" }
            let who = (status.account ?? "signed in").padding(toLength: whoWidth, withPad: " ", startingAt: 0)
            let plans = status.plans.joined(separator: ", ").padding(toLength: planWidth, withPad: " ", startingAt: 0)
            let usage: String
            if let back = status.usableAgain {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = timeZone
                formatter.dateFormat = calendar.isDate(back, inSameDayAs: now) ? "HH:mm" : "MMM d HH:mm"
                usage = "out of usage until \(formatter.string(from: back))"
            } else {
                usage = (status.windows ?? []).map {
                    "\(SubscriptionUsageFormat.title($0)): \(SubscriptionUsageFormat.detail($0, now: now, calendar: calendar, locale: Locale(identifier: "en_US_POSIX")))"
                }.joined(separator: "; ")
            }
            return "\(name)  \(who)  \(plans)  \(usage)".replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        }.joined(separator: "\n")
    }
}
