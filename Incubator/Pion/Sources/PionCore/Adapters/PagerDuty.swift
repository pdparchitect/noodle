// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// PagerDuty: incidents over a period, how fast each was acknowledged and resolved and by whom, one incident's whole
/// timeline and notes, services with their escalation policies, who is on call, and the account's users and roles, as
/// evidence for an audit. Read with a read-only general access REST API key in the account's service region, which
/// PagerDuty takes only as `Token token=<key>` in Authorization. Every request is a GET. check-access tries each read once.
///
/// The tool's guide is Incubator/Pion/docs/tools/pagerduty.md. Change it with the setup steps or operations here.
public enum PagerDuty {
    public static let preset = ToolDefinition(
        id: "9898b3f1-ff9c-4ad0-aef0-9fdc950bc7e1", name: "PagerDuty",
        summary: "Incidents with their acknowledgement and resolution times and timelines, services and escalation policies, who is on call, and users and roles, read-only.",
        defaultInstructions: """
        Use PagerDuty for incident response and on-call evidence. incidents lists the incidents created in a period, \
        with urgency, status, priority, service, and when and by whom each was resolved, and the median time to resolve. \
        response-times reads, for such a population of up to 100 incidents, when each was first acknowledged and by \
        whom and when it was resolved, and flags incidents resolved without being acknowledged. incident-timeline reads \
        one sampled incident in full: every log entry, who acknowledged, escalated, reassigned and resolved it and when, \
        and its notes. services lists services with their escalation policies, each level's targets and delay, and flags \
        policies with one level only. on-call says who is on call, now or at a time, for each escalation policy and \
        level, and flags policies with nobody on call at the first level. users lists the account's users with their \
        roles, and who administers the account. Record each population and sample as evidence, citing the period and \
        the incident numbers. Times are in UTC. These tools only read. When a tool is refused, run check-access and tell \
        the champion exactly what it says to change.

        ## Caveats

        - response-times reads up to 100 incidents: ask for everything before giving an average for a long period. \
        PagerDuty gives the first 10,000 of a period at most.
        - With a user's token rather than the account's read-only key, only what that user may see is there. \
        check-access says which it is.
        """,
        iconName: "pagerduty",
        configuration: .connection(.init(endpointTemplate: "https://{region}",
            fields: [ToolField(key: "region", title: "Service region", placeholder: "api.pagerduty.com", kind: .choice([
                .init(value: "api.pagerduty.com", title: "United States"), .init(value: "api.eu.pagerduty.com", title: "European Union")]))],
            tokenHeader: "Authorization", tokenScheme: "Token token=", adapter: "pagerduty")),
        setup: setup)

    static let setup = [
        "In PagerDuty, signed in as an Admin, a Global Admin or the Account Owner, open **Integrations › Developer Tools › API Access Keys**, at `/api_keys` after your account's address, such as `https://kestrel.pagerduty.com/api_keys`, or `https://kestrel.eu.pagerduty.com/api_keys` in the EU region. Choose **Create New API Key**.",
        "Describe it as Pion, check **Read-only API Key**, which keeps it to reading, and choose **Create Key**. PagerDuty shows the key only once: copy it.",
        "Enter the key here. Choose the service region the account is in, the European Union when its address ends in `.eu.pagerduty.com`. Then ask an agent to run check-access.",
    ]

    public static let adapter = OperationAdapter(operations: [Incidents(), ResponseTimes(), IncidentTimeline(), Services(), OnCall(), Users(), CheckAccess()])

    /// The version of the API every request asks for, as PagerDuty's reference says to.
    static let accept = "application/vnd.pagerduty+json;version=2"

    // MARK: What PagerDuty answers

    /// Another object, named in its summary.
    struct Ref: Codable, Sendable { let id: String?; let type: String?; let summary: String? }
    struct Priority: Decodable, Sendable { let name: String?; let summary: String? }
    struct Incident: Decodable, Sendable {
        let id: String, incident_number: Int?, title: String?, status: String?, urgency: String?
        let created_at: String?, resolved_at: String?, html_url: String?
        let service: Ref?, escalation_policy: Ref?, priority: Priority?, last_status_change_by: Ref?
    }
    struct Channel: Decodable, Sendable { let type: String? }
    struct Entry: Decodable, Sendable { let type: String?; let created_at: String?; let summary: String?; let agent: Ref?; let channel: Channel?; let note: String? }

    /// An incident as results keep it.
    struct Kept: Encodable, Sendable {
        let id: String, number: Int?, title: String?, status: String?, urgency: String?, priority: String?
        let service: String?, escalationPolicy: String?, created: String?, resolved: String?, resolvedBy: String?
        let hoursToResolve: Double?, link: String?

        init(_ incident: Incident) {
            id = incident.id; number = incident.incident_number; title = incident.title; status = incident.status
            urgency = incident.urgency; priority = incident.priority?.name ?? incident.priority?.summary
            service = incident.service?.summary; escalationPolicy = incident.escalation_policy?.summary
            created = incident.created_at; resolved = incident.resolved_at
            resolvedBy = incident.status == "resolved" ? incident.last_status_change_by?.summary : nil
            hoursToResolve = PagerDuty.between(incident.created_at, incident.resolved_at).map { ($0 / 360).rounded() / 10 }
            link = incident.html_url
        }

        var name: String { number.map { "#\($0)" } ?? id }

        var line: String {
            "\(name) [\(urgency ?? "?"), \(status ?? "?")\(priority.map { ", \($0)" } ?? "")] \(title ?? "")"
                + " — \(service ?? "no service"), created \(created ?? "?")"
                + (resolved.map { ", resolved \($0)" } ?? "") + (resolvedBy.map { " by \($0)" } ?? "")
                + (hoursToResolve.map { " (\(PagerDuty.span($0 * 3_600)))" } ?? "")
        }
    }

    /// One page of a list, under the list's own name, and whether more follow.
    struct Page<Item: Decodable>: Decodable {
        static var list: CodingUserInfoKey { CodingUserInfoKey(rawValue: "list")! }
        struct Name: CodingKey {
            let stringValue: String
            init(stringValue: String) { self.stringValue = stringValue }
            var intValue: Int? { nil }
            init?(intValue: Int) { nil }
        }
        let items: [Item], more: Bool

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Name.self)
            items = try container.decodeIfPresent([Item].self, forKey: Name(stringValue: decoder.userInfo[Self.list] as? String ?? "")) ?? []
            more = try container.decodeIfPresent(Bool.self, forKey: Name(stringValue: "more")) ?? false
        }
    }

    // MARK: Reading

    /// One answer, asking for the API's version.
    static func get<Answer: Decodable>(_ path: [String], query: [String: String?] = [:], on service: ServiceClient,
                                       as answer: Answer.Type = Answer.self) async throws -> Answer {
        let data = try await service.exchange(path, query: query, headers: ["Accept": accept]).data
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw ServiceError.unreadable }
        return answer
    }

    /// Up to `limit` items of the list `name` at `path`, from `offset`, 100 a page; and whether more follow.
    static func list<Item: Decodable>(_ path: [String], _ name: String, query: [String: String?] = [:], repeated: [String: [String]] = [:],
                                      limit: Int, offset: Int = 0, on service: ServiceClient) async throws -> (items: [Item], more: Bool) {
        let decoder = JSONDecoder()
        decoder.userInfo[Page<Item>.list] = name
        var items: [Item] = [], more = true
        // PagerDuty gives nothing past the 10,000th item of a list.
        let limit = min(limit, 10_000 - offset)
        while more && items.count < limit {
            var asked = query
            asked["limit"] = String(min(100, limit - items.count)); asked["offset"] = String(offset + items.count)
            let data = try await service.exchange(path, query: asked, repeated: repeated, headers: ["Accept": accept]).data
            guard let page = try? decoder.decode(Page<Item>.self, from: data) else { throw ServiceError.unreadable }
            items += page.items
            more = page.more && !page.items.isEmpty
        }
        return (Array(items.prefix(limit)), more)
    }

    // MARK: Inputs

    /// The period from `since` through `until`, days in UTC both included: 90 days to today when left out, and at most
    /// 180, as PagerDuty searches incidents over six months at most. As PagerDuty takes it, and as results say it.
    static func period(_ since: String?, _ until: String?) throws -> (since: String, until: String, said: String) {
        let days = ISO8601DateFormatter()
        days.formatOptions = [.withFullDate]
        func day(_ value: String) throws -> Date {
            let value = value.trimmingCharacters(in: .whitespaces)
            guard value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil, let date = days.date(from: value) else {
                throw ServiceError.input("Give days as YYYY-MM-DD, such as 2026-01-31.")
            }
            return date
        }
        let end = try until.map(day) ?? days.date(from: days.string(from: Date()))!
        let start = try since.map(day) ?? end.addingTimeInterval(-89 * 86_400)
        guard start <= end else { throw ServiceError.input("since must not be after until.") }
        guard end.timeIntervalSince(start) < 180 * 86_400 else {
            throw ServiceError.input("Give a period of at most 180 days: PagerDuty searches incidents six months at a time.")
        }
        let time = ISO8601DateFormatter()
        return (time.string(from: start), time.string(from: end.addingTimeInterval(86_400)), "\(days.string(from: start)) to \(days.string(from: end))")
    }

    /// A PagerDuty ID, such as PXPGF42, or for an incident its number too.
    static func id(_ value: String, _ name: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
        guard value.range(of: #"^[A-Z0-9]{1,32}$"#, options: .regularExpression) != nil else {
            throw ServiceError.input("Give the \(name) by its PagerDuty ID, such as PXPGF42.")
        }
        return value
    }

    /// The filters a population takes, as PagerDuty's repeated parameters.
    static func filters(urgency: String?, status: String?, service: String?) throws -> [String: [String]] {
        var repeated: [String: [String]] = [:]
        if let urgency { repeated["urgencies[]"] = [try ServiceInput.oneOf(urgency, ["high", "low"], "urgency")] }
        if let status { repeated["statuses[]"] = [try ServiceInput.oneOf(status, ["triggered", "acknowledged", "resolved"], "status")] }
        if let service { repeated["service_ids[]"] = [try id(service, "service")] }
        return repeated
    }

    /// The incidents created in a period, oldest first.
    static func incidents(_ period: (since: String, until: String, said: String), filters: [String: [String]], limit: Int, offset: Int,
                          on service: ServiceClient) async throws -> (items: [Incident], more: Bool) {
        try await list(["incidents"], "incidents", query: ["since": period.since, "until": period.until, "time_zone": "Etc/UTC",
                                                           "sort_by": "created_at:asc"],
                       repeated: filters, limit: limit, offset: offset, on: service)
    }

    /// How to read the incidents past the first `read`.
    static func goOn(_ read: Int) -> String {
        read <= 9_000 ? "; more match: pass offset \(read) to go on, or ask for everything."
            : "; more match, and PagerDuty gives nothing past the 10,000th: read the rest in shorter periods."
    }

    /// What a population is said to be: its period and filters.
    static func described(_ period: String, _ filters: [String: [String]]) -> String {
        let named = [("urgencies[]", "urgency"), ("statuses[]", "status"), ("service_ids[]", "service")].compactMap { key, title in
            filters[key].map { "\(title) \($0.joined(separator: ", "))" }
        }
        return "created \(period)" + (named.isEmpty ? "" : ", " + named.joined(separator: ", "))
    }

    // MARK: Times

    /// The seconds from one time PagerDuty gives to another, when both are there.
    static func between(_ start: String?, _ end: String?) -> Double? {
        guard let start = ServiceAlert.time(start), let end = ServiceAlert.time(end) else { return nil }
        return end.timeIntervalSince(start)
    }

    /// A duration, in minutes under two hours, hours under two days and days after.
    static func span(_ seconds: Double) -> String {
        func shown(_ value: Double) -> String {
            let tenths = (value * 10).rounded() / 10
            return tenths == tenths.rounded() ? String(Int(tenths)) : String(tenths)
        }
        if seconds < 60 { return "under a minute" }
        if seconds < 7_200 { return "\(Int((seconds / 60).rounded())) min" }
        return seconds < 172_800 ? "\(shown(seconds / 3_600)) h" : "\(shown(seconds / 86_400)) d"
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// Log entries oldest first, however PagerDuty ordered them.
    static func ordered(_ entries: [Entry]) -> [Entry] {
        entries.enumerated().sorted { a, b in
            let first = ServiceAlert.time(a.element.created_at), second = ServiceAlert.time(b.element.created_at)
            guard let first, let second, first != second else { return a.offset < b.offset }
            return first < second
        }.map(\.element)
    }
}

extension PagerDuty {
    struct Incidents: ServiceOperation {
        struct Input: Decodable, Sendable { let since: String?, until: String?, urgency: String?, status: String?, service: String?, limit: Int?, offset: Int? }
        static let name = "incidents"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "The incidents created in a period, such as the audit period, with each one's urgency, status, priority, service and escalation policy, when it was created and resolved and by whom, and the median time to resolve."
        static let input = JSONSchema.object([
            "since": .string("The first day, YYYY-MM-DD, in UTC. 90 days before until when left out."),
            "until": .string("The last day, YYYY-MM-DD, included. Today when left out. At most 180 days after since."),
            "urgency": .string("Only incidents of this urgency.", oneOf: ["high", "low"]),
            "status": .string("Only incidents now in this status.", oneOf: ["triggered", "acknowledged", "resolved"]),
            "service": .string("Only the incidents of this service, by its ID, such as PXPGF42."),
            "limit": .integer("How many incidents, at most. 100 when left out.", minimum: 1, maximum: 500),
            "offset": .integer("How many to skip, from an earlier result that matched more.", minimum: 0, maximum: 9_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 100, maximum: 500, "Ask for between 1 and 500 incidents."), offset = input.offset ?? 0
            guard (0...9_000).contains(offset) else { throw ServiceError.input("Give an offset between 0 and 9000.") }
            let period = try PagerDuty.period(input.since, input.until)
            let filters = try PagerDuty.filters(urgency: input.urgency, status: input.status, service: input.service)
            let found = try await PagerDuty.incidents(period, filters: filters, limit: limit, offset: offset, on: service)
            let incidents = found.items.map(Kept.init)
            let hours = incidents.compactMap(\.hoursToResolve), high = incidents.filter { $0.urgency == "high" }.count
            var text = "\(AccessCheck.count(incidents.count, "incident", "incidents")) \(PagerDuty.described(period.said, filters))"
            text += offset > 0 ? " from \(offset + 1) on" : ""
            text += found.more ? PagerDuty.goOn(offset + incidents.count) : "."
            if !incidents.isEmpty { text += " \(high) high urgency." }
            if let median = PagerDuty.median(hours) { text += " \(hours.count) resolved, median \(PagerDuty.span(median * 3_600)) to resolve." }
            if !incidents.isEmpty { text += "\n" + incidents.prefix(50).map(\.line).joined(separator: "\n") }
            if incidents.count > 50 { text += "\n… \(incidents.count - 50) more in the structured result." }
            struct Result: Encodable { let period: String, incidents: [Kept], medianHoursToResolve: Double?, nextOffset: Int? }
            return try ServiceResult(text: text, structured: Result(period: period.said, incidents: incidents, medianHoursToResolve: PagerDuty.median(hours),
                                                                  nextOffset: found.more && offset + incidents.count <= 9_000 ? offset + incidents.count : nil))
        }
    }

    struct ResponseTimes: ServiceOperation {
        struct Input: Decodable, Sendable { let since: String?, until: String?, urgency: String?, status: String?, service: String?, limit: Int?, offset: Int? }
        static let name = "response-times"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "For the incidents created in a period, up to 100, when each was first acknowledged and by whom, when it was resolved and by whom or by its service, and the medians; flags incidents resolved without being acknowledged."
        static let input = JSONSchema.object([
            "since": .string("The first day, YYYY-MM-DD, in UTC. 90 days before until when left out."),
            "until": .string("The last day, YYYY-MM-DD, included. Today when left out. At most 180 days after since."),
            "urgency": .string("Only incidents of this urgency.", oneOf: ["high", "low"]),
            "status": .string("Only incidents now in this status.", oneOf: ["triggered", "acknowledged", "resolved"]),
            "service": .string("Only the incidents of this service, by its ID, such as PXPGF42."),
            "limit": .integer("How many incidents, at most. 50 when left out.", minimum: 1, maximum: 100),
            "offset": .integer("How many to skip, from an earlier result that matched more.", minimum: 0, maximum: 9_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 50, maximum: 100, "Ask for between 1 and 100 incidents."), offset = input.offset ?? 0
            guard (0...9_000).contains(offset) else { throw ServiceError.input("Give an offset between 0 and 9000.") }
            let period = try PagerDuty.period(input.since, input.until)
            let filters = try PagerDuty.filters(urgency: input.urgency, status: input.status, service: input.service)
            let found = try await PagerDuty.incidents(period, filters: filters, limit: limit, offset: offset, on: service)
            struct Response: Encodable {
                let incident: Kept, acknowledged: String?, acknowledgedBy: String?, minutesToAcknowledge: Double?
                let resolvedAt: String?, resolvedBy: String?, resolvedAutomatically: Bool, minutesToResolve: Double?, complete: Bool
            }
            var responses: [Response] = []
            // Each incident's overview, the log entries that change it, one page of up to 100.
            for incident in found.items {
                let entries: (items: [Entry], more: Bool) = try await PagerDuty.list(["incidents", incident.id, "log_entries"], "log_entries",
                                                       query: ["is_overview": "true", "time_zone": "Etc/UTC"], limit: ReadLimit.most(100), on: service)
                let ordered = PagerDuty.ordered(entries.items)
                let ack = ordered.first { $0.type == "acknowledge_log_entry" }
                let resolve = ordered.last { $0.type == "resolve_log_entry" }
                responses.append(Response(
                    incident: Kept(incident), acknowledged: ack?.created_at, acknowledgedBy: ack?.agent?.summary,
                    minutesToAcknowledge: PagerDuty.between(incident.created_at, ack?.created_at).map { ($0 / 6).rounded() / 10 },
                    resolvedAt: resolve?.created_at ?? incident.resolved_at, resolvedBy: resolve?.agent?.summary,
                    resolvedAutomatically: resolve.map { $0.agent?.type != "user_reference" } ?? false,
                    minutesToResolve: PagerDuty.between(incident.created_at, resolve?.created_at ?? incident.resolved_at).map { ($0 / 6).rounded() / 10 },
                    complete: !entries.more))
            }
            let acks = responses.compactMap(\.minutesToAcknowledge), resolves = responses.compactMap(\.minutesToResolve)
            let unacknowledged = responses.filter { $0.incident.status == "resolved" && $0.acknowledged == nil }
            var text = "\(AccessCheck.count(responses.count, "incident", "incidents")) \(PagerDuty.described(period.said, filters))"
            text += found.more ? PagerDuty.goOn(offset + responses.count) : "."
            if let median = PagerDuty.median(acks) { text += " \(acks.count) acknowledged, median \(PagerDuty.span(median * 60)) to acknowledge." }
            if let median = PagerDuty.median(resolves) { text += " \(resolves.count) resolved, median \(PagerDuty.span(median * 60)) to resolve." }
            if !unacknowledged.isEmpty {
                let automatic = unacknowledged.filter(\.resolvedAutomatically)
                text += " Resolved without being acknowledged: \(unacknowledged.map(\.incident.name).joined(separator: ", "))"
                    + (automatic.isEmpty ? "." : "; of these, resolved by their service or a timeout rather than a person: \(automatic.map(\.incident.name).joined(separator: ", ")).")
            }
            let open = responses.filter { $0.incident.status == "triggered" }
            if !open.isEmpty { text += " Still unacknowledged: \(open.map(\.incident.name).joined(separator: ", "))." }
            for response in responses.prefix(40) {
                text += "\n\(response.incident.name) [\(response.incident.urgency ?? "?")] \(response.incident.title ?? ""): "
                text += response.acknowledged.map { at in
                    "acknowledged \(at) by \(response.acknowledgedBy ?? "someone")" + (response.minutesToAcknowledge.map { " (\(PagerDuty.span($0 * 60)))" } ?? "")
                } ?? "never acknowledged"
                if let at = response.resolvedAt {
                    text += "; resolved \(at)" + (response.resolvedBy.map { " by \($0)" } ?? "") + (response.minutesToResolve.map { " (\(PagerDuty.span($0 * 60)))" } ?? "")
                }
                if !response.complete { text += "; its overview runs past 100 entries, so read it with incident-timeline" }
            }
            if responses.count > 40 { text += "\n… \(responses.count - 40) more in the structured result." }
            struct Result: Encodable {
                let period: String, incidents: [Response], medianMinutesToAcknowledge: Double?, medianMinutesToResolve: Double?
                let resolvedWithoutAcknowledgement: [String], nextOffset: Int?
            }
            return try ServiceResult(text: text, structured: Result(
                period: period.said, incidents: responses, medianMinutesToAcknowledge: PagerDuty.median(acks), medianMinutesToResolve: PagerDuty.median(resolves),
                resolvedWithoutAcknowledgement: unacknowledged.map(\.incident.name), nextOffset: found.more && offset + responses.count <= 9_000 ? offset + responses.count : nil))
        }
    }

    struct IncidentTimeline: ServiceOperation {
        struct Input: Decodable, Sendable { let incident: String }
        static let name = "incident-timeline"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "One incident in full: its details, every log entry of its timeline, who triggered, acknowledged, escalated, reassigned and resolved it and when, and its notes."
        static let input = JSONSchema.object(["incident": .string("The incident's ID, such as Q2KAJR3MZD4BXE, or its number, such as 1042.")], required: ["incident"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let asked = try PagerDuty.id(input.incident, "incident")
            struct Answer: Decodable { let incident: Incident }
            let incident = try await PagerDuty.get(["incidents", asked], on: service, as: Answer.self).incident
            let kept = Kept(incident)
            let found: (items: [Entry], more: Bool) = try await PagerDuty.list(["incidents", incident.id, "log_entries"], "log_entries",
                                                                               query: ["time_zone": "Etc/UTC"], limit: ReadLimit.most(500), on: service)
            struct Note: Decodable { let content: String?; let created_at: String?; let user: Ref? }
            struct Notes: Decodable { let notes: [Note]? }
            let notes = try await PagerDuty.get(["incidents", incident.id, "notes"], on: service, as: Notes.self).notes ?? []
            struct Event: Encodable { let at: String?, type: String?, by: String?, byType: String?, channel: String?, summary: String?, note: String? }
            let events = PagerDuty.ordered(found.items).map {
                Event(at: $0.created_at, type: $0.type, by: $0.agent?.summary, byType: $0.agent?.type, channel: $0.channel?.type, summary: $0.summary, note: $0.note)
            }
            var lines = [kept.line]
            // Notifications are many and say only who was paged: counted, kept in the structured result.
            let shown = events.filter { $0.type != "notify_log_entry" }
            lines.append("Timeline, \(AccessCheck.count(events.count, "entry", "entries"))" + (shown.count < events.count ? ", \(events.count - shown.count) of them notifications, not shown:" : ":"))
            lines += shown.prefix(80).map { event in
                "  \(event.at ?? "?") \(event.summary ?? event.type ?? "?")" + (event.channel.map { " (via \($0))" } ?? "") + (event.note.map { ": \($0)" } ?? "")
            }
            if shown.count > 80 { lines.append("  … \(shown.count - 80) more in the structured result.") }
            if found.more { lines.append("The timeline runs past \(found.items.count) entries, the most read\(ReadLimit.lifted ? "" : "; ask for everything to read the rest").") }
            lines.append("Notes: " + (notes.isEmpty ? "none" : String(notes.count)))
            lines += notes.map { "  \($0.created_at ?? "?") \($0.user?.summary ?? "someone"): \(String(($0.content ?? "").prefix(500)))" }
            struct Said: Encodable { let at: String?, by: String?, content: String? }
            struct Result: Encodable { let incident: Kept, timeline: [Event], notes: [Said], complete: Bool }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: Result(
                incident: kept, timeline: events, notes: notes.map { Said(at: $0.created_at, by: $0.user?.summary, content: $0.content) }, complete: !found.more))
        }
    }
}

extension PagerDuty {
    struct Rule: Decodable, Sendable { let escalation_delay_in_minutes: Int?; let targets: [Ref]? }
    struct Policy: Decodable, Sendable { let id: String; let name: String?; let num_loops: Int?; let escalation_rules: [Rule]? }

    /// A policy's levels in a line, such as L1 Primary (30 min); L2 Ana Silva (30 min).
    static func levels(_ policy: Policy) -> String {
        let rules = policy.escalation_rules ?? []
        guard !rules.isEmpty else { return "no levels" }
        return rules.enumerated().map { index, rule in
            "L\(index + 1) " + (rule.targets ?? []).map { $0.summary ?? $0.id ?? "?" }.joined(separator: ", ")
                + (rule.escalation_delay_in_minutes.map { " (\($0) min)" } ?? "")
        }.joined(separator: "; ") + ((policy.num_loops ?? 0) > 0 ? "; repeats \(policy.num_loops!) times" : "")
    }

    /// Every escalation policy, up to 500.
    static func policies(on service: ServiceClient) async throws -> (items: [Policy], more: Bool) {
        try await list(["escalation_policies"], "escalation_policies", query: ["sort_by": "name"], limit: ReadLimit.most(500), on: service)
    }

    struct Services: ServiceOperation {
        struct Input: Decodable, Sendable { let query: String?, limit: Int? }
        static let name = "services"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The services, each with its status, team and escalation policy, the policy's levels with their targets and delays; flags policies with one level only, and disabled services."
        static let input = JSONSchema.object([
            "query": .string("Only services whose name matches this."),
            "limit": .integer("How many services, at most. 200 when left out.", minimum: 1, maximum: 500),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 200, maximum: 500, "Ask for between 1 and 500 services.")
            let query = try input.query.map { try ServiceInput.query($0, limit: 200) }
            struct Service: Decodable { let id: String; let name: String?; let status: String?; let escalation_policy: Ref?; let teams: [Ref]?; let last_incident_timestamp: String? }
            let services: (items: [Service], more: Bool) = try await PagerDuty.list(["services"], "services", query: [
                "query": query, "sort_by": "name", "time_zone": "Etc/UTC",
            ], limit: limit, on: service)
            let policies = try await PagerDuty.policies(on: service)
            let byID = Dictionary(policies.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            struct Kept: Encodable { let id: String, name: String?, status: String?, teams: [String], lastIncident: String?, escalationPolicy: String?, levels: String? }
            let kept = services.items.map { item in
                Kept(id: item.id, name: item.name, status: item.status, teams: (item.teams ?? []).compactMap(\.summary), lastIncident: item.last_incident_timestamp,
                     escalationPolicy: item.escalation_policy?.summary, levels: item.escalation_policy?.id.flatMap { byID[$0] }.map(PagerDuty.levels))
            }
            let used = Set(services.items.compactMap(\.escalation_policy?.id))
            let single = policies.items.filter { used.contains($0.id) && ($0.escalation_rules ?? []).count <= 1 }
            let disabled = kept.filter { $0.status == "disabled" }, maintenance = kept.filter { $0.status == "maintenance" }
            var text = AccessCheck.count(kept.count, "service", "services")
            if let query { text += " matching \(query)" }
            if services.more { text += ", the first \(limit); more match" }
            text += ", on \(AccessCheck.count(used.count, "escalation policy", "escalation policies"))."
            if !disabled.isEmpty { text += " Disabled: \(disabled.compactMap(\.name).joined(separator: ", "))." }
            if !maintenance.isEmpty { text += " In maintenance: \(maintenance.compactMap(\.name).joined(separator: ", "))." }
            if !single.isEmpty {
                text += " Escalation policies with one level only, so an unacknowledged incident reaches no one else: \(single.compactMap(\.name).joined(separator: ", "))."
            }
            for item in kept.prefix(60) {
                text += "\n\(item.name ?? item.id) [\(item.status ?? "?")]" + (item.teams.isEmpty ? "" : " (\(item.teams.joined(separator: ", ")))")
                    + " → \(item.escalationPolicy ?? "no escalation policy")" + (item.levels.map { ": \($0)" } ?? "")
            }
            if kept.count > 60 { text += "\n… \(kept.count - 60) more in the structured result." }
            if policies.more { text += "\nThe account has more than \(policies.items.count) escalation policies; the levels of some services may be missing." }
            struct Result: Encodable { let services: [Kept], singleLevelPolicies: [String], complete: Bool }
            return try ServiceResult(text: text, structured: Result(services: kept, singleLevelPolicies: single.compactMap(\.name), complete: !services.more && !policies.more))
        }
    }

    struct OnCall: ServiceOperation {
        struct Input: Decodable, Sendable { let at: String? }
        static let name = "on-call"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "Who is on call, now or at a time, for each escalation policy and level, from which schedule and until when; flags escalation policies with nobody on call at the first level."
        static let input = JSONSchema.object([
            "at": .string("The time, in ISO 8601, such as 2026-11-13T02:00:00Z. Now when left out."),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let at = try input.at.map(ServiceInput.time)
            struct Shift: Decodable { let escalation_policy: Ref?; let user: Ref?; let schedule: Ref?; let escalation_level: Int?; let start: String?; let end: String? }
            let shifts: (items: [Shift], more: Bool) = try await PagerDuty.list(["oncalls"], "oncalls", query: [
                "since": at, "until": at, "time_zone": "Etc/UTC",
            ], limit: ReadLimit.most(1_000), on: service)
            let policies = try await PagerDuty.policies(on: service)
            struct Level: Encodable { let level: Int, people: [String] }
            struct Kept: Encodable { let policy: String, id: String?, levels: [Level] }
            let grouped = Dictionary(grouping: shifts.items) { $0.escalation_policy?.id ?? "" }
            let kept = grouped.map { id, items in
                let levels = Dictionary(grouping: items) { $0.escalation_level ?? 0 }.sorted { $0.key < $1.key }.map { level, items in
                    Level(level: level, people: items.map { shift in
                        (shift.user?.summary ?? "?") + " (" + (shift.schedule?.summary ?? "directly") + (shift.end.map { ", until \($0)" } ?? ", permanently") + ")"
                    })
                }
                return Kept(policy: items.first?.escalation_policy?.summary ?? id, id: id.isEmpty ? nil : id, levels: levels)
            }.sorted { $0.policy < $1.policy }
            let covered = Set(shifts.items.filter { $0.escalation_level == 1 }.compactMap(\.escalation_policy?.id))
            let uncovered = shifts.more ? [] : policies.items.filter { !covered.contains($0.id) }
            var text = "On call \(at ?? "now"): \(AccessCheck.count(kept.count, "escalation policy", "escalation policies")) of \(policies.items.count)."
            if !uncovered.isEmpty { text += " Nobody on call at the first level of: \(uncovered.compactMap(\.name).joined(separator: ", "))." }
            for item in kept.prefix(60) {
                text += "\n\(item.policy): " + item.levels.map { "L\($0.level) \($0.people.joined(separator: ", "))" }.joined(separator: "; ")
            }
            if kept.count > 60 { text += "\n… \(kept.count - 60) more in the structured result." }
            if shifts.more { text += "\nMore than \(shifts.items.count) on-call entries: some policies are left out, and none is flagged\(ReadLimit.lifted ? "" : "; ask for everything to read the rest")." }
            struct Result: Encodable { let at: String?, policies: [Kept], nobodyAtFirstLevel: [String], complete: Bool }
            return try ServiceResult(text: text, structured: Result(at: at, policies: kept, nobodyAtFirstLevel: uncovered.compactMap(\.name),
                                                                  complete: !shifts.more && !policies.more))
        }
    }

    /// PagerDuty's base roles by the names its API gives them.
    static let roles = ["owner": "Account Owner", "admin": "Global Admin", "user": "Manager", "limited_user": "Responder", "observer": "Observer",
                        "restricted_access": "Restricted Access", "read_only_user": "Full Stakeholder", "read_only_limited_user": "Limited Stakeholder"]

    struct Users: ServiceOperation {
        struct Input: Decodable, Sendable { let role: String?, query: String?, limit: Int? }
        static let name = "users"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The account's users, with each one's base role, email, job title and teams, counts by role, who administers the account, and invitations not yet accepted."
        static let input = JSONSchema.object([
            "role": .string("Only users with this base role, as the API names it: owner is Account Owner, admin Global Admin, user Manager, limited_user Responder.",
                            oneOf: ["owner", "admin", "user", "limited_user", "observer", "restricted_access", "read_only_user", "read_only_limited_user"]),
            "query": .string("Only users whose name matches this."),
            "limit": .integer("How many users to read, at most. 1000 when left out.", minimum: 1, maximum: 2_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 1_000, maximum: 2_000, "Ask for between 1 and 2000 users.")
            let role = try input.role.map { try ServiceInput.oneOf($0, PagerDuty.roles.keys.sorted(), "role") }
            let query = try input.query.map { try ServiceInput.query($0, limit: 200) }
            struct User: Decodable { let id: String; let name: String?; let email: String?; let role: String?; let job_title: String?; let invitation_sent: Bool?; let teams: [Ref]? }
            let found: (items: [User], more: Bool) = try await PagerDuty.list(["users"], "users", query: ["query": query], limit: limit, on: service)
            struct Kept: Encodable { let id: String, name: String?, email: String?, role: String?, roleName: String?, jobTitle: String?, invitationPending: Bool, teams: [String] }
            let all = found.items.map { user in
                Kept(id: user.id, name: user.name, email: user.email, role: user.role, roleName: user.role.flatMap { PagerDuty.roles[$0] }, jobTitle: user.job_title,
                     invitationPending: user.invitation_sent == true, teams: (user.teams ?? []).compactMap(\.summary))
            }
            let kept = role.map { role in all.filter { $0.role == role } } ?? all
            let grouped: [String: [Kept]] = Dictionary(grouping: all) { $0.roleName ?? $0.role ?? "no role" }
            let counts: [(role: String, users: Int)] = grouped.map { (role: $0.key, users: $0.value.count) }
                .sorted { $0.users != $1.users ? $0.users > $1.users : $0.role < $1.role }
            let admins = all.filter { $0.role == "owner" || $0.role == "admin" }
            let pending = kept.filter(\.invitationPending)
            func who(_ user: Kept) -> String { (user.name ?? user.id) + (user.email.map { " <\($0)>" } ?? "") }
            var text = AccessCheck.count(all.count, "user", "users")
            if let query { text += " matching \(query)" }
            if found.more { text += ", the first \(limit); more exist" }
            text += ": " + counts.map { "\($0.users) \($0.role)" }.joined(separator: ", ") + "."
            text += " Account Owner and Global Admins: " + (admins.isEmpty ? "none read." : admins.map(who).joined(separator: ", ") + ".")
            if !pending.isEmpty { text += " Invitations not yet accepted: \(pending.map(who).joined(separator: ", "))." }
            if let role { text += "\n\(AccessCheck.count(kept.count, "user", "users")) with the \(PagerDuty.roles[role] ?? role) role:" }
            for user in kept.prefix(100) {
                text += "\n\(who(user)) — \(user.roleName ?? user.role ?? "no role")" + (user.jobTitle.map { ", \($0)" } ?? "")
                    + (user.teams.isEmpty ? "" : ", teams \(user.teams.joined(separator: ", "))")
            }
            if kept.count > 100 { text += "\n… \(kept.count - 100) more in the structured result." }
            struct Count: Encodable { let role: String, users: Int }
            struct Result: Encodable { let users: [Kept], counts: [Count], admins: [String], complete: Bool }
            return try ServiceResult(text: text, structured: Result(users: kept, counts: counts.map { Count(role: $0.role, users: $0.users) },
                                                                  admins: admins.map(who), complete: !found.more))
        }
    }
}

extension PagerDuty {
    static let fixes = AccessCheck.Fixes(
        rejected: "PagerDuty did not accept the key: it is wrong, disabled or removed, or belongs to the account of the other service region. Enter it again in Settings › Tools, and check the service region.",
        forbidden: "the key may not read this: a user's token reads only what that user may. Use a general access key created with Read-only API Key checked, which reads the whole account.",
        rateLimited: "PagerDuty is rate limiting this key: wait a minute before trying again.")

    /// Tries each read once with harmless input: a page of one of each list, and one incident's timeline. Then says
    /// whose key it is: an account's general access key, or a user's token, whose user's role says what it may change.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "Tries each thing this tool reads once, incidents, an incident's timeline, services, escalation policies, on-call and users, and says what works and, for what does not, what to change; and whether the key could change PagerDuty, which these tools never do. It sends only reads."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(PagerDuty.fixes)
            check.note("PagerDuty's \(service.base.host == "api.eu.pagerduty.com" ? "EU" : "US") service region, at \(service.base.absoluteString).")
            var incident: Incident?
            guard await check.probe("Incidents", { () async throws -> String in
                let time = ISO8601DateFormatter()
                incident = try await PagerDuty.list(["incidents"], "incidents", query: [
                    "since": time.string(from: Date().addingTimeInterval(-30 * 86_400)), "until": time.string(from: Date()), "time_zone": "Etc/UTC",
                ], limit: 1, on: service).items.first
                return incident.map { "it finds incidents, such as \(Kept($0).name)" } ?? "it works, but finds no incident created in the last 30 days"
            }) else { return try check.result() }
            if let incident {
                await check.probe("Incident timelines") {
                    let _: (items: [Entry], more: Bool) = try await PagerDuty.list(["incidents", incident.id, "log_entries"], "log_entries",
                                                                                   query: ["is_overview": "true"], limit: 1, on: service)
                    return ""
                }
            }
            let lists: [(title: String, path: String)] = [("Services", "services"), ("Escalation policies", "escalation_policies"), ("On-call", "oncalls"), ("Users", "users")]
            for part in lists {
                await check.probe(part.title) {
                    struct Item: Decodable {}
                    let found: (items: [Item], more: Bool) = try await PagerDuty.list([part.path], part.path, limit: 1, on: service)
                    return found.items.isEmpty ? "it works, but finds none" : ""
                }
            }
            // A user's token says whose it is; an account's key answers that it has no user.
            struct Me: Decodable { struct User: Decodable { let name: String?; let email: String?; let role: String? }; let user: User? }
            if let answer = try? await service.exchange(["users", "me"], headers: ["Accept": PagerDuty.accept], returning: [400]) {
                if answer.response.statusCode == 200, let me = try? JSONDecoder().decode(Me.self, from: answer.data).user {
                    let role = me.role.flatMap { PagerDuty.roles[$0] } ?? me.role ?? "an unknown role"
                    check.note("The key is the user token of \(me.name ?? "?")\(me.email.map { " <\($0)>" } ?? ""), with the \(role) base role.")
                    check.note("A user's token cannot be made read-only, and may change whatever its user may. A general access key created with Read-only API Key checked is the least that reads all of this.")
                } else {
                    check.note("The key is a general access key of the account. PagerDuty does not say whether it is read-only: make sure Read-only API Key was checked when it was created, at Integrations › Developer Tools › API Access Keys.")
                }
            }
            return try check.result()
        }
    }
}
