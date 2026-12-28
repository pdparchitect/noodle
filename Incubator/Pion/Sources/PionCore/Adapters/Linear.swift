// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Linear, read through its GraphQL API with a personal API key, for audit evidence: issues by team, label, state and
/// date as the population of changes or incidents, one issue's history of state, assignee and label changes with who
/// made each and when, with its sub-issues, linked pull requests and comments, the teams and their workflow states, and
/// the workspace's members and sign-in settings. Every request is a query. check-access reads the key's own user and
/// one item of each kind.
///
/// The tool's guide is Incubator/Pion/docs/tools/linear.md. Change it with the setup steps or operations here.
public enum Linear {
    public static let preset = ToolDefinition(
        id: "9f8508d8-1fd7-4c58-be3a-d94a435f5f87", name: "Linear Audit", summary: "Issues and their history, teams and members, read-only, for audit evidence.",
        defaultInstructions: """
        Use Linear Audit for change and incident evidence: list issues by team, label, state and date as a population, then read \
        a sampled issue's history to show who moved it through each state and when, who it was assigned to, its labels, \
        sub-issues, linked pull requests and comments. List the teams with their workflow states, and the workspace's \
        members with their roles and its sign-in settings, for access reviews. Record each finding as evidence, citing the \
        issue identifier, the filter and when it was read. These tools only read. When a tool is refused, run check-access \
        and tell the champion exactly what it says to change.

        ## Caveats

        - Linear's audit log of sign-ins and setting changes is not read: only a workspace owner on the Enterprise plan \
        can open it, so ask the champion for it.
        - Some sign-in settings may be hidden from a Member. members then says so: treat them as unknown.
        """,
        iconName: "linear",
        // A personal API key goes in the Authorization header as it is, with no scheme before it.
        configuration: .connection(.init(endpoint: URL(string: "https://api.linear.app/graphql")!, tokenHeader: "Authorization", adapter: "linear")),
        setup: setup)

    static let setup = [
        "In Linear, a workspace admin invites a user for Pion, such as `pion@example.com`, as a **Member**, not an Admin, at **Settings › Administration › Members** ([linear.app/settings/members](https://linear.app/settings/members)). Add it to each private team whose issues are evidence; it sees public teams already.",
        "If members may not make API keys, an admin turns on **Member API keys** at **Settings › Administration › API** ([linear.app/settings/api](https://linear.app/settings/api)).",
        "Signed in as that user, open **Settings › Account › Security & access** ([linear.app/settings/account/security](https://linear.app/settings/account/security)) and create a personal API key named Pion. Choose restricted permissions with **Read** alone, and leave its teams at all teams, or the teams to read. Copy the key here; Linear shows it once. Then ask an agent to run check-access.",
    ]

    public static let adapter = OperationAdapter(operations: [Issues(), IssueHistory(), Teams(), Members(), CheckAccess()])

    /// A query and its variables, as Linear takes them.
    struct Request<Variables: Encodable>: Encodable { let query: String; let variables: Variables }
    struct NoVariables: Encodable {}

    /// Why Linear refused, from its errors' extensions where it says.
    struct Problem: Decodable {
        struct Extensions: Decodable { let type: String?, code: String?, statusCode: Int?, userPresentableMessage: String? }
        let message: String?
        let extensions: Extensions?
    }
    struct Problems: Decodable { let errors: [Problem]? }
    struct Answered<Answer: Decodable>: Decodable { let data: Answer? }

    /// Runs one query. Linear says why it refused in its errors, often with HTTP 400: one about the key is said as a
    /// refused key, one about permission as a missing permission, one about its limits as rate limiting, and any other
    /// as a refusal with its messages. An answer with errors is refused whole, though it may carry part of the data.
    static func ask<Answer: Decodable>(_ service: ServiceClient, _ query: String, _ variables: some Encodable = NoVariables(),
                                       as answer: Answer.Type = Answer.self) async throws -> Answer {
        let body = try JSONEncoder().encode(Request(query: query, variables: variables))
        let (data, _) = try await service.exchange([], method: "POST", body: body, returning: [400])
        if let problems = (try? JSONDecoder().decode(Problems.self, from: data))?.errors, let first = problems.first {
            let said = first.extensions?.userPresentableMessage ?? first.message
            let kind = [first.extensions?.type, first.extensions?.code].compactMap { $0?.lowercased() }.joined(separator: " ")
            let status = first.extensions?.statusCode
            if status == 401 || kind.contains("authentication") || kind.contains("unauthenticated") { throw ServiceError.rejected(said) }
            if status == 403 || kind.contains("forbidden") { throw ServiceError.forbidden(said) }
            if status == 429 || kind.contains("ratelimited") { throw ServiceError.rateLimited(said) }
            throw ServiceError.refused(problems.compactMap(\.message).prefix(3).joined(separator: "; "))
        }
        guard let answered = try? JSONDecoder().decode(Answered<Answer>.self, from: data), let result = answered.data else { throw ServiceError.unreadable }
        return result
    }

    /// The page size asked for, between 1 and `most`, or `standard` when left out.
    static func limit(_ value: Int?, standard: Int = 50, most: Int = 100) throws -> Int {
        try ReadLimit.listed(value, standard, maximum: most, "Ask for between 1 and \(most) at a time.")
    }

    /// A cursor from an earlier page, as Linear gave it.
    static func cursor(_ value: String?) throws -> String? {
        guard let value else { return nil }
        let cursor = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cursor.isEmpty, cursor.count <= 500 else { throw ServiceError.input("Give the cursor exactly as the last page's nextCursor gave it.") }
        return cursor
    }

    /// A name to match, such as a team key or label: not empty, on one line.
    static func name(_ value: String, _ what: String) throws -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100, !name.contains(where: \.isNewline) else { throw ServiceError.input("Give \(what) on one line, such as \(what == "a team key" ? "ENG" : "incident").") }
        return name
    }

    struct Person: Codable { let name: String?; let email: String? }
    struct Named: Codable { let name: String? }
    struct State: Codable { let name: String?; let type: String? }
    struct TeamRef: Codable { let key: String?; let name: String? }
    struct Labels: Codable { let nodes: [Named]? }
    struct PageInfo: Codable {
        let hasNextPage: Bool; let endCursor: String?
        var next: String? { hasNextPage ? endCursor : nil }
    }
    /// The most Linear gives in a page.
    static let largestPage = 250

    /// A day and time as Linear gives it, to the minute.
    static func when(_ value: String?) -> String { value.map { String($0.prefix(16)).replacingOccurrences(of: "T", with: " ") } ?? "?" }
}

extension Linear {
    /// Issues as a population: by team, label, workflow state type and a window on when they were created, updated or
    /// completed, a page at a time. Archived issues are included, since Linear archives closed ones on its own.
    struct Issues: ServiceOperation {
        struct Input: Decodable, Sendable {
            let team: String?, label: String?, states: [String]?, field: String?, since: String?, until: String?, limit: Int?, cursor: String?
        }
        static let name = "issues"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Issues by team, label, workflow state and a time window on when they were created, updated or completed, with their state, dates, creator, assignee and labels: a population of changes or incidents, a page at a time."
        static let states = ["triage", "backlog", "unstarted", "started", "completed", "canceled", "duplicate"]
        static let input = JSONSchema.object([
            "team": .string("A team's key, such as ENG, from the teams operation. Every team the key may read when left out."),
            "label": .string("A label's name, such as change or incident; any case."),
            "states": .array(.string("A workflow state type.", oneOf: states), "The state types to include, such as completed. All when left out."),
            "field": .string("Which time the window is on. created when left out.", oneOf: ["created", "updated", "completed"]),
            "since": .string("The window's start, in ISO 8601. 90 days ago when left out."),
            "until": .string("The window's end, in ISO 8601. Now when left out."),
            "limit": .integer("How many issues on this page. 50 when left out.", minimum: 1, maximum: 100),
            "cursor": .string("The nextCursor of the page before, to read the next one with the same filter."),
        ])

        static let query = """
        query Issues($filter: IssueFilter, $first: Int, $after: String) {
          issues(filter: $filter, first: $first, after: $after, includeArchived: true) {
            nodes {
              id identifier title url priorityLabel createdAt updatedAt startedAt completedAt canceledAt
              state { name type } team { key name } creator { name email } assignee { name email }
              labels(first: 20) { nodes { name } } parent { identifier }
            }
            pageInfo { hasNextPage endCursor }
          }
        }
        """

        struct Filter: Encodable {
            struct Text: Encodable { var eqIgnoreCase: String? = nil; var `in`: [String]? = nil }
            struct Key: Encodable { let key: Text }
            struct LabelName: Encodable { let name: Text }
            struct Some: Encodable { let some: LabelName }
            struct StateType: Encodable { let type: Text }
            struct Window: Encodable { let gte: String; let lte: String? }
            var team: Key?, labels: Some?, state: StateType?
            var createdAt: Window?, updatedAt: Window?, completedAt: Window?
        }
        struct Variables: Encodable { let filter: Filter; let first: Int; let after: String? }

        struct Parent: Codable { let identifier: String? }
        struct Issue: Codable {
            let id: String, identifier: String, title: String?, url: String?, priorityLabel: String?
            let createdAt: String?, updatedAt: String?, startedAt: String?, completedAt: String?, canceledAt: String?
            let state: State?, team: TeamRef?, creator: Person?, assignee: Person?, labels: Labels?, parent: Parent?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var filter = Filter()
            if let team = input.team { filter.team = .init(key: .init(eqIgnoreCase: try Linear.name(team, "a team key"))) }
            if let label = input.label { filter.labels = .init(some: .init(name: .init(eqIgnoreCase: try Linear.name(label, "a label")))) }
            if let states = input.states {
                guard !states.isEmpty else { throw ServiceError.input("Give at least one state type, or leave states out.") }
                filter.state = .init(type: .init(in: try states.map { try ServiceInput.oneOf($0, Self.states, "A state type") }))
            }
            let field = try ServiceInput.oneOf(input.field ?? "created", ["created", "updated", "completed"], "field")
            let window = Filter.Window(gte: try input.since.map(ServiceInput.time) ?? ServiceInput.daysAgo(90), lte: try input.until.map(ServiceInput.time))
            switch field {
            case "updated": filter.updatedAt = window
            case "completed": filter.completedAt = window
            default: filter.createdAt = window
            }
            let limit = try Linear.limit(input.limit)
            struct Page: Decodable { let nodes: [Issue]; let pageInfo: PageInfo }
            struct Answer: Decodable { let issues: Page }
            let (issues, next) = try await ReadLimit.followed(limit, size: Linear.largestPage, from: try Linear.cursor(input.cursor)) { first, after in
                let page = try await Linear.ask(service, Self.query, Variables(filter: filter, first: first, after: after), as: Answer.self).issues
                return (page.nodes, page.pageInfo.next)
            }
            struct Report: Encodable { let issues: [Issue]; let field: String; let since: String; let until: String?; let nextCursor: String? }
            let scope = [input.team.map { "in \($0)" }, input.label.map { "labelled \($0)" }].compactMap { $0 }.joined(separator: ", ")
            var text = "\(AccessCheck.count(issues.count, "issue", "issues"))\(scope.isEmpty ? "" : " " + scope) \(field) from \(window.gte)\(window.lte.map { " to \($0)" } ?? "")"
            text += issues.isEmpty ? "." : ":\n" + issues.map { issue in
                var line = "\(issue.identifier) [\(issue.state?.name ?? "?")] \(issue.title ?? "")"
                line += " — created \(Linear.when(issue.createdAt))"
                if let completed = issue.completedAt { line += ", completed \(Linear.when(completed))" }
                if let canceled = issue.canceledAt { line += ", canceled \(Linear.when(canceled))" }
                line += ", by \(issue.creator?.name ?? "?"), assigned to \(issue.assignee?.name ?? "no one")"
                let labels = (issue.labels?.nodes ?? []).compactMap(\.name)
                if !labels.isEmpty { line += ", labels \(labels.joined(separator: ", "))" }
                return line
            }.joined(separator: "\n")
            if let next { text += "\nMore issues match: pass cursor \(next) with the same filter and since \(window.gte) for the next page." }
            return try ServiceResult(text: text, structured: Report(issues: issues, field: field, since: window.gte, until: window.lte, nextCursor: next))
        }
    }

    /// One issue as an auditor samples it: who changed its state, assignee, labels and priority, and when, with its
    /// sub-issues, the pull requests and other links attached to it, and its oldest 20 comments.
    struct IssueHistory: ServiceOperation {
        struct Input: Decodable, Sendable { let issue: String; let limit: Int? }
        static let name = "issue-history"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "One issue by its identifier, such as ENG-123: each change of state, assignee, labels and priority with who made it and when, its sub-issues, linked pull requests and other attachments, and its oldest 20 comments, for the approval and review trail of a sampled change or incident."
        static let input = JSONSchema.object([
            "issue": .string("The issue's identifier, such as ENG-123, or its ID."),
            "limit": .integer("How many history entries, newest first. 50 when left out.", minimum: 1, maximum: 250),
        ], required: ["issue"])

        static let query = """
        query IssueHistory($id: String!, $first: Int, $after: String, $subIssues: Int, $related: Int) {
          issue(id: $id) {
            id identifier title url priorityLabel createdAt startedAt completedAt canceledAt
            state { name type } team { key name } creator { name email } assignee { name email }
            labels(first: 20) { nodes { name } }
            parent { identifier title }
            children(first: $subIssues, includeArchived: true) { nodes { identifier title completedAt state { name type } assignee { name email } } }
            attachments(first: $related) { nodes { title url sourceType createdAt creator { name email } } }
            comments(last: $related) { nodes { createdAt body user { name email } } }
            history(first: $first, after: $after) {
              nodes {
                createdAt actor { name email } fromState { name } toState { name } fromAssignee { name email } toAssignee { name email }
                addedLabels { name } removedLabels { name } fromPriority toPriority
              }
              pageInfo { hasNextPage endCursor }
            }
          }
        }
        """
        struct Variables: Encodable { let id: String; let first: Int; let after: String?; let subIssues: Int; let related: Int }

        struct Parent: Codable { let identifier: String?; let title: String? }
        struct Child: Codable { let identifier: String?, title: String?, completedAt: String?, state: State?, assignee: Person? }
        struct Attachment: Codable { let title: String?, url: String?, sourceType: String?, createdAt: String?, creator: Person? }
        struct Comment: Codable { let createdAt: String?; var body: String?; let user: Person? }
        struct Change: Codable {
            let createdAt: String, actor: Person?, fromState: Named?, toState: Named?, fromAssignee: Person?, toAssignee: Person?
            let addedLabels: [Named]?, removedLabels: [Named]?, fromPriority: Double?, toPriority: Double?
        }
        struct Nodes<Node: Codable>: Codable { let nodes: [Node] }
        struct History: Codable { let nodes: [Change]; let pageInfo: PageInfo }
        struct Issue: Codable {
            let id: String, identifier: String, title: String?, url: String?, priorityLabel: String?
            let createdAt: String?, startedAt: String?, completedAt: String?, canceledAt: String?
            let state: State?, team: TeamRef?, creator: Person?, assignee: Person?, labels: Labels?, parent: Parent?
            let children: Nodes<Child>, attachments: Nodes<Attachment>
            var comments: Nodes<Comment>, history: History
        }

        static let priorities = [0: "no priority", 1: "urgent", 2: "high", 3: "medium", 4: "low"]

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let id = input.issue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard id.range(of: #"^([A-Za-z0-9]{1,10}-[0-9]{1,9}|[0-9a-fA-F-]{36})$"#, options: .regularExpression) != nil else {
                throw ServiceError.input("Give the issue's identifier, such as ENG-123, or its ID.")
            }
            let limit = try Linear.limit(input.limit, most: 250)
            struct Answer: Decodable { let issue: Issue }
            let subIssues = min(Linear.largestPage, ReadLimit.most(50)), related = min(Linear.largestPage, ReadLimit.most(20))
            var first: Issue?, history: [Change] = [], older: String?
            do {
                (history, older) = try await ReadLimit.followed(limit, size: Linear.largestPage) { size, after in
                    let page = try await Linear.ask(service, Self.query, Variables(id: id, first: size, after: after, subIssues: subIssues, related: related),
                                                    as: Answer.self).issue
                    first = first ?? page
                    return (page.history.nodes, page.history.pageInfo.next)
                }
            } catch ServiceError.refused(let said) where said.lowercased().contains("not found") {
                return try ServiceResult(text: "Linear has no issue \(id) that this key may read.", structured: ["issue": id])
            }
            // The oldest comments, where approvals and reviews usually are, cut short: the trail needs who said what and
            // when, not whole discussions.
            guard var issue = first else { throw ServiceError.unreadable }
            let comments = issue.comments.nodes.sorted { ($0.createdAt ?? "") < ($1.createdAt ?? "") }.map { comment in
                var kept = comment
                kept.body = comment.body.map { $0.count > ReadLimit.most(500) ? String($0.prefix(500)) + "…" : $0 }
                return kept
            }
            issue.comments = Nodes(nodes: comments)
            issue.history = History(nodes: history, pageInfo: PageInfo(hasNextPage: older != nil, endCursor: older))

            var text = "\(issue.identifier) \(issue.title ?? "") — \(issue.state?.name ?? "?") in \(issue.team?.key ?? "?"), created \(Linear.when(issue.createdAt)) by \(issue.creator?.name ?? "?")"
            if let completed = issue.completedAt { text += ", completed \(Linear.when(completed))" }
            if let canceled = issue.canceledAt { text += ", canceled \(Linear.when(canceled))" }
            text += ", assigned to \(issue.assignee?.name ?? "no one")."
            let labels = (issue.labels?.nodes ?? []).compactMap(\.name)
            if !labels.isEmpty { text += " Labels: \(labels.joined(separator: ", "))." }
            if let parent = issue.parent?.identifier { text += " Sub-issue of \(parent)." }

            let changes = issue.history.nodes.sorted { $0.createdAt < $1.createdAt }.compactMap { change -> String? in
                var parts: [String] = []
                if change.fromState != nil || change.toState != nil { parts.append("state \(change.fromState?.name ?? "—") → \(change.toState?.name ?? "—")") }
                if change.fromAssignee != nil || change.toAssignee != nil {
                    parts.append("assignee \(change.fromAssignee?.name ?? "no one") → \(change.toAssignee?.name ?? "no one")")
                }
                let added = (change.addedLabels ?? []).compactMap(\.name), removed = (change.removedLabels ?? []).compactMap(\.name)
                if !added.isEmpty || !removed.isEmpty { parts.append("labels" + added.map { " +\($0)" }.joined() + removed.map { " −\($0)" }.joined()) }
                if let to = change.toPriority { parts.append("priority \(Self.priorities[Int(change.fromPriority ?? 0)] ?? "?") → \(Self.priorities[Int(to)] ?? "?")") }
                guard !parts.isEmpty else { return nil }
                return "\(Linear.when(change.createdAt)) \(change.actor?.name ?? "Linear or an integration"): " + parts.joined(separator: "; ")
            }
            text += changes.isEmpty ? "\nNo state, assignee, label or priority changes recorded." : "\nHistory, oldest first:\n" + changes.joined(separator: "\n")
            if older != nil { text += "\nOlder history is left out: ask for a larger limit, up to 250, or for everything." }
            if !issue.children.nodes.isEmpty {
                text += "\nSub-issues:\n" + issue.children.nodes.map { "\($0.identifier ?? "?") [\($0.state?.name ?? "?")] \($0.title ?? "")" }.joined(separator: "\n")
            }
            if !issue.attachments.nodes.isEmpty {
                text += "\nAttached:\n" + issue.attachments.nodes.map { "\($0.sourceType ?? "link"): \($0.title ?? "") \($0.url ?? "")" }.joined(separator: "\n")
            }
            if !comments.isEmpty {
                text += "\nComments, oldest first\(comments.count == related ? ", the first \(related); later ones are left out" : ""):\n" + comments.map { comment in
                    "\(Linear.when(comment.createdAt)) \(comment.user?.name ?? "?"): \((comment.body ?? "").split(whereSeparator: \.isNewline).joined(separator: " ").prefix(160))"
                }.joined(separator: "\n")
            }
            return try ServiceResult(text: text, structured: ["issue": issue])
        }
    }

    /// The teams the key may read, with their workflow states, which say how a team's issues move to done and whether
    /// it has a review or approval state.
    struct Teams: ServiceOperation {
        struct Input: Decodable, Sendable { let limit: Int?, cursor: String? }
        static let name = "teams"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The teams the key may read, with their keys, whether each is public, private or restricted, when it was made, and its workflow states, such as a review state changes pass through."
        static let input = JSONSchema.object([
            "limit": .integer("How many teams on this page. 50 when left out.", minimum: 1, maximum: 100),
            "cursor": .string("The nextCursor of the page before, to read the next one."),
        ])

        static let query = """
        query Teams($first: Int, $after: String) {
          teams(first: $first, after: $after) {
            nodes { id key name visibility createdAt states(first: 50) { nodes { name type } } }
            pageInfo { hasNextPage endCursor }
          }
        }
        """
        struct Variables: Encodable { let first: Int; let after: String? }
        struct States: Codable { let nodes: [State] }
        struct Team: Codable { let id: String, key: String, name: String?, visibility: String?, createdAt: String?, states: States? }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            struct Page: Decodable { let nodes: [Team]; let pageInfo: PageInfo }
            struct Answer: Decodable { let teams: Page }
            let limit = try Linear.limit(input.limit)
            let (teams, next) = try await ReadLimit.followed(limit, size: Linear.largestPage, from: try Linear.cursor(input.cursor)) { first, after in
                let page = try await Linear.ask(service, Self.query, Variables(first: first, after: after), as: Answer.self).teams
                return (page.nodes, page.pageInfo.next)
            }
            var text = teams.isEmpty ? "The key may read no teams." : "\(AccessCheck.count(teams.count, "team", "teams")):\n" + teams.map { team in
                "\(team.key) \(team.name ?? "")\(team.visibility.map { $0 == "public" ? "" : " (\($0))" } ?? ""): " + (team.states?.nodes ?? []).map { "\($0.name ?? "?") (\($0.type ?? "?"))" }.joined(separator: ", ")
            }.joined(separator: "\n")
            if let next { text += "\nMore teams: pass cursor \(next) for the next page." }
            struct Report: Encodable { let teams: [Team]; let nextCursor: String? }
            return try ServiceResult(text: text, structured: Report(teams: teams, nextCursor: next))
        }
    }

    /// The workspace's people with their role, whether active and when last seen, for an access review, and on the first
    /// page the workspace's sign-in settings.
    struct Members: ServiceOperation {
        struct Input: Decodable, Sendable { let admins: Bool?, includeDisabled: Bool?, limit: Int?, cursor: String? }
        static let name = "members"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The workspace's members with their role (owner, admin, member, guest or app), whether active, when added and last seen, a page at a time; the first page also gives the workspace's SAML, SCIM and allowed sign-in methods."
        static let input = JSONSchema.object([
            "admins": .boolean("Only admins, owners among them."),
            "includeDisabled": .boolean("Also suspended and disabled accounts, as leavers' are."),
            "limit": .integer("How many people on this page. 100 when left out.", minimum: 1, maximum: 100),
            "cursor": .string("The nextCursor of the page before, to read the next one with the same filter."),
        ])

        static let query = """
        query Members($filter: UserFilter, $first: Int, $after: String, $includeDisabled: Boolean) {
          users(filter: $filter, first: $first, after: $after, includeDisabled: $includeDisabled) {
            nodes { id name email admin owner guest app active createdAt lastSeen }
            pageInfo { hasNextPage endCursor }
          }
        }
        """
        static let workspace = "query Workspace { organization { name urlKey createdAt userCount samlEnabled scimEnabled authSettings } }"

        /// Admins and owners, whom Linear keeps as separate roles.
        struct Filter: Encodable {
            struct Flag: Encodable { let eq: Bool }
            struct Role: Encodable { var admin: Flag? = nil; var owner: Flag? = nil }
            let or: [Role]
            static let admins = Filter(or: [Role(admin: .init(eq: true)), Role(owner: .init(eq: true))])
        }
        struct Variables: Encodable { let filter: Filter?; let first: Int; let after: String?; let includeDisabled: Bool? }
        struct Member: Codable {
            let id: String, name: String?, email: String?, admin: Bool?, owner: Bool?, guest: Bool?, app: Bool?, active: Bool?
            let createdAt: String?, lastSeen: String?
            var role: String { owner == true ? "owner" : admin == true ? "admin" : guest == true ? "guest" : app == true ? "app" : "member" }
        }
        /// The one sign-in setting read from Linear's open-ended authSettings; the rest is left alone.
        struct AuthSettings: Codable {
            let allowedAuthServices: [String]?
            init(from decoder: Decoder) throws {
                allowedAuthServices = try? decoder.container(keyedBy: CodingKeys.self).decode([String].self, forKey: .allowedAuthServices)
            }
        }
        struct Workspace: Codable {
            let name: String?, urlKey: String?, createdAt: String?, userCount: Int?, samlEnabled: Bool?, scimEnabled: Bool?, authSettings: AuthSettings?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            struct Page: Decodable { let nodes: [Member]; let pageInfo: PageInfo }
            struct Answer: Decodable { let users: Page }
            let cursor = try Linear.cursor(input.cursor)
            let limit = try Linear.limit(input.limit, standard: 100)
            let (members, next) = try await ReadLimit.followed(limit, size: Linear.largestPage, from: cursor) { first, after in
                let page = try await Linear.ask(service, Self.query, Variables(filter: input.admins == true ? Filter.admins : nil, first: first,
                                                                             after: after, includeDisabled: input.includeDisabled), as: Answer.self).users
                return (page.nodes, page.pageInfo.next)
            }
            var text = ""
            var workspace: Workspace?
            if cursor == nil {
                // The workspace's sign-in settings, where Linear shows them to the key; the members stand without them.
                struct Organization: Decodable { let organization: Workspace }
                workspace = try? await Linear.ask(service, Self.workspace, as: Organization.self).organization
                if let workspace {
                    // Linear's empty list means every sign-in method is allowed.
                    let methods = workspace.authSettings?.allowedAuthServices.map { $0.isEmpty ? ", allows any sign-in method" : ", allows " + $0.joined(separator: ", ") } ?? ""
                    text += "Workspace \(workspace.name ?? "?") (\(workspace.urlKey ?? "?")): \(workspace.userCount.map { "\($0) active users, " } ?? "")"
                        + "SAML \(workspace.samlEnabled == true ? "on" : "off"), SCIM \(workspace.scimEnabled == true ? "on" : "off")\(methods).\n"
                } else {
                    text += "Linear did not show this key the workspace's sign-in settings.\n"
                }
            }
            let counts = Dictionary(grouping: members, by: \.role).mapValues(\.count)
            text += "\(AccessCheck.count(members.count, "person", "people"))" + (counts.isEmpty ? "." : " (" + counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ") + "):\n")
            text += members.map { member in
                "\(member.name ?? "?") <\(member.email ?? "?")> — \(member.role)\(member.active == false ? ", disabled" : ""), added \(Linear.when(member.createdAt)), last seen \(member.lastSeen.map { Linear.when($0) } ?? "never")"
            }.joined(separator: "\n")
            if let next { text += "\nMore people: pass cursor \(next) with the same filter for the next page." }
            struct Report: Encodable { let workspace: Workspace?; let members: [Member]; let nextCursor: String? }
            return try ServiceResult(text: text, structured: Report(workspace: workspace, members: members, nextCursor: next))
        }
    }
}

extension Linear {
    static let fixes = AccessCheck.Fixes(
        rejected: "Linear did not accept the key: it is wrong, was revoked, or its user was suspended or removed. Create a new key under Settings › Account › Security & access (linear.app/settings/account/security) and enter it again in Settings › Tools.",
        forbidden: "the key may not read this: create it again with the Read permission, and with all teams or the teams to read; for a private team, add the key's user to the team.",
        rateLimited: "Linear is rate limiting this key's user, whose keys share 2,500 requests an hour: wait before trying again.")

    /// Reads the key's own user and workspace, then asks for one issue, one team and one member, each with only its ID.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Tries the key once for each thing the tools read, its own user, an issue, a team and a member, and says whose key it is, its role, and what to change for what does not work. It sends only queries."
        static let input = JSONSchema.object([:])

        static let viewer = "query Viewer { viewer { id name email admin owner guest active } organization { name urlKey } }"
        static let probes = [
            ("Issues", "query ProbeIssues { issues(first: 1) { nodes { id } } }"),
            ("Teams", "query ProbeTeams { teams(first: 1) { nodes { id } } }"),
            ("Members", "query ProbeMembers { users(first: 1) { nodes { id } } }"),
        ]

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(Linear.fixes)
            struct User: Decodable { let id: String, name: String?, email: String?, admin: Bool?, owner: Bool?, guest: Bool?, active: Bool? }
            struct Organization: Decodable { let name: String?, urlKey: String? }
            struct Answer: Decodable { let viewer: User; let organization: Organization }
            var who: Answer?
            guard await check.probe("The key and its user", {
                let answer = try await Linear.ask(service, Self.viewer, as: Answer.self)
                who = answer
                return "\(answer.viewer.name ?? "?") <\(answer.viewer.email ?? "?")> in \(answer.organization.name ?? "?") (\(answer.organization.urlKey ?? "?"))"
            }) else { return try check.result() }
            for (title, query) in Self.probes {
                await check.probe(title) {
                    _ = try await Linear.ask(service, query, as: CellValueTree.self)
                    return ""
                }
            }
            if let user = who?.viewer {
                if user.owner == true || user.admin == true {
                    check.note("The key's user is \(user.owner == true ? "a workspace owner" : "an admin"), which may change the workspace: a Member is enough for these tools. On Linear's Free plan every member is an admin.")
                } else if user.guest == true {
                    check.note("The key's user is a guest, who sees only the teams it is added to: make it a Member to read every public team.")
                }
            }
            check.note("Linear does not say through its API which permissions a key holds: under Settings › Account › Security & access, Pion's key should show Read alone.")
            return try check.result()
        }
    }
}
