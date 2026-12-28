// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Datadog: its monitors and whom they notify, the Audit Trail of who changed what, how long logs are kept, and
/// incidents with their milestones, as evidence for an audit. Read with a service account's Service Access Token, sent
/// as a bearer token, which needs no API key, at the API of the organisation's site. A read works only when both the
/// token's scopes and the service account's roles allow it. Every request only reads. check-access says whose token it
/// is and tries each read once.
///
/// The tool's guide is Incubator/Pion/docs/tools/datadog.md. Change it with the setup steps, permissions or operations here.
public enum Datadog {
    public static let preset = ToolDefinition(
        id: "5592f45d-fc07-447c-8722-062889bb857e", name: "Datadog Audit",
        summary: "Monitors and whom they notify, Audit Trail events, log retention and incidents with their milestones, read-only.",
        defaultInstructions: """
        Use Datadog Audit for monitoring, logging and incident evidence. monitors lists the alert rules with their state, \
        priority and whom each one notifies, and flags those that notify no one or that a downtime mutes. audit-trail \
        reads who changed what in Datadog over a period, newest first, narrowed with Audit Trail's own query syntax, such \
        as @evt.name:Monitors @action:deleted. log-retention lists how long each log index keeps logs, its exclusion \
        filters, and the archives that keep logs longer. incidents lists the incidents declared in a period with their \
        severity, state, commander and milestones: detected, declared, customer impact and resolved. Record each result \
        as evidence, citing the site, the period and any query. These tools only read. When a tool is refused, run \
        check-access and tell the champion exactly what it says to change.

        ## Caveats

        - A monitor can also notify through notification rules, which are not read: one flagged as notifying no one may \
        still do so, so confirm with the champion.
        - incidents reads the newest 2,000 unless you ask for everything, and says when it could not reach the start of the period.
        - Audit Trail holds nothing from before it was turned on: an empty period is not proof nothing changed.
        """,
        iconName: "datadog",
        configuration: .connection(.init(endpointTemplate: "https://api.{site}", fields: [site],
            tokenHeader: "Authorization", tokenScheme: "Bearer", adapter: "datadog")),
        setup: setup)

    /// Datadog's sites: each answers at api. before its own domain.
    static let site = ToolField(key: "site", title: "Site", placeholder: "datadoghq.com", kind: .choice([
        .init(value: "datadoghq.com", title: "US1 (app.datadoghq.com)"),
        .init(value: "us3.datadoghq.com", title: "US3 (us3.datadoghq.com)"),
        .init(value: "us5.datadoghq.com", title: "US5 (us5.datadoghq.com)"),
        .init(value: "datadoghq.eu", title: "EU1 (app.datadoghq.eu)"),
        .init(value: "ap1.datadoghq.com", title: "AP1 (ap1.datadoghq.com)"),
        .init(value: "ap2.datadoghq.com", title: "AP2 (ap2.datadoghq.com)"),
        .init(value: "uk1.datadoghq.com", title: "UK1 (uk1.datadoghq.com)"),
        .init(value: "ddog-gov.com", title: "US1-FED (app.ddog-gov.com)"),
        .init(value: "us2.ddog-gov.com", title: "US2-FED (us2.ddog-gov.com)"),
    ]))

    /// The permissions the reads need, named alike as a role's permissions and as a token's scopes. Audit Trail Read is
    /// otherwise only in the Datadog Admin Role.
    static let permissions = [monitorsNeed, auditNeed, indexesNeed, archivesNeed, incidentsNeed].map(\.permission)

    /// Whether a permission changes nothing. Datadog's reads have _read in their names, such as logs_read_data, but for
    /// the ones in its Read Only Role that do not; user_self_profile_write is there too, and changes only the account's
    /// own profile.
    static func onlyReads(_ permission: String) -> Bool {
        permission.contains("_read") || ["logs_live_tail", "timeseries_query", "ai_guard_view", "assistant_access", "user_self_profile_write"].contains(permission)
    }

    static let setup = [
        "In Datadog, open **Organization Settings › Roles**, at [app.datadoghq.com/access/roles](https://app.datadoghq.com/access/roles) on US1 or `/access/roles` after your site's address, and choose **New Role**; if there is none, enable custom roles from the page's gear first. Name it Pion Evidence and give it only \(permissions.map { "`\($0)`" }.joined(separator: ", ")).",
        "Open **Organization Settings › Service Accounts**, at [app.datadoghq.com/organization-settings/service-accounts](https://app.datadoghq.com/organization-settings/service-accounts) or `/organization-settings/service-accounts` after your site's address. Choose **New Service Account**, enter the name Pion and an email address, such as a team mailbox, and assign it only the Pion Evidence role.",
        "Open that service account and, under **Access Tokens**, choose **New Token**. Name it Pion, choose an expiration, such as 1 year, and under **Select Scopes** choose only the same five. Copy the token, which starts `ddsat_`: Datadog shows it once.",
        "Enter the token here and choose the site in your Datadog address, such as US1 for app.datadoghq.com or EU1 for app.datadoghq.eu. Then ask an agent to run check-access.",
    ]

    public static let adapter = OperationAdapter(operations: [Monitors(), AuditTrail(), LogRetention(), Incidents(), CheckAccess()])

    // MARK: Refusals

    /// What one read needs: the permission its role and its token's scope must both hold.
    struct Need: Sendable {
        let title: String
        let permission: String
        /// More that can refuse it, such as a product that is off.
        var also = ""

        var fix: String {
            "give the token the scope `\(permission)`, under the service account's **Access Tokens**, and give the service account a role with that permission, such as Pion Evidence\(also)"
        }
    }

    static let monitorsNeed = Need(title: "Monitors", permission: "monitors_read")
    static let auditNeed = Need(title: "Audit Trail", permission: "audit_logs_read",
                                also: "; Audit Trail must also be on, under **Organization Settings › Audit Trail Settings**")
    static let indexesNeed = Need(title: "Log indexes", permission: "logs_read_config")
    static let archivesNeed = Need(title: "Log archives", permission: "logs_read_archives")
    static let incidentsNeed = Need(title: "Incidents", permission: "incident_read")

    static let fixes = AccessCheck.Fixes(
        rejected: "Datadog did not accept the token: it is wrong, expired or revoked, its service account is disabled, or it belongs to another site than the one chosen. Create a new Service Access Token and enter it, with the site in your Datadog address, in Settings › Tools.",
        forbidden: "the token's scopes or its service account's roles do not allow this read.",
        rateLimited: "Datadog is rate limiting this organisation's requests: wait before trying again.")

    static func said(_ reason: String?) -> String { reason.map { " (it said: \($0))" } ?? "" }

    /// A request, with a refusal said as what to change.
    static func read<Result>(_ need: Need, _ body: () async throws -> Result) async throws -> Result {
        do { return try await body() } catch ServiceError.forbidden(let reason) {
            throw ServiceError.input("Datadog refused \(need.title.lowercased())\(said(reason)): \(need.fix). Running check-access shows what the token reaches.")
        } catch ServiceError.rejected(let reason) {
            throw ServiceError.input(fixes.rejected + said(reason))
        }
    }

    // MARK: Inputs

    /// A period from `since` to `until`, ISO 8601 times: `days` back to now when left out.
    static func period(_ since: String?, _ until: String?, days: Double) throws -> (since: String, until: String) {
        let until = try until.map(ServiceInput.time) ?? ISO8601DateFormatter().string(from: Date())
        let since = try since.map(ServiceInput.time) ?? ServiceInput.daysAgo(days)
        if let start = date(since), let end = date(until), start >= end { throw ServiceError.input("since must be before until.") }
        return (since, until)
    }

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return ServiceAlert.time(value)
    }

    static func hours(_ seconds: Int?) -> Double? { seconds.map { (Double($0) / 360).rounded() / 10 } }

    /// Counts of each value, most first, as "a 3, b 1".
    static func tally(_ values: [String]) -> String {
        Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +).sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    }
}

// MARK: Monitors

extension Datadog {
    struct Creator: Decodable, Sendable { let email: String?, name: String?, handle: String? }
    struct MonitorOptions: Decodable, Sendable { let notify_no_data: Bool?, renotify_interval: Int? }
    struct MatchingDowntime: Decodable, Sendable { let id: Int, start: Int?, end: Int?, scope: [String]? }
    struct Monitor: Decodable, Sendable {
        let id: Int?, name: String?, type: String?, message: String?, overall_state: String?, priority: Int?
        let tags: [String]?, created: String?, modified: String?, creator: Creator?, options: MonitorOptions?
        let matching_downtimes: [MatchingDowntime]?
    }

    /// A monitor as results keep it.
    struct MonitorRecord: Encodable, Sendable {
        let id: Int?, name: String?, type: String?, state: String?, priority: Int?
        let notifies: [String], notifiesOnNoData: Bool, renotifyMinutes: Int?, mutedByDowntimes: [Int]
        let creator: String?, created: String?, modified: String?, tags: [String]

        init(_ monitor: Monitor) {
            id = monitor.id; name = monitor.name; type = monitor.type; state = monitor.overall_state; priority = monitor.priority
            notifies = Datadog.handles(monitor.message)
            notifiesOnNoData = monitor.options?.notify_no_data ?? false
            renotifyMinutes = monitor.options?.renotify_interval.flatMap { $0 > 0 ? $0 : nil }
            mutedByDowntimes = (monitor.matching_downtimes ?? []).map(\.id)
            creator = monitor.creator?.email ?? monitor.creator?.name ?? monitor.creator?.handle
            created = monitor.created; modified = monitor.modified; tags = monitor.tags ?? []
        }

        var line: String {
            "#\(id.map(String.init) ?? "?") \(name ?? "unnamed") [\(type ?? "?"), \(state ?? "?")\(priority.map { ", P\($0)" } ?? "")] → "
                + (notifies.isEmpty ? "no one" : notifies.joined(separator: ", "))
                + (notifiesOnNoData ? "; alerts on missing data" : "") + (renotifyMinutes.map { "; renotifies every \($0) min" } ?? "")
                + (mutedByDowntimes.isEmpty ? "" : "; muted by downtime \(mutedByDowntimes.map(String.init).joined(separator: ", "))")
        }
    }

    /// The @-handles a monitor's message notifies, such as @pagerduty-checkout, @slack-ops or @sre@example.com, in order
    /// and once each. An address written without an @ before it notifies no one, so it is not one.
    static func handles(_ message: String?) -> [String] {
        guard let message, let pattern = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_.+\-@])@[A-Za-z0-9_][A-Za-z0-9_.+\-]*(?:@[A-Za-z0-9.\-]+)?"#) else { return [] }
        var seen = Set<String>()
        return pattern.matches(in: message, range: NSRange(message.startIndex..., in: message)).compactMap { match in
            let handle = String(message[Range(match.range, in: message)!]).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
            return seen.insert(handle).inserted ? handle : nil
        }
    }

    struct Monitors: ServiceOperation {
        struct Input: Decodable, Sendable { let name: String?, tags: String?, limit: Int? }
        static let name = "monitors"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The organisation's monitors, its alert rules: each one's type, state, priority, the @-handles its message notifies, whether it alerts on missing data, and the downtimes muting it now. Flags monitors that notify no one."
        static let input = JSONSchema.object([
            "name": .string("Only monitors whose name contains this text."),
            "tags": .string("Only monitors with these service or custom tags, comma separated, such as service:checkout,team:sre."),
            "limit": .integer("How many monitors at most. 500 when left out.", minimum: 1, maximum: 1000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 500, maximum: 1000, "Ask for between 1 and 1000 monitors.")
            let name = try input.name.map { try ServiceInput.query($0, limit: 200) }
            let tags = try input.tags.map { try ServiceInput.query($0, limit: 500) }
            let size = min(limit, 100)
            var monitors: [Monitor] = [], page = 0, complete = false
            while monitors.count < limit {
                let batch = try await Datadog.read(Datadog.monitorsNeed) {
                    try await service.get(["api", "v1", "monitor"], query: [
                        "page": String(page), "page_size": String(size), "with_downtimes": "true", "name": name, "monitor_tags": tags,
                    ], as: [Monitor].self)
                }
                monitors += batch
                if batch.count < size { complete = true; break }
                page += 1
            }
            if monitors.count > limit { monitors = Array(monitors.prefix(limit)); complete = false }
            let records = monitors.map(MonitorRecord.init)
            let silent = records.filter(\.notifies.isEmpty), muted = records.filter { !$0.mutedByDowntimes.isEmpty }
            var text = "\(records.count) monitor\(records.count == 1 ? "" : "s")"
                + (complete ? "" : ", the first \(records.count): more may exist, so raise limit, ask for everything or narrow by name or tags")
                + (records.isEmpty ? "." : ": \(Datadog.tally(records.map { $0.state ?? "unknown" })).")
            if !silent.isEmpty { text += "\nNotify no one: " + silent.prefix(20).map { "\($0.name ?? "?") (#\($0.id.map(String.init) ?? "?"))" }.joined(separator: ", ") + "." }
            if !muted.isEmpty { text += "\nMuted by a downtime now: " + muted.prefix(20).map { "\($0.name ?? "?") (#\($0.id.map(String.init) ?? "?"))" }.joined(separator: ", ") + "." }
            if !records.isEmpty {
                text += "\n" + records.prefix(40).map(\.line).joined(separator: "\n")
                if records.count > 40 { text += "\n… \(records.count - 40) more in the structured result." }
            }
            struct Report: Encodable { let monitors: [MonitorRecord]; let complete: Bool; let notifyNoOne: Int; let muted: Int }
            return try ServiceResult(text: text, structured: Report(monitors: records, complete: complete, notifyNoOne: silent.count, muted: muted.count))
        }
    }
}

// MARK: Audit Trail

extension Datadog {
    struct AuditEvent: Decodable, Sendable {
        struct Attributes: Decodable, Sendable { let timestamp: String?, message: String?, service: String?, attributes: [String: CellValue]? }
        let id: String?, attributes: Attributes?
    }
    struct AuditPage: Decodable, Sendable {
        struct Meta: Decodable, Sendable {
            struct Page: Decodable, Sendable { let after: String? }
            struct Warning: Decodable, Sendable { let title: String?, detail: String? }
            let page: Page?, status: String?, warnings: [Warning]?
        }
        let data: [AuditEvent]?, meta: Meta?
    }

    /// An event's attribute at a dotted path, such as usr.email, nested as Audit Trail gives it or under the dotted key.
    static func attribute(_ attributes: [String: CellValue]?, _ path: String) -> String? {
        var node: CellValue? = attributes.map { .object($0) }
        for key in path.split(separator: ".") {
            guard case .object(let object)? = node else { node = nil; break }
            node = object[String(key)]
        }
        let text = (node ?? attributes?[path])?.shown
        return text?.isEmpty == false && text != "…" ? text : nil
    }

    /// An Audit Trail event as results keep it: who did what to which asset, from the attributes Datadog documents.
    struct AuditRecord: Encodable, Sendable {
        let id: String?, time: String?, actor: String?, actorType: String?, onBehalfOf: String?
        let event: String?, action: String?, assetType: String?, asset: String?, method: String?, message: String?

        init(_ event: AuditEvent) {
            let values = event.attributes?.attributes
            func value(_ path: String) -> String? { Datadog.attribute(values, path) }
            id = event.id; time = event.attributes?.timestamp
            actor = value("usr.email") ?? value("usr.name") ?? value("usr.id"); actorType = value("evt.actor.type")
            onBehalfOf = value("delegator.email") ?? value("delegator.id")
            self.event = value("evt.name"); action = value("action"); assetType = value("asset.type"); asset = value("asset.name")
            method = value("http.method"); message = event.attributes?.message.map { String($0.prefix(ReadLimit.most(300))) }
        }

        var line: String {
            "\(time ?? "?") \(actor ?? "someone")\(onBehalfOf.map { " for \($0)" } ?? ""): \(action ?? method ?? "?") "
                + [assetType, asset.map { "“\($0)”" }].compactMap { $0 }.joined(separator: " ") + (event.map { " (\($0))" } ?? "")
        }
    }

    struct AuditTrail: ServiceOperation {
        struct Input: Decodable, Sendable { let query: String?, since: String?, until: String?, limit: Int?, cursor: String? }
        static let name = "audit-trail"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "Datadog's Audit Trail over a period, newest first: who did what to which asset, such as a monitor deleted, an index's retention changed or a role modified, with the actor, any user an agent acted for, the action and the event type."
        static let input = JSONSchema.object([
            "query": .string("Audit Trail search syntax, such as @evt.name:Monitors @action:deleted or @asset.type:role. Every event when left out."),
            "since": .string("Start, ISO 8601, such as 2026-01-01T00:00:00Z. 30 days ago when left out."),
            "until": .string("End, ISO 8601. Now when left out."),
            "limit": .integer("How many events at most. 100 when left out.", minimum: 1, maximum: 1000),
            "cursor": .string("Where to go on, from an earlier result's nextCursor, with the same query and the since and until it gave."),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 100, maximum: 1000, "Ask for between 1 and 1000 events.")
            let query = try input.query.map { try ServiceInput.query($0, limit: 2_000) }
            let period = try Datadog.period(input.since, input.until, days: 30)
            var events: [AuditEvent] = [], cursor = input.cursor, timedOut = false, warnings: [String] = []
            repeat {
                let page = try await Datadog.read(Datadog.auditNeed) {
                    try await service.get(["api", "v2", "audit", "events"], query: [
                        "filter[query]": query, "filter[from]": period.since, "filter[to]": period.until, "sort": "-timestamp",
                        "page[limit]": String(min(limit - events.count, 1000)), "page[cursor]": cursor,
                    ], as: AuditPage.self)
                }
                events += page.data ?? []
                timedOut = timedOut || page.meta?.status == "timeout"
                warnings += (page.meta?.warnings ?? []).compactMap { $0.detail ?? $0.title }
                cursor = (page.data ?? []).isEmpty ? nil : page.meta?.page?.after
            } while cursor != nil && events.count < limit
            let records = events.prefix(limit).map(AuditRecord.init)
            var text = "\(records.count) Audit Trail event\(records.count == 1 ? "" : "s") from \(period.since) to \(period.until)"
                + (query.map { " matching \($0)" } ?? "") + (records.isEmpty ? "." : ", newest first.")
            if !records.isEmpty {
                text += "\nBy actor: " + Datadog.tally(records.map { $0.actor ?? "unknown" }) + "."
                text += "\n" + records.prefix(50).map(\.line).joined(separator: "\n")
                if records.count > 50 { text += "\n… \(records.count - 50) more in the structured result." }
            } else if query == nil {
                text += " If that is unexpected, Audit Trail may be off: it is turned on under Organization Settings › Audit Trail Settings, and keeps events for 90 days unless set shorter."
            }
            if let cursor { text += "\nMore match: pass cursor \(cursor) with since \(period.since) and until \(period.until)" + (query == nil ? "." : " and the same query.") }
            if timedOut { text += "\nDatadog timed out searching, so this may be partial: narrow the period or query." }
            if !warnings.isEmpty { text += "\nDatadog warned: " + warnings.prefix(3).joined(separator: "; ") }
            struct Report: Encodable { let since: String, until: String, query: String?; let events: [AuditRecord]; let nextCursor: String?; let partial: Bool }
            return try ServiceResult(text: text, structured: Report(since: period.since, until: period.until, query: query, events: records,
                                                                    nextCursor: cursor, partial: timedOut))
        }
    }
}

// MARK: Log retention

extension Datadog {
    struct LogsIndex: Decodable, Sendable {
        struct Filter: Decodable, Sendable { let query: String? }
        struct Exclusion: Decodable, Sendable {
            struct Rule: Decodable, Sendable { let query: String?, sample_rate: Double? }
            let name: String?, is_enabled: Bool?, filter: Rule?
        }
        let name: String, filter: Filter?, num_retention_days: Int?, num_flex_logs_retention_days: Int?, daily_limit: Int?
        let exclusion_filters: [Exclusion]?
    }
    struct LogsIndexes: Decodable, Sendable { let indexes: [LogsIndex]? }
    struct LogsArchive: Decodable, Sendable {
        struct Attributes: Decodable, Sendable {
            struct Destination: Decodable, Sendable {
                struct Encryption: Decodable, Sendable { let type: String? }
                let type: String?, bucket: String?, container: String?, storage_account: String?, path: String?, encryption: Encryption?
            }
            let name: String?, query: String?, state: String?, destination: Destination?
        }
        let id: String?, attributes: Attributes?
    }
    struct LogsArchives: Decodable, Sendable { let data: [LogsArchive]? }

    /// An index as results keep it.
    struct IndexRecord: Encodable, Sendable {
        struct Exclusion: Encodable, Sendable {
            let name: String?, enabled: Bool, query: String?, excludedShare: Double?

            /// The share Datadog drops from the index, where 1 drops every matching log.
            var line: String {
                let share = excludedShare ?? 1
                return "\(name ?? "?") (\(share >= 1 ? "all" : "\(Int((share * 100).rounded()))%") of “\(query ?? "*")”)"
            }
        }
        let name: String, query: String?, standardDays: Int?, totalDays: Int?, dailyLimit: Int?, exclusions: [Exclusion]

        init(_ index: LogsIndex) {
            name = index.name; query = index.filter?.query; standardDays = index.num_retention_days
            // Flex's count is the whole time a log is kept, Standard's days included.
            totalDays = index.num_flex_logs_retention_days.map { max($0, index.num_retention_days ?? 0) } ?? index.num_retention_days
            dailyLimit = index.daily_limit
            exclusions = (index.exclusion_filters ?? []).map {
                Exclusion(name: $0.name, enabled: $0.is_enabled ?? false, query: $0.filter?.query, excludedShare: $0.filter?.sample_rate)
            }
        }

        var line: String {
            var line = "\(name): \(standardDays.map { "\($0) days searchable" } ?? "retention not given")"
            if let totalDays, totalDays != standardDays { line += ", kept \(totalDays) days in all with Flex" }
            line += " for “\(query ?? "*")”" + (dailyLimit.map { ", daily limit \($0) events" } ?? "")
            let on = exclusions.filter(\.enabled)
            if !on.isEmpty { line += "; excludes " + on.map(\.line).joined(separator: ", ") }
            return line
        }
    }

    /// An archive as results keep it.
    struct ArchiveRecord: Encodable, Sendable {
        let id: String?, name: String?, query: String?, state: String?, destination: String?, location: String?, encryption: String?

        init(_ archive: LogsArchive) {
            let attributes = archive.attributes, destination = attributes?.destination
            id = archive.id; name = attributes?.name; query = attributes?.query; state = attributes?.state; self.destination = destination?.type
            location = [destination?.storage_account, destination?.bucket ?? destination?.container, destination?.path].compactMap { $0 }.joined(separator: "/").nonEmpty
            encryption = destination?.encryption?.type
        }

        var line: String {
            "\(name ?? "?") → \(destination ?? "?") \(location ?? "?")\(encryption.map { " (\($0))" } ?? ""), \(state ?? "state unknown"), for “\(query ?? "*")”"
        }
    }

    struct LogRetention: ServiceOperation {
        struct Input: Decodable, Sendable { let minimumDays: Int? }
        static let name = "log-retention"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "How long Datadog keeps logs: each log index's retention, Standard and with Flex, its filter, daily limit and exclusion filters, and the archives that keep logs beyond it, with their destination and state. Flags indexes kept fewer days than asked."
        static let input = JSONSchema.object([
            "minimumDays": .integer("Flag indexes that keep logs fewer days than this, such as the 365 a policy asks for.", minimum: 1, maximum: 3650),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            if let days = input.minimumDays, !(1...3650).contains(days) { throw ServiceError.input("Give minimumDays between 1 and 3650.") }
            let indexes = try await Datadog.read(Datadog.indexesNeed) {
                try await service.get(["api", "v1", "logs", "config", "indexes"], as: LogsIndexes.self)
            }.indexes ?? []
            let records = indexes.map(IndexRecord.init)
            // Archives need their own permission; without it the indexes still answer.
            var archives: [ArchiveRecord]?, archivesNote: String?
            do {
                archives = try await Datadog.read(Datadog.archivesNeed) {
                    try await service.get(["api", "v2", "logs", "config", "archives"], as: LogsArchives.self)
                }.data?.map(ArchiveRecord.init) ?? []
            } catch ServiceError.input(let reason) { archivesNote = reason }
            var text = "\(records.count) log index\(records.count == 1 ? "" : "es")"
            let kept = records.compactMap { record in (record.totalDays ?? record.standardDays).map { (record.name, $0) } }
            if let shortest = kept.min(by: { $0.1 < $1.1 }), let longest = kept.max(by: { $0.1 < $1.1 }) {
                text += ": kept from \(shortest.1) days (\(shortest.0)) to \(longest.1) days (\(longest.0))."
            } else { text += "." }
            var short: [String] = []
            if let minimum = input.minimumDays {
                short = kept.filter { $0.1 < minimum }.map { "\($0.0) (\($0.1) days)" }
                text += short.isEmpty ? "\nEvery index keeps logs at least \(minimum) days." : "\nKept fewer than \(minimum) days: \(short.joined(separator: ", "))."
            }
            if !records.isEmpty { text += "\n" + records.prefix(40).map(\.line).joined(separator: "\n") }
            switch archives {
            case .some(let archives) where archives.isEmpty:
                text += "\nNo log archive is set up: logs are kept only as long as each index keeps them."
            case .some(let archives):
                text += "\n\(archives.count) archive\(archives.count == 1 ? "" : "s") keep logs beyond that:\n" + archives.map(\.line).joined(separator: "\n")
                let failing = archives.filter { $0.state == "FAILING" }
                if !failing.isEmpty { text += "\nFailing, so not archiving: " + failing.map { $0.name ?? "?" }.joined(separator: ", ") + "." }
            case .none:
                text += "\nArchives were not read. " + (archivesNote ?? "")
            }
            struct Report: Encodable { let indexes: [IndexRecord]; let archives: [ArchiveRecord]?; let minimumDays: Int?; let shorterThanMinimum: [String] }
            return try ServiceResult(text: text, structured: Report(indexes: records, archives: archives, minimumDays: input.minimumDays, shorterThanMinimum: short))
        }
    }
}

// MARK: Incidents

extension Datadog {
    struct Incident: Decodable, Sendable {
        struct Attributes: Decodable, Sendable {
            let public_id: Int?, title: String?, severity: String?, state: String?, created: String?, declared: String?
            let detected: String?, resolved: String?, customer_impacted: Bool?, customer_impact_start: String?, customer_impact_end: String?
            let time_to_detect: Int?, time_to_repair: Int?, time_to_resolve: Int?, is_test: Bool?
        }
        struct Relationships: Decodable, Sendable {
            struct Commander: Decodable, Sendable { struct Reference: Decodable, Sendable { let id: String? }; let data: Reference? }
            let commander_user: Commander?
        }
        let id: String, attributes: Attributes?, relationships: Relationships?
    }
    struct IncidentUser: Decodable, Sendable {
        struct Attributes: Decodable, Sendable { let email: String?, name: String?, handle: String? }
        let id: String?, type: String?, attributes: Attributes?
    }
    struct IncidentSearch: Decodable, Sendable {
        struct Results: Decodable, Sendable {
            struct Attributes: Decodable, Sendable { struct Found: Decodable, Sendable { let data: Incident }; let incidents: [Found] }
            let attributes: Attributes?
        }
        let data: Results, included: [IncidentUser]?
        var incidents: [Incident] { data.attributes?.incidents.map(\.data) ?? [] }
    }

    /// The search for every incident: Datadog's search needs a query, and an incident is in one of these states.
    static let everyIncident = "state:(active OR stable OR resolved OR completed)"

    /// One page of incidents, newest created first.
    static func incidents(_ service: ServiceClient, size: Int, offset: Int) async throws -> IncidentSearch {
        try await service.get(["api", "v2", "incidents", "search"], query: [
            "query": everyIncident, "sort": "-created", "include": "users", "page[size]": String(size), "page[offset]": String(offset),
        ], as: IncidentSearch.self)
    }

    /// When an incident was declared, or created where Datadog gives no declaration; long ago when it gives neither.
    static func declared(_ incident: Incident) -> Date {
        date(incident.attributes?.declared ?? incident.attributes?.created) ?? .distantPast
    }

    /// An incident as results keep it, with its milestones in order.
    struct IncidentRecord: Encodable, Sendable {
        let id: String, number: Int?, title: String?, severity: String?, state: String?, test: Bool, commander: String?
        let detected: String?, declared: String?, customerImpacted: Bool, customerImpactStart: String?, customerImpactEnd: String?, resolved: String?
        let hoursToDetect: Double?, hoursToRepair: Double?, hoursToResolve: Double?

        init(_ incident: Incident, users: [String: String]) {
            let attributes = incident.attributes
            id = incident.id; number = attributes?.public_id; title = attributes?.title; severity = attributes?.severity; state = attributes?.state
            test = attributes?.is_test ?? false
            commander = incident.relationships?.commander_user?.data?.id.map { users[$0] ?? $0 }
            detected = attributes?.detected; declared = attributes?.declared ?? attributes?.created
            customerImpacted = attributes?.customer_impacted ?? false
            customerImpactStart = attributes?.customer_impact_start; customerImpactEnd = attributes?.customer_impact_end; resolved = attributes?.resolved
            hoursToDetect = Datadog.hours(attributes?.time_to_detect); hoursToRepair = Datadog.hours(attributes?.time_to_repair)
            hoursToResolve = Datadog.hours(attributes?.time_to_resolve)
        }

        var line: String {
            var line = "#\(number.map(String.init) ?? id) [\(severity ?? "?"), \(state ?? "?")\(test ? ", test" : "")] \(title ?? "")"
                + " — commander \(commander ?? "none"); declared \(declared ?? "?")"
            if let detected { line += ", detected \(detected)" }
            if customerImpacted { line += ", customer impact \(customerImpactStart ?? "?") to \(customerImpactEnd ?? "ongoing")" }
            line += resolved.map { ", resolved \($0)" } ?? ", not resolved"
            if let hoursToResolve { line += " (\(hoursToResolve) h to resolve)" }
            return line
        }
    }

    struct Incidents: ServiceOperation {
        struct Input: Decodable, Sendable { let since: String?, until: String?, limit: Int? }
        static let name = "incidents"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "The incidents declared in a period, newest first, each with its severity, state, commander and milestones: detected, declared, customer impact start and end, and resolved, with hours to detect, repair and resolve. Flags those still open or without a commander."
        static let input = JSONSchema.object([
            "since": .string("Start, ISO 8601, such as 2026-01-01T00:00:00Z. 365 days ago when left out."),
            "until": .string("End, ISO 8601. Now when left out."),
            "limit": .integer("How many incidents at most. 100 when left out.", minimum: 1, maximum: 500),
        ])

        /// The most incidents read, newest created first, to reach the start of the period.
        static var scanned: Int { ReadLimit.most(2_000) }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 100, maximum: 500, "Ask for between 1 and 500 incidents.")
            let period = try Datadog.period(input.since, input.until, days: 365)
            guard let start = Datadog.date(period.since), let end = Datadog.date(period.until) else { throw ServiceError.input("Give times in ISO 8601, such as 2026-11-13T00:00:00Z.") }
            // Reads until an incident created before the period, or one more than limit, which says more were declared.
            var incidents: [Incident] = [], users: [String: String] = [:], read = 0, complete = false
            scan: while read < Self.scanned {
                let page = try await Datadog.read(Datadog.incidentsNeed) { try await Datadog.incidents(service, size: 100, offset: read) }
                for user in page.included ?? [] where user.type == "users" {
                    if let id = user.id { users[id] = user.attributes?.email ?? user.attributes?.name ?? user.attributes?.handle }
                }
                read += page.incidents.count
                for incident in page.incidents {
                    if Datadog.date(incident.attributes?.created) ?? .distantPast < start { complete = true; break scan }
                    if (start...end).contains(Datadog.declared(incident)) { incidents.append(incident) }
                    if incidents.count > limit { complete = true; break scan }
                }
                if page.incidents.count < 100 { complete = true; break }
            }
            let sorted = incidents.sorted { Datadog.declared($0) > Datadog.declared($1) }
            let records = sorted.prefix(limit).map { IncidentRecord($0, users: users) }
            let more = sorted.count > limit, open = records.filter { $0.resolved == nil }, leaderless = records.filter { $0.commander == nil }
            var text = "\(records.count) incident\(records.count == 1 ? "" : "s") declared from \(period.since) to \(period.until)"
                + (more ? ", the newest \(records.count): more were declared, so narrow the period, raise limit or ask for everything" : "")
                + (records.isEmpty ? "." : ": \(Datadog.tally(records.map { $0.severity ?? "no severity" })).")
            if !complete { text += "\nRead the newest \(read) incidents created in Datadog without reaching the start of the period, so older ones of it may be missing: narrow the period." }
            if !open.isEmpty { text += "\nNot resolved: " + open.prefix(20).map { "#\($0.number.map(String.init) ?? $0.id)" }.joined(separator: ", ") + "." }
            if !leaderless.isEmpty { text += "\nNo commander: " + leaderless.prefix(20).map { "#\($0.number.map(String.init) ?? $0.id)" }.joined(separator: ", ") + "." }
            if !records.isEmpty {
                text += "\n" + records.prefix(30).map(\.line).joined(separator: "\n")
                if records.count > 30 { text += "\n… \(records.count - 30) more in the structured result." }
            }
            struct Report: Encodable { let since: String, until: String; let incidents: [IncidentRecord]; let more: Bool; let scanned: Int; let complete: Bool }
            return try ServiceResult(text: text, structured: Report(since: period.since, until: period.until, incidents: records, more: more,
                                                                    scanned: read, complete: complete && !more))
        }
    }
}

// MARK: Check access

extension Datadog {
    struct CurrentUser: Decodable, Sendable {
        struct User: Decodable, Sendable {
            struct Attributes: Decodable, Sendable { let email: String?, name: String?, handle: String?, service_account: Bool?, status: String?, disabled: Bool? }
            let id: String?, attributes: Attributes?
        }
        struct Included: Decodable, Sendable {
            struct Attributes: Decodable, Sendable { let name: String? }
            let id: String?, type: String?, attributes: Attributes?
        }
        let data: User?, included: [Included]?
    }

    /// Says whose token it is, its roles and any change those roles allow, then tries each read once with harmless input:
    /// one monitor, one Audit Trail event of the last day, the indexes and archives, and one incident.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "Says whose token it is and its roles, then tries each read once (monitors, Audit Trail, log indexes, log archives, incidents) and says what to change for what does not work. It sends only reads."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(Datadog.fixes)
            // Datadog answers whose token it is to any token it accepts, so a refusal here is the token's own.
            var notes: [String] = []
            guard await check.probe("Token and site", forbidden: Datadog.fixes.rejected, { () async throws -> String in
                let me = try await service.get(["api", "v2", "current_user"], as: CurrentUser.self)
                let user = me.data?.attributes
                let roles = (me.included ?? []).filter { $0.type == "roles" }.compactMap(\.attributes?.name)
                let granted = Set((me.included ?? []).filter { $0.type == "permissions" }.compactMap(\.attributes?.name))
                let beyond = granted.filter { !Datadog.onlyReads($0) }.sorted()
                if !beyond.isEmpty {
                    notes.append("The service account's roles also allow changes, such as \(beyond.prefix(5).joined(separator: ", ")): these tools never change Datadog. The token's scopes still limit it; Datadog does not show a token its own scopes, so check them under Organization Settings › Access Tokens, and keep them to \(Datadog.permissions.joined(separator: ", ")).")
                }
                if user?.service_account == false {
                    notes.append("It is a person's token, which stops working when they leave: a service account's Service Access Token does not.")
                }
                return "it acts as \(user?.name ?? user?.handle ?? "?")\(user?.email.map { " <\($0)>" } ?? "")"
                    + (user?.service_account == true ? ", a service account" : "") + (user?.status.map { ", \($0)" } ?? "")
                    + (roles.isEmpty ? "" : ", with the role\(roles.count == 1 ? "" : "s") \(roles.joined(separator: ", "))")
            }) else { return try check.result() }
            notes.forEach { check.note($0) }
            await check.probe("Monitors (\(Datadog.monitorsNeed.permission))", forbidden: Datadog.monitorsNeed.fix + ".") {
                _ = try await service.get(["api", "v1", "monitor"], query: ["page": "0", "page_size": "1"], as: [Monitor].self)
                return "monitors can be listed"
            }
            await check.probe("Audit Trail (\(Datadog.auditNeed.permission))", forbidden: Datadog.auditNeed.fix + ".") {
                let page = try await service.get(["api", "v2", "audit", "events"], query: [
                    "filter[from]": ServiceInput.daysAgo(1), "filter[to]": ISO8601DateFormatter().string(from: Date()), "page[limit]": "1",
                ], as: AuditPage.self)
                return (page.data ?? []).isEmpty
                    ? "readable, but it holds no event from the last day: if Datadog was used, Audit Trail may be off, under Organization Settings › Audit Trail Settings"
                    : "events can be read"
            }
            await check.probe("Log indexes (\(Datadog.indexesNeed.permission))", forbidden: Datadog.indexesNeed.fix + ".") {
                let indexes = try await service.get(["api", "v1", "logs", "config", "indexes"], as: LogsIndexes.self).indexes ?? []
                return AccessCheck.count(indexes.count, "index", "indexes") + " can be read"
            }
            await check.probe("Log archives (\(Datadog.archivesNeed.permission))", forbidden: Datadog.archivesNeed.fix + ".") {
                let archives = try await service.get(["api", "v2", "logs", "config", "archives"], as: LogsArchives.self).data ?? []
                return AccessCheck.count(archives.count, "archive", "archives") + " can be read"
            }
            await check.probe("Incidents (\(Datadog.incidentsNeed.permission))", forbidden: Datadog.incidentsNeed.fix + ".") {
                _ = try await Datadog.incidents(service, size: 1, offset: 0)
                return "incidents can be searched"
            }
            return try check.result()
        }
    }
}
