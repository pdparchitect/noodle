// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Vanta: a compliance program as Vanta keeps it, its frameworks' progress and controls' owners, the automated tests
/// that fail with the resources that fail them, people's security tasks, policies' approvals, documents and vendors,
/// as evidence for SOC 2 and ISO 27001 readiness. Read through a Manage Vanta application's client ID and secret,
/// exchanged for an hour's token asked for `vanta-api.all:read` alone, so it reads whatever the application could
/// otherwise change. Vanta keeps one token per application: another program using the same one revokes Pion's.
///
/// The tool's guide is Incubator/Pion/docs/tools/vanta.md. Change it with the setup steps or operations here.
public enum Vanta {
    public static let preset = ToolDefinition(
        id: "5d2cf5bb-8621-41a5-85c6-5f17c1a2f6a9", name: "Vanta",
        summary: "A Vanta compliance program: frameworks and controls, failing tests and what fails them, people's security tasks, policies, documents and vendors, read-only.",
        defaultInstructions: """
        Use Vanta for evidence of how ready a compliance program is, as Vanta tracks it. frameworks shows each \
        framework's progress, and one framework's controls with their owners; failing-tests lists the automated tests \
        that need attention, most urgent first, with the resources that fail each; people counts security training, \
        policy acceptance, background checks and device monitoring across current staff and names who is overdue; \
        policies lists each policy with when it was last approved; documents lists the evidence documents and those \
        needing an upload; vendors lists vendors by risk with their security reviews. Vanta's view is only as good as its \
        integrations: confirm a sampled item in the system it comes from before relying on it. Record each finding as \
        evidence, citing the item's name or ID and the date read. These tools only read. When a tool is refused, run \
        check-access and tell the champion exactly what it says to change.

        ## Caveats

        - Unless you ask for everything, reads stop at 1,000 people, 500 tests, documents, vendors and controls, and 300 \
        policies, and say so: a larger population is counted only from those.
        - As a rule failing resources are read for the first ten tests listed only: the others have them too.
        """,
        iconName: "vanta",
        configuration: .connection(.init(endpoint: URL(string: "https://api.vanta.com/v1")!,
                                         clientCredentials: ClientCredentialsPreset(tokenEndpointTemplate: "https://api.vanta.com/oauth/token", scope: scope, jsonBody: true),
                                         adapter: "vanta")),
        setup: setup)

    /// The one scope the token is asked for: every read of the Manage Vanta API, and nothing that changes it.
    static let scope = "vanta-api.all:read"

    static let setup = [
        "In Vanta, as an Admin, open **Settings › Developer Console** at [app.vanta.com/settings/developer-console](https://app.vanta.com/settings/developer-console), or the same path on app.eu.vanta.com or app.aus.vanta.com for a tenant in Europe or Australia, and choose **Create**.",
        "Choose the app type **Manage Vanta**, name it Pion, and save. Keep it for Pion alone: Vanta allows one token per application, so another program using it and Pion would sign each other out.",
        "Choose **Generate client secret** and copy the **Client ID** and **Client Secret** here. Pion asks only for the `\(scope)` scope, which reads and cannot change anything. Then ask an agent to run check-access.",
    ]

    public static let adapter = OperationAdapter(operations: [IssueAccessToken(), Frameworks(), FailingTests(), People(), Policies(), Documents(),
                                                              Vendors(), CheckAccess()])

    // MARK: Reading

    /// Items asked for in each page: the most Vanta gives.
    static let pageSize = 100

    /// One page of a Vanta listing.
    struct Page<Item: Decodable>: Decodable {
        struct Results: Decodable {
            struct Info: Decodable { let endCursor: String?, hasNextPage: Bool? }
            let data: [Item]?, pageInfo: Info?
        }
        let results: Results?
    }

    /// Every item of a listing, page by page, up to `pages`: the items, and whether every one was read.
    static func all<Item: Decodable>(_ service: ServiceClient, _ path: [String], query: [String: String?] = [:], repeated: [String: [String]] = [:],
                                     pageSize: Int = Vanta.pageSize, pages: Int) async throws -> (items: [Item], complete: Bool) {
        var items: [Item] = [], cursor: String?
        for _ in 0..<pages {
            var asked = query
            asked["pageSize"] = String(pageSize)
            asked["pageCursor"] = cursor
            let page = try await service.get(path, query: asked, repeated: repeated, as: Page<Item>.self)
            guard let results = page.results, let data = results.data else { throw ServiceError.unreadable }
            items += data
            guard results.pageInfo?.hasNextPage == true, let next = results.pageInfo?.endCursor, !next.isEmpty else { return (items, true) }
            cursor = next
        }
        return (items, false)
    }

    /// An ID as Vanta gives them, such as soc2 or inventory-list-owners.
    static func identifier(_ value: String, _ name: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 100, value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) else {
            throw ServiceError.input("Give \(name) as Vanta's ID, such as soc2 or iso27001_2022, as frameworks lists it.")
        }
        return value
    }

    static func limit(_ value: Int?, _ fallback: Int, _ most: Int, _ what: String) throws -> Int {
        try ReadLimit.listed(value, fallback, maximum: most, "List between 1 and \(most) \(what).")
    }

    /// A date as the day alone.
    static func day(_ time: String?) -> String { time.map { String($0.prefix(10)) } ?? "?" }

    /// Whole days from `time` to now; negative when it is ahead.
    static func days(since time: String?, now: Date = Date()) -> Int? {
        ServiceAlert.time(time).map { Int((now.timeIntervalSince($0) / 86_400).rounded(.down)) }
    }

    /// A first-N-of-M heading for a list.
    static func heading(_ what: String, shown: Int, of total: Int) -> String {
        "\(what) (\(shown < total ? "first \(shown) of \(total)" : String(total)))"
    }

    /// A note that a population was cut short at what was read.
    static func partial(_ complete: Bool, _ read: Int, _ what: String) -> String {
        complete ? "" : " Only the first \(read) \(what) were read; the counts cover only those."
    }

    struct Owner: Codable { let id: String?, displayName: String?, emailAddress: String? }

    /// The answer when the program has no framework `wanted`, naming those it has, so a mistyped ID reads as one
    /// rather than as an empty, clean population.
    static func missing(_ wanted: String, _ frameworks: [Framework]) throws -> ServiceResult {
        try ServiceResult(text: "The Vanta program has no framework \(wanted); it has " + (frameworks.isEmpty ? "none."
            : frameworks.map(\.id).joined(separator: ", ") + "."), structured: ["frameworks": frameworks.map(\.id)])
    }

    /// `missing`'s answer when a framework was asked for and the program has no such framework; nil otherwise.
    static func unknown(framework wanted: String?, on service: ServiceClient) async throws -> ServiceResult? {
        guard let wanted else { return nil }
        let frameworks: (items: [Framework], complete: Bool) = try await all(service, ["frameworks"], pages: ReadLimit.most(3))
        return frameworks.items.contains { $0.id == wanted } ? nil : try missing(wanted, frameworks.items)
    }
}

// MARK: Frameworks and controls

extension Vanta {
    struct Framework: Codable {
        let id: String, displayName: String?, shorthandName: String?, status: String?
        let numControlsCompleted: Double?, numControlsTotal: Double?, numDocumentsPassing: Double?, numDocumentsTotal: Double?
        let numTestsPassing: Double?, numTestsTotal: Double?

        var line: String {
            func part(_ done: Double?, _ total: Double?, _ what: String) -> String {
                "\(AccessCheck.whole(done) ?? "?") of \(AccessCheck.whole(total) ?? "?") \(what)"
            }
            return "\(displayName ?? id) (\(id))\(status.map { ", \($0)" } ?? ""): " + [
                part(numControlsCompleted, numControlsTotal, "controls complete"), part(numDocumentsPassing, numDocumentsTotal, "documents passing"),
                part(numTestsPassing, numTestsTotal, "tests passing"),
            ].joined(separator: ", ") + "."
        }
    }

    struct Control: Codable { let id: String, externalId: String?, name: String?, domains: [String]?, owner: Owner? }

    struct Frameworks: ServiceOperation {
        struct Input: Decodable, Sendable { let framework: String?, limit: Int? }
        static let name = "frameworks"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The frameworks in the Vanta program, such as SOC 2 or ISO 27001, each with how many controls are complete and documents and tests passing; with a framework, its controls too, each with its owner, those without one first."
        static let input = JSONSchema.object([
            "framework": .string("A framework's ID, such as soc2 or iso27001_2022, as listed when left out, to list its controls. Every framework's progress when left out."),
            "limit": .integer("How many controls to list, at most. 50 when left out.", minimum: 1, maximum: 200),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let wanted = try input.framework.map { try Vanta.identifier($0, "framework") }
            let limit = try Vanta.limit(input.limit, 50, 200, "controls")
            let frameworks: (items: [Framework], complete: Bool) = try await Vanta.all(service, ["frameworks"], pages: ReadLimit.most(3))
            guard let wanted else {
                struct Report: Encodable { let frameworks: [Framework] }
                let text = frameworks.items.isEmpty ? "The Vanta program has no frameworks." : frameworks.items.map(\.line).joined(separator: "\n")
                return try ServiceResult(text: text, structured: Report(frameworks: frameworks.items))
            }
            guard let framework = frameworks.items.first(where: { $0.id == wanted }) else { return try Vanta.missing(wanted, frameworks.items) }
            let controls: (items: [Control], complete: Bool) = try await Vanta.all(service, ["frameworks", framework.id, "controls"], pages: ReadLimit.most(5))
            let unowned = controls.items.filter { $0.owner == nil }
            let listed = (unowned + controls.items.filter { $0.owner != nil }).prefix(limit)
            struct Report: Encodable {
                let framework: Framework
                let controls: Int, unowned: Int, complete: Bool
                let listed: [Control]
            }
            var text = framework.line + "\n\(AccessCheck.count(controls.items.count, "control", "controls")), \(unowned.count) without an owner."
            text += Vanta.partial(controls.complete, controls.items.count, "controls")
            if !listed.isEmpty {
                text += "\n" + Vanta.heading("Controls", shown: listed.count, of: controls.items.count) + ":\n" + listed.map { control in
                    "- \(control.externalId.map { "\($0) " } ?? "")\(control.name ?? control.id): "
                        + (control.owner.map { "owner \($0.displayName ?? $0.id ?? "?")" } ?? "no owner")
                        + ((control.domains ?? []).isEmpty ? "" : " (\((control.domains ?? []).joined(separator: ", ")))")
                }.joined(separator: "\n")
            }
            return try ServiceResult(text: text, structured: Report(framework: framework, controls: controls.items.count, unowned: unowned.count,
                                                                    complete: controls.complete, listed: Array(listed)))
        }
    }
}

// MARK: Tests

extension Vanta {
    struct Test: Codable {
        struct Remediation: Codable { let status: String?, soonestRemediateByDate: String?, itemCount: Double? }
        let id: String, name: String?, status: String?, category: String?, integrations: [String]?, lastTestRunDate: String?
        let remediationStatusInfo: Remediation?, owner: Owner?
    }

    struct Entity: Codable { let id: String, displayName: String?, responseType: String?, createdDate: String?, lastUpdatedDate: String? }

    static let testStatuses = ["NEEDS_ATTENTION", "OK", "IN_PROGRESS", "INVALID", "NOT_APPLICABLE", "DEACTIVATED"]

    struct FailingTests: ServiceOperation {
        struct Input: Decodable, Sendable { let framework: String?, status: String?, limit: Int?, entities: Int? }
        static let name = "failing-tests"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Vanta's automated tests that need attention, soonest remediation deadline first, each with its category, integrations, owner, how many items fail and by when they must be fixed, and the resources failing the first ten, such as an account, bucket or person."
        static let input = JSONSchema.object([
            "framework": .string("Only tests of this framework, by its ID as frameworks lists it, such as soc2 or iso27001_2022."),
            "status": .string("Tests in this status. NEEDS_ATTENTION, the failing ones, when left out.", oneOf: Vanta.testStatuses),
            "limit": .integer("How many tests to list, at most. 25 when left out.", minimum: 1, maximum: 100),
            "entities": .integer("How many failing resources to read for each of the first ten failing tests; 0 for none. 10 when left out.", minimum: 0, maximum: 50),
        ])

        /// The most tests whose failing resources are read, each one more request.
        static var detailed: Int { ReadLimit.most(10) }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let framework = try input.framework.map { try Vanta.identifier($0, "framework") }
            let status = try ServiceInput.oneOf(input.status ?? "NEEDS_ATTENTION", Vanta.testStatuses, "status")
            let limit = try Vanta.limit(input.limit, 25, 100, "tests")
            let perTest = input.entities ?? ReadLimit.most(10)
            guard (0...50).contains(perTest) else { throw ServiceError.input("Read between 0 and 50 failing resources for each test.") }
            // Vanta answers an unknown framework with no tests, which would read as none failing.
            if let unknown = try await Vanta.unknown(framework: framework, on: service) { return unknown }
            let read: (items: [Test], complete: Bool) = try await Vanta.all(service, ["tests"], query: ["statusFilter": status, "frameworkFilter": framework],
                                                                           pages: ReadLimit.most(5))
            // Most urgent first: the soonest deadline, then those without one, by name.
            let tests = read.items.sorted { a, b in
                switch (ServiceAlert.time(a.remediationStatusInfo?.soonestRemediateByDate), ServiceAlert.time(b.remediationStatusInfo?.soonestRemediateByDate)) {
                case let (x?, y?) where x != y: x < y
                case (_?, nil): true
                case (nil, _?): false
                default: (a.name ?? a.id) < (b.name ?? b.id)
                }
            }
            let listed = Array(tests.prefix(limit))
            var failing: [String: [Entity]] = [:]
            if status == "NEEDS_ATTENTION", perTest > 0 {
                for test in listed.prefix(Self.detailed) {
                    failing[test.id] = try await Vanta.all(service, ["tests", test.id, "entities"], query: ["entityStatus": "FAILING"],
                                                           pageSize: min(Vanta.pageSize, perTest), pages: input.entities == nil ? ReadLimit.most(1) : 1).items
                }
            }
            let byRemediation = Dictionary(tests.map { ($0.remediationStatusInfo?.status ?? "unknown", 1) }, uniquingKeysWith: +)
            struct Listed: Encodable { let test: Test; let failing: [Entity]? }
            struct Report: Encodable { let status: String, framework: String?, total: Int, complete: Bool, byRemediation: [String: Int], tests: [Listed] }
            let report = Report(status: status, framework: framework, total: tests.count, complete: read.complete, byRemediation: byRemediation,
                                tests: listed.map { Listed(test: $0, failing: failing[$0.id]) })
            guard !tests.isEmpty else {
                return try ServiceResult(text: "No tests are \(status)\(framework.map { " for \($0)" } ?? "").", structured: report)
            }
            var text = "\(AccessCheck.count(tests.count, "test", "tests")) \(status)\(framework.map { " for \($0)" } ?? "")"
            text += ": " + byRemediation.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + "."
            text += Vanta.partial(read.complete, tests.count, "tests")
            text += "\n" + Vanta.heading("Most urgent", shown: listed.count, of: tests.count) + ":\n" + listed.map { test in
                let remediation = test.remediationStatusInfo
                var line = "- [\(remediation?.status ?? "?")\(remediation?.soonestRemediateByDate.map { ", fix by \(Vanta.day($0))" } ?? "")] \(test.name ?? test.id) (\(test.id))"
                line += ", " + [test.category, (test.integrations ?? []).isEmpty ? nil : (test.integrations ?? []).joined(separator: "/"),
                                test.owner.map { "owner \($0.displayName ?? $0.id ?? "?")" } ?? "no owner"].compactMap { $0 }.joined(separator: ", ")
                if let count = AccessCheck.whole(remediation?.itemCount) { line += ": \(count) failing" }
                line += ", last run \(Vanta.day(test.lastTestRunDate))"
                for entity in failing[test.id] ?? [] {
                    line += "\n    \(entity.responseType ?? "item") \(entity.displayName ?? entity.id), failing since \(Vanta.day(entity.createdDate))"
                }
                return line
            }.joined(separator: "\n")
            return try ServiceResult(text: text, structured: report)
        }
    }
}

// MARK: People

extension Vanta {
    struct Named: Codable { let name: String? }
    struct PersonTask: Codable {
        struct Disabled: Codable { let date: String?, reason: String? }
        let status: String?, dueDate: String?, completionDate: String?, disabled: Disabled?
        let incompleteTrainings: [Named]?, unacceptedPolicies: [Named]?
    }
    struct Person: Codable {
        struct Name: Codable { let display: String? }
        struct Employment: Codable { let status: String?, startDate: String?, jobTitle: String?, endDate: String? }
        struct Summary: Codable {
            struct Details: Codable {
                let completeTrainings: PersonTask?, acceptPolicies: PersonTask?, completeBackgroundChecks: PersonTask?, installDeviceMonitoring: PersonTask?
                let completeCustomTasks: PersonTask?, completeOffboardingCustomTasks: PersonTask?
            }
            let status: String?, dueDate: String?, details: Details?
        }
        let id: String, emailAddress: String?, name: Name?, employment: Employment?, tasksSummary: Summary?

        /// Each kind of task, as people call it, with the person's own.
        var tasks: [(kind: String, task: PersonTask?)] {
            let details = tasksSummary?.details
            return [("security training", details?.completeTrainings), ("policy acceptance", details?.acceptPolicies),
                    ("background check", details?.completeBackgroundChecks), ("device monitoring", details?.installDeviceMonitoring),
                    ("custom tasks", details?.completeCustomTasks), ("offboarding tasks", details?.completeOffboardingCustomTasks)]
        }
    }

    static let employments = ["CURRENT", "UPCOMING", "ON_LEAVE", "INACTIVE", "FORMER", "ALL"]

    struct People: ServiceOperation {
        struct Input: Decodable, Sendable { let employment: String?, show: String?, limit: Int? }
        static let name = "people"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Everyone Vanta tracks, current staff by default, with how many have completed, are due soon or are overdue on security training, policy acceptance, background checks and device monitoring, and those overdue or due soon listed with which trainings and policies they still owe."
        static let input = JSONSchema.object([
            "employment": .string("Whose tasks: CURRENT staff (when left out), UPCOMING joiners, ON_LEAVE, INACTIVE, FORMER, or ALL.", oneOf: Vanta.employments),
            "show": .string("Whom to list: attention, those overdue or due soon (when left out); overdue only; or all.", oneOf: ["attention", "overdue", "all"]),
            "limit": .integer("How many people to list, at most. 50 when left out.", minimum: 1, maximum: 200),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let employment = try ServiceInput.oneOf(input.employment ?? "CURRENT", Vanta.employments, "employment")
            let show = try ServiceInput.oneOf(input.show ?? "attention", ["attention", "overdue", "all"], "show")
            let limit = try Vanta.limit(input.limit, 50, 200, "people")
            let read: (items: [Person], complete: Bool) = try await Vanta.all(service, ["people"],
                query: ["employmentStatus": employment == "ALL" ? nil : employment], pages: ReadLimit.most(10))
            let people = read.items
            // Counts of each task's status, by kind of task; a disabled task counts as disabled whatever its status.
            var counts: [String: [String: Int]] = [:]
            for person in people {
                for (kind, task) in person.tasks {
                    guard let task else { continue }
                    counts[kind, default: [:]][task.disabled != nil ? "DISABLED" : task.status ?? "unknown", default: 0] += 1
                }
            }
            func owing(_ person: Person, _ statuses: Set<String>) -> [String] {
                person.tasks.compactMap { kind, task in
                    guard let task, task.disabled == nil, let status = task.status, statuses.contains(status) else { return nil }
                    let names = (task.incompleteTrainings ?? task.unacceptedPolicies ?? []).compactMap(\.name)
                    return "\(kind) \(status == "OVERDUE" ? "overdue" : "due soon")" + (task.dueDate.map { " (due \(Vanta.day($0)))" } ?? "")
                        + (names.isEmpty ? "" : ": " + names.prefix(10).joined(separator: ", ") + (names.count > 10 ? ", …" : ""))
                }
            }
            let wanted: Set<String> = show == "overdue" ? ["OVERDUE"] : ["OVERDUE", "DUE_SOON"]
            let matched = people.map { ($0, owing($0, wanted)) }.filter { show == "all" || !$0.1.isEmpty }
                .sorted { ($0.1.count, $1.0.name?.display ?? "") > ($1.1.count, $0.0.name?.display ?? "") }
            let listed = matched.prefix(limit)
            struct Listed: Encodable {
                let id: String, name: String?, email: String?, jobTitle: String?, employment: String?, started: String?, ended: String?
                let tasksStatus: String?, owing: [String]
            }
            struct Report: Encodable { let employment: String, total: Int, complete: Bool, tasks: [String: [String: Int]], show: String, matching: Int, people: [Listed] }
            let report = Report(employment: employment, total: people.count, complete: read.complete, tasks: counts, show: show, matching: matched.count,
                                people: listed.map { person, owes in
                Listed(id: person.id, name: person.name?.display, email: person.emailAddress, jobTitle: person.employment?.jobTitle,
                       employment: person.employment?.status, started: person.employment?.startDate, ended: person.employment?.endDate,
                       tasksStatus: person.tasksSummary?.status, owing: owes)
            })
            var text = AccessCheck.count(people.count, "person", "people") + (employment == "ALL" ? "." : ", employment \(employment).")
            text += Vanta.partial(read.complete, people.count, "people")
            let order = ["COMPLETE", "DUE_SOON", "OVERDUE", "NONE", "DISABLED"]
            let words = ["COMPLETE": "complete", "DUE_SOON": "due soon", "OVERDUE": "overdue", "NONE": "none set", "DISABLED": "disabled"]
            for (kind, _) in people.first?.tasks ?? [] {
                guard let count = counts[kind] else { continue }
                text += "\n\(kind.prefix(1).uppercased() + kind.dropFirst()): " + count.sorted {
                    (order.firstIndex(of: $0.key) ?? order.count, $0.key) < (order.firstIndex(of: $1.key) ?? order.count, $1.key)
                }.map { "\($0.value) \(words[$0.key] ?? $0.key)" }.joined(separator: ", ") + "."
            }
            let what = show == "all" ? "All" : show == "overdue" ? "Overdue" : "Overdue or due soon"
            if matched.isEmpty { return try ServiceResult(text: text + "\n\(what): none.", structured: report) }
            text += "\n" + Vanta.heading(what, shown: listed.count, of: matched.count) + ":\n" + listed.map { person, owes in
                var line = "- \(person.name?.display ?? person.id)\(person.emailAddress.map { " <\($0)>" } ?? "")"
                line += [person.employment?.jobTitle, person.employment?.startDate.map { "started \(Vanta.day($0))" },
                         person.employment?.endDate.map { "left \(Vanta.day($0))" }].compactMap { $0 }.map { ", " + $0 }.joined()
                return line + (owes.isEmpty ? "" : ": " + owes.joined(separator: "; "))
            }.joined(separator: "\n")
            return try ServiceResult(text: text, structured: report)
        }
    }
}

// MARK: Policies, documents and vendors

extension Vanta {
    struct Policy: Codable {
        struct Version: Codable { let status: String? }
        let id: String, name: String?, status: String?, approvedAtDate: String?, latestVersion: Version?
    }

    struct Policies: ServiceOperation {
        struct Input: Decodable, Sendable { let maxAgeDays: Int?, show: String?, limit: Int? }
        static let name = "policies"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Every policy in Vanta with its status, when it was last approved and its latest version's state, flagging those never approved, approved longer ago than a year (or as asked), expired or needing remediation."
        static let input = JSONSchema.object([
            "maxAgeDays": .integer("An approval older than this many days is flagged. 365 when left out.", minimum: 30, maximum: 1095),
            "show": .string("Which to list: attention, those flagged (when left out); or all.", oneOf: ["attention", "all"]),
            "limit": .integer("How many policies to list, at most. 100 when left out.", minimum: 1, maximum: 200),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let maxAge = input.maxAgeDays ?? 365
            guard (30...1095).contains(maxAge) else { throw ServiceError.input("Give maxAgeDays between 30 and 1095.") }
            let show = try ServiceInput.oneOf(input.show ?? "attention", ["attention", "all"], "show")
            let limit = try Vanta.limit(input.limit, 100, 200, "policies")
            let read: (items: [Policy], complete: Bool) = try await Vanta.all(service, ["policies"], pages: ReadLimit.most(3))
            func issues(_ policy: Policy) -> [String] {
                var issues: [String] = []
                if policy.status == "NEEDS_REMEDIATION" { issues.append("needs remediation") }
                if let age = Vanta.days(since: policy.approvedAtDate) {
                    if age > maxAge { issues.append("approved \(age) days ago") }
                } else { issues.append("never approved") }
                if let state = policy.latestVersion?.status, ["EXPIRED", "RENEW_SOON"].contains(state) { issues.append("latest version \(state)") }
                return issues
            }
            let judged = read.items.map { ($0, issues($0)) }
            let flagged = judged.filter { !$0.1.isEmpty }
            let matched = (show == "all" ? flagged + judged.filter { $0.1.isEmpty } : flagged)
            let listed = matched.prefix(limit)
            struct Listed: Encodable { let policy: Policy; let issues: [String] }
            struct Report: Encodable { let total: Int, flagged: Int, maxAgeDays: Int, complete: Bool, policies: [Listed] }
            var text = "\(AccessCheck.count(read.items.count, "policy", "policies")), \(flagged.count) flagged (approval older than \(maxAge) days counts)."
            text += Vanta.partial(read.complete, read.items.count, "policies")
            if !listed.isEmpty {
                text += "\n" + Vanta.heading(show == "all" ? "All" : "Flagged", shown: listed.count, of: matched.count) + ":\n" + listed.map { policy, issues in
                    "- \(policy.name ?? policy.id): \(policy.status ?? "?"), approved \(policy.approvedAtDate.map { Vanta.day($0) } ?? "never")"
                        + (policy.latestVersion?.status.map { ", latest version \($0)" } ?? "") + (issues.isEmpty ? "" : " — " + issues.joined(separator: "; "))
                }.joined(separator: "\n")
            }
            return try ServiceResult(text: text, structured: Report(total: read.items.count, flagged: flagged.count, maxAgeDays: maxAge, complete: read.complete,
                                                                    policies: listed.map { Listed(policy: $0.0, issues: $0.1) }))
        }
    }

    struct Document: Codable { let id: String, title: String?, category: String?, uploadStatus: String?, uploadStatusDate: String?, ownerId: String?, url: String? }

    struct Documents: ServiceOperation {
        struct Input: Decodable, Sendable { let framework: String?, show: String?, limit: Int? }
        static let name = "documents"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The evidence documents Vanta asks for, counted by status, with those that need a document or an update listed with their category and since when."
        static let input = JSONSchema.object([
            "framework": .string("Only documents of this framework, by its ID as frameworks lists it, such as soc2 or iso27001_2022."),
            "show": .string("Which to list: attention, those needing a document or an update (when left out); or all.", oneOf: ["attention", "all"]),
            "limit": .integer("How many documents to list, at most. 50 when left out.", minimum: 1, maximum: 200),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let framework = try input.framework.map { try Vanta.identifier($0, "framework") }
            let show = try ServiceInput.oneOf(input.show ?? "attention", ["attention", "all"], "show")
            let limit = try Vanta.limit(input.limit, 50, 200, "documents")
            // Vanta answers an unknown framework with no documents, which would read as none missing.
            if let unknown = try await Vanta.unknown(framework: framework, on: service) { return unknown }
            let read: (items: [Document], complete: Bool) = try await Vanta.all(service, ["documents"],
                repeated: framework.map { ["frameworkMatchesAny": [$0]] } ?? [:], pages: ReadLimit.most(5))
            let needing = ["Needs document", "Needs update"]
            let matched = read.items.filter { show == "all" || needing.contains($0.uploadStatus ?? "") }
                .sorted { (needing.contains($0.uploadStatus ?? "") ? 0 : 1, $0.title ?? "") < (needing.contains($1.uploadStatus ?? "") ? 0 : 1, $1.title ?? "") }
            let listed = matched.prefix(limit)
            let byStatus = Dictionary(read.items.map { ($0.uploadStatus ?? "unknown", 1) }, uniquingKeysWith: +)
            struct Report: Encodable { let framework: String?, total: Int, complete: Bool, byStatus: [String: Int], show: String, matching: Int, documents: [Document] }
            var text = "\(AccessCheck.count(read.items.count, "document", "documents"))\(framework.map { " for \($0)" } ?? "")"
            text += byStatus.isEmpty ? "." : ": " + byStatus.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + "."
            text += Vanta.partial(read.complete, read.items.count, "documents")
            let what = show == "all" ? "All" : "Needing a document or an update"
            text += matched.isEmpty ? "\n\(what): none." : "\n" + Vanta.heading(what, shown: listed.count, of: matched.count) + ":\n" + listed.map { document in
                "- \(document.uploadStatus ?? "?"): \(document.title ?? document.id)\(document.category.map { " (\($0))" } ?? "")"
                    + (document.uploadStatusDate.map { ", since \(Vanta.day($0))" } ?? "")
            }.joined(separator: "\n")
            return try ServiceResult(text: text, structured: Report(framework: framework, total: read.items.count, complete: read.complete, byStatus: byStatus,
                                                                    show: show, matching: matched.count, documents: Array(listed)))
        }
    }

    struct Vendor: Codable {
        let id: String, name: String?, websiteUrl: String?, status: String?, inherentRiskLevel: String?, residualRiskLevel: String?
        let securityOwnerUserId: String?, lastSecurityReviewCompletionDate: String?, nextSecurityReviewDueDate: String?
    }

    static let vendorStatuses = ["MANAGED", "IN_PROCUREMENT", "ARCHIVED"]

    struct Vendors: ServiceOperation {
        struct Input: Decodable, Sendable { let status: String?, show: String?, limit: Int? }
        static let name = "vendors"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Vanta's vendor inventory, counted by inherent risk, each with its residual risk, security owner and last and next security review, flagging reviews overdue, critical and high-risk vendors never reviewed, and vendors without a security owner or risk score."
        static let input = JSONSchema.object([
            "status": .string("Vendors in this status: MANAGED (when left out), IN_PROCUREMENT or ARCHIVED.", oneOf: Vanta.vendorStatuses),
            "show": .string("Which to list: attention, those flagged (when left out); or all.", oneOf: ["attention", "all"]),
            "limit": .integer("How many vendors to list, at most. 50 when left out.", minimum: 1, maximum: 200),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let status = try ServiceInput.oneOf(input.status ?? "MANAGED", Vanta.vendorStatuses, "status")
            let show = try ServiceInput.oneOf(input.show ?? "attention", ["attention", "all"], "show")
            let limit = try Vanta.limit(input.limit, 50, 200, "vendors")
            let read: (items: [Vendor], complete: Bool) = try await Vanta.all(service, ["vendors"], repeated: ["statusMatchesAny": [status]], pages: ReadLimit.most(5))
            func issues(_ vendor: Vendor) -> [String] {
                var issues: [String] = []
                if let late = Vanta.days(since: vendor.nextSecurityReviewDueDate), late > 0 { issues.append("security review overdue by \(late) days") }
                if vendor.lastSecurityReviewCompletionDate == nil, ["CRITICAL", "HIGH"].contains(vendor.inherentRiskLevel ?? "") { issues.append("never reviewed") }
                if vendor.securityOwnerUserId == nil { issues.append("no security owner") }
                if vendor.inherentRiskLevel == "UNSCORED" { issues.append("risk not scored") }
                return issues
            }
            let risks = ["CRITICAL", "HIGH", "MEDIUM", "LOW", "UNSCORED"]
            func rank(_ vendor: Vendor) -> Int { risks.firstIndex(of: vendor.inherentRiskLevel ?? "") ?? risks.count }
            let judged = read.items.map { ($0, issues($0)) }.filter { show == "all" || !$0.1.isEmpty }
                .sorted { (rank($0.0), $0.0.name ?? "") < (rank($1.0), $1.0.name ?? "") }
            let listed = judged.prefix(limit)
            let byRisk = Dictionary(read.items.map { ($0.inherentRiskLevel ?? "unknown", 1) }, uniquingKeysWith: +)
            struct Listed: Encodable { let vendor: Vendor; let issues: [String] }
            struct Report: Encodable { let status: String, total: Int, complete: Bool, byRisk: [String: Int], show: String, matching: Int, vendors: [Listed] }
            var text = "\(AccessCheck.count(read.items.count, "vendor", "vendors")) \(status)"
            text += byRisk.isEmpty ? "." : ", by inherent risk: " + byRisk.sorted { (risks.firstIndex(of: $0.key) ?? 9, $0.key) < (risks.firstIndex(of: $1.key) ?? 9, $1.key) }
                .map { "\($0.value) \($0.key)" }.joined(separator: ", ") + "."
            text += Vanta.partial(read.complete, read.items.count, "vendors")
            let what = show == "all" ? "All" : "Flagged"
            text += judged.isEmpty ? "\n\(what): none." : "\n" + Vanta.heading(what, shown: listed.count, of: judged.count) + ":\n" + listed.map { vendor, issues in
                "- \(vendor.name ?? vendor.id): \(vendor.inherentRiskLevel ?? "?") inherent, \(vendor.residualRiskLevel ?? "?") residual risk"
                    + ", last review \(vendor.lastSecurityReviewCompletionDate.map { Vanta.day($0) } ?? "never"), next due \(vendor.nextSecurityReviewDueDate.map { Vanta.day($0) } ?? "unset")"
                    + (issues.isEmpty ? "" : " — " + issues.joined(separator: "; "))
            }.joined(separator: "\n")
            return try ServiceResult(text: text, structured: Report(status: status, total: read.items.count, complete: read.complete, byRisk: byRisk, show: show,
                                                                    matching: judged.count, vendors: listed.map { Listed(vendor: $0.0, issues: $0.1) }))
        }
    }
}

// MARK: Access

extension Vanta {
    static let fixes = AccessCheck.Fixes(
        rejected: "Vanta did not accept the application's token: the client secret is wrong or was rotated, the application was deleted, or another program got a token with the same application, which revokes Pion's. Give Pion a Manage Vanta application of its own in Settings › Developer Console, generate a new client secret, and enter both again in Settings › Tools.",
        forbidden: "Vanta accepted the token but refused this read, though vanta-api.all:read covers it: check this part of Vanta, such as vendor risk management, is in the organisation's plan and turned on. If it is, ask Vanta's support why the application may not read it.",
        rateLimited: "Vanta is limiting requests, 50 a minute for each application: wait a minute before trying again.")

    /// Reads the organisation the token belongs to, then one item of each listing the tools read.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Says which Vanta organisation the application belongs to, tries one item of each listing the tools read, frameworks, tests, people, policies, documents and vendors, and says what works and, for what does not, what to change. It sends only reads."
        static let input = JSONSchema.object([:])

        struct Item: Decodable {}

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(Vanta.fixes)
            struct Organization: Decodable { let id: String?, displayName: String?, region: String? }
            guard await check.probe("Organisation", {
                let organization = try await service.get(["organization"], as: Organization.self)
                return "\(organization.displayName ?? organization.id ?? "?")\(organization.region.map { ", in region \($0)" } ?? "")"
            }) else { return try check.result() }
            for (title, path, what) in [("Frameworks", "frameworks", "frameworks"), ("Tests", "tests", "failing-tests"), ("People", "people", "people"),
                                        ("Policies", "policies", "policies"), ("Documents", "documents", "documents"), ("Vendors", "vendors", "vendors")] {
                await check.probe("\(title), for \(what)") {
                    let page = try await service.get([path], query: ["pageSize": "1"], as: Page<Item>.self)
                    guard page.results?.data != nil else { throw ServiceError.unreadable }
                    return "can be read"
                }
            }
            check.note("Pion asks Vanta only for \(Vanta.scope), so its token reads and cannot change anything, whatever else the application may do.")
            return try check.result()
        }
    }
}
