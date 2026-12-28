// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Opsgenie: an account's alerts and incidents over a period, with who acknowledged and closed each and how soon, one
/// alert's log, its on-call schedules and escalation policies, and its users and teams with their roles, as evidence
/// for an audit. Read with an API key from API key management that holds only Read and Configuration Access, sent as
/// GenieKey to the region's API. Every request only reads. check-access tries each read once.
///
/// Atlassian ends Opsgenie on 15 December 2027 and then retires the configuration reads (users, teams, schedules and
/// escalation policies); it promises only the alert and integration endpoints beyond it. Its successor is Jira Service
/// Management.
///
/// The tool's guide is Incubator/Pion/docs/tools/opsgenie.md. Change it with the setup steps or operations here.
public enum Opsgenie {
    public static let preset = ToolDefinition(
        id: "b6f716ff-9737-4d11-ae4c-3b71eed8d96b", name: "Opsgenie",
        summary: "Alerts and incidents with who acknowledged and closed them and how soon, on-call schedules, escalations, users and teams, read-only. Atlassian ends Opsgenie on 15 December 2027.",
        defaultInstructions: """
        Use Opsgenie for incident response and on-call evidence. alerts lists the alerts created in a period, with \
        priority, who acknowledged and closed each and how long that took, and names those never acknowledged; \
        alert-log reads one sampled alert's log: every notification, acknowledgement, escalation and close, by whom \
        and when; incidents lists incidents created in a period with priority and status; on-call reads the \
        schedules with their rotations and who is on call now, and the escalation policies; users lists users with \
        their role and whether they are blocked or unverified; teams lists teams with their members and team roles. \
        Record each population with its period and how many Opsgenie counted, and cite alert and incident numbers. \
        Atlassian ends Opsgenie on 15 December 2027: say so where evidence depends on it, and suggest Jira Service \
        Management. These tools only read. When a tool is refused, run check-access and tell the champion exactly \
        what it says to change.

        ## Caveats

        - Opsgenie gives no last sign-in, so users cannot show who has stopped using it.
        - An alert acknowledged or closed by a rule or an integration names that instead of a person.
        - Rotations and escalation rules name people by ID only: on-call names who is on call now.
        """,
        iconName: "atlassian",
        configuration: .connection(.init(endpointTemplate: "https://{region}",
            fields: [ToolField(key: "region", title: "Region", placeholder: "api.opsgenie.com", kind: .choice([
                .init(value: "api.opsgenie.com", title: "United States"), .init(value: "api.eu.opsgenie.com", title: "European Union")]))],
            tokenHeader: "Authorization", tokenScheme: "GenieKey", adapter: "opsgenie")),
        setup: setup)

    static let setup = [
        "In Opsgenie, signed in as the account owner or an admin, open **Settings › App settings › API key management**, at `/settings/api-key-management` after your Opsgenie address, such as `https://kestrel.app.opsgenie.com/settings/api-key-management`, and choose **Add new API key**. Name it Pion.",
        "Tick only **Read**, which reads alerts and incidents, and **Configuration Access**, which lets it read users, teams, schedules and escalation policies. Leave **Create/Update** and **Delete** unticked, so the key can never change Opsgenie. Save it and copy the key.",
        "Choose the region your account is in: **European Union** if you open Opsgenie at an address ending `app.eu.opsgenie.com`, otherwise **United States**. Enter the key here. Then ask an agent to run check-access.",
        "Atlassian ends Opsgenie on 15 December 2027, and its configuration reads (users, teams, schedules and escalation policies) are retired then; it promises only the alert and integration endpoints beyond it. Plan the move to Jira Service Management, and Pion's Jira tool, before that date.",
    ]

    public static let adapter = OperationAdapter(operations: [Alerts(), AlertLog(), Incidents(), OnCall(), Users(), Teams(), CheckAccess()])

    static let endOfSupport = "Atlassian ends Opsgenie on 15 December 2027, and retires the configuration reads (users, teams, schedules and escalation policies) then; it promises only the alert and integration endpoints beyond it. Plan the move to Jira Service Management before that date."

    static let fixes = AccessCheck.Fixes(
        rejected: "Opsgenie did not accept the key: it is wrong or was deleted, or it belongs to an account in the other region. Check the region, or make a new key in Settings › App settings › API key management and enter it again in Settings › Tools.",
        forbidden: "the key may not read this: give it Read and Configuration Access in Settings › App settings › API key management.",
        rateLimited: "Opsgenie is rate limiting this account's API requests: wait before trying again.")

    static let alertsForbidden = "the key may not read alerts: make a key with Read in Settings › App settings › API key management."
    static let configurationForbidden = "the key may not read Opsgenie's configuration (users, teams, schedules and escalation policies): make a key with Configuration Access as well as Read in Settings › App settings › API key management."
    static let noIncidents = "Opsgenie's plan for this account does not include incidents, so there are none to read."

    // MARK: Answers

    /// Every answer carries what was asked for in data.
    struct Envelope<Content: Decodable>: Decodable { let data: Content? }
    struct Paging: Decodable { let next: String? }

    struct Alert: Codable, Sendable {
        struct Integration: Codable, Sendable { let name: String?, type: String? }
        /// Milliseconds from the alert's creation to its acknowledgement and close, and by whom.
        struct Report: Codable, Sendable { let ackTime: Int?, closeTime: Int?, acknowledgedBy: String?, closedBy: String? }
        let id: String
        let tinyId: String?, message: String?, status: String?, acknowledged: Bool?, priority: String?, owner: String?, source: String?
        let createdAt: String?, updatedAt: String?, count: Int?, tags: [String]?
        let integration: Integration?
        let report: Report?
        /// Only the alert read alone has one.
        let description: String?
    }

    struct Incident: Codable, Sendable {
        struct Responder: Codable, Sendable { let type: String, id: String }
        let id: String
        let tinyId: String?, message: String?, status: String?, priority: String?, owner: String?, ownerTeam: String?
        let createdAt: String?, updatedAt: String?, tags: [String]?, responders: [Responder]?
    }

    struct TeamMeta: Codable, Sendable { let id: String?, name: String? }
    struct Recipient: Codable, Sendable { let type: String?, id: String? }

    // MARK: Checked values

    static func utc(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = format
        return formatter
    }

    /// A day as YYYY-MM-DD, in UTC.
    static func day(_ value: String, _ name: String) throws -> Date {
        let formatter = utc("yyyy-MM-dd"), value = value.trimmingCharacters(in: .whitespaces)
        guard value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil, let date = formatter.date(from: value),
              formatter.string(from: date) == value else { throw ServiceError.input("Give \(name) as a day, such as 2026-11-01.") }
        return date
    }

    /// The period from `from` through the whole of `to`, `days` before today through today when left out, as the days
    /// it names and the search Opsgenie takes for it, in milliseconds as its search syntax says.
    static func period(_ from: String?, _ to: String?, days: Int) throws -> (from: String, to: String, query: String) {
        let formatter = utc("yyyy-MM-dd")
        let end = try day(to ?? formatter.string(from: Date()), "to")
        let start = try from.map { try day($0, "from") } ?? end.addingTimeInterval(-Double(days) * 86_400)
        guard start <= end else { throw ServiceError.input("from must be on or before to.") }
        guard end.timeIntervalSince(start) <= 366 * 86_400 else { throw ServiceError.input("Give a period of a year at most.") }
        let first = Int64(start.timeIntervalSince1970 * 1000), last = Int64(end.timeIntervalSince1970 * 1000) + 86_399_999
        return (formatter.string(from: start), formatter.string(from: end), "createdAt >= \(first) AND createdAt <= \(last)")
    }

    static func paging(_ limit: Int?, _ offset: Int?, most: Int = 100) throws -> (limit: Int, offset: Int) {
        let limit = try ReadLimit.listed(limit, most, maximum: most, "Ask for between 1 and \(most) at a time."), offset = offset ?? 0
        guard (0...20_000).contains(offset) else { throw ServiceError.input("Give an offset between 0 and 20000.") }
        return (limit, offset)
    }

    /// Up to `limit` items from `offset`, 100 at a time. Opsgenie gives nothing past the 20,000th.
    static func pages<Item>(_ limit: Int, _ offset: Int, _ read: (_ query: [String: String?]) async throws -> [Item]) async throws -> [Item] {
        try await ReadLimit.pages(min(limit, max(1, 20_000 - offset)), size: 100) { size, skipped in
            try await read(["limit": String(size), "offset": offset + skipped > 0 ? String(offset + skipped) : nil])
        }
    }

    /// A priority from P1, the most urgent, to P5.
    static func priority(_ value: String) throws -> String {
        try ServiceInput.oneOf(value.trimmingCharacters(in: .whitespaces).uppercased(), ["P1", "P2", "P3", "P4", "P5"], "priority")
    }

    /// How long a number of milliseconds is, to the minute.
    static func lasted(_ milliseconds: Int?) -> String? {
        guard let milliseconds, milliseconds >= 0 else { return nil }
        let minutes = Int((Double(milliseconds) / 60_000).rounded())
        switch minutes {
        case 0: return "under a minute"
        case ..<60: return "\(minutes) min"
        case ..<2_880: return "\(minutes / 60) h \(minutes % 60) min"
        default: return "\(minutes / 1_440) d \(minutes % 1_440 / 60) h"
        }
    }

    /// Runs one read, with a refusal said as what to change.
    static func read<Answer>(_ what: String, forbidden: String, _ body: () async throws -> Answer) async throws -> Answer {
        do { return try await body() } catch {
            func said(_ reason: String?) -> String { reason.map { " (it said: \($0))" } ?? "" }
            switch error {
            case ServiceError.rejected(let reason): throw ServiceError.input("Opsgenie refused \(what)\(said(reason)): \(fixes.rejected)")
            case ServiceError.forbidden(let reason):
                throw ServiceError.input("Opsgenie refused \(what)\(said(reason)): \(forbidden) Running check-access shows what the key reaches.")
            case ServiceError.status(402, let reason): throw ServiceError.input("Opsgenie refused \(what)\(said(reason)): \(noIncidents)")
            default: throw error
            }
        }
    }

    /// What a page showed, and how to ask for more.
    static func shown(_ count: Int, offset: Int, total: Int?, more: Bool, _ noun: String) -> String {
        guard count > 0 else { return "" }
        let last = offset + count
        if last >= 20_000, total ?? Int.max > last {
            return "\nShowing \(offset + 1)–\(last)\(total.map { " of \($0)" } ?? "") \(noun); Opsgenie gives nothing past the 20,000th: narrow the period for the rest."
        }
        if let total { return last < total ? "\nShowing \(offset + 1)–\(last) of \(total) \(noun); ask again with offset \(last) for more." : "" }
        return more ? "\nShowing \(offset + 1)–\(last); there are more: ask again with offset \(last)." : ""
    }
}

extension Opsgenie {
    struct Alerts: ServiceOperation {
        struct Input: Decodable, Sendable { let from: String?, to: String?, limit: Int?, offset: Int? }
        static let name = "alerts"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "Alerts created in a period, oldest first, with priority, status, owner and source, who acknowledged and closed each and how long after it was created; counts them, and names those never acknowledged."
        static let input = JSONSchema.object([
            "from": .string("The first day, such as 2026-11-01. 30 days before to when left out."),
            "to": .string("The last day, included. Today when left out."),
            "limit": .integer("How many alerts, at most. 100 when left out.", minimum: 1, maximum: 100),
            "offset": .integer("How many to skip, to read the next page.", minimum: 0, maximum: 20_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let period = try Opsgenie.period(input.from, input.to, days: 30)
            let (limit, offset) = try Opsgenie.paging(input.limit, input.offset)
            struct Count: Decodable { let count: Int? }
            let total = try await Opsgenie.read("alerts", forbidden: Opsgenie.alertsForbidden) {
                try await service.get(["v2", "alerts", "count"], query: ["query": period.query], as: Envelope<Count>.self).data?.count
            }
            let alerts = try await Opsgenie.read("alerts", forbidden: Opsgenie.alertsForbidden) {
                try await Opsgenie.pages(limit, offset) { page in
                    try await service.get(["v2", "alerts"], query: page.merging(["query": period.query, "sort": "createdAt", "order": "asc"]) { $1 },
                                          as: Envelope<[Alert]>.self).data ?? []
                }
            }
            let unacknowledged = alerts.filter { $0.report?.ackTime == nil && $0.acknowledged != true }.map { "#" + ($0.tinyId ?? $0.id) }
            let open = alerts.filter { $0.status == "open" }.count
            var text = "\(AccessCheck.count(total ?? alerts.count, "alert", "alerts")) created \(period.from) to \(period.to)"
            let priorities = Dictionary(grouping: alerts) { $0.priority ?? "?" }.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.count)" }
            text += alerts.isEmpty ? "." : " (\(priorities.joined(separator: ", ")) shown)."
            if open > 0 { text += " \(open) shown still open." }
            let whole = offset == 0 && alerts.count == (total ?? alerts.count)
            if !unacknowledged.isEmpty { text += (whole ? "\nNever acknowledged: " : "\nNever acknowledged, of those shown: ") + unacknowledged.joined(separator: ", ") + "." }
            for alert in alerts {
                text += "\n#\(alert.tinyId ?? alert.id) [\(alert.priority ?? "?"), \(alert.status ?? "?")] \(alert.message ?? "") — created \(alert.createdAt ?? "?")"
                if let report = alert.report {
                    if let after = Opsgenie.lasted(report.ackTime) { text += ", acknowledged by \(report.acknowledgedBy ?? "?") after \(after)" }
                    if let after = Opsgenie.lasted(report.closeTime) { text += ", closed by \(report.closedBy ?? "?") after \(after)" }
                }
                if let owner = alert.owner, !owner.isEmpty { text += "; owner \(owner)" }
                if let integration = alert.integration?.name { text += "; from \(integration)" }
            }
            text += Opsgenie.shown(alerts.count, offset: offset, total: total, more: alerts.count == limit, "alerts")
            struct Kept: Encodable { let from: String, to: String, total: Int?, offset: Int, unacknowledged: [String], alerts: [Alert] }
            return try ServiceResult(text: text, structured: Kept(from: period.from, to: period.to, total: total, offset: offset,
                                                                  unacknowledged: unacknowledged, alerts: alerts))
        }
    }

    struct AlertLog: ServiceOperation {
        struct Input: Decodable, Sendable { let alert: String, after: String? }
        static let name = "alert-log"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "One alert, by its number or ID, with its priority, status and timings, and its log, oldest first: every notification, acknowledgement, escalation, note and close, by whom and when."
        static let input = JSONSchema.object([
            "alert": .string("The alert's number, such as 1791, or its ID."),
            "after": .string("Where the last page of the log ended, as the result says, to read the next."),
        ], required: ["alert"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var given = input.alert.trimmingCharacters(in: .whitespaces)
            if given.hasPrefix("#") { given.removeFirst() }
            let type: String
            if (1...12).contains(given.count), given.allSatisfy({ $0.isASCII && $0.isNumber }) { type = "tiny" }
            else if (8...100).contains(given.count), given.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) { type = "id" }
            else { throw ServiceError.input("Give the alert by its number, such as 1791, or its ID.") }
            if let after = input.after, !(1...100).contains(after.count) || !after.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) {
                throw ServiceError.input("Give after as the result gave it.")
            }
            let alert: Alert
            do {
                guard let found = try await Opsgenie.read("the alert", forbidden: Opsgenie.alertsForbidden, {
                    try await service.get(["v2", "alerts", given], query: ["identifierType": type], as: Envelope<Alert>.self).data
                }) else { throw ServiceError.notFound }
                alert = found
            } catch ServiceError.notFound {
                return try ServiceResult(text: "Opsgenie has no alert \(type == "tiny" ? "#" : "")\(given).", structured: ["alert": given])
            }
            struct Entry: Codable { let log: String?, type: String?, owner: String?, createdAt: String?, offset: String? }
            struct Logs: Decodable { let data: [Entry]?, paging: Paging? }
            let (entries, next) = try await Opsgenie.read("the alert's log", forbidden: Opsgenie.alertsForbidden) {
                try await ReadLimit.followed(ReadLimit.most(100), size: 100, from: input.after) { _, after -> ([Entry], String?) in
                    let logs = try await service.get(["v2", "alerts", alert.id, "logs"], query: [
                        "limit": "100", "order": "asc", "offset": after, "direction": after == nil ? nil : "next",
                    ], as: Logs.self)
                    let entries = logs.data ?? []
                    return (entries, logs.paging?.next != nil && entries.count == 100 ? entries.last?.offset : nil)
                }
            }
            var text = "#\(alert.tinyId ?? alert.id) [\(alert.priority ?? "?"), \(alert.status ?? "?")] \(alert.message ?? "") — created \(alert.createdAt ?? "?")"
            if let report = alert.report {
                text += Opsgenie.lasted(report.ackTime).map { ", acknowledged by \(report.acknowledgedBy ?? "?") after \($0)" } ?? ", never acknowledged"
                if let after = Opsgenie.lasted(report.closeTime) { text += ", closed by \(report.closedBy ?? "?") after \(after)" }
            }
            text += "."
            if entries.isEmpty { text += "\nNo log entries." }
            for entry in entries {
                text += "\n\(entry.createdAt ?? "?") \(entry.type ?? "?") \(entry.owner.map { "by \($0)" } ?? ""): \(entry.log ?? "")"
            }
            if let next { text += "\nThe log goes on: ask again with after \(next)." }
            struct Kept: Encodable { let alert: Alert, log: [Entry], after: String? }
            return try ServiceResult(text: text, structured: Kept(alert: alert, log: entries, after: next))
        }
    }

    struct Incidents: ServiceOperation {
        struct Input: Decodable, Sendable { let from: String?, to: String?, priority: String?, limit: Int?, offset: Int? }
        static let name = "incidents"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "Incidents created in a period, oldest first, with priority, status, owner team and responders, and when each was created and last updated."
        static let input = JSONSchema.object([
            "from": .string("The first day, such as 2026-01-01. 90 days before to when left out."),
            "to": .string("The last day, included. Today when left out."),
            "priority": .string("Only incidents of this priority or more urgent: P1 is the most urgent.", oneOf: ["P1", "P2", "P3", "P4", "P5"]),
            "limit": .integer("How many incidents, at most. 100 when left out.", minimum: 1, maximum: 100),
            "offset": .integer("How many to skip, to read the next page.", minimum: 0, maximum: 20_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let period = try Opsgenie.period(input.from, input.to, days: 90)
            let (limit, offset) = try Opsgenie.paging(input.limit, input.offset)
            var query = period.query
            if let given = input.priority {
                let most = try Opsgenie.priority(given)
                let levels = ["P1", "P2", "P3", "P4", "P5"].prefix { $0 <= most }
                query += " AND (" + levels.map { "priority: \($0)" }.joined(separator: " OR ") + ")"
            }
            struct Page: Decodable { let data: [Incident]?, paging: Paging? }
            var next: String?
            let incidents = try await Opsgenie.read("incidents", forbidden: Opsgenie.alertsForbidden) {
                try await Opsgenie.pages(limit, offset) { page in
                    let page = try await service.get(["v1", "incidents"], query: page.merging(["query": query, "sort": "createdAt", "order": "asc"]) { $1 },
                                                     as: Page.self)
                    next = page.paging?.next
                    return page.data ?? []
                }
            }
            let open = incidents.filter { $0.status == "open" }.count
            var text = "\(AccessCheck.count(incidents.count, "incident", "incidents")) shown, created \(period.from) to \(period.to)"
            if let priority = input.priority { text += " at \(priority.uppercased()) or more urgent" }
            text += open > 0 ? "; \(open) still open." : "."
            for incident in incidents {
                text += "\n#\(incident.tinyId ?? incident.id) [\(incident.priority ?? "?"), \(incident.status ?? "?")] \(incident.message ?? "") — created \(incident.createdAt ?? "?"), last updated \(incident.updatedAt ?? "?")"
                if let team = incident.ownerTeam, !team.isEmpty { text += "; owner team \(team)" }
                let responders = Dictionary(grouping: incident.responders ?? []) { $0.type }.sorted { $0.key < $1.key }
                if !responders.isEmpty { text += "; responders: " + responders.map { AccessCheck.count($0.value.count, $0.key, $0.key + "s") }.joined(separator: ", ") }
            }
            text += Opsgenie.shown(incidents.count, offset: offset, total: nil, more: next != nil && incidents.count >= min(limit, 20_000 - offset), "incidents")
            struct Kept: Encodable { let from: String, to: String, offset: Int, incidents: [Incident] }
            return try ServiceResult(text: text, structured: Kept(from: period.from, to: period.to, offset: offset, incidents: incidents))
        }
    }

    struct OnCall: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "on-call"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Every on-call schedule with its owner team, rotations and their participants, and who is on call now; and every escalation policy with its rules; names schedules nobody is on call for and rotations with no one in them."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            struct Rotation: Codable { let name: String?, type: String?, length: Int?, startDate: String?, endDate: String?, participants: [Recipient]? }
            struct Schedule: Codable { let id: String?, name: String?, timezone: String?, enabled: Bool?, ownerTeam: TeamMeta?, rotations: [Rotation]? }
            struct Parent: Decodable { let id: String?, name: String? }
            struct Now: Decodable {
                let parent: Parent?, onCallRecipients: [String]?
                enum CodingKeys: String, CodingKey { case parent = "_parent", onCallRecipients }
            }
            struct Delay: Codable { let timeAmount: Int?, timeUnit: String? }
            struct Rule: Codable { let condition: String?, notifyType: String?, delay: Delay?, recipient: Recipient? }
            struct Escalation: Codable { let id: String?, name: String?, ownerTeam: TeamMeta?, rules: [Rule]? }
            let schedules = try await Opsgenie.read("schedules", forbidden: Opsgenie.configurationForbidden) {
                try await service.get(["v2", "schedules"], query: ["expand": "rotation"], as: Envelope<[Schedule]>.self).data ?? []
            }
            let now = try await Opsgenie.read("who is on call", forbidden: Opsgenie.configurationForbidden) {
                try await service.get(["v2", "schedules", "on-calls"], query: ["flat": "true"], as: Envelope<[Now]>.self).data ?? []
            }
            let escalations = try await Opsgenie.read("escalation policies", forbidden: Opsgenie.configurationForbidden) {
                try await service.get(["v2", "escalations"], as: Envelope<[Escalation]>.self).data ?? []
            }
            var onCall: [String: [String]] = [:]
            for entry in now { if let id = entry.parent?.id { onCall[id] = entry.onCallRecipients ?? [] } }
            let names = Dictionary(schedules.compactMap { schedule in schedule.id.map { ($0, schedule.name ?? $0) } }, uniquingKeysWith: { first, _ in first })
            let uncovered = schedules.filter { $0.enabled != false && (onCall[$0.id ?? ""] ?? []).isEmpty }.map { $0.name ?? $0.id ?? "?" }
            var empty: [String] = []
            var text = "\(AccessCheck.count(schedules.count, "schedule", "schedules")), \(AccessCheck.count(escalations.count, "escalation policy", "escalation policies"))."
            if !uncovered.isEmpty { text += "\nNobody on call now: " + uncovered.joined(separator: ", ") + "." }
            for schedule in schedules {
                let name = schedule.name ?? schedule.id ?? "?"
                text += "\n\(name) [\(schedule.enabled == false ? "disabled" : "enabled"), \(schedule.timezone ?? "?")], team \(schedule.ownerTeam?.name ?? "none")"
                text += "; on call now: " + ((onCall[schedule.id ?? ""] ?? []).isEmpty ? "nobody" : (onCall[schedule.id ?? ""] ?? []).joined(separator: ", "))
                for rotation in schedule.rotations ?? [] {
                    let people = rotation.participants ?? []
                    if people.isEmpty { empty.append("\(name) › \(rotation.name ?? "?")") }
                    text += "\n  rotation \(rotation.name ?? "?"): \(rotation.type ?? "?") × \(rotation.length ?? 1), \(AccessCheck.count(people.count, "participant", "participants")), from \(rotation.startDate ?? "?")"
                    if let end = rotation.endDate { text += " to \(end)" }
                }
            }
            if !empty.isEmpty { text += "\nRotations with no one in them: " + empty.joined(separator: ", ") + "." }
            for escalation in escalations {
                text += "\nEscalation \(escalation.name ?? escalation.id ?? "?"), team \(escalation.ownerTeam?.name ?? "none")"
                let rules = escalation.rules ?? []
                text += rules.isEmpty ? ": no rules." : ":"
                for rule in rules {
                    let target = rule.recipient.map { recipient in
                        recipient.type == "schedule" ? "schedule \(names[recipient.id ?? ""] ?? recipient.id ?? "?")" : "\(recipient.type ?? "?") \(recipient.id ?? "")"
                    } ?? "?"
                    text += " \(rule.condition ?? "?") after \(rule.delay?.timeAmount ?? 0) \(rule.delay?.timeUnit ?? "minutes"), notify \(target) (\(rule.notifyType ?? "default"));"
                }
            }
            struct Kept: Encodable { let schedules: [Schedule], onCall: [String: [String]], uncovered: [String], emptyRotations: [String], escalations: [Escalation] }
            return try ServiceResult(text: text, structured: Kept(schedules: schedules, onCall: onCall, uncovered: uncovered, emptyRotations: empty,
                                                                  escalations: escalations))
        }
    }

    struct Users: ServiceOperation {
        struct Input: Decodable, Sendable { let limit: Int?, offset: Int? }
        static let name = "users"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The account's users with their role, when each was added, and whether blocked or unverified; counts them by role and names the owners and admins."
        static let input = JSONSchema.object([
            "limit": .integer("How many users, at most. 100 when left out.", minimum: 1, maximum: 100),
            "offset": .integer("How many to skip, to read the next page.", minimum: 0, maximum: 20_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let (limit, offset) = try Opsgenie.paging(input.limit, input.offset)
            struct Role: Codable { let id: String?, name: String? }
            struct User: Codable { let id: String?, username: String?, fullName: String?, role: Role?, blocked: Bool?, verified: Bool?, createdAt: String? }
            struct Page: Decodable { let data: [User]?, totalCount: Int? }
            var total: Int?
            let users = try await Opsgenie.read("users", forbidden: Opsgenie.configurationForbidden) {
                try await Opsgenie.pages(limit, offset) { page in
                    let page = try await service.get(["v2", "users"], query: page, as: Page.self)
                    total = page.totalCount
                    return page.data ?? []
                }
            }
            let roles = Dictionary(grouping: users) { $0.role?.name ?? "?" }.sorted { $0.key < $1.key }.map { "\($0.value.count) \($0.key)" }
            let privileged = users.filter { ["owner", "admin"].contains($0.role?.name?.lowercased() ?? "") }.map { $0.username ?? $0.id ?? "?" }
            var text = "\(AccessCheck.count(total ?? users.count, "user", "users"))"
            text += users.isEmpty ? "." : " (\(roles.joined(separator: ", ")) shown)."
            let whole = offset == 0 && users.count == (total ?? users.count)
            if !privileged.isEmpty { text += (whole ? "\nOwners and admins: " : "\nOwners and admins shown: ") + privileged.joined(separator: ", ") + "." }
            for user in users {
                text += "\n\(user.username ?? user.id ?? "?") (\(user.fullName ?? "?")): \(user.role?.name ?? "?"), added \(user.createdAt ?? "?")"
                if user.blocked == true { text += "; blocked" }
                if user.verified == false { text += "; not verified" }
            }
            text += Opsgenie.shown(users.count, offset: offset, total: total, more: users.count == limit, "users")
            struct Kept: Encodable { let total: Int?, offset: Int, privileged: [String], users: [User] }
            return try ServiceResult(text: text, structured: Kept(total: total, offset: offset, privileged: privileged, users: users))
        }
    }

    struct Teams: ServiceOperation {
        struct Input: Decodable, Sendable { let limit: Int?, offset: Int? }
        static let name = "teams"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The account's teams, each with its members and their team role; names teams with no admin or no members."
        static let input = JSONSchema.object([
            "limit": .integer("How many teams to read members for, at most. 50 when left out.", minimum: 1, maximum: 50),
            "offset": .integer("How many teams to skip, to read the next ones.", minimum: 0, maximum: 20_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let (limit, offset) = try Opsgenie.paging(input.limit, input.offset, most: 50)
            struct Member: Codable {
                struct Person: Codable { let id: String?, username: String? }
                let user: Person?, role: String?
            }
            struct Team: Codable { let id: String?, name: String?, description: String?, members: [Member]? }
            let all = try await Opsgenie.read("teams", forbidden: Opsgenie.configurationForbidden) {
                try await service.get(["v2", "teams"], as: Envelope<[Team]>.self).data ?? []
            }
            var teams: [Team] = []
            for team in all.dropFirst(offset).prefix(limit) {
                guard let id = team.id else { teams.append(team); continue }
                let full = try await Opsgenie.read("team \(team.name ?? id)", forbidden: Opsgenie.configurationForbidden) {
                    try await service.get(["v2", "teams", id], as: Envelope<Team>.self).data
                }
                teams.append(full ?? team)
            }
            let unmanaged = teams.filter { !($0.members ?? []).contains { $0.role == "admin" } }.map { $0.name ?? $0.id ?? "?" }
            var text = "\(AccessCheck.count(all.count, "team", "teams"))."
            if !unmanaged.isEmpty { text += "\nNo team admin: " + unmanaged.joined(separator: ", ") + "." }
            for team in teams {
                let members = team.members ?? []
                text += "\n\(team.name ?? team.id ?? "?"): " + (members.isEmpty ? "no members" : members.map { "\($0.user?.username ?? $0.user?.id ?? "?") (\($0.role ?? "user"))" }.joined(separator: ", "))
            }
            text += Opsgenie.shown(teams.count, offset: offset, total: all.count, more: false, "teams")
            struct Kept: Encodable { let total: Int, offset: Int, withoutAdmin: [String], teams: [Team] }
            return try ServiceResult(text: text, structured: Kept(total: all.count, offset: offset, withoutAdmin: unmanaged, teams: teams))
        }
    }
}

extension Opsgenie {
    /// Tries each part the tools read once, with one record at most where Opsgenie takes a limit, and says what to change
    /// for what fails; then names the account and its plan, and reminds that Opsgenie ends.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "Tries each read once, alerts, incidents, users, teams, schedules and escalation policies, and says what works and, for what does not, which access to give the key; and names the account and its plan. It sends only reads."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(Opsgenie.fixes)
            check.note("Region \(service.base.host ?? "?").")
            var rejected = false
            let alerts = await check.probe("Alerts", forbidden: Opsgenie.alertsForbidden) {
                do {
                    _ = try await service.get(["v2", "alerts"], query: ["limit": "1"], as: Envelope<[Alert]>.self)
                    return "readable"
                } catch ServiceError.rejected(let reason) {
                    rejected = true
                    throw ServiceError.rejected(reason)
                }
            }
            // The same key is refused everywhere: one line says so.
            guard alerts || !rejected else { return try check.result() }
            await check.probe("Incidents", forbidden: Opsgenie.alertsForbidden) {
                do {
                    let since = Int64(Date().addingTimeInterval(-30 * 86_400).timeIntervalSince1970 * 1000)
                    struct Page: Decodable { let data: [Incident]? }
                    _ = try await service.get(["v1", "incidents"], query: ["query": "createdAt >= \(since)", "limit": "1"], as: Page.self)
                    return "readable"
                } catch ServiceError.status(402, _) { throw ServiceError.input(Opsgenie.noIncidents) }
            }
            await check.probe("Users", forbidden: Opsgenie.configurationForbidden) {
                struct Page: Decodable { let totalCount: Int? }
                let page = try await service.get(["v2", "users"], query: ["limit": "1"], as: Page.self)
                return page.totalCount.map { "Opsgenie counts \($0)" } ?? "readable"
            }
            struct Named: Decodable { let id: String? }
            for (title, path) in [("Teams", ["v2", "teams"]), ("Schedules", ["v2", "schedules"]), ("Escalation policies", ["v2", "escalations"])] {
                await check.probe(title, forbidden: Opsgenie.configurationForbidden) {
                    let found = try await service.get(path, as: Envelope<[Named]>.self).data?.count ?? 0
                    return "\(found) found"
                }
            }
            struct Plan: Decodable { let name: String? }
            struct Account: Decodable { let name: String?, userCount: Int?, plan: Plan? }
            if let account = try? await service.get(["v2", "account"], as: Envelope<Account>.self).data {
                check.note("Account \(account.name ?? "?")" + (account.plan?.name.map { ", on the \($0) plan" } ?? "")
                    + (account.userCount.map { ", with \(AccessCheck.count($0, "user", "users"))" } ?? "") + ".")
            }
            check.note("Opsgenie does not say which rights a key holds: in Settings › App settings › API key management, check that this key has only Read and Configuration Access, and not Create/Update or Delete.")
            check.note(Opsgenie.endOfSupport)
            return try check.result()
        }
    }
}
