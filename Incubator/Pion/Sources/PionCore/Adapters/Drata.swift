// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Drata: what it holds as evidence for SOC 2, ISO 27001 and the other frameworks it tracks: a workspace's controls
/// with their readiness and owners, its failing monitoring tests, its evidence library with renewal dates, the
/// personnel with their compliance checks, and the vendors and risks the account keeps. Read through Drata's public
/// API, V2, in the account's region, with an API key given only the read permissions these use. check-access tries each
/// read once; Drata does not tell a key its own scopes, so it cannot say when a key holds more.
///
/// The tool's guide is Incubator/Pion/docs/tools/drata.md. Change it with the setup steps, permissions or operations here.
public enum Drata {
    public static let preset = ToolDefinition(
        id: "f3c179a5-e9ca-4861-8c89-61b24f3adde6", name: "Drata",
        summary: "Drata's controls, failing tests, evidence, personnel compliance, vendors and risks, read-only.",
        defaultInstructions: """
        Use Drata for the evidence a compliance programme keeps there. controls lists a workspace's controls with \
        whether each is ready, its owners, evidence and frameworks, and names those not ready or without an owner; \
        monitoring-tests lists the automated tests failing, since when and for which controls; evidence lists evidence \
        library items needing attention, with renewal dates and owners; personnel lists current or former staff with \
        their failing compliance checks, such as security training, accepted policies, MFA and device checks; vendors \
        lists vendors in use with risk, criticality and review status; risks lists the risk register by residual score \
        with treatment, owners and target dates. Each works on the account's primary workspace unless given another. \
        Record each population with the date read and how many Drata counted, citing control codes, test names, \
        people's email addresses and risk IDs. Drata's own status is its view, not an auditor's: say so where a \
        finding rests on it. These tools only read. When a tool is refused, run check-access and tell the champion \
        exactly what it says to change.

        ## Caveats

        - A framework filter applies to the page read: read every page before counting a framework's controls.
        - Up to ten owners of a control, evidence item or risk are named, with how many more there are.
        """,
        iconName: "drata",
        configuration: .connection(.init(endpointTemplate: "https://{region}/public/v2",
            fields: [ToolField(key: "region", title: "Region", placeholder: "public-api.drata.com", kind: .choice([
                .init(value: "public-api.drata.com", title: "North America"),
                .init(value: "public-api.eu.drata.com", title: "Europe"),
                .init(value: "public-api.apac.drata.com", title: "Asia Pacific"),
            ]))],
            tokenHeader: "Authorization", tokenScheme: "Bearer", adapter: "drata")),
        setup: setup)

    static let setup = [
        "In Drata, signed in as an administrator, open your account menu at the bottom left, then **Settings › API Keys**, at `https://app.drata.com/account-settings/api-keys`, and choose **Create API Key**. Name it Pion, choose an **Expiration date** (12 months is the default), and if Pion reaches the internet from fixed addresses, list them under **Allowed IP Addresses**.",
        "Set **Access** to **Custom**, not **All read** or **All read and write**, and give **Read** on only these: \(permissions.map { "**\($0.label)**" }.joined(separator: ", ")). Vendors need Drata's Third Party Risk Management; leave that permission out if the account does not have it.",
        "Save, copy the key, which Drata shows only once, and enter it here. Choose the region the account is in: North America for `app.drata.com` accounts in the US, Europe or Asia Pacific for accounts kept there. Then ask an agent to run check-access.",
    ]

    public static let adapter = OperationAdapter(operations: [Controls(), MonitoringTests(), Evidence(), Personnel(), Vendors(), Risks(), CheckAccess()])

    // MARK: Permissions

    /// One read permission of a key's Custom access, as Drata's settings name it: the area, then the permission.
    struct Permission: Sendable {
        let area: String
        let name: String
        /// What the read is, in the result's words.
        let what: String
        /// The paid feature the account needs for the read, as Drata's reference names it.
        var feature: String? = nil
        var label: String { "\(area) › \(name)" }
    }

    static let workspaces = Permission(area: "Workspaces", name: "List Workspaces", what: "workspaces")
    static let controls = Permission(area: "Controls", name: "List Controls", what: "controls")
    static let monitors = Permission(area: "Monitoring", name: "List Monitors", what: "monitoring tests")
    static let evidence = Permission(area: "Evidence Library", name: "List Evidence", what: "evidence")
    static let personnel = Permission(area: "Personnel & Users", name: "List Personnel", what: "personnel")
    static let vendors = Permission(area: "Vendors", name: "List Vendors", what: "vendors",
                                    feature: "Third Party Risk Management (TPRM Standard, Third Party Risk Management Pro or TPRM Pro Max)")
    static let risks = Permission(area: "Risk Management", name: "List Risks", what: "risks")
    static let permissions = [workspaces, controls, monitors, evidence, personnel, vendors, risks]

    static let fixes = AccessCheck.Fixes(
        rejected: "Drata did not accept the key: it is wrong, expired or revoked, the region chosen is not the account's, or the request came from an address outside the key's Allowed IP Addresses. Check the region, or create a new key in Settings › API Keys and enter it again in Settings › Tools.",
        forbidden: "the key's Custom access lacks this permission: edit the key in Drata's Settings › API Keys and give it Read on it.",
        rateLimited: "Drata allows 500 requests a minute from each address: wait a minute before trying again.",
        notFound: "Drata has no such workspace, or this API is not at the region chosen: check the workspace's ID and the region.")

    /// What to change when Drata refuses `permission` (HTTP 403).
    static func missing(_ permission: Permission) -> String {
        "the key lacks **\(permission.label)**: give it Read on it in Drata's Settings › API Keys."
    }

    /// What to change when Drata answers that the account's plan lacks the read's feature (HTTP 402).
    static func unpaid(_ permission: Permission) -> String {
        "the account's Drata plan does not include \(permission.feature ?? "this feature"), which \(permission.what) need: ask Drata's account manager to add it, or leave \(permission.what) out."
    }

    // MARK: Reading

    struct Pagination: Decodable, Sendable { let cursor: String?; let totalCount: Int? }
    struct List<Item: Decodable & Sendable>: Decodable, Sendable { let data: [Item]; let pagination: Pagination? }

    struct User: Codable, Sendable {
        let id: Int
        let email: String?
        let firstName: String?
        let lastName: String?
    }
    struct Owners: Codable, Sendable { let data: [User]; let totalCount: Int? }
    struct ControlSummary: Codable, Sendable { let id: Int; let code: String; let name: String; let isReady: Bool? }
    struct LinkedControls: Codable, Sendable { let data: [ControlSummary]; let totalCount: Int? }

    /// One page of a list, with a refusal said as what to change.
    static func list<Item: Decodable & Sendable>(_ permission: Permission, _ path: [String], query: [String: String?] = [:],
                                                 repeated: [String: [String]] = [:], limit: Int = largestPage, as item: Item.Type,
                                                 on service: ServiceClient) async throws -> List<Item> {
        do {
            var total: Int?
            let found = try await ReadLimit.followed(limit, size: largestPage, from: query["cursor"] ?? nil) { _, cursor in
                var query = query
                query["cursor"] = cursor
                if total != nil { query["includeTotalCount"] = nil }
                let page = try await service.get(path, query: query, repeated: repeated, as: List<Item>.self)
                total = total ?? page.pagination?.totalCount
                return (page.data, page.pagination?.cursor.flatMap { $0.isEmpty ? nil : $0 })
            }
            return List(data: found.items, pagination: Pagination(cursor: found.next, totalCount: total))
        } catch {
            let refusal: (said: String?, fix: String) = switch error {
            case ServiceError.rejected(let reason): (reason, fixes.rejected)
            case ServiceError.forbidden(let reason): (reason, missing(permission) + " Running check-access shows what the key reaches.")
            case ServiceError.status(402, let reason): (reason, unpaid(permission))
            default: throw error
            }
            let (said, fix) = refusal
            throw ServiceError.input("Drata refused \(permission.what)\(said.map { " (it said: \($0))" } ?? ""): \(fix)")
        }
    }

    /// Paging values: a page of `limit`, 100 when left out, and where it starts.
    static func paging(_ limit: Int?, _ cursor: String?) throws -> (size: Int, cursor: String?) {
        let size = try ReadLimit.listed(limit, 100, maximum: 500, "Ask for between 1 and 500 at a time.")
        guard let cursor else { return (size, nil) }
        let trimmed = cursor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 1000, !trimmed.contains(where: { $0.isWhitespace }) else {
            throw ServiceError.input("Give the cursor exactly as the last page's cursor gave it.")
        }
        return (size, trimmed)
    }

    /// The most Drata gives in a page.
    static let largestPage = 500

    /// The query every page sends, asking for the total on the first page where the list counts.
    static func pageQuery(_ paging: (size: Int, cursor: String?), counted: Bool = true) -> [String: String?] {
        ["size": String(min(largestPage, paging.size)), "cursor": paging.cursor, "includeTotalCount": counted && paging.cursor == nil ? "true" : nil]
    }

    struct Workspace: Decodable, Sendable { let id: Int; let primary: Bool?; let name: String? }

    /// The query listing workspaces: Drata's largest page, so the primary one is on it.
    static let workspaceQuery: [String: String?] = ["size": "500"]

    /// The account's primary workspace among `found`: the one Drata marks, or the only one. Never a guess among several.
    static func primary(_ found: [Workspace]) -> Workspace? {
        found.first { $0.primary == true } ?? (found.count == 1 ? found[0] : nil)
    }

    /// The workspace a workspace's read is for: the one asked for, or the account's primary one.
    static func workspace(_ id: Int?, on service: ServiceClient) async throws -> (id: Int, name: String?) {
        if let id {
            guard id > 0 else { throw ServiceError.input("Give the workspace by its numeric ID, from check-access.") }
            return (id, nil)
        }
        let found = try await list(workspaces, ["workspaces"], query: workspaceQuery, as: Workspace.self, on: service).data
        guard let chosen = primary(found) else {
            throw ServiceError.input(found.isEmpty ? "Drata lists no workspace for this key."
                : "Drata marks none of the key's \(found.count) workspaces as primary: give the workspace's ID, from check-access.")
        }
        return (chosen.id, chosen.name)
    }

    /// The workspace said in a result.
    static func named(_ workspace: (id: Int, name: String?)) -> String {
        workspace.name.map { "Workspace \($0) (\(workspace.id))" } ?? "Workspace \(workspace.id)"
    }

    /// What follows a page: how many Drata counted, and how to ask for the next.
    static func more(_ pagination: Pagination?, shown: Int) -> String {
        guard let cursor = pagination?.cursor, !cursor.isEmpty else { return "" }
        return " Showing \(shown)\(pagination?.totalCount.map { " of \($0)" } ?? ""); ask again with cursor \(cursor) for more."
    }

    static func person(_ user: User?) -> String {
        guard let user else { return "?" }
        return user.email ?? [user.firstName, user.lastName].compactMap { $0 }.joined(separator: " ")
    }

    static func people(_ owners: Owners?) -> String {
        guard let owners, !owners.data.isEmpty else { return "no owner" }
        let extra = (owners.totalCount ?? owners.data.count) - owners.data.count
        return owners.data.map(person).joined(separator: ", ") + (extra > 0 ? " and \(extra) more" : "")
    }

    static func codes(_ controls: [ControlSummary]?, total: Int? = nil) -> String {
        guard let controls, !controls.isEmpty else { return "" }
        let extra = (total ?? controls.count) - controls.count
        return "; controls " + controls.map(\.code).joined(separator: ", ") + (extra > 0 ? " and \(extra) more" : "")
    }

    static func day(_ stamp: String?) -> String { stamp.map { String($0.prefix(10)) } ?? "?" }

    static func today() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter.string(from: Date())
    }

    static let workspaceField = JSONSchema.integer("The workspace's ID. The account's primary workspace when left out.", minimum: 1)
    static let limitField = JSONSchema.integer("How many at most, one page. 100 when left out.", minimum: 1, maximum: 500)
    static let cursorField = JSONSchema.string("Where the next page starts, as the last result's cursor gave it.")
}

extension Drata {
    struct Controls: ServiceOperation {
        struct Input: Decodable, Sendable { let workspace: Int?, framework: String?, notReady: Bool?, limit: Int?, cursor: String? }
        static let name = "controls"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "A workspace's controls, with whether each is ready, has evidence, a policy, a test and an owner, its owners and frameworks; names those not ready or without an owner."
        static let input = JSONSchema.object([
            "workspace": Drata.workspaceField,
            "framework": .string("Only controls tagged with this framework, as Drata names it, such as SOC_2, ISO270012022 or CYBER_ESSENTIALS."),
            "notReady": .boolean("Only controls Drata says are not ready."),
            "limit": Drata.limitField, "cursor": Drata.cursorField,
        ])

        struct Flags: Codable, Sendable { let hasEvidence: Bool?; let hasPolicy: Bool?; let isReady: Bool?; let hasOwner: Bool?; let isMonitored: Bool? }
        struct Control: Codable, Sendable {
            let id: Int
            let code: String
            let name: String
            let updatedAt: String?
            let frameworkTags: [String]?
            let flags: Flags?
            let owners: Owners?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let paging = try Drata.paging(input.limit, input.cursor)
            let framework = try input.framework.map { value in
                let tag = value.trimmingCharacters(in: .whitespaces).uppercased()
                guard (2...40).contains(tag.count), tag.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
                    throw ServiceError.input("Give the framework as Drata tags it, such as SOC_2, ISO270012022 or CYBER_ESSENTIALS.")
                }
                return tag
            }
            let workspace = try await Drata.workspace(input.workspace, on: service)
            var query = Drata.pageQuery(paging)
            query["isArchived"] = "false"
            if input.notReady == true { query["isReady"] = "false" }
            let page = try await Drata.list(Drata.controls, ["workspaces", String(workspace.id), "controls"], query: query,
                                            repeated: ["expand[]": ["flags", "frameworkTags", "owners"]], limit: paging.size, as: Control.self, on: service)
            let controls = framework.map { tag in page.data.filter { $0.frameworkTags?.contains(tag) == true } } ?? page.data
            let notReady = controls.filter { $0.flags?.isReady != true }
            let ownerless = controls.filter { $0.flags?.hasOwner == false || $0.owners?.data.isEmpty == true }
            let noEvidence = controls.filter { $0.flags?.hasEvidence == false }
            var text = "\(Drata.named(workspace)), read \(Drata.today()): \(AccessCheck.count(controls.count, "control", "controls"))"
            if input.notReady == true { text += " not ready" }
            if let framework { text += " tagged \(framework), of \(page.data.count) read" }
            text += page.pagination?.totalCount.map { " (Drata counted \($0)\(framework == nil ? "" : " before the framework filter"))" } ?? ""
            text += ": \(controls.count - notReady.count) ready, \(notReady.count) not ready, \(ownerless.count) without an owner, \(noEvidence.count) without evidence."
            let exceptions = controls.filter { control in notReady.contains { $0.id == control.id } || ownerless.contains { $0.id == control.id } }
            for control in exceptions.prefix(60) {
                var gaps: [String] = []
                if control.flags?.isReady != true { gaps.append("not ready") }
                if control.flags?.hasEvidence == false { gaps.append("no evidence") }
                if control.flags?.hasPolicy == false { gaps.append("no policy") }
                if control.flags?.isMonitored == false { gaps.append("no test") }
                let tags = (control.frameworkTags ?? []).joined(separator: ", ")
                text += "\n\(control.code) \(control.name)\(gaps.isEmpty ? "" : " [\(gaps.joined(separator: ", "))]") — \(Drata.people(control.owners))\(tags.isEmpty ? "" : "; \(tags)")"
            }
            if exceptions.count > 60 { text += "\n… and \(exceptions.count - 60) more in the structured result." }
            text += Drata.more(page.pagination, shown: page.data.count)
            struct Kept: Encodable { let workspace: Int, framework: String?, total: Int?, cursor: String?, controls: [Control] }
            return try ServiceResult(text: text, structured: Kept(workspace: workspace.id, framework: framework, total: page.pagination?.totalCount,
                                                                  cursor: page.pagination?.cursor, controls: controls))
        }
    }

    struct MonitoringTests: ServiceOperation {
        struct Input: Decodable, Sendable { let workspace: Int?, result: String?, limit: Int?, cursor: String? }
        static let name = "monitoring-tests"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "A workspace's automated monitoring tests with a given latest result, failed when left out: since when each has failed, when it last passed, and the controls it tests."
        static let results = ["failed", "error", "passed", "all"]
        static let input = JSONSchema.object([
            "workspace": Drata.workspaceField,
            "result": .string("Which tests by their latest result. failed when left out.", oneOf: results),
            "limit": Drata.limitField, "cursor": Drata.cursorField,
        ])

        struct Test: Codable, Sendable {
            let id: Int
            let testId: Int?
            let name: String
            let checkResultStatus: String?
            let checkStatus: String?
            let lastPassedAt: String?
            let failedSince: String?
            let controls: [ControlSummary]?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let paging = try Drata.paging(input.limit, input.cursor)
            let result = try ServiceInput.oneOf(input.result ?? "failed", Self.results, "result")
            let workspace = try await Drata.workspace(input.workspace, on: service)
            var query = Drata.pageQuery(paging)
            if result != "all" { query["checkResultStatus"] = result.uppercased() }
            let page = try await Drata.list(Drata.monitors, ["workspaces", String(workspace.id), "monitoring-tests"], query: query,
                                            repeated: ["expand[]": ["controls"]], limit: paging.size, as: Test.self, on: service)
            let tests = page.data.sorted { ($0.failedSince ?? "~") < ($1.failedSince ?? "~") }
            let counted = page.pagination?.totalCount ?? tests.count
            var text = "\(Drata.named(workspace)), read \(Drata.today()): \(AccessCheck.count(counted, "monitoring test", "monitoring tests"))"
            text += result == "all" ? "." : " with the latest result \(result)."
            for test in tests.prefix(80) {
                text += "\n\(test.name) [\(test.checkResultStatus ?? "?"), \(test.checkStatus ?? "?")]"
                if let since = test.failedSince { text += " failing since \(Drata.day(since))" }
                text += test.lastPassedAt.map { ", last passed \(Drata.day($0))" } ?? ", never passed"
                text += Drata.codes(test.controls)
            }
            if tests.count > 80 { text += "\n… and \(tests.count - 80) more in the structured result." }
            text += Drata.more(page.pagination, shown: tests.count)
            struct Kept: Encodable { let workspace: Int, result: String, total: Int?, cursor: String?, tests: [Test] }
            return try ServiceResult(text: text, structured: Kept(workspace: workspace.id, result: result, total: page.pagination?.totalCount,
                                                                  cursor: page.pagination?.cursor, tests: tests))
        }
    }

    struct Evidence: ServiceOperation {
        struct Input: Decodable, Sendable { let workspace: Int?, status: String?, limit: Int?, cursor: String? }
        static let name = "evidence"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "A workspace's evidence library: items needing attention, or all, with status, renewal date and schedule, owners and the controls they support."
        static let statuses = ["attention", "all"]
        static let attention = ["NEEDS_ARTIFACT", "EXPIRED", "EXPIRING_SOON", "TEST_FAILED", "TEST_ERROR"]
        static let input = JSONSchema.object([
            "workspace": Drata.workspaceField,
            "status": .string("attention for items missing an artifact, expired, expiring soon or with a failing test; all for every item. attention when left out.", oneOf: statuses),
            "limit": Drata.limitField, "cursor": Drata.cursorField,
        ])

        struct Item: Codable, Sendable {
            let id: Int
            let name: String
            let status: String?
            let renewalDate: String?
            let renewalScheduleType: String?
            let updatedAt: String?
            let owners: Owners?
            let controls: LinkedControls?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let paging = try Drata.paging(input.limit, input.cursor)
            let status = try ServiceInput.oneOf(input.status ?? "attention", Self.statuses, "status")
            let workspace = try await Drata.workspace(input.workspace, on: service)
            var repeated = ["expand[]": ["owners", "controls"]]
            if status == "attention" { repeated["evidenceStatuses[]"] = Self.attention }
            let page = try await Drata.list(Drata.evidence, ["workspaces", String(workspace.id), "evidence"],
                                            query: Drata.pageQuery(paging, counted: false), repeated: repeated, limit: paging.size, as: Item.self, on: service)
            let items = page.data.sorted { ($0.renewalDate ?? "~") < ($1.renewalDate ?? "~") }
            let today = Drata.today()
            let overdue = items.filter { ($0.renewalDate.map { String($0.prefix(10)) } ?? "~") < today }
            var text = "\(Drata.named(workspace)), read \(today): \(AccessCheck.count(items.count, "evidence item", "evidence items"))"
            text += status == "attention" ? " needing attention" : ""
            text += overdue.isEmpty ? "." : ", \(overdue.count) past their renewal date."
            for item in items.prefix(80) {
                text += "\n\(item.name) [\(item.status ?? "?"), renewal \(Drata.day(item.renewalDate)), \(item.renewalScheduleType ?? "no schedule")] — \(Drata.people(item.owners))"
                text += Drata.codes(item.controls?.data, total: item.controls?.totalCount)
            }
            if items.count > 80 { text += "\n… and \(items.count - 80) more in the structured result." }
            text += Drata.more(page.pagination, shown: items.count)
            struct Kept: Encodable { let workspace: Int, status: String, cursor: String?, evidence: [Item] }
            return try ServiceResult(text: text, structured: Kept(workspace: workspace.id, status: status, cursor: page.pagination?.cursor, evidence: items))
        }
    }

    struct Personnel: ServiceOperation {
        struct Input: Decodable, Sendable { let employment: String?, failingOnly: Bool?, limit: Int?, cursor: String? }
        static let name = "personnel"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Current or former personnel with their compliance checks: security training, accepted policies, MFA, background check, device checks and offboarding; counts each failing check and names who fails it."
        static let employments = ["current", "former", "all"]
        static let statuses = ["current": ["CURRENT_EMPLOYEE", "CURRENT_CONTRACTOR"], "former": ["FORMER_EMPLOYEE", "FORMER_CONTRACTOR"]]
        static let input = JSONSchema.object([
            "employment": .string("Current employees and contractors, former ones, or everyone. current when left out.", oneOf: employments),
            "failingOnly": .boolean("Only people whose overall compliance Drata marks as failing."),
            "limit": Drata.limitField, "cursor": Drata.cursorField,
        ])

        struct Check: Codable, Sendable {
            let type: String
            let status: String
            let expiresAt: String?
            let lastCheckedAt: String?
            let completionDate: String?
        }
        struct Person: Codable, Sendable {
            let id: Int
            let user: User?
            let employmentStatus: String?
            let startedAt: String?
            let separatedAt: String?
            let complianceChecks: [Check]?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let paging = try Drata.paging(input.limit, input.cursor)
            let employment = try ServiceInput.oneOf(input.employment ?? "current", Self.employments, "employment")
            var repeated = ["expand[]": ["complianceChecks", "user"]]
            if let statuses = Self.statuses[employment] { repeated["employmentStatus[]"] = statuses }
            if input.failingOnly == true { repeated["complianceStatus[]"] = ["FAIL"] }
            let page = try await Drata.list(Drata.personnel, ["personnel"], query: Drata.pageQuery(paging), repeated: repeated,
                                            limit: paging.size, as: Person.self, on: service)
            // The overall check repeats the others; a failing one is any Drata does not pass or excuse.
            func failing(_ person: Person) -> [Check] {
                (person.complianceChecks ?? []).filter { $0.type != "FULL_COMPLIANCE" && ["FAIL", "MISCONFIGURED"].contains($0.status) }
            }
            var byCheck: [String: Int] = [:]
            for person in page.data { for check in failing(person) { byCheck[check.type, default: 0] += 1 } }
            let counted = page.pagination?.totalCount ?? page.data.count
            var text = "Read \(Drata.today()): \(AccessCheck.count(counted, "person", "people"))\(employment == "all" ? "" : " \(employment)")"
            text += input.failingOnly == true ? " failing compliance." : "."
            text += byCheck.isEmpty ? " No failing checks among those shown."
                : " Failing checks: " + byCheck.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + "."
            let shown = page.data.filter { !failing($0).isEmpty || employment == "former" }
            for person in shown.prefix(80) {
                text += "\n\(Drata.person(person.user)) [\(person.employmentStatus ?? "?")], started \(Drata.day(person.startedAt))"
                if let left = person.separatedAt { text += ", left \(Drata.day(left))" }
                let checks = failing(person).map { check in check.type + (check.expiresAt.map { " (expired \(Drata.day($0)))" } ?? "") }
                text += checks.isEmpty ? "" : ": failing " + checks.joined(separator: ", ")
                if employment == "former", let offboarding = person.complianceChecks?.first(where: { $0.type == "OFFBOARDING" }) {
                    text += "; offboarding \(offboarding.status)\(offboarding.completionDate.map { " \(Drata.day($0))" } ?? "")"
                }
            }
            if shown.count > 80 { text += "\n… and \(shown.count - 80) more in the structured result." }
            text += Drata.more(page.pagination, shown: page.data.count)
            struct Kept: Encodable { let employment: String, total: Int?, cursor: String?, failingChecks: [String: Int], personnel: [Person] }
            return try ServiceResult(text: text, structured: Kept(employment: employment, total: page.pagination?.totalCount,
                                                                  cursor: page.pagination?.cursor, failingChecks: byCheck, personnel: page.data))
        }
    }

    struct Vendors: ServiceOperation {
        struct Input: Decodable, Sendable { let review: String?, limit: Int?, cursor: String? }
        static let name = "vendors"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The vendors in use, with risk, criticality, impact, personal data, sub-processor, MFA, renewal date and review status, and who owns each; names those overdue for review."
        static let reviews = ["overdue": "OVERDUE", "due-soon": "DUE_SOON"]
        static let input = JSONSchema.object([
            "review": .string("Only vendors whose next review is overdue, or due soon.", oneOf: ["overdue", "due-soon"]),
            "limit": Drata.limitField, "cursor": Drata.cursorField,
        ])

        struct Vendor: Codable, Sendable {
            let id: Int
            let name: String
            let risk: String?
            let critical: Bool?
            let status: String?
            let impactLevel: String?
            let hasPii: Bool?
            let isSubProcessor: Bool?
            let passwordMfaEnabled: Bool?
            let renewalDate: String?
            let renewalDateStatus: String?
            let confirmedAt: String?
            let user: User?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let paging = try Drata.paging(input.limit, input.cursor)
            var repeated = ["expand[]": ["vendorUser"], "statuses[]": ["CURRENT"]]
            if let review = input.review {
                let chosen = try ServiceInput.oneOf(review, ["overdue", "due-soon"], "review")
                repeated["nextReviewDeadlineStatus[]"] = [Self.reviews[chosen]!]
            }
            let page = try await Drata.list(Drata.vendors, ["vendors"], query: Drata.pageQuery(paging), repeated: repeated, limit: paging.size, as: Vendor.self, on: service)
            let order = ["HIGH": 0, "MODERATE": 1, "LOW": 2]
            let vendors = page.data.sorted { (order[$0.risk ?? ""] ?? 3, $0.name) < (order[$1.risk ?? ""] ?? 3, $1.name) }
            let counted = page.pagination?.totalCount ?? vendors.count
            let today = Drata.today()
            let overdue = vendors.filter { ($0.renewalDate.map { String($0.prefix(10)) } ?? "~") < today }
            var text = "Read \(today): \(AccessCheck.count(counted, "vendor", "vendors")) in use"
            text += input.review.map { " with a review \($0)" } ?? ""
            text += ": \(vendors.filter { $0.risk == "HIGH" }.count) high risk, \(vendors.filter { $0.critical == true }.count) critical"
            text += overdue.isEmpty ? "." : ", \(overdue.count) past their renewal date."
            for vendor in vendors.prefix(80) {
                var traits = ["\(vendor.risk ?? "unrated") risk"]
                if vendor.critical == true { traits.append("critical") }
                if let impact = vendor.impactLevel { traits.append("impact \(impact)") }
                if let status = vendor.status { traits.append(status) }
                text += "\n\(vendor.name) [\(traits.joined(separator: ", "))]"
                var facts: [String] = []
                if vendor.hasPii == true { facts.append("personal data") }
                if vendor.isSubProcessor == true { facts.append("sub-processor") }
                if vendor.passwordMfaEnabled == false { facts.append("no MFA") }
                if !facts.isEmpty { text += " " + facts.joined(separator: ", ") + ";" }
                text += " renewal \(Drata.day(vendor.renewalDate))\(vendor.renewalDateStatus.map { " (\($0))" } ?? "")"
                text += vendor.user.map { "; owner \(Drata.person($0))" } ?? "; no owner"
            }
            if vendors.count > 80 { text += "\n… and \(vendors.count - 80) more in the structured result." }
            text += Drata.more(page.pagination, shown: vendors.count)
            struct Kept: Encodable { let total: Int?, cursor: String?, vendors: [Vendor] }
            return try ServiceResult(text: text, structured: Kept(total: page.pagination?.totalCount, cursor: page.pagination?.cursor, vendors: vendors))
        }
    }

    struct Risks: ServiceOperation {
        struct Input: Decodable, Sendable { let status: String?, limit: Int?, cursor: String? }
        static let name = "risks"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The risk register, highest residual score first: each risk's treatment, inherent and residual score, owners, mapped controls and target date; names untreated risks and treatments past their date."
        static let statuses = ["active", "closed", "all"]
        static let input = JSONSchema.object([
            "status": .string("Active, closed or all risks. active when left out.", oneOf: statuses),
            "limit": Drata.limitField, "cursor": Drata.cursorField,
        ])

        struct Risk: Codable, Sendable {
            let id: Int
            let riskId: String
            let title: String
            let treatmentPlan: String?
            let score: Double?
            let residualScore: Double?
            let anticipatedCompletionDate: String?
            let completionDate: String?
            let status: String?
            let owners: Owners?
            let controls: LinkedControls?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let paging = try Drata.paging(input.limit, input.cursor)
            let status = try ServiceInput.oneOf(input.status ?? "active", Self.statuses, "status")
            var query = Drata.pageQuery(paging)
            query["sort"] = "residualScore"
            query["sortDir"] = "DESC"
            var repeated = ["expand[]": ["owners", "controls"]]
            if status != "all" { repeated["status[]"] = [status.uppercased()] }
            let page = try await Drata.list(Drata.risks, ["risks-search"], query: query, repeated: repeated, limit: paging.size, as: Risk.self, on: service)
            let today = Drata.today()
            let late = page.data.filter { $0.completionDate == nil && ($0.anticipatedCompletionDate.map { String($0.prefix(10)) } ?? "~") < today }
            let untreated = page.data.filter { $0.treatmentPlan == "UNTREATED" }
            let counted = page.pagination?.totalCount ?? page.data.count
            var text = "Read \(today): \(AccessCheck.count(counted, "risk", "risks"))\(status == "all" ? "" : " \(status)"): "
            text += "\(untreated.count) untreated, \(late.count) with treatment past its target date, \(page.data.filter { $0.owners?.data.isEmpty != false }.count) without an owner."
            for risk in page.data.prefix(80) {
                text += "\n\(risk.riskId) \(risk.title) [\(risk.treatmentPlan ?? "?"), score \(AccessCheck.whole(risk.score) ?? "?") → residual \(AccessCheck.whole(risk.residualScore) ?? "?"), \(risk.status ?? "?")]"
                text += " — \(Drata.people(risk.owners))"
                if let done = risk.completionDate { text += "; treated \(Drata.day(done))" } else if let due = risk.anticipatedCompletionDate {
                    text += "; due \(Drata.day(due))\(late.contains { $0.id == risk.id } ? " (late)" : "")"
                }
                text += Drata.codes(risk.controls?.data, total: risk.controls?.totalCount)
            }
            if page.data.count > 80 { text += "\n… and \(page.data.count - 80) more in the structured result." }
            text += Drata.more(page.pagination, shown: page.data.count)
            struct Kept: Encodable { let status: String, total: Int?, cursor: String?, risks: [Risk] }
            return try ServiceResult(text: text, structured: Kept(status: status, total: page.pagination?.totalCount, cursor: page.pagination?.cursor, risks: page.data))
        }
    }
}

extension Drata {
    /// Lists the workspaces, then reads one of each list the tools read, in the primary workspace where it is one's,
    /// and says what to change for each that fails. Drata does not tell a key its own scopes, so it can only advise
    /// keeping them to these.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Lists the workspaces, then tries each list the tools read once, one record each, and says what to give the key for what does not work. It sends only reads."
        static let input = JSONSchema.object([:])

        struct Empty: Decodable, Sendable {}

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(Drata.fixes)
            var workspace: Workspace? = nil
            var listed: Int? = nil
            var rejected = false
            await check.probe("Workspaces (\(Drata.workspaces.label))", forbidden: Drata.missing(Drata.workspaces)) { () async throws -> String in
                do {
                    let found = try await service.get(["workspaces"], query: Drata.workspaceQuery, as: List<Workspace>.self).data
                    listed = found.count
                    workspace = Drata.primary(found)
                    guard !found.isEmpty else { return "none listed" }
                    return found.map { "\($0.name ?? "?") (\($0.id))\($0.primary == true ? ", primary" : "")" }.joined(separator: "; ")
                } catch ServiceError.rejected(let reason) { rejected = true; throw ServiceError.rejected(reason) }
            }
            if rejected { return try check.result() }
            let one = ["size": "1"]
            if let workspace {
                let base = ["workspaces", String(workspace.id)]
                for (permission, path) in [(Drata.controls, "controls"), (Drata.monitors, "monitoring-tests"), (Drata.evidence, "evidence")] {
                    await check.probe("\(permission.what.prefix(1).uppercased() + permission.what.dropFirst()) (\(permission.label))",
                                      forbidden: Drata.missing(permission)) { () async throws -> String in
                        _ = try await service.get(base + [path], query: one, as: List<Empty>.self)
                        return "can be read in workspace \(workspace.id)"
                    }
                }
            } else {
                let why = switch listed {
                case nil: "which Pion could not list: give the key Read on **\(Drata.workspaces.label)**, or give each call the workspace's ID."
                case 0?: "and Drata lists none for this key."
                default: "and Drata marks none of those listed as primary: give each call the workspace's ID."
                }
                check.fail("Controls, monitoring tests and evidence", "they are read in a workspace, " + why)
            }
            for (permission, path) in [(Drata.personnel, "personnel"), (Drata.vendors, "vendors"), (Drata.risks, "risks-search")] {
                await check.probe("\(permission.what.prefix(1).uppercased() + permission.what.dropFirst()) (\(permission.label))",
                                  forbidden: Drata.missing(permission)) { () async throws -> String in
                    do { _ = try await service.get([path], query: one, as: List<Empty>.self) } catch ServiceError.status(402, _) {
                        throw ServiceError.input(Drata.unpaid(permission))
                    }
                    return "can be read"
                }
            }
            check.note("Drata does not tell a key which permissions it holds, so Pion cannot see whether it holds more than these. Keep its Access on Custom, with Read on only the permissions in Setup Steps, never All read and write: these tools never change Drata.")
            return try check.result()
        }
    }
}
