// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// ServiceNow: one instance's change requests with their approvals, its incidents, and the active users who no longer
/// sign in, read through the Table API as an integration user of Pion's own, with HTTP Basic authentication. Every
/// read asks for named fields with their stored and shown values, one bounded page at a time, and counts the rest from
/// X-Total-Count. check-access tries each table once and lists the user's roles, where ServiceNow lets it read them.
///
/// The tool's guide is Incubator/Pion/docs/tools/servicenow.md. Change it with the setup steps, roles or operations here.
public enum ServiceNow {
    public static let preset = ToolDefinition(
        id: "a7f16373-5c64-42de-85af-b870e2889955", name: "ServiceNow",
        summary: "A ServiceNow instance's change requests with their approvals, its incidents, and active users who no longer sign in, read-only.",
        defaultInstructions: """
        Use ServiceNow for change and incident evidence. change-requests lists the changes opened or closed in a \
        period, with type, risk, approval, who requested and implemented them, and when, and names normal and \
        emergency changes closed without approval; change-approvals reads one change's approvers, their decisions \
        and when, and names anyone who approved their own change; incidents lists incidents opened in a period with \
        priority and when each was resolved and closed; inactive-users lists active users with no sign-in for a \
        number of days. Record each population with the period and how many ServiceNow counted, so it can be \
        reproduced, and cite change and incident numbers. Silence is not proof: every result says when it showed \
        only part of what ServiceNow counted, and ServiceNow leaves out records the user may not read. These tools \
        only read. When a tool is refused, run check-access and tell the champion exactly what it says to change.

        ## Caveats

        - An approval's date is when its record last changed, so a comment added later moves it: do not give it as when \
        the approver decided.
        - A page can show fewer records than asked for while more remain, as hidden ones are counted: read on from the \
        offset it gives.
        """,
        iconName: "servicenow",
        configuration: .connection(.init(endpointTemplate: "https://{instance}/api/now",
            fields: [ToolField(key: "instance", title: "Instance", placeholder: "kestrel.service-now.com", kind: .host)],
            tokenHeader: "Authorization", tokenScheme: "Basic",
            composedToken: ComposedToken(first: "User ID", second: "Password", format: .basic), adapter: "servicenow")),
        setup: setup)

    static let setup = [
        "In ServiceNow, signed in as an administrator, open `/sys_user.do?sys_id=-1` after your instance's address to make a user for Pion, such as **User ID** `pion.integration`. Set **Identity type** to **Machine** where the form has it, which ticks **Web service access only**; on older releases tick **Web service access only** yourself, so the user can never sign in to the web interface. Set its **Time zone** to **GMT**, so the dates Pion reads and asks for are UTC. Save it, then choose **Set Password** and keep the password.",
        "On the user's **Roles** tab choose **Edit…** and give it only **sn_change_read** and **sn_incident_read**, which read every change request and incident, and **snc_read_only**, which keeps the user read-only whatever else it is given. If those roles are missing, the ITSM Roles plugins are not active: check **System Definition › Plugins** at `/v_plugin_list.do`, or give **itil** instead, which with **snc_read_only** still only reads.",
        "For the instance, give the name you open ServiceNow at, such as `kestrel.service-now.com`. Enter the **User ID** and password here. Then ask an agent to run check-access: it says whether approvals and users' last sign-in are readable too, and what to give where they are not.",
    ]

    public static let adapter = OperationAdapter(operations: [ChangeRequests(), ChangeApprovals(), Incidents(), InactiveUsers(), CheckAccess()])

    // MARK: Reading tables

    /// One field as the Table API gives it with sysparm_display_value=all: the stored value, such as a sys_id, a choice's
    /// code or a date in UTC, and what people see, such as a name or 3 - Moderate.
    struct Field: Decodable, Sendable {
        let display_value: String?
        let value: String?
    }
    typealias Record = [String: Field]

    /// A table the tool reads: the fields it asks for, the dates among them, kept as stored, and what reading it needs.
    struct Table: Sendable {
        let name: String
        let title: String
        let fields: [String]
        let dates: Set<String>
        /// What to give the user when ServiceNow refuses this table.
        let forbidden: String

        /// The record's fields as one line each would show them: dates as stored, in UTC, the rest as people see them.
        func flat(_ record: Record) -> [String: String] {
            var kept: [String: String] = [:]
            for field in fields {
                let value = dates.contains(field) ? record[field]?.value : record[field]?.display_value ?? record[field]?.value
                if let value, !value.isEmpty { kept[field] = value }
            }
            return kept
        }
    }

    static let changes = Table(name: "change_request", title: "Change requests",
        fields: ["sys_id", "number", "short_description", "type", "risk", "approval", "state", "requested_by", "assigned_to",
                 "opened_at", "start_date", "end_date", "work_start", "work_end", "closed_at", "close_code"],
        dates: ["opened_at", "start_date", "end_date", "work_start", "work_end", "closed_at"],
        forbidden: "the user may not read change requests: give it sn_change_read, or itil where the ITSM Roles plugins are not active, with snc_read_only.")
    static let approvals = Table(name: "sysapproval_approver", title: "Approvals",
        fields: ["sys_id", "approver", "state", "sysapproval", "sys_created_on", "sys_updated_on"],
        dates: ["sys_created_on", "sys_updated_on"],
        forbidden: "the user may not read approvals: ServiceNow does not say that sn_change_read reaches them, so give it itil, with snc_read_only, or have an administrator add a read ACL on sysapproval_approver for its role.")
    static let incidents = Table(name: "incident", title: "Incidents",
        fields: ["sys_id", "number", "short_description", "priority", "state", "category", "caller_id", "assigned_to",
                 "assignment_group", "opened_at", "resolved_at", "closed_at", "close_code"],
        dates: ["opened_at", "resolved_at", "closed_at"],
        forbidden: "the user may not read incidents: give it sn_incident_read, or itil where the ITSM Roles plugins are not active, with snc_read_only.")
    static let users = Table(name: "sys_user", title: "Users and their last sign-in",
        fields: ["sys_id", "user_name", "name", "email", "active", "last_login_time", "locked_out", "web_service_access_only", "sys_created_on"],
        dates: ["last_login_time", "sys_created_on"],
        forbidden: "the user may not read users or their last sign-in: have an administrator let its role read sys_user and its last_login_time field, through a read ACL.")
    static let roles = Table(name: "sys_user_has_role", title: "Roles", fields: ["role"], dates: [],
        forbidden: "the user may not read its own roles.")

    /// What ServiceNow said a page holds: the records shown, and how many the query matched, from X-Total-Count.
    struct Page: Sendable {
        let records: [Record]
        let total: Int?
    }

    static let fixes = AccessCheck.Fixes(
        rejected: "ServiceNow did not accept the user ID and password: they are wrong, the password was changed or expired, or the user is locked out or inactive. Set a new password on Pion's user and enter both again in Settings › Tools. An instance that sends every sign-in through single sign-on or multi-factor authentication turns a password down too: leave Pion's web-service-only user out of that.",
        forbidden: "the user may not read this table: give it the roles in Setup Steps.",
        rateLimited: "ServiceNow's rate limit rules are holding this user back: wait before trying again, or ask an administrator to raise the limit for it under System Web Services › REST › Rate Limit Rules, at `/sys_rate_limit_rules_list.do`.",
        notFound: "ServiceNow has no such table at this instance, or the Table API is turned off: check the instance's address, and that the Change or Incident application is active.")

    /// One page of `table`, matching `query`, an encoded query built from checked values only.
    static func fetch(_ table: Table, query: String, limit: Int, offset: Int = 0, on service: ServiceClient) async throws -> Page {
        let (data, response) = try await service.exchange(["table", table.name], query: [
            "sysparm_query": query, "sysparm_fields": table.fields.joined(separator: ","), "sysparm_display_value": "all",
            "sysparm_exclude_reference_link": "true", "sysparm_limit": String(limit), "sysparm_offset": offset > 0 ? String(offset) : nil,
        ])
        struct Answer: Decodable { let result: [Record] }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw ServiceError.unreadable }
        return Page(records: answer.result, total: response.value(forHTTPHeaderField: "X-Total-Count").flatMap { Int($0) })
    }

    /// The most asked for in a page.
    static let largestPage = 1_000

    /// As `fetch`, page after page when `limit` passes one, with a refusal said as what to change.
    static func read(_ table: Table, query: String, limit: Int, offset: Int = 0, on service: ServiceClient) async throws -> Page {
        do {
            var records: [Record] = [], covered = 0
            while true {
                let size = min(largestPage, limit - covered)
                let page = try await fetch(table, query: query, limit: size, offset: offset + covered, on: service)
                records += page.records
                covered += size
                // Read ACLs drop records after ServiceNow pages, so a short page is not the last one.
                guard covered < limit, page.total.map({ offset + covered < $0 }) ?? !page.records.isEmpty else { return Page(records: records, total: page.total) }
            }
        } catch {
            let refusal: (said: String?, fix: String) = switch error {
            case ServiceError.rejected(let reason): (reason, fixes.rejected)
            case ServiceError.forbidden(let reason): (reason, table.forbidden + " Running check-access shows what the user reaches.")
            default: throw error
            }
            let (said, fix) = refusal
            throw ServiceError.input("ServiceNow refused \(table.title.lowercased())\(said.map { " (it said: \($0))" } ?? ""): \(fix)")
        }
    }

    /// What a page of `limit` from `offset` showed of what ServiceNow counted, and how to ask for more. ServiceNow
    /// pages and counts before its read ACLs drop records, so a page covers `limit` rows however few it shows.
    static func shown(_ page: Page, offset: Int, limit: Int, _ noun: String) -> String {
        guard let total = page.total else {
            return page.records.isEmpty || limit == ReadLimit.unlimited ? "" : " ServiceNow gave no count: ask again with offset \(offset + limit) to see whether there are more."
        }
        let end = min(offset + limit, total)
        guard end > offset else { return offset > 0 ? " Nothing from offset \(offset): ServiceNow counts \(total) \(noun)." : "" }
        let hidden = end - offset - page.records.count
        let part = hidden > 0 ? ", \(hidden) of them hidden from the user by ServiceNow's access rules (check-access says which role to give)" : ""
        if end < total { return " Showing \(offset + 1)–\(end) of \(total) \(noun)\(part); ask again with offset \(end) for more." }
        return hidden > 0 ? " Showing \(offset + 1)–\(end) of \(total) \(noun)\(part)." : ""
    }

    // MARK: Checked values

    /// A day as YYYY-MM-DD, in UTC.
    static func day(_ value: String, _ name: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        let value = value.trimmingCharacters(in: .whitespaces)
        guard value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil, let date = formatter.date(from: value),
              formatter.string(from: date) == value else {
            throw ServiceError.input("Give \(name) as a day, such as 2026-11-01.")
        }
        return date
    }

    /// A moment as ServiceNow stores and takes it, in the integration user's time zone, which setup makes UTC.
    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    static func parsed(_ stamp: String?) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return stamp.flatMap(formatter.date)
    }

    /// The period from `from` through the whole of `to`, the last 90 days when left out, as two stamps.
    static func period(_ from: String?, _ to: String?) throws -> (from: String, to: String) {
        let end = try to.map { try day($0, "to") } ?? day(String(stamp(Date()).prefix(10)), "to")
        let start = try from.map { try day($0, "from") } ?? end.addingTimeInterval(-90 * 86_400)
        guard start <= end else { throw ServiceError.input("from must be on or before to.") }
        return (stamp(start), stamp(end.addingTimeInterval(86_399)))
    }

    static func paging(_ limit: Int?, _ offset: Int?, most: Int = 200) throws -> (limit: Int, offset: Int) {
        let limit = try ReadLimit.listed(limit, 100, maximum: most, "Ask for between 1 and \(most) records."), offset = offset ?? 0
        guard (0...100_000).contains(offset) else { throw ServiceError.input("Give an offset between 0 and 100000.") }
        return (limit, offset)
    }

    /// A sys_id as ServiceNow makes them, before it goes into a query.
    static func isSysID(_ value: String?) -> Bool {
        value.map { $0.count == 32 && $0.allSatisfy(\.isHexDigit) } ?? false
    }
}

extension ServiceNow {
    struct ChangeRequests: ServiceOperation {
        struct Input: Decodable, Sendable { let from: String?, to: String?, dates: String?, type: String?, limit: Int?, offset: Int? }
        static let name = "change-requests"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Change requests opened or closed in a period, with type, risk, approval, state, who requested and implemented each, and when it was planned, worked and closed; names normal and emergency changes closed without approval."
        static let input = JSONSchema.object([
            "from": .string("The first day, such as 2026-01-01. 90 days before to when left out."),
            "to": .string("The last day, included. Today when left out."),
            "dates": .string("Which date falls in the period: when changes were opened or closed. closed when left out.", oneOf: ["opened", "closed"]),
            "type": .string("Only this type of change.", oneOf: ["normal", "standard", "emergency"]),
            "limit": .integer("How many changes, at most. 100 when left out.", minimum: 1, maximum: 200),
            "offset": .integer("How many to skip, to read the next page.", minimum: 0, maximum: 100_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let period = try ServiceNow.period(input.from, input.to)
            let (limit, offset) = try ServiceNow.paging(input.limit, input.offset)
            let field = try ServiceInput.oneOf(input.dates ?? "closed", ["opened", "closed"], "dates") + "_at"
            var query = "\(field)>=\(period.from)^\(field)<=\(period.to)"
            if let type = input.type { query += "^type=" + (try ServiceInput.oneOf(type, ["normal", "standard", "emergency"], "type")) }
            let page = try await ServiceNow.read(ServiceNow.changes, query: query + "^ORDERBY\(field)", limit: limit, offset: offset, on: service)
            let changes = page.records.map(ServiceNow.changes.flat)
            // Standard changes are approved in advance, as their template; any other closed, not cancelled (4), without approval is a finding.
            let unapproved = page.records.filter { $0["type"]?.value != "standard" && $0["state"]?.value != "4"
                && $0["closed_at"]?.value?.isEmpty == false && $0["approval"]?.value != "approved" }.compactMap { $0["number"]?.value }
            let byType = Dictionary(grouping: page.records) { $0["type"]?.value ?? "?" }.mapValues(\.count)
            let counted = page.total ?? changes.count
            var text = "\(AccessCheck.count(counted, "change request", "change requests")) \(input.dates ?? "closed") \(period.from.prefix(10)) to \(period.to.prefix(10))"
            let types = byType.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
            text += changes.isEmpty ? "." : " (\(types) shown)."
            if !unapproved.isEmpty { text += "\nClosed without approval: " + unapproved.joined(separator: ", ") + "." }
            for change in changes {
                let outcome = change["close_code"].map { ", \($0)" } ?? ""
                text += "\n\(change["number"] ?? "?") [\(change["type"] ?? "?"), risk \(change["risk"] ?? "?"), approval \(change["approval"] ?? "?"), \(change["state"] ?? "?")\(outcome)]"
                text += " \(change["short_description"] ?? "") — requested by \(change["requested_by"] ?? "?"), assigned to \(change["assigned_to"] ?? "nobody"), opened \(change["opened_at"] ?? "?")"
                if let start = change["start_date"] { text += ", planned \(start)–\(change["end_date"] ?? "?")" }
                if let start = change["work_start"] { text += ", worked \(start)–\(change["work_end"] ?? "?")" }
                if let closed = change["closed_at"] { text += ", closed \(closed)" }
            }
            text += ServiceNow.shown(page, offset: offset, limit: limit, "change requests")
            struct Kept: Encodable { let from: String, to: String, dates: String, total: Int?, offset: Int, unapproved: [String], changes: [[String: String]] }
            return try ServiceResult(text: text, structured: Kept(from: period.from, to: period.to, dates: field, total: page.total, offset: offset,
                                                                  unapproved: unapproved, changes: changes))
        }
    }

    struct ChangeApprovals: ServiceOperation {
        struct Input: Decodable, Sendable { let number: String }
        static let name = "change-approvals"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "One change request's approvers, each one's decision and when it was made, and whether anyone approved a change they requested."
        static let input = JSONSchema.object(["number": .string("The change's number, such as CHG0030001.")], required: ["number"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let number = input.number.trimmingCharacters(in: .whitespaces).uppercased()
            guard (4...40).contains(number.count), number.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                throw ServiceError.input("Give the change by its number, such as CHG0030001.")
            }
            guard let change = try await ServiceNow.read(ServiceNow.changes, query: "number=\(number)", limit: 1, on: service).records.first,
                  let id = change["sys_id"]?.value, ServiceNow.isSysID(id) else {
                return try ServiceResult(text: "ServiceNow has no change request \(number) the user may read.", structured: ["number": number])
            }
            let page = try await ServiceNow.read(ServiceNow.approvals, query: "sysapproval=\(id)^ORDERBYsys_created_on", limit: ReadLimit.most(100), on: service)
            let requester = change["requested_by"]?.value
            let own = page.records.filter { $0["state"]?.value == "approved" && requester?.isEmpty == false && $0["approver"]?.value == requester }
                .compactMap { $0["approver"]?.display_value }
            let kept = ServiceNow.changes.flat(change)
            var text = "\(number) [\(kept["type"] ?? "?"), risk \(kept["risk"] ?? "?"), approval \(kept["approval"] ?? "?"), \(kept["state"] ?? "?")] \(kept["short_description"] ?? ""), requested by \(kept["requested_by"] ?? "?")."
            let counted = page.total ?? page.records.count
            // Read ACLs drop approvals from the answer after ServiceNow counts them, rather than refuse the read.
            if page.records.isEmpty, counted > 0 {
                text += "\nServiceNow counts \(counted) approval records for this change but let the user read none of them, so this says nothing of its approval; "
                    + ServiceNow.approvals.forbidden
            } else if page.records.isEmpty {
                text += "\nNo approval records."
            }
            for approval in page.records.map(ServiceNow.approvals.flat) {
                text += "\n\(approval["approver"] ?? "?"): \(approval["state"] ?? "?"), asked \(approval["sys_created_on"] ?? "?"), last changed \(approval["sys_updated_on"] ?? "?")"
            }
            if !own.isEmpty { text += "\nApproved by the person who requested it: " + own.joined(separator: ", ") + "." }
            if !page.records.isEmpty, counted > page.records.count {
                text += "\nServiceNow counts \(counted) approval records; \(page.records.count) are shown"
                    + (counted > ReadLimit.most(100) ? ", the first 100: ask for everything to read the rest." : ", the rest hidden from the user by ServiceNow's access rules.")
            }
            struct Kept: Encodable { let change: [String: String], approvals: [[String: String]], selfApproved: [String], total: Int? }
            return try ServiceResult(text: text, structured: Kept(change: kept, approvals: page.records.map(ServiceNow.approvals.flat),
                                                                  selfApproved: own, total: page.total))
        }
    }

    struct Incidents: ServiceOperation {
        struct Input: Decodable, Sendable { let from: String?, to: String?, priority: Int?, limit: Int?, offset: Int? }
        static let name = "incidents"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "Incidents opened in a period, with priority, state, category, caller and assignee, and when each was opened, resolved and closed, with the hours to resolve."
        static let input = JSONSchema.object([
            "from": .string("The first day, such as 2026-01-01. 90 days before to when left out."),
            "to": .string("The last day, included. Today when left out."),
            "priority": .integer("Only incidents of this priority or more urgent: 1 is critical, 5 planning.", minimum: 1, maximum: 5),
            "limit": .integer("How many incidents, at most. 100 when left out.", minimum: 1, maximum: 200),
            "offset": .integer("How many to skip, to read the next page.", minimum: 0, maximum: 100_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let period = try ServiceNow.period(input.from, input.to)
            let (limit, offset) = try ServiceNow.paging(input.limit, input.offset)
            var query = "opened_at>=\(period.from)^opened_at<=\(period.to)"
            if let priority = input.priority {
                guard (1...5).contains(priority) else { throw ServiceError.input("Give a priority from 1, critical, to 5, planning.") }
                query += "^priority<=\(priority)"
            }
            let page = try await ServiceNow.read(ServiceNow.incidents, query: query + "^ORDERBYopened_at", limit: limit, offset: offset, on: service)
            let incidents = page.records.map(ServiceNow.incidents.flat)
            func hours(_ incident: [String: String]) -> Int? {
                guard let opened = ServiceNow.parsed(incident["opened_at"]), let resolved = ServiceNow.parsed(incident["resolved_at"]) else { return nil }
                return Int((resolved.timeIntervalSince(opened) / 3_600).rounded())
            }
            let open = incidents.filter { $0["resolved_at"] == nil && $0["closed_at"] == nil }.count
            var text = "\(AccessCheck.count(page.total ?? incidents.count, "incident", "incidents")) opened \(period.from.prefix(10)) to \(period.to.prefix(10))"
            if let priority = input.priority { text += " at priority \(priority) or more urgent" }
            text += open > 0 ? "; \(open) shown still open." : "."
            for incident in incidents {
                let category = incident["category"].map { ", \($0)" } ?? ""
                text += "\n\(incident["number"] ?? "?") [\(incident["priority"] ?? "?"), \(incident["state"] ?? "?")\(category)] \(incident["short_description"] ?? "")"
                text += " — opened \(incident["opened_at"] ?? "?")"
                if let resolved = incident["resolved_at"] { text += ", resolved \(resolved)" }
                if let hours = hours(incident) { text += " (\(hours) h)" }
                if let closed = incident["closed_at"] { text += ", closed \(closed)" }
                text += ", assigned to \(incident["assigned_to"] ?? incident["assignment_group"] ?? "nobody")"
            }
            text += ServiceNow.shown(page, offset: offset, limit: limit, "incidents")
            struct Kept: Encodable { let from: String, to: String, total: Int?, offset: Int, incidents: [[String: String]] }
            return try ServiceResult(text: text, structured: Kept(from: period.from, to: period.to, total: page.total, offset: offset, incidents: incidents))
        }
    }

    struct InactiveUsers: ServiceOperation {
        struct Input: Decodable, Sendable { let days: Int?, limit: Int?, offset: Int? }
        static let name = "inactive-users"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Active users, made before the cut-off, who have not signed in for a number of days or never have, longest first, with web-service-only accounts marked."
        static let input = JSONSchema.object([
            "days": .integer("How many days without a sign-in. 90 when left out.", minimum: 30, maximum: 730),
            "limit": .integer("How many users, at most. 100 when left out.", minimum: 1, maximum: 200),
            "offset": .integer("How many to skip, to read the next page.", minimum: 0, maximum: 100_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let days = input.days ?? 90
            guard (30...730).contains(days) else { throw ServiceError.input("Give between 30 and 730 days.") }
            let (limit, offset) = try ServiceNow.paging(input.limit, input.offset)
            let cutoff = ServiceNow.stamp(Date().addingTimeInterval(-Double(days) * 86_400))
            // ^OR joins only the condition before it: active, made before the cut-off, and last in before it or never.
            let query = "active=true^sys_created_on<\(cutoff)^last_login_time<\(cutoff)^ORlast_login_timeISEMPTY^ORDERBYlast_login_time"
            let page = try await ServiceNow.read(ServiceNow.users, query: query, limit: limit, offset: offset, on: service)
            let users = page.records.map(ServiceNow.users.flat)
            var text = "\(AccessCheck.count(page.total ?? users.count, "active user", "active users")) made before \(cutoff.prefix(10)) with no sign-in since."
            for user in users {
                let email = user["email"].map { ", \($0)" } ?? ""
                let last = user["last_login_time"].map { "last signed in \($0)" } ?? "never signed in"
                text += "\n\(user["user_name"] ?? "?") (\(user["name"] ?? "?")\(email)): \(last), made \(user["sys_created_on"] ?? "?")"
                if user["web_service_access_only"] == "true" { text += "; web service only, so it signs in through the API, which may leave no last sign-in" }
                if user["locked_out"] == "true" { text += "; locked out" }
            }
            text += ServiceNow.shown(page, offset: offset, limit: limit, "users")
            struct Kept: Encodable { let days: Int, cutoff: String, total: Int?, offset: Int, users: [[String: String]] }
            return try ServiceResult(text: text, structured: Kept(days: days, cutoff: cutoff, total: page.total, offset: offset, users: users))
        }
    }
}

extension ServiceNow {
    /// Roles that may change records or users, which these tools never do; snc_read_only keeps a user read-only whatever
    /// it holds besides.
    static let changingRoles: Set<String> = ["admin", "security_admin", "user_admin", "itil", "itil_admin", "change_manager",
                                             "sn_change_write", "sn_incident_write", "incident_manager", "sn_service_desk_agent",
                                             "approver_user", "business_stakeholder"]

    /// Tries each table once, with one record at most, and says what to change for what fails; then lists the user's
    /// roles where ServiceNow lets it read them, and warns of any that change ServiceNow without snc_read_only. A read
    /// ACL drops records from a 200 rather than refuse it, so only a record read proves a table readable.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "Tries each table this tool reads once, change requests, approvals, incidents and users with their last sign-in, and says what works and, for what does not, which role to give; and lists the user's roles. It sends only reads."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(ServiceNow.fixes)
            check.note("Instance \(service.base.host ?? "?").")
            var accepted = true
            for (table, query) in [(ServiceNow.changes, "ORDERBYDESCopened_at"), (ServiceNow.approvals, "ORDERBYDESCsys_created_on"),
                                   (ServiceNow.incidents, "ORDERBYDESCopened_at"),
                                   (ServiceNow.users, "active=true^last_login_timeISNOTEMPTY^ORDERBYDESClast_login_time")] {
                let title = "\(table.title) (\(table.name))"
                do {
                    let page = try await ServiceNow.fetch(table, query: query, limit: 1, on: service)
                    if let record = page.records.first {
                        // A field the user may not read is left out of the record rather than refused.
                        if table.name == "sys_user", record["last_login_time"] == nil {
                            check.fail(title, "ServiceNow left out last_login_time, so " + table.forbidden)
                        } else {
                            check.pass(title, page.total.map { "ServiceNow counts \($0)" } ?? "readable")
                        }
                    } else if let total = page.total, total > 0 {
                        check.fail(title, "ServiceNow counts \(total) but let the user read none, so " + table.forbidden)
                    } else {
                        check.note("\(title): there was nothing to read, so whether the user may read it is unknown; run check-access again once there is.")
                    }
                } catch {
                    check.fail(title, check.fix(for: error, forbidden: table.forbidden))
                    // The same password is refused everywhere: one line says so.
                    if case ServiceError.rejected = error { accepted = false; break }
                }
            }
            guard accepted else { return try check.result() }
            guard let page = try? await ServiceNow.read(ServiceNow.roles, query: "user=javascript:gs.getUserID()", limit: 100, on: service),
                  !page.records.isEmpty else {
                check.note("ServiceNow did not let the user read its own roles, so Pion cannot say whether it holds more than it needs: check the Roles tab on its user record.")
                return try check.result()
            }
            let held = Set(page.records.compactMap { $0["role"]?.display_value })
            check.note("The user holds " + held.sorted().joined(separator: ", ") + ".")
            let changing = held.intersection(ServiceNow.changingRoles)
            if !held.contains("snc_read_only") {
                check.note(changing.isEmpty
                    ? "It does not hold snc_read_only, which would keep it read-only whatever it is given later."
                    : "\(changing.sorted().joined(separator: ", ")) may change ServiceNow, which these tools never do, and it does not hold snc_read_only: give it snc_read_only, or take those away.")
            } else if held.contains("admin") || held.contains("security_admin") {
                check.note("admin reaches far more than these tools read, even kept read-only: take it away.")
            }
            return try check.result()
        }
    }
}
