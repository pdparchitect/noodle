// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Jira Cloud: change, incident and access-request tickets over a period, with who moved each one through its workflow
/// and when, their Jira Service Management approvals, and how long they took, as evidence for an audit. Read with an
/// account's email and an API token with scopes, which Atlassian takes only at its API gateway, so each account names
/// its site by Cloud ID. Every request only reads: searches, issues, changelogs and approvals. check-access tries each
/// read once.
///
/// The tool's guide is Incubator/Pion/docs/tools/jira.md. Change it with the setup steps, scopes or operations here.
public enum Jira {
    public static let preset = ToolDefinition(
        id: "382de391-416f-4419-b107-1ee5976f607f", name: "Jira",
        summary: "Change, incident and access-request tickets with their approvals, status history and time to resolve, read-only.",
        defaultInstructions: """
        Use Jira for change, incident and access-request evidence. tickets lists a population by JQL over a period, such \
        as project = CHG AND issuetype = Change, by when tickets were created, resolved or updated, with reporter, \
        assignee, status and time to resolve. status-changes reads who moved each ticket of such a population into each \
        status and when, and flags tickets moved into an approval status by their own reporter or assignee. \
        ticket-history reads one sampled ticket in full: every status and assignee change, by whom and when, and its \
        Jira Service Management approvals with each approver's decision. Record each population and sample as evidence, \
        citing the JQL, the period and the ticket keys. Dates in JQL are in the Jira account's own time zone. Tickets \
        the account may not browse are left out of every result, silently, as Jira does. These tools only read. When a \
        tool is refused, run check-access and tell the champion exactly what it says to change.

        ## Caveats

        - Approvals are Jira Service Management's. One kept another way, such as in a custom field or a comment, shows \
        only as a change to it, or not at all.
        - Jira gives when an approval completed, not when each approver decided.
        - A ticket's history can be cut short by a migration or an import: a missing step is not proof it was skipped.
        - Unless you ask for everything, status-changes reads up to 5,000 changes and ticket-history 1,000 of one \
        ticket. Each says when it stopped short.
        """,
        iconName: "atlassian",
        configuration: .connection(.init(endpointTemplate: "https://api.atlassian.com/ex/jira/{cloudId}",
            fields: [ToolField(key: "cloudId", title: "Cloud ID", placeholder: "1d3c5a7e-2b4f-4c6d-8e0a-9f1b3d5c7e2a", kind: .identifier)],
            tokenHeader: "Authorization", tokenScheme: "Basic",
            composedToken: ComposedToken(first: "Email", second: "API token", format: .basic), adapter: "jira")),
        setup: setup)

    /// Only reading scopes, Atlassian's classic ones: issues, searches and changelogs; the account itself; and service
    /// requests with their approvals.
    static let scopes = ["read:jira-work", "read:jira-user", "read:servicedesk-request"]

    static let setup = [
        "Give Pion an account of its own: a service account, under **Directory › Service accounts** in [Atlassian Administration](https://admin.atlassian.com), with the **User** role on Jira, or else a dedicated user. In Jira, give it the **Browse projects** permission in the projects to audit, through their permission schemes, at `/secure/admin/ViewPermissionSchemes.jspa` after your site's address, or **Project settings › Access** in team-managed projects. For approvals, it also needs to see the service projects' requests. Give it nothing that edits or administers.",
        "Create an API token with scopes for it: for a service account, choose **Create credentials › API token** on its page; for a user, signed in as it, choose **Create API token with scopes** at [id.atlassian.com › Security › API tokens](https://id.atlassian.com/manage-profile/security/api-tokens). Choose Jira and only the scopes \(scopes.map { "`\($0)`" }.joined(separator: ", ")); leave out every write scope. A token without scopes is not accepted.",
        "Enter the account's email and the token here. For the **Cloud ID**, open `https://<your-site>.atlassian.net/_edge/tenant_info` signed in, and copy its `cloudId`. Then ask an agent to run check-access.",
    ]

    public static let adapter = OperationAdapter(operations: [Tickets(), StatusChanges(), TicketHistory(), CheckAccess()])

    /// Where Jira's platform API lives, below the gateway's address for the site.
    static let api = ["rest", "api", "3"]
    /// The fields every ticket is read with.
    static let fields = "summary,issuetype,status,priority,resolution,created,resolutiondate,reporter,assignee,project,labels"

    // MARK: What Jira answers

    struct Named: Codable, Sendable { let name: String? }
    struct Person: Codable, Sendable { let accountId: String?, displayName: String?, emailAddress: String? }
    struct Project: Codable, Sendable { let key: String?, name: String? }
    struct Fields: Decodable, Sendable {
        let summary: String?, issuetype: Named?, status: Named?, priority: Named?, resolution: Named?
        let created: String?, resolutiondate: String?, reporter: Person?, assignee: Person?, project: Project?, labels: [String]?
    }
    struct Issue: Decodable, Sendable { let id: String, key: String, fields: Fields? }
    struct ChangeItem: Decodable, Sendable { let field: String?, fieldId: String?, fromString: String?, toString: String? }
    struct History: Decodable, Sendable { let author: Person?, created: String?, items: [ChangeItem]? }

    /// A ticket as results keep it.
    struct Ticket: Encodable, Sendable {
        let key: String, id: String, type: String?, status: String?, priority: String?, summary: String?, project: String?
        let reporter: String?, reporterId: String?, assignee: String?, assigneeId: String?
        let created: String?, resolved: String?, resolution: String?, hoursToResolve: Double?, labels: [String]

        init(_ issue: Issue) {
            let fields = issue.fields
            key = issue.key; id = issue.id; type = fields?.issuetype?.name; status = fields?.status?.name
            priority = fields?.priority?.name; summary = fields?.summary; project = fields?.project?.key
            reporter = Jira.who(fields?.reporter); reporterId = fields?.reporter?.accountId
            assignee = Jira.who(fields?.assignee); assigneeId = fields?.assignee?.accountId
            created = fields?.created; resolved = fields?.resolutiondate; resolution = fields?.resolution?.name
            hoursToResolve = Jira.date(created).flatMap { start in
                Jira.date(fields?.resolutiondate).map { (($0.timeIntervalSince(start) / 360).rounded() / 10) }
            }
            labels = fields?.labels ?? []
        }

        var line: String {
            "\(key) [\(type ?? "?"), \(status ?? "?")\(resolution.map { " / \($0)" } ?? "")] \(summary ?? "")"
                + " — reported by \(reporter ?? "nobody"), assigned to \(assignee ?? "nobody"), created \(created ?? "?")"
                + (resolved.map { ", resolved \($0)" } ?? "") + (hoursToResolve.map { " (\(Jira.span($0)))" } ?? "")
        }
    }

    /// One field's change, as results keep it.
    struct Change: Encodable, Sendable {
        let at: String?, by: String?, byId: String?, field: String, from: String?, to: String?

        static func all(_ histories: [History]) -> [Change] {
            histories.flatMap { history in
                (history.items ?? []).map { Change(at: history.created, by: Jira.who(history.author), byId: history.author?.accountId,
                                                   field: $0.fieldId ?? $0.field ?? "?", from: $0.fromString, to: $0.toString) }
            }
        }

        var line: String { "\(at ?? "?") \(by ?? "someone"): \(from ?? "none") → \(to ?? "none")" }
    }

    // MARK: Inputs

    /// A day as JQL takes it, such as 2026-01-31.
    static func day(_ value: String) throws -> Date {
        let value = value.trimmingCharacters(in: .whitespaces)
        guard value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil, let date = dayFormat.date(from: value) else {
            throw ServiceError.input("Give days as YYYY-MM-DD, such as 2026-01-31.")
        }
        return date
    }

    static var dayFormat: DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = TimeZone(identifier: "UTC"); format.dateFormat = "yyyy-MM-dd"
        return format
    }

    /// The JQL for `filter` over a period, from `since` through `until`, both days included: 90 days to today when left
    /// out; with the days it settled on. The filter is the person's or bot's own; it can only narrow the search, which the
    /// period always bounds, as its parentheses must balance and so cannot close the group it is wrapped in.
    static func jql(_ filter: String?, by field: String?, since: String?, until: String?) throws -> (jql: String, period: String, since: String, until: String) {
        let field = try ServiceInput.oneOf(field ?? "created", ["created", "resolved", "updated"], "dateField")
        let end = try until.map(day) ?? dayFormat.date(from: dayFormat.string(from: Date()))!
        let start = try since.map(day) ?? end.addingTimeInterval(-90 * 86_400)
        guard start <= end else { throw ServiceError.input("since must not be after until.") }
        let after = end.addingTimeInterval(86_400)
        var clauses = ["\(field) >= \"\(dayFormat.string(from: start))\"", "\(field) < \"\(dayFormat.string(from: after))\""]
        if let filter {
            let filter = try ServiceInput.query(filter, limit: 2_000)
            guard filter.range(of: #"\border\s+by\b"#, options: [.regularExpression, .caseInsensitive]) == nil else {
                throw ServiceError.input("Leave ORDER BY out of jql: results come in order of the date field.")
            }
            guard balanced(filter) else { throw ServiceError.input("The parentheses in jql do not balance outside quotes.") }
            clauses.insert("(\(filter))", at: 0)
        }
        return (clauses.joined(separator: " AND ") + " ORDER BY \(field) ASC",
                "\(field) \(dayFormat.string(from: start)) to \(dayFormat.string(from: end))",
                dayFormat.string(from: start), dayFormat.string(from: end))
    }

    /// Whether every parenthesis outside JQL's quoted strings closes one opened before it, and every one opened is closed.
    static func balanced(_ filter: String) -> Bool {
        var depth = 0, quote: Character?, escaped = false
        for character in filter {
            if let open = quote {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
                if depth < 0 { return false }
            }
        }
        return depth == 0 && quote == nil
    }

    /// An issue key such as CHG-42, or an issue's numeric ID.
    static func key(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespaces).uppercased()
        guard value.range(of: #"^([A-Z][A-Z0-9_]{0,99}-[0-9]{1,12}|[0-9]{1,18})$"#, options: .regularExpression) != nil else {
            throw ServiceError.input("Give the ticket by its key, such as CHG-42, or its numeric ID.")
        }
        return value
    }

    // MARK: Reading

    /// Issues matching `jql`, up to `limit`, following Jira's pages from `token`; and where to go on from, when more match.
    /// Jira's reason for a search it could not run, such as a JQL mistake, comes back as a refusal.
    static func search(_ jql: String, limit: Int, from token: String?, on service: ServiceClient) async throws -> (issues: [Issue], next: String?) {
        struct Page: Decodable { let issues: [Issue]?; let nextPageToken: String?; let isLast: Bool? }
        var issues: [Issue] = [], token = token
        repeat {
            let answer = try await service.exchange(api + ["search", "jql"], query: [
                "jql": jql, "fields": fields, "maxResults": String(min(100, limit - issues.count)), "nextPageToken": token,
            ], returning: [400])
            if answer.response.statusCode == 400 { throw ServiceError.refused(problem(answer.data) ?? "Jira could not run this JQL.") }
            guard let page = try? JSONDecoder().decode(Page.self, from: answer.data) else { throw ServiceError.unreadable }
            issues += page.issues ?? []
            token = page.isLast == true || (page.issues ?? []).isEmpty ? nil : page.nextPageToken
        } while token != nil && issues.count < limit
        return (Array(issues.prefix(limit)), token)
    }

    /// What Jira said was wrong, from its errorMessages and errors.
    static func problem(_ data: Data) -> String? {
        struct Problem: Decodable { let errorMessages: [String]?; let errors: [String: String]? }
        guard let problem = try? JSONDecoder().decode(Problem.self, from: data) else { return nil }
        let said = (problem.errorMessages ?? []) + (problem.errors ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        return said.isEmpty ? nil : String(said.joined(separator: "; ").prefix(300))
    }

    /// A person as results name them: their name, with their email where Jira shows it.
    static func who(_ person: Person?) -> String? {
        guard let person else { return nil }
        let name = [person.displayName, person.emailAddress.map { "<\($0)>" }].compactMap { $0 }.joined(separator: " ")
        return name.isEmpty ? person.accountId : name
    }

    /// A time as Jira gives it, such as 2026-11-03T10:15:00.000+0000.
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let jira = DateFormatter()
        jira.locale = Locale(identifier: "en_US_POSIX"); jira.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return jira.date(from: text) ?? precise.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// A duration in hours, said in hours under two days and in days after.
    static func span(_ hours: Double) -> String {
        func shown(_ value: Double) -> String {
            let tenths = (value * 10).rounded() / 10
            return tenths == tenths.rounded() ? String(Int(tenths)) : String(tenths)
        }
        return hours < 48 ? "\(shown(hours)) h to resolve" : "\(shown(hours / 24)) d to resolve"
    }

    /// The median of the times to resolve, for a population's line.
    static func median(_ hours: [Double]) -> Double? {
        guard !hours.isEmpty else { return nil }
        let sorted = hours.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// Whether a status says the ticket was approved, such as Approved or Approved for release; not Not approved.
    static func approves(_ status: String?) -> Bool {
        status?.lowercased().hasPrefix("approved") == true
    }
}

extension Jira {
    struct Tickets: ServiceOperation {
        struct Input: Decodable, Sendable { let jql: String?, since: String?, until: String?, dateField: String?, limit: Int?, nextPageToken: String? }
        static let name = "tickets"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "A population of tickets by JQL over a period, such as every change created in the audit period, with each one's type, status, reporter, assignee, when created and resolved and the time to resolve, and the median."
        static let input = JSONSchema.object([
            "jql": .string("A JQL filter without ORDER BY, such as project = CHG AND issuetype = Change. Every ticket the account may browse when left out."),
            "since": .string("The first day, YYYY-MM-DD. 90 days before until when left out."),
            "until": .string("The last day, YYYY-MM-DD, included. Today when left out."),
            "dateField": .string("Which date the period is of. created when left out.", oneOf: ["created", "resolved", "updated"]),
            "limit": .integer("How many tickets, at most. 100 when left out.", minimum: 1, maximum: 500),
            "nextPageToken": .string("Where to go on from, from an earlier result that matched more; pass it with that result's jql filter, dateField, since and until."),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 100, maximum: 500, "Ask for between 1 and 500 tickets.")
            let (jql, period, since, until) = try Jira.jql(input.jql, by: input.dateField, since: input.since, until: input.until)
            let found = try await Jira.search(jql, limit: limit, from: try input.nextPageToken.map { try ServiceInput.query($0, limit: 2_000) }, on: service)
            let tickets = found.issues.map(Ticket.init)
            let hours = tickets.compactMap(\.hoursToResolve)
            var text = "\(AccessCheck.count(tickets.count, "ticket", "tickets")) for \(period), by \(jql)"
            text += found.next == nil ? "." : "; more match: pass nextPageToken with the same jql and dateField, since \(since) and until \(until) to go on."
            if let median = Jira.median(hours) { text += " \(hours.count) resolved, median \(Jira.span(median))." }
            if !tickets.isEmpty { text += "\n" + tickets.prefix(50).map(\.line).joined(separator: "\n") }
            if tickets.count > 50 { text += "\n… \(tickets.count - 50) more in the structured result." }
            struct Kept: Encodable { let jql: String, period: String, since: String, until: String, tickets: [Ticket], medianHoursToResolve: Double?, nextPageToken: String? }
            return try ServiceResult(text: text, structured: Kept(jql: jql, period: period, since: since, until: until, tickets: tickets,
                                                                  medianHoursToResolve: Jira.median(hours), nextPageToken: found.next))
        }
    }

    struct StatusChanges: ServiceOperation {
        struct Input: Decodable, Sendable { let jql: String?, since: String?, until: String?, dateField: String?, limit: Int? }
        static let name = "status-changes"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "For a population of tickets by JQL over a period, who moved each one into each status and when, and who it was assigned to; flags a ticket moved into an approved status by its own reporter or assignee."
        static let input = JSONSchema.object([
            "jql": .string("A JQL filter without ORDER BY, such as project = CHG AND issuetype = Change."),
            "since": .string("The first day, YYYY-MM-DD. 90 days before until when left out."),
            "until": .string("The last day, YYYY-MM-DD, included. Today when left out."),
            "dateField": .string("Which date the period is of. created when left out.", oneOf: ["created", "resolved", "updated"]),
            "limit": .integer("How many tickets, at most. 50 when left out.", minimum: 1, maximum: 100),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 50, maximum: 100, "Ask for between 1 and 100 tickets.")
            let (jql, period, _, _) = try Jira.jql(input.jql, by: input.dateField, since: input.since, until: input.until)
            let found = try await Jira.search(jql, limit: limit, from: nil, on: service)
            let tickets = found.issues.map(Ticket.init)
            // Every ticket's status and assignee changes at once, oldest first, a page of up to 1,000 at a time.
            struct Body: Encodable { let issueIdsOrKeys: [String]; let fieldIds: [String]; let maxResults: Int; let nextPageToken: String? }
            struct Log: Decodable { let issueId: String?; let changeHistories: [History]? }
            struct Page: Decodable { let issueChangeLogs: [Log]?; let nextPageToken: String? }
            var histories: [String: [History]] = [:], token: String?
            // Jira takes up to 1,000 tickets at a time.
            for start in stride(from: 0, to: tickets.count, by: 1_000) {
                let batch = tickets[start..<min(start + 1_000, tickets.count)].map(\.id)
                var pages = 0
                repeat {
                    let page = try await service.post(Jira.api + ["changelog", "bulkfetch"], body: Body(
                        issueIdsOrKeys: batch, fieldIds: ["status", "assignee"], maxResults: 1_000, nextPageToken: token), as: Page.self)
                    for log in page.issueChangeLogs ?? [] { histories[log.issueId ?? "", default: []] += log.changeHistories ?? [] }
                    token = page.nextPageToken; pages += 1
                } while token != nil && pages < ReadLimit.most(5)
            }
            struct Kept: Encodable { let ticket: Ticket; let changes: [Change]; let approvedByOwnReporterOrAssignee: Bool }
            let kept = tickets.map { ticket in
                let changes = Change.all(histories[ticket.id] ?? [])
                let own = changes.contains { change in
                    change.field == "status" && Jira.approves(change.to) && change.byId != nil
                        && (change.byId == ticket.reporterId || change.byId == ticket.assigneeId)
                }
                return Kept(ticket: ticket, changes: changes, approvedByOwnReporterOrAssignee: own)
            }
            var text = "\(AccessCheck.count(tickets.count, "ticket", "tickets")) for \(period), by \(jql)"
            text += found.next == nil ? "." : "; more match than the limit, so narrow the JQL or the period, or ask for everything."
            if token != nil { text += " Jira had more changes than Pion reads at once: the most recent changes of some tickets may be missing; read them with ticket-history." }
            let flagged = kept.filter(\.approvedByOwnReporterOrAssignee)
            if !flagged.isEmpty { text += " Moved into an approved status by its own reporter or assignee: \(flagged.map(\.ticket.key).joined(separator: ", "))." }
            for item in kept.prefix(30) {
                let steps = item.changes.filter { $0.field == "status" }.map { "→ \($0.to ?? "?") by \($0.by ?? "someone") at \($0.at ?? "?")" }
                text += "\n\(item.ticket.key) (\(item.ticket.status ?? "?"), reported by \(item.ticket.reporter ?? "nobody")): "
                    + (steps.isEmpty ? "no status changes" : steps.joined(separator: "; "))
            }
            if kept.count > 30 { text += "\n… \(kept.count - 30) more in the structured result." }
            struct Result: Encodable { let jql: String, period: String, tickets: [Kept], complete: Bool }
            return try ServiceResult(text: text, structured: Result(jql: jql, period: period, tickets: kept, complete: found.next == nil && token == nil))
        }
    }

    struct TicketHistory: ServiceOperation {
        struct Input: Decodable, Sendable { let key: String }
        static let name = "ticket-history"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "One ticket in full: its details and time to resolve, every status and assignee change with who made it and when, the other fields changed, and its Jira Service Management approvals with each approver's decision."
        static let input = JSONSchema.object(["key": .string("The ticket's key, such as CHG-42.")], required: ["key"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let key = try Jira.key(input.key)
            let ticket = Ticket(try await service.get(Jira.api + ["issue", key], query: ["fields": Jira.fields], as: Issue.self))
            // The whole changelog, oldest first, up to 1,000 entries as a rule.
            struct Page: Decodable { let values: [History]?; let isLast: Bool?; let total: Int? }
            var histories: [History] = [], complete = false
            for _ in 0..<ReadLimit.most(10) {
                let page = try await service.get(Jira.api + ["issue", key, "changelog"], query: ["startAt": String(histories.count), "maxResults": "100"], as: Page.self)
                let values = page.values ?? []
                histories += values
                if values.isEmpty || page.isLast == true || (page.isLast == nil && histories.count >= page.total ?? 0) { complete = true; break }
            }
            let changes = Change.all(histories)
            var lines = [ticket.line]
            let approvals = await Jira.approvals(key, ticket: ticket, on: service)
            lines += approvals.lines
            for (field, title) in [("status", "Status"), ("assignee", "Assignee")] {
                let these = changes.filter { $0.field == field }
                lines.append("\(title) changes: " + (these.isEmpty ? "none" : String(these.count)))
                lines += these.map { "  " + $0.line }
            }
            let others = Dictionary(grouping: changes.filter { $0.field != "status" && $0.field != "assignee" }, by: \.field)
            if !others.isEmpty {
                lines.append("Other changes: " + others.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.count)" }.joined(separator: ", ") + "; each in the structured result.")
            }
            if !complete { lines.append("The changelog runs past 1,000 entries; only the first 1,000 are read: ask for everything to read the rest.") }
            struct Kept: Encodable { let ticket: Ticket; let changes: [Change]; let complete: Bool; let approvals: [Approval]?; let approvalsNote: String? }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: Kept(
                ticket: ticket, changes: changes, complete: complete, approvals: approvals.approvals, approvalsNote: approvals.note))
        }
    }

    /// A Jira Service Management approval, as results keep it.
    struct Approval: Encodable, Sendable {
        struct Decision: Encodable, Sendable { let approver: String?, approverId: String?, decision: String? }
        let name: String?, finalDecision: String?, created: String?, completed: String?, approvers: [Decision]
    }

    /// A ticket's approvals, when it is a service request whose approvals the token may read; otherwise a note why not,
    /// which leaves the rest of its history standing.
    static func approvals(_ key: String, ticket: Ticket, on service: ServiceClient) async -> (approvals: [Approval]?, note: String?, lines: [String]) {
        struct When: Decodable { let iso8601: String? }
        struct Approver: Decodable { let approver: Person?; let approverDecision: String? }
        struct Item: Decodable { let name: String?; let finalDecision: String?; let approvers: [Approver]?; let createdDate: When?; let completedDate: When? }
        struct Page: Decodable { let values: [Item]? }
        do {
            let items = try await service.get(["rest", "servicedeskapi", "request", key, "approval"], query: ["start": "0", "limit": "50"], as: Page.self).values ?? []
            let approvals = items.map { item in
                Approval(name: item.name, finalDecision: item.finalDecision, created: item.createdDate?.iso8601, completed: item.completedDate?.iso8601,
                         approvers: (item.approvers ?? []).map { .init(approver: who($0.approver), approverId: $0.approver?.accountId, decision: $0.approverDecision) })
            }
            guard !approvals.isEmpty else { return (approvals, nil, ["Approvals: none on this request."]) }
            var lines = ["Approvals:"]
            for approval in approvals {
                let decisions = approval.approvers.map { "\($0.approver ?? "?"): \($0.decision ?? "?")" }.joined(separator: ", ")
                lines.append("  \(approval.name ?? "Approval"): \(approval.finalDecision ?? "?") (\(decisions)), asked \(approval.created ?? "?")"
                             + (approval.completed.map { ", completed \($0)" } ?? ""))
                let own = approval.approvers.filter { $0.decision == "approved" && $0.approverId != nil
                    && ($0.approverId == ticket.reporterId || $0.approverId == ticket.assigneeId) }
                if !own.isEmpty { lines.append("  Approved by its own reporter or assignee: \(own.compactMap(\.approver).joined(separator: ", ")).") }
            }
            return (approvals, nil, lines)
        } catch {
            let note: String = switch error {
            case ServiceError.notFound: "No Jira Service Management approvals: \(key) is not a service request, or the site has no Jira Service Management."
            case ServiceError.rejected, ServiceError.forbidden:
                "Its Jira Service Management approvals could not be read: the token may lack read:servicedesk-request, or the account may not see this service project's requests. Run check-access."
            default: "Its Jira Service Management approvals could not be read: \(error.localizedDescription)"
            }
            return (nil, note, [note])
        }
    }
}

extension Jira {
    static let fixes = AccessCheck.Fixes(
        rejected: "Atlassian did not accept the email and API token: the token is wrong, expired or revoked; the email is not the token's own account; the token has no scopes, which the API gateway refuses; or it lacks the scope this read needs, which Atlassian also answers this way. Create an API token with scopes, \(scopes.joined(separator: ", ")), and enter the email and token again in Settings › Tools.",
        forbidden: "the account may not read this: give it the Browse projects permission in the projects to audit, through their permission schemes.",
        rateLimited: "Atlassian is rate limiting this account: wait before trying again.",
        notFound: "Atlassian found no Jira at this Cloud ID: open https://<your-site>.atlassian.net/_edge/tenant_info and enter its cloudId in Settings › Tools.")

    /// Permissions that administer Jira, none of which these tools need.
    static let administering = ["ADMINISTER": "Administer Jira", "ADMINISTER_PROJECTS": "Administer projects"]
    /// Permissions that change tickets. Jira reports one held when the account would hold it on any ticket, such as Edit
    /// issues granted to every ticket's reporter, so holding one is no sure sign of write access.
    static let editing = ["EDIT_ISSUES": "Edit issues", "TRANSITION_ISSUES": "Transition issues", "DELETE_ISSUES": "Delete issues"]

    /// Tries each read once with harmless input: the account, a search of the last 30 days, one ticket's changelog and
    /// the service desks. Then says which permissions the account holds that change Jira, as Jira reports them.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "Tries each thing this tool reads once, the account, a ticket search, a ticket's changelog and Jira Service Management, and says what works and, for what does not, what to change; and whether the account may change Jira, which these tools never do. It sends only reads."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(Jira.fixes)
            check.note("Site \(try service.setting("cloudId")), reached through Atlassian's API gateway at \(service.base.absoluteString).")
            await check.probe("The account (read:jira-user)") {
                struct Me: Decodable { let displayName: String?; let emailAddress: String?; let accountType: String?; let active: Bool? }
                let me = try await service.get(Jira.api + ["myself"], as: Me.self)
                let kind = me.accountType == "app" ? ", a service account" : me.accountType == "atlassian" ? ", a user" : ""
                return "\(me.displayName ?? "?")\(me.emailAddress.map { " <\($0)>" } ?? "")\(kind)\(me.active == false ? ", deactivated" : "")"
            }
            var found: Issue?
            await check.probe("Ticket search (read:jira-work)") {
                found = try await Jira.search("created >= -30d ORDER BY created DESC", limit: 1, from: nil, on: service).issues.first
                return found.map { "it finds tickets, such as \($0.key)" } ?? "it works, but finds no ticket created in the last 30 days the account may browse"
            }
            if let found {
                await check.probe("Ticket history (read:jira-work)") {
                    struct Page: Decodable { let total: Int? }
                    _ = try await service.get(Jira.api + ["issue", found.key, "changelog"], query: ["startAt": "0", "maxResults": "1"], as: Page.self)
                    return ""
                }
            }
            do {
                struct Page: Decodable { let size: Int?; let isLastPage: Bool? }
                let page = try await service.get(["rest", "servicedeskapi", "servicedesk"], query: ["start": "0", "limit": "1"], as: Page.self)
                check.pass("Jira Service Management (read:servicedesk-request)",
                           page.size == 0 ? "it works, but the account sees no service project, so no approvals" : "the account sees service projects, so approvals can be read")
            } catch ServiceError.notFound {
                check.note("This site has no Jira Service Management, so tickets have no approvals to read.")
            } catch {
                check.fail("Jira Service Management", check.fix(for: error,
                    forbidden: "the account may not see service projects: give it Browse projects in them, or leave approvals out.")
                    + " Without it, ticket-history leaves approvals out.")
            }
            // What the account may change anywhere, as Jira reports it for the whole site.
            struct Held: Decodable { let havePermission: Bool? }
            struct Permissions: Decodable { let permissions: [String: Held]? }
            if let held = try? await service.get(Jira.api + ["mypermissions"], query: [
                "permissions": (["BROWSE_PROJECTS"] + Jira.administering.keys.sorted() + Jira.editing.keys.sorted()).joined(separator: ","),
            ], as: Permissions.self).permissions {
                if held["BROWSE_PROJECTS"]?.havePermission == false {
                    check.fail("Browse projects", "the account may browse no project: give it Browse projects in the projects to audit.")
                }
                func holds(_ names: [String: String]) -> [String] { names.keys.sorted().filter { held[$0]?.havePermission == true }.compactMap { names[$0] } }
                if !holds(Jira.administering).isEmpty {
                    check.note("The account holds \(holds(Jira.administering).joined(separator: ", ")): the token's read scopes keep Pion from using it, but an account with Browse projects alone is enough, so take it away.")
                }
                if !holds(Jira.editing).isEmpty {
                    check.note("Jira reports the account may hold \(holds(Jira.editing).joined(separator: ", ")) somewhere, which includes rights it would have as a ticket's reporter or assignee; the token's read scopes keep Pion from using them.")
                }
            }
            check.note("Atlassian does not say which scopes a token holds: create it with \(Jira.scopes.joined(separator: ", ")) alone.")
            return try check.result()
        }
    }
}
