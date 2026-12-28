// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// What wakes Fastly Detection's agents, and security-events, which reads it back the same way: high-risk changes in
/// the account's event log, by their type, and the DDoS attacks DDoS Protection saw. A busy account activates versions
/// and changes backends many times a day, so those wake no one: the watch keeps to who may act in the account, where its
/// logs go and what turns its protections off.
extension Fastly {
    /// The event types that wake agents, each with why.
    static let highRisk: [String: String] = [
        "token.create": "API token made", "api_key.create": "API key made", "two_factor_auth.disable": "two-factor authentication turned off",
        "user.create": "user added", "user.update": "user changed, such as their role", "user.destroy": "user removed", "user.lock": "user locked",
        "invitation.sent": "user invited", "customer.update": "account settings changed, such as required two-factor authentication or SSO",
        "service_authorization.create": "service access given", "service_authorization.update": "service access changed",
        "logging.create": "logging endpoint added, which may send logs elsewhere", "logging.update": "logging endpoint changed",
        "acl.delete": "ACL deleted", "waf.disable": "legacy WAF turned off", "ngwaf.workspace.update": "Next-Gen WAF workspace changed, such as its mode",
        "ngwaf.rule.delete": "Next-Gen WAF rule deleted", "ngwaf.virtual_patch.update": "Next-Gen WAF virtual patch changed",
        "ngwaf.agent_key.create": "Next-Gen WAF agent key made", "tls.private_key.create": "TLS private key uploaded",
        "service.delete": "service deleted", "service.move": "service moved to another account", "service.purge_all": "everything purged from a service",
    ]

    /// The most pages of the event log one check reads.
    static let watchPages = 4

    struct Found {
        let id: String, time: Date, line: String, record: Resource
    }

    /// What there is from `since` on, newest first, each feed read on its own; only when neither answers does it fail.
    static func found(since: Date, on service: ServiceClient) async throws -> (found: [Found], failures: [UnreadFeed]) {
        let now = Date()
        let (found, failures) = try await ServiceAlert.eachFeed([
            ("Event log", {
                let listing = try await events(service, since: since, until: now, limit: ReadLimit.unlimited, pages: watchPages, partial: false)
                let risky = listing.items.filter { highRisk[$0.field("event_type") ?? ""] != nil }
                let logins = risky.isEmpty ? [:] : await logins(service)
                var found = risky.compactMap { event -> Found? in
                    guard let id = event.id, let time = event.date("created_at") else { return nil }
                    return Found(id: "event:" + id, time: time, line: "\(highRisk[event.field("event_type")!]!): " + eventLine(event, logins: logins), record: event)
                }
                // The oldest read is where an incomplete read stopped, so what came before it waits for the next check.
                if listing.more, let oldest = listing.items.compactMap({ $0.date("created_at") }).min() {
                    found.append(Found(id: "event-log-more:\(iso(oldest))", time: oldest, line: "The event log had more than \(watchPages) pages since \(iso(since)): read event-log for what came before \(iso(oldest)).", record: Resource(.none)))
                }
                return found
            }),
            ("DDoS attacks", {
                let listing = try await read(ddosNeed) {
                    try await list(service, ["ddos-protection", "v1", "events"], query: ["from": iso(since), "to": iso(now)], paging: .cursor, pages: watchPages, partial: false)
                }
                return listing.items.compactMap { attack -> Found? in
                    guard let id = attack.id, let time = attack.date("started_at") else { return nil }
                    return Found(id: "ddos:" + id, time: time, line: "DDoS attack: " + attackLine(attack), record: attack)
                }
            }),
        ])
        return (found.sorted { $0.time > $1.time }, failures)
    }

    struct NewSecurityEvents: ServiceTrigger {
        var tool: String { SecurityEvents.name }
        static let unread = UnreadFeeds()

        func check(since: Date, on service: ServiceClient) async throws -> [ServiceAlert] {
            raised(try await Fastly.found(since: since, on: service).found)
        }

        func check(since: Date, on service: ServiceClient, account: UUID) async throws -> [ServiceAlert] {
            let (found, failures) = try await Fastly.found(since: since, on: service)
            return try Self.unread.take(failures, since: since, account: account) + raised(found)
        }

        private func raised(_ found: [Found]) -> [ServiceAlert] {
            Array(found.map { ServiceAlert(id: $0.id, time: $0.time, reference: $0.id) }.prefix(ServiceAlert.most))
        }
    }

    struct SecurityEvents: ServiceOperation {
        struct Input: Decodable, Sendable { let since: String? }
        static let name = "security-events"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "What agents are woken for, newest first: high-risk changes in the event log, such as tokens made, users added or changed, two-factor authentication turned off, logging endpoints added and protections turned off, and DDoS attacks, with what could not be read."
        static let input = JSONSchema.object(["since": .string("The earliest time, in ISO 8601, up to 30 days ago. The last day when left out.")])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let since = try input.since.flatMap { ServiceAlert.time(try ServiceInput.time($0)) } ?? Date().addingTimeInterval(-86_400)
            guard since <= Date(), since > Date().addingTimeInterval(-30 * 86_400 - 60) else { throw ServiceError.input("Give a time in the last 30 days.") }
            let (found, failures) = try await Fastly.found(since: since, on: service)
            let shown = found.prefix(ReadLimit.most(100))
            var text = found.isEmpty ? "Nothing high-risk since \(Fastly.iso(since))." : "\(Vercel.plural(found.count, "finding")) since \(Fastly.iso(since)):"
            for item in shown { text += "\n- " + item.line }
            if found.count > shown.count { text += "\n… \(found.count - shown.count) more: give everything or a later since." }
            for failure in failures { text += "\n" + failure.line }
            struct Kept: Encodable { let since: String; let total: Int; let findings: [Resource]; let notRead: [String] }
            return try ServiceResult(text: text, structured: Kept(since: Fastly.iso(since), total: found.count, findings: shown.map(\.record), notRead: failures.map(\.line)))
        }
    }
}
