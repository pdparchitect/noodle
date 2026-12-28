// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// GitLab: one group's change controls and access, on GitLab.com or a self-managed GitLab, read with an access token
/// that holds only the read_api scope, as audit evidence: the group's settings and two-factor requirement, its members
/// and their roles, its projects' protected branches and merge request approval rules, merge requests merged in a
/// period with who approved them, and the group's audit events. GitLab.com and a self-managed GitLab are two entries
/// over the same operations. Every request is a GET to the instance's REST API v4, under the connection's group or a
/// project taken from the group's own listing. check-access tries each read once.
///
/// Both tools' guide is Incubator/Pion/docs/tools/gitlab.md. Change it with the setup steps, scope or operations here.
public enum GitLab {
    static let instructions = """
        Use GitLab for change management and access evidence from one GitLab group. group-settings reads whether the \
        group requires two-factor authentication, who may create projects and subgroups, sharing and forking limits, \
        default branch protection and the group's merge request approval settings. members lists everyone with access, \
        inherited members included, with their role and when they were added, and, for a token with the Owner role, who \
        has no two-factor authentication. branch-protection reads each project's protected branches, who may push and \
        merge to them and whether force push is allowed, and flags default branches left unprotected or open to direct \
        pushes. approval-rules reads each project's merge request approval rules and settings. merged-changes lists the \
        merge requests merged in a period and flags those merged with no approval or approved only by their author. \
        audit-events reads the group's audit events in a period. Record each population and finding as evidence, \
        citing the group, the project, the merge request's reference and the period. Approval rules and audit events \
        need GitLab Premium or Ultimate. These tools only read. When a tool is refused, run check-access and tell the \
        champion exactly what it says to change.

        ## Caveats

        - Only this group and its subgroups are read. Projects shared into it from elsewhere and archived projects are \
        left out: say so when giving a population.
        - On GitLab Free approvals are optional, so a merge request merged without one broke no rule.
        - Below the Owner role, audit-events shows only the token's own actions and members cannot show two-factor \
        authentication, which also needs GitLab 19.4 or later: treat both as unknown, not as none.
        - Periods are whole days in UTC.
        """

    public static let cloud = ToolDefinition(
        id: "a68b3bc7-3cc6-4574-81be-145d6313fbe9", name: "GitLab",
        summary: "A GitLab.com group's settings, members, branch protection, approval rules, merged changes and audit events, read-only.",
        defaultInstructions: instructions, iconName: "gitlab",
        configuration: .connection(.init(endpointTemplate: "https://gitlab.com/api/v4", fields: [groupField],
                                         tokenHeader: "PRIVATE-TOKEN", adapter: "gitlab")),
        setup: cloudSetup)

    public static let server = ToolDefinition(
        id: "ccf834b0-6ab0-4f04-896c-771303ea6e17", name: "Self-Managed GitLab",
        summary: "A self-managed GitLab group's settings, members, branch protection, approval rules, merged changes and audit events, read-only.",
        defaultInstructions: instructions, iconName: "gitlab",
        configuration: .connection(.init(endpointTemplate: "https://{host}/api/v4",
                                         fields: [ToolField(key: "host", title: "GitLab host", placeholder: "gitlab.example.com", kind: .host), groupField],
                                         tokenHeader: "PRIVATE-TOKEN", adapter: "gitlab")),
        setup: serverSetup)

    static let groupField = ToolField(key: "group", title: "Group", placeholder: "kestrel-labs", kind: .identifier)

    /// The one scope the token holds: it reads the whole API and can change nothing.
    static let scope = "read_api"

    /// The token's steps, at `site`, such as https://gitlab.com.
    static func tokenSteps(_ site: String, plan: String) -> [String] {
        [
            "Give Pion a token of its own that only reads. \(plan) open the group's **Settings › Access tokens**, at `\(site)/groups/<group>/-/settings/access_tokens`, choose **Add new token**, name it Pion, choose the **Owner** role and only the **\(scope)** scope. The Owner role lets it read every user's audit events and members' two-factor status; \(scope) keeps it from changing anything, whatever its role.",
            "Without group access tokens, sign in as a GitLab user kept for Pion, make it an **Owner** of the group, and create a personal access token at [User settings › Personal access tokens](\(site)/-/user_settings/personal_access_tokens?name=Pion&scopes=\(scope)) with only **\(scope)**. Either way, set an expiry date, at most a year away unless your administrator allows longer, and copy the token here.",
        ]
    }

    static let groupStep = "For the group, give its path from its address, such as `kestrel-labs` in `/kestrel-labs`. For a subgroup, give its numeric ID instead: on the group's overview page choose **Actions** (⋮) › **Copy Group ID**. Then ask an agent to run check-access."

    static let cloudSetup = tokenSteps("https://gitlab.com", plan: "With GitLab Premium or Ultimate, which GitLab.com's group access tokens need,") + [groupStep]

    static let serverSetup = tokenSteps("https://<host>", plan: "In your GitLab,") + [
        "For the host, give the name you open GitLab at, such as `gitlab.example.com`: Pion reaches its API only over https on the default port. " + groupStep,
    ]

    public static let adapter = OperationAdapter(operations: [GroupSettings(), Members(), BranchProtection(), ApprovalRules(), MergedChanges(), AuditEvents(), CheckAccess()])

    /// GitLab's roles by access level, as its members and protected branches give them.
    static let roles = [0: "No one", 5: "Minimal Access", 10: "Guest", 15: "Planner", 20: "Reporter", 25: "Security Manager",
                        30: "Developer", 40: "Maintainer", 50: "Owner", 60: "Administrator"]

    static func role(_ level: Int?) -> String {
        level.flatMap { roles[$0] } ?? level.map { "access level \($0)" } ?? "an unknown role"
    }

    // MARK: Requests

    /// The connection's group, as GitLab takes it in a path: a top-level group's path or any group's numeric ID.
    static func group(_ service: ServiceClient) throws -> String {
        let value = try service.setting("group").trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...255).contains(value.count), value != ".", value != "..",
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else {
            throw ServiceError.input("Nothing was sent: this connection's group is not a group path or ID, such as kestrel-labs or 4512. Correct it in Settings › Tools.")
        }
        return value
    }

    static func groupPath(_ service: ServiceClient, _ rest: String...) throws -> [String] { ["groups", try group(service)] + rest }

    static func decode<Answer: Decodable>(_ data: Data, as answer: Answer.Type = Answer.self) throws -> Answer {
        do { return try JSONDecoder().decode(Answer.self, from: data) } catch { throw ServiceError.unreadable }
    }

    /// A listing read page after page, up to `limit` items; `more` when GitLab had more where it stopped.
    struct Listing<Item> {
        var items: [Item] = []
        var more = false
    }

    /// Reads by page number, or for `keyset` by GitLab's cursor, newest first, as its audit events are to be read now
    /// that their page numbers are deprecated.
    static func list<Item: Decodable>(_ service: ServiceClient, _ path: [String], query: [String: String?] = [:], limit: Int, keyset: Bool = false,
                                      as item: Item.Type = Item.self) async throws -> Listing<Item> {
        var found = Listing<Item>()
        let size = min(100, max(1, limit))
        var page = 1, cursor: String?
        while true {
            var asked = query
            asked["per_page"] = String(size)
            if keyset {
                asked["pagination"] = "keyset"; asked["order_by"] = "id"; asked["sort"] = "desc"
                if let cursor { asked["cursor"] = cursor }
            } else {
                asked["page"] = String(page)
            }
            let answer = try await service.exchange(path, query: asked)
            let items: [Item] = try decode(answer.data)
            found.items += items
            if keyset {
                // Only the cursor is taken from the next link, so every request stays on the connection's own address.
                guard let link = nextLink(answer.response), !items.isEmpty else { return found }
                guard let next = link.queryItems?.first(where: { $0.name == "cursor" })?.value, !next.isEmpty else {
                    found.more = true
                    return found
                }
                cursor = next
            } else {
                // GitLab names the next page, and leaves the header empty on the last; a full page is the sign without it.
                let next = answer.response.value(forHTTPHeaderField: "X-Next-Page").map { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? true
                guard next, items.count >= size else { return found }
                page += 1
            }
            if found.items.count >= limit {
                found.items = Array(found.items.prefix(limit))
                found.more = true
                return found
            }
        }
    }

    /// The link GitLab's Link header gives as rel="next", or nil at the end.
    static func nextLink(_ response: HTTPURLResponse) -> URLComponents? {
        guard let header = response.value(forHTTPHeaderField: "Link"),
              let match = header.firstMatch(of: #/<([^>]*)>\s*;\s*rel\s*=\s*"?next"?/#.ignoresCase()) else { return nil }
        return URLComponents(string: String(match.1))
    }

    static var dayFormat: DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = TimeZone(identifier: "UTC"); format.dateFormat = "yyyy-MM-dd"
        format.isLenient = false
        return format
    }

    /// A period of whole days in UTC, from `since` through `until`, both included: the last `days` to today when left out.
    static func period(_ since: String?, _ until: String?, days: Int) throws -> (after: String, before: String, said: String) {
        let format = dayFormat
        func day(_ value: String) throws -> Date {
            let value = value.trimmingCharacters(in: .whitespaces)
            guard value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil, let date = format.date(from: value) else {
                throw ServiceError.input("Give days as YYYY-MM-DD, such as 2026-01-31.")
            }
            return date
        }
        let end = try until.map(day) ?? format.date(from: format.string(from: Date()))!
        let start = try since.map(day) ?? end.addingTimeInterval(-Double(days - 1) * 86_400)
        guard start <= end else { throw ServiceError.input("since must not be after until.") }
        let first = format.string(from: start), last = format.string(from: end)
        return (first + "T00:00:00Z", last + "T23:59:59Z", "\(first) to \(last)")
    }

    static let periodInput: [String: JSONSchema] = [
        "since": .string("The first day, as YYYY-MM-DD in UTC. 90 days before until when left out."),
        "until": .string("The last day, as YYYY-MM-DD in UTC, included. Today when left out."),
    ]

    // MARK: Refusals

    /// What one thing the tool reads needs: the token's least role in the group and, for what GitLab offers only on
    /// some plans, which.
    struct Need: Sendable {
        let title: String
        let role: String
        var plan: String? = nil
    }

    static let groupNeed = Need(title: "The group", role: "Guest")
    static let membersNeed = Need(title: "Members", role: "Guest")
    static let projectsNeed = Need(title: "Projects", role: "Guest")
    static let branchesNeed = Need(title: "Protected branches", role: "Reporter")
    static let rulesNeed = Need(title: "Approval rules", role: "Developer", plan: "Premium or Ultimate")
    static let groupApprovalNeed = Need(title: "Group approval settings", role: "Owner", plan: "Premium or Ultimate")
    static let mergesNeed = Need(title: "Merge requests and their approvals", role: "Reporter")
    static let auditNeed = Need(title: "Audit events", role: "Owner", plan: "Premium or Ultimate")

    /// What to change when GitLab refused, or nil when it did not.
    static func fix(for error: Error, _ need: Need) -> String? {
        switch error {
        case ServiceError.rejected:
            return "GitLab did not accept the token: it is wrong, expired or revoked, or its user was blocked or removed. Make a new token with only the \(scope) scope and enter it again in Settings › Tools."
        case ServiceError.forbidden:
            return "the token may not read this: it needs the \(scope) scope and at least the \(need.role) role in the group"
                + (need.plan.map { ", and the group needs GitLab \($0)" } ?? "") + ". Make a new token with \(scope) and the Owner role, as the setup asks."
        case ServiceError.notFound:
            return need.plan.map { "GitLab found nothing here: this needs GitLab \($0), and at least the \(need.role) role in the group." }
                ?? "GitLab found no such group or project that the token can see: check the group in Settings › Tools, and that the token's user is a member of it."
        case is URLError:
            return "Pion could not reach GitLab: check the host in Settings › Tools, and that this Mac may reach it."
        default: return nil
        }
    }

    /// A request, with a refusal said as what to change.
    static func read<Result>(_ need: Need, _ body: () async throws -> Result) async throws -> Result {
        do { return try await body() } catch {
            guard let fix = fix(for: error, need) else { throw error }
            let said: String? = switch error {
            case ServiceError.forbidden(let reason), ServiceError.rejected(let reason): reason
            default: nil
            }
            throw ServiceError.input("GitLab refused \(need.title.lowercased())\(said.map { " (it said: \($0))" } ?? ""): \(fix) Running check-access shows what the token reaches.")
        }
    }

    // MARK: What GitLab answers

    struct Person: Codable, Sendable { let id: Int?; let username: String?; let name: String? }

    static func who(_ person: Person?) -> String { person?.username ?? person?.name ?? person?.id.map { "user \($0)" } ?? "someone" }

    struct Project: Codable, Sendable {
        let id: Int
        let path_with_namespace: String?, default_branch: String?, web_url: String?, empty_repo: Bool?
        let only_allow_merge_if_pipeline_succeeds: Bool?, only_allow_merge_if_all_discussions_are_resolved: Bool?
        var title: String { path_with_namespace ?? "project \(id)" }
    }

    static let projectsInput: [String: JSONSchema] = [
        "search": .string("Only projects whose name or path holds this, as GitLab's project search matches."),
        "limit": .integer("How many projects, at most. 50 when left out.", minimum: 1, maximum: 100),
    ]

    /// The group's own projects, its subgroups' included, without archived ones or those shared into it.
    static func projects(_ service: ServiceClient, search: String?, limit: Int?) async throws -> Listing<Project> {
        let limit = try ReadLimit.listed(limit, 50, maximum: 100, "Ask for between 1 and 100 projects.")
        let query: [String: String?] = ["include_subgroups": "true", "archived": "false", "with_shared": "false", "order_by": "path", "sort": "asc",
                                        "search": try search.map { try ServiceInput.query($0, limit: 100) }]
        let path = try groupPath(service, "projects")
        return try await read(projectsNeed) { try await list(service, path, query: query, limit: limit, as: Project.self) }
    }

    static func projectsNote(_ listing: Listing<Project>) -> String {
        listing.more ? "\nStopped at \(listing.items.count) projects; the group has more: narrow with search, raise limit or ask for everything." : ""
    }
}

// MARK: - Group and members

extension GitLab {
    struct GroupSettings: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "group-settings"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The group's security settings: whether it or a parent group requires two-factor authentication and its grace period, visibility, who may create projects and subgroups, sharing and forking limits, IP and email domain restrictions, default branch protection for new projects, and its merge request approval settings (Premium)."
        static let input = JSONSchema.object([:])

        struct Level: Codable, Sendable { let access_level: Int? }
        struct Protection: Codable, Sendable { let allowed_to_push: [Level]?; let allow_force_push: Bool?; let allowed_to_merge: [Level]? }
        struct Group: Codable, Sendable {
            let id: Int?, name: String?, full_path: String?, web_url: String?, visibility: String?, parent_id: Int?
            let require_two_factor_authentication: Bool?, require_two_factor_authentication_from_ancestor: Bool?, two_factor_grace_period: Int?
            let project_creation_level: String?, subgroup_creation_level: String?, request_access_enabled: Bool?
            let membership_lock: Bool?, share_with_group_lock: Bool?, prevent_sharing_groups_outside_hierarchy: Bool?, prevent_forking_outside_group: Bool?
            let ip_restriction_ranges: String?, allowed_email_domains_list: String?
            let default_branch_protection_defaults: Protection?
        }
        /// One group approval setting: its value, whether groups and projects below may change it, and the level it
        /// comes from when not the group's own, such as instance.
        struct Setting: Codable, Sendable {
            let value: Bool?, locked: Bool?, inherited_from: String?
            var said: String {
                [locked == true ? "locked" : nil, inherited_from.map { "set by the \($0)" }].compactMap { $0 }.joined(separator: ", ")
            }
        }
        struct Approval: Codable, Sendable {
            let allow_author_approval: Setting?, allow_committer_approval: Setting?, allow_overrides_to_approver_list_per_merge_request: Setting?
            let retain_approvals_on_push: Setting?, require_reauthentication_to_approve: Setting?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let path = try GitLab.groupPath(service)
            let group = try await GitLab.read(GitLab.groupNeed) { try await service.get(path, query: ["with_projects": "false"], as: Group.self) }
            var lines = ["\(group.name ?? "?") (\(group.full_path ?? "?")), \(group.visibility ?? "?") group."]
            func line(_ ok: Bool, _ text: String) { lines.append("\(ok ? "·" : "⚠") \(text)") }
            let own = group.require_two_factor_authentication == true, inherited = group.require_two_factor_authentication_from_ancestor == true
            line(own || inherited, own || inherited
                 ? "Two-factor authentication is required\(own ? "" : " by a parent group")\(group.two_factor_grace_period.map { ", with a grace period of \($0) hours" } ?? "")."
                 : "Two-factor authentication is not required of the group's members.")
            line(group.visibility != "public", "Visibility: \(group.visibility ?? "?").")
            lines.append("· Projects may be created by: \(group.project_creation_level ?? "?"); subgroups by: \(group.subgroup_creation_level ?? "?").")
            if let lock = group.membership_lock { lines.append("· Members \(lock ? "may not" : "may") be added to projects directly (membership lock \(lock ? "on" : "off")).") }
            if let lock = group.share_with_group_lock { lines.append("· Projects \(lock ? "may not" : "may") be shared with other groups.") }
            if let prevent = group.prevent_sharing_groups_outside_hierarchy { lines.append("· Sharing with groups outside the group's hierarchy is \(prevent ? "prevented" : "allowed").") }
            if let prevent = group.prevent_forking_outside_group { lines.append("· Forking outside the group is \(prevent ? "prevented" : "allowed").") }
            if let ranges = group.ip_restriction_ranges, !ranges.isEmpty { lines.append("· Access is restricted to the IP ranges \(ranges).") }
            if let domains = group.allowed_email_domains_list, !domains.isEmpty { lines.append("· Members must have an email at \(domains).") }
            if group.request_access_enabled == true { lines.append("· Users may request access to the group.") }
            if let protection = group.default_branch_protection_defaults {
                let push = (protection.allowed_to_push ?? []).map { GitLab.role($0.access_level) }
                let merge = (protection.allowed_to_merge ?? []).map { GitLab.role($0.access_level) }
                let exposed = (protection.allowed_to_push ?? []).contains { ($0.access_level ?? 0) != 0 && ($0.access_level ?? 0) < 40 } || protection.allow_force_push == true
                line(!exposed, "New projects' default branch: push by \(push.isEmpty ? "no one" : push.joined(separator: ", ")), merge by \(merge.isEmpty ? "no one" : merge.joined(separator: ", ")), force push \(protection.allow_force_push == true ? "allowed" : "not allowed").")
            }
            let approvalPath = try GitLab.groupPath(service, "merge_request_approval_setting")
            var approval: Approval?
            do {
                let found = try await GitLab.read(GitLab.groupApprovalNeed) { try await service.get(approvalPath, as: Approval.self) }
                approval = found
                // A setting at its weak value is flagged; a locked one or one set above the group is said so.
                func setting(_ setting: Setting?, weak: Bool? = true, _ text: (Bool) -> String) {
                    guard let value = setting?.value else { return }
                    let said = setting?.said ?? ""
                    line(value != weak, text(value) + (said.isEmpty ? "." : " (\(said))."))
                }
                setting(found.allow_author_approval) { "Authors \($0 ? "may" : "may not") approve their own merge requests" }
                setting(found.allow_committer_approval) { "Committers \($0 ? "may" : "may not") approve merge requests they added commits to" }
                setting(found.allow_overrides_to_approver_list_per_merge_request) { "Approval rules \($0 ? "may" : "may not") be changed on each merge request" }
                setting(found.retain_approvals_on_push) { "Approvals are \($0 ? "kept" : "removed") when new commits are pushed" }
                setting(found.require_reauthentication_to_approve, weak: nil) { "Approvers \($0 ? "must" : "need not") authenticate again to approve" }
            } catch ServiceError.input(let said) {
                lines.append("· Group approval settings not read: \(said)")
            } catch ServiceError.unreadable {
                lines.append("⚠ Group approval settings not read: GitLab's answer was not in the form its documentation gives.")
            }
            struct Kept: Encodable { let group: Group; let approvalSettings: Approval? }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: Kept(group: group, approvalSettings: approval))
        }
    }

    struct Members: ServiceOperation {
        struct Input: Decodable, Sendable { let minimumRole: String?; let limit: Int? }
        static let name = "members"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let roleNames = ["guest", "planner", "reporter", "security-manager", "developer", "maintainer", "owner"]
        static let summary = "Everyone with access to the group, inherited and invited members included, with their role, account state, when they were added and by whom, and when their access expires; counts by role, and who has no two-factor authentication, which GitLab shows only to a token with the Owner role."
        static let input = JSONSchema.object([
            "minimumRole": .string("Only members with this role or above, such as maintainer for those who can change protected branches.", oneOf: roleNames),
            "limit": .integer("How many members to read, at most. 500 when left out.", minimum: 1, maximum: 2_000),
        ])

        struct Member: Decodable, Sendable {
            let id: Int?, username: String?, name: String?, state: String?, access_level: Int?, created_at: String?, expires_at: String?
            let two_factor_enabled: Bool?, created_by: Person?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 500, maximum: 2_000, "Ask for between 1 and 2000 members.")
            let levels = ["guest": 10, "planner": 15, "reporter": 20, "security-manager": 25, "developer": 30, "maintainer": 40, "owner": 50]
            let minimum = try input.minimumRole.map { levels[try ServiceInput.oneOf($0, Self.roleNames, "minimumRole")]! } ?? 0
            let path = try GitLab.groupPath(service, "members", "all")
            let listing = try await GitLab.read(GitLab.membersNeed) { try await GitLab.list(service, path, limit: limit, as: Member.self) }
            let all = listing.items, group = try GitLab.group(service)
            let members = all.filter { ($0.access_level ?? 0) >= minimum }
            struct Kept: Encodable {
                let username: String?, name: String?, role: String, accessLevel: Int?, state: String?, twoFactor: Bool?
                let added: String?, addedBy: String?, expires: String?
            }
            let kept = members.map {
                Kept(username: $0.username, name: $0.name, role: GitLab.role($0.access_level), accessLevel: $0.access_level, state: $0.state,
                     twoFactor: $0.two_factor_enabled, added: $0.created_at, addedBy: $0.created_by.map { GitLab.who($0) }, expires: $0.expires_at)
            }
            func line(_ member: Kept) -> String {
                "\(member.username ?? "?") (\(member.name ?? "?")): \(member.role)\(member.state.map { $0 == "active" ? "" : ", \($0)" } ?? "")"
                    + (member.added.map { ", added \($0)" } ?? "") + (member.addedBy.map { " by \($0)" } ?? "") + (member.expires.map { ", expires \($0)" } ?? "")
            }
            let counts = Dictionary(grouping: members) { $0.access_level ?? -1 }.sorted { $0.key > $1.key }
                .map { "\($0.value.count) \(GitLab.role($0.key))" }.joined(separator: ", ")
            var lines = ["\(members.count) member\(members.count == 1 ? "" : "s") of \(group)\(minimum > 0 ? " with \(GitLab.role(minimum)) or above" : ""), inherited ones included\(members.isEmpty ? "." : ": \(counts).")"]
            let known = members.filter { $0.two_factor_enabled != nil }
            if known.isEmpty {
                lines.append("· GitLab did not say who has two-factor authentication: it tells only a token with the Owner role in the group, from GitLab 19.4.")
            } else {
                let without = kept.filter { $0.twoFactor == false }
                lines.append(without.isEmpty ? "· Every member has two-factor authentication." : "⚠ Without two-factor authentication (\(without.count)): " + without.map { $0.username ?? "?" }.joined(separator: ", "))
            }
            let inactive = kept.filter { ($0.state ?? "active") != "active" }
            if !inactive.isEmpty { lines.append("⚠ Members whose account is not active (\(inactive.count)): " + inactive.map { "\($0.username ?? "?") (\($0.state ?? "?"))" }.joined(separator: ", ")) }
            lines += kept.prefix(60).map(line)
            if kept.count > 60 { lines.append("… \(kept.count - 60) more in the structured result.") }
            if listing.more { lines.append("Stopped after \(all.count) members; the group has more: raise limit or ask for everything.") }
            struct Result: Encodable { let group: String; let members: [Kept]; let more: Bool }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: Result(group: group, members: kept, more: listing.more))
        }
    }
}

// MARK: - Change controls

extension GitLab {
    struct Access: Codable, Sendable {
        let access_level: Int?, access_level_description: String?, user_id: Int?, group_id: Int?, deploy_key_id: Int?
    }
    struct Branch: Codable, Sendable {
        let name: String
        let push_access_levels: [Access]?, merge_access_levels: [Access]?
        let allow_force_push: Bool?, code_owner_approval_required: Bool?
    }

    static func allowed(_ levels: [Access]?) -> String {
        let names = (levels ?? []).map { $0.access_level_description ?? role($0.access_level) }
        return names.isEmpty ? "No one" : names.joined(separator: ", ")
    }

    /// Whether anyone may push to the branch directly, without a merge request.
    static func pushable(_ branch: Branch) -> Bool {
        (branch.push_access_levels ?? []).contains { ($0.access_level ?? 0) != 0 || $0.user_id != nil || $0.group_id != nil || $0.deploy_key_id != nil }
    }

    /// Whether a protected branch's name, which may hold * wildcards, covers `branch`.
    static func covers(_ pattern: String, _ branch: String) -> Bool {
        let expression = "^" + pattern.components(separatedBy: "*").map(NSRegularExpression.escapedPattern(for:)).joined(separator: ".*") + "$"
        return branch.range(of: expression, options: .regularExpression) != nil
    }

    struct BranchProtection: ServiceOperation {
        struct Input: Decodable, Sendable { let search: String?; let limit: Int? }
        static let name = "branch-protection"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Each of the group's projects with its default branch and protected branches: who may push and merge, whether force push is allowed and code owners must approve, and whether pipelines must succeed. It flags default branches left unprotected, open to direct pushes or to force pushes."
        static let input = JSONSchema.object(GitLab.projectsInput)

        struct Report: Encodable {
            let project: String, id: Int, defaultBranch: String?, defaultProtected: Bool?, protectedBranches: [Branch]
            let pipelineMustSucceed: Bool?, discussionsMustBeResolved: Bool?, flags: [String], failure: String?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let projects = try await GitLab.projects(service, search: input.search, limit: input.limit)
            var reports: [Report] = [], lines: [String] = []
            for project in projects.items {
                let branches: [Branch]
                do {
                    branches = try await GitLab.read(GitLab.branchesNeed) {
                        try await GitLab.list(service, ["projects", String(project.id), "protected_branches"], limit: ReadLimit.most(100), as: Branch.self).items
                    }
                } catch ServiceError.input(let said) {
                    reports.append(Report(project: project.title, id: project.id, defaultBranch: project.default_branch, defaultProtected: nil, protectedBranches: [],
                                          pipelineMustSucceed: nil, discussionsMustBeResolved: nil, flags: [], failure: said))
                    lines.append("✗ \(project.title): \(said)")
                    continue
                }
                var flags: [String] = [], described: String
                let target = project.empty_repo == true ? nil : project.default_branch
                if let target {
                    let covering = branches.filter { GitLab.covers($0.name, target) }
                    if covering.isEmpty { flags.append("default branch \(target) is not protected") }
                    if let pushed = covering.first(where: GitLab.pushable) { flags.append("\(GitLab.allowed(pushed.push_access_levels)) may push to \(target) directly") }
                    if covering.contains(where: { $0.allow_force_push == true }) { flags.append("force push to \(target) is allowed") }
                    described = covering.isEmpty ? "\(target) not protected" : covering.map { branch in
                        "\(branch.name): push \(GitLab.allowed(branch.push_access_levels)); merge \(GitLab.allowed(branch.merge_access_levels)); force push \(branch.allow_force_push == true ? "on" : "off"); code owners \(branch.code_owner_approval_required == true ? "must" : "need not") approve"
                    }.joined(separator: "; ")
                } else {
                    described = "empty repository, no default branch"
                }
                let others = branches.filter { branch in target.map { !GitLab.covers(branch.name, $0) } ?? true }.map(\.name)
                if !others.isEmpty { described += "; also protected: " + others.joined(separator: ", ") }
                if let pipelines = project.only_allow_merge_if_pipeline_succeeds { described += "; pipelines \(pipelines ? "must" : "need not") succeed to merge" }
                lines.append("\(flags.isEmpty ? "·" : "⚠") \(project.title)\(target.map { " (default \($0))" } ?? ""): \(described)" + (flags.isEmpty ? "" : " — " + flags.joined(separator: "; ")))
                reports.append(Report(project: project.title, id: project.id, defaultBranch: target, defaultProtected: target.map { name in branches.contains { GitLab.covers($0.name, name) } },
                                      protectedBranches: branches, pipelineMustSucceed: project.only_allow_merge_if_pipeline_succeeds,
                                      discussionsMustBeResolved: project.only_allow_merge_if_all_discussions_are_resolved, flags: flags, failure: nil))
            }
            if let failure = reports.first?.failure, reports.allSatisfy({ $0.failure != nil }) { throw ServiceError.input(failure) }
            let read = reports.filter { $0.failure == nil && $0.defaultBranch != nil }
            let header = projects.items.isEmpty ? "The group has no projects the token can see." :
                "\(projects.items.count) project\(projects.items.count == 1 ? "" : "s"): \(read.filter { $0.defaultProtected == true }.count) with the default branch protected, "
                + "\(read.filter { $0.defaultProtected == false }.count) without, \(read.filter { $0.flags.contains { $0.contains("directly") } }.count) open to direct pushes, "
                + "\(read.filter { $0.flags.contains { $0.contains("force push") } }.count) allowing force push."
            struct Kept: Encodable { let projects: [Report]; let more: Bool }
            return try ServiceResult(text: ([header] + lines).joined(separator: "\n") + GitLab.projectsNote(projects),
                                     structured: Kept(projects: reports, more: projects.more))
        }
    }

    struct ApprovalRules: ServiceOperation {
        struct Input: Decodable, Sendable { let search: String?; let limit: Int? }
        static let name = "approval-rules"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Each of the group's projects' merge request approval rules, with how many approvals each needs from whom and for which branches, and its approval settings: whether authors and committers may approve, whether approvals reset on new commits and whether rules may be changed per merge request. Needs GitLab Premium or Ultimate."
        static let input = JSONSchema.object(GitLab.projectsInput)

        struct Settings: Codable, Sendable {
            let reset_approvals_on_push: Bool?, disable_overriding_approvers_per_merge_request: Bool?, merge_requests_author_approval: Bool?
            let merge_requests_disable_committers_approval: Bool?, require_reauthentication_to_approve: Bool?
        }
        struct Named: Decodable, Sendable { let name: String? }
        struct Rule: Decodable, Sendable {
            let name: String?, rule_type: String?, approvals_required: Int?, eligible_approvers: [Person]?
            let applies_to_all_protected_branches: Bool?, protected_branches: [Named]?
        }
        struct KeptRule: Encodable { let name: String?, type: String?, approvalsRequired: Int, eligible: [String], branches: String }
        struct Report: Encodable { let project: String, id: Int, rules: [KeptRule], settings: Settings?, flags: [String], failure: String? }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let projects = try await GitLab.projects(service, search: input.search, limit: input.limit)
            var reports: [Report] = [], lines: [String] = []
            for project in projects.items {
                let id = String(project.id)
                let settings: Settings, rules: [Rule]
                do {
                    settings = try await GitLab.read(GitLab.rulesNeed) { try await service.get(["projects", id, "approvals"], as: Settings.self) }
                    rules = try await GitLab.read(GitLab.rulesNeed) { try await GitLab.list(service, ["projects", id, "approval_rules"], limit: ReadLimit.most(100), as: Rule.self).items }
                } catch ServiceError.input(let said) {
                    reports.append(Report(project: project.title, id: project.id, rules: [], settings: nil, flags: [], failure: said))
                    lines.append("✗ \(project.title): \(said)")
                    continue
                }
                let kept = rules.map { rule in
                    KeptRule(name: rule.name, type: rule.rule_type, approvalsRequired: rule.approvals_required ?? 0,
                             eligible: (rule.eligible_approvers ?? []).map { GitLab.who($0) },
                             branches: rule.applies_to_all_protected_branches == true ? "all protected branches"
                                : (rule.protected_branches ?? []).isEmpty ? "all branches" : (rule.protected_branches ?? []).compactMap(\.name).joined(separator: ", "))
                }
                var flags: [String] = []
                if !kept.contains(where: { $0.approvalsRequired > 0 }) { flags.append("no rule requires an approval") }
                if settings.merge_requests_author_approval == true { flags.append("authors may approve their own merge requests") }
                if settings.merge_requests_disable_committers_approval == false { flags.append("committers may approve") }
                if settings.reset_approvals_on_push == false { flags.append("approvals stay after new commits") }
                if settings.disable_overriding_approvers_per_merge_request == false { flags.append("rules may be changed on each merge request") }
                for rule in kept where rule.type == "regular" && rule.approvalsRequired > rule.eligible.count {
                    flags.append("\(rule.name ?? "a rule") needs \(rule.approvalsRequired) approvals but only \(rule.eligible.count) \(rule.eligible.count == 1 ? "person" : "people") can give them")
                }
                let described = kept.isEmpty ? "no approval rules" : kept.map {
                    "\($0.name ?? "?") needs \($0.approvalsRequired)\($0.type == "any_approver" ? " from anyone eligible" : " of \($0.eligible.count) eligible") on \($0.branches)"
                }.joined(separator: "; ")
                lines.append("\(flags.isEmpty ? "·" : "⚠") \(project.title): \(described)" + (flags.isEmpty ? "" : " — " + flags.joined(separator: "; ")))
                reports.append(Report(project: project.title, id: project.id, rules: kept, settings: settings, flags: flags, failure: nil))
            }
            if let failure = reports.first?.failure, reports.allSatisfy({ $0.failure != nil }) { throw ServiceError.input(failure) }
            let read = reports.filter { $0.failure == nil }
            let header = projects.items.isEmpty ? "The group has no projects the token can see." :
                "\(projects.items.count) project\(projects.items.count == 1 ? "" : "s"): \(read.filter { $0.rules.contains { $0.approvalsRequired > 0 } }.count) require an approval, "
                + "\(read.filter { $0.flags.isEmpty }.count) with nothing flagged."
            struct Kept: Encodable { let projects: [Report]; let more: Bool }
            return try ServiceResult(text: ([header] + lines).joined(separator: "\n") + GitLab.projectsNote(projects),
                                     structured: Kept(projects: reports, more: projects.more))
        }
    }

    struct MergedChanges: ServiceOperation {
        struct Input: Decodable, Sendable { let since: String?; let until: String?; let targetBranch: String?; let limit: Int? }
        static let name = "merged-changes"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The merge requests merged in the group's projects over a period, oldest first, each with its author, who merged it and who approved it; it flags those merged with no approval, approved only by their author, or merged by their author. A population and sample for change management."
        static let input = JSONSchema.object(GitLab.periodInput.merging([
            "targetBranch": .string("Only merge requests merged into this branch, such as main."),
            "limit": .integer("How many merge requests, at most, each read with its approvals. 100 when left out.", minimum: 1, maximum: 300),
        ]) { $1 })

        struct References: Codable, Sendable { let full: String? }
        struct MergeRequest: Decodable, Sendable {
            let iid: Int, project_id: Int, title: String?, author: Person?, merge_user: Person?, merged_by: Person?, merged_at: String?
            let target_branch: String?, web_url: String?, references: References?
        }
        struct Approval: Decodable, Sendable { let user: Person?; let approved_at: String? }
        struct Approvals: Decodable, Sendable { let approved_by: [Approval]? }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 100, maximum: 300, "Ask for between 1 and 300 merge requests.")
            let period = try GitLab.period(input.since, input.until, days: 90)
            let branch = try input.targetBranch.map { try ServiceInput.quoted($0, "the target branch") }
            let query: [String: String?] = ["state": "merged", "scope": "all", "merged_after": period.after, "merged_before": period.before,
                                            "order_by": "merged_at", "sort": "asc", "target_branch": branch]
            let path = try GitLab.groupPath(service, "merge_requests")
            let listing = try await GitLab.read(GitLab.mergesNeed) { try await GitLab.list(service, path, query: query, limit: limit, as: MergeRequest.self) }
            struct Kept: Encodable {
                let reference: String, title: String?, author: String, mergedBy: String?, mergedAt: String?, targetBranch: String?
                let approvers: [String]?, finding: String?, mergedByAuthor: Bool, url: String?
            }
            var kept: [Kept] = []
            for request in listing.items {
                let approvals = try? await GitLab.read(GitLab.mergesNeed) {
                    try await service.get(["projects", String(request.project_id), "merge_requests", String(request.iid), "approvals"], as: Approvals.self)
                }
                let author = request.author, merger = request.merge_user ?? request.merged_by
                func same(_ person: Person?) -> Bool {
                    guard let person, let author else { return false }
                    if let one = person.id, let other = author.id { return one == other }
                    return person.username != nil && person.username == author.username
                }
                let approvers = approvals.map { ($0.approved_by ?? []).compactMap(\.user) }
                let finding: String? = switch approvers {
                case nil: "approvals not read"
                case let people? where people.isEmpty: "no approval"
                case let people? where people.allSatisfy({ same($0) }): "approved only by its author"
                default: nil
                }
                kept.append(Kept(reference: request.references?.full ?? "project \(request.project_id)!\(request.iid)", title: request.title,
                                 author: GitLab.who(author), mergedBy: merger.map { GitLab.who($0) }, mergedAt: request.merged_at, targetBranch: request.target_branch,
                                 approvers: approvers?.map { GitLab.who($0) }, finding: finding, mergedByAuthor: same(merger), url: request.web_url))
            }
            let into = branch.map { " into \($0)" } ?? "", group = try GitLab.group(service)
            var lines = ["\(kept.count) merge request\(kept.count == 1 ? "" : "s") merged\(into) from \(period.said) in \(group): "
                + "\(kept.filter { $0.finding == "no approval" }.count) with no approval, \(kept.filter { $0.finding == "approved only by its author" }.count) approved only by their author, "
                + "\(kept.filter(\.mergedByAuthor).count) merged by their author."]
            let unread = kept.filter { $0.finding == "approvals not read" }.count
            if unread > 0 { lines.append("⚠ The approvals of \(unread) could not be read; run check-access.") }
            let flagged = kept.filter { $0.finding != nil && $0.finding != "approvals not read" }
            lines += flagged.prefix(50).map {
                "⚠ \($0.reference) \($0.title ?? ""): \($0.finding!) — by \($0.author), merged \($0.mergedAt ?? "?")\($0.mergedBy.map { " by \($0)" } ?? "")\($0.url.map { " \($0)" } ?? "")"
            }
            if flagged.count > 50 { lines.append("… \(flagged.count - 50) more flagged in the structured result.") }
            if flagged.isEmpty, !kept.isEmpty, unread == 0 { lines.append("· Every one was approved by someone other than its author.") }
            if listing.more { lines.append("Stopped at \(kept.count); more were merged in the period: narrow it, raise limit or ask for everything.") }
            struct Result: Encodable { let period: String; let mergeRequests: [Kept]; let more: Bool }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: Result(period: period.said, mergeRequests: kept, more: listing.more))
        }
    }

    struct AuditEvents: ServiceOperation {
        struct Input: Decodable, Sendable { let since: String?; let until: String?; let event: String?; let limit: Int? }
        static let name = "audit-events"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .detection]
        static let summary = "The group's audit events over a period, newest first: who changed what and when, such as members added or removed, roles changed, protected branches or approval rules changed, and access tokens made. Needs GitLab Premium or Ultimate and, for every user's events, a token with the Owner role."
        static let input = JSONSchema.object(GitLab.periodInput.merging([
            "event": .string("Only events whose name holds this, such as member or protected_branch."),
            "limit": .integer("How many events to read, at most. 200 when left out.", minimum: 1, maximum: 1_000),
        ]) { $1 })

        struct Event: Decodable, Sendable {
            let id: Int?, author_id: Int?, entity_id: Int?, entity_type: String?, event_name: String?, details: [String: CellValue]?, created_at: String?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 200, maximum: 1_000, "Ask for between 1 and 1000 events.")
            let period = try GitLab.period(input.since, input.until, days: 30)
            let filter = try input.event.map { try ServiceInput.query($0, limit: 100).lowercased() }
            let path = try GitLab.groupPath(service, "audit_events")
            let listing = try await GitLab.read(GitLab.auditNeed) {
                try await GitLab.list(service, path, query: ["created_after": period.after, "created_before": period.before], limit: limit, keyset: true, as: Event.self)
            }
            let events = listing.items.filter { event in filter.map { (event.event_name ?? "").lowercased().contains($0) } ?? true }
            struct Kept: Encodable {
                let at: String?, event: String?, author: String, ip: String?, entity: String?, what: String, details: [String: CellValue]
            }
            let kept = events.map { event -> Kept in
                let details = event.details ?? [:]
                func value(_ key: String) -> String? { details[key].map(\.shown).flatMap { $0.isEmpty ? nil : $0 } }
                let what = value("custom_message")
                    ?? value("change").map { "\($0): \(value("from") ?? "none") → \(value("to") ?? "none")" }
                    ?? value("add").map { "added \($0) \(value("target_details") ?? "")" }
                    ?? value("remove").map { "removed \($0) \(value("target_details") ?? "")" }
                    ?? value("target_details") ?? ""
                return Kept(at: event.created_at, event: event.event_name, author: value("author_name") ?? event.author_id.map { "user \($0)" } ?? "someone",
                            ip: value("ip_address"), entity: value("entity_path") ?? event.entity_type, what: what, details: details)
            }
            let group = try GitLab.group(service)
            var lines = ["\(kept.count) audit event\(kept.count == 1 ? "" : "s") in \(group) from \(period.said)\(filter.map { " named like \($0)" } ?? "")\(filter == nil ? "" : ", of \(listing.items.count) read")."]
            if kept.isEmpty { lines.append("· None. A token without the Owner role sees only its own actions.") }
            lines += kept.prefix(50).map { "\($0.at ?? "?") \($0.event ?? "event") by \($0.author)\($0.ip.map { " from \($0)" } ?? "") on \($0.entity ?? "?"): \($0.what)" }
            if kept.count > 50 { lines.append("… \(kept.count - 50) more in the structured result.") }
            if listing.more { lines.append("Stopped after \(listing.items.count) events; there are more: narrow the period, raise limit or ask for everything.") }
            struct Result: Encodable { let period: String; let events: [Kept]; let more: Bool }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: Result(period: period.said, events: kept, more: listing.more))
        }
    }
}

// MARK: - Access

extension GitLab {
    /// Tries each thing the tool reads once and says what works and what to change; which token it is, its scopes and
    /// its role in the group; and the GitLab version. It sends only reads.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.detection, .audit]
        static let summary = "Tries each thing this tool reads once, the group, members, projects, protected branches, approval rules, merge requests and their approvals, group approval settings and audit events, and says what works and, for what does not, what to change; which token it is, its scopes and its role in the group. It sends only reads."
        static let input = JSONSchema.object([:])

        struct Item: Decodable { let id: Int? }
        struct Token: Decodable { let name: String?; let scopes: [String]?; let expires_at: String?; let user_id: Int?; let active: Bool? }
        struct Member: Decodable { let username: String?; let access_level: Int?; let two_factor_enabled: Bool? }
        struct Project: Decodable { let id: Int; let path_with_namespace: String? }
        struct MergeRequest: Decodable { let iid: Int; let project_id: Int; let references: MergedChanges.References? }
        struct Metadata: Decodable { let version: String?; let enterprise: Bool?; let plan: String? }

        /// Tries a read once: a line that starts ✓ with what it found, or ✗ with what to change.
        static func probe(_ need: GitLab.Need, _ lines: inout [String], _ body: () async throws -> String) async -> Bool {
            do {
                let found = try await body()
                lines.append("✓ \(need.title)" + (found.isEmpty ? "" : ": \(found)"))
                return true
            } catch {
                lines.append("✗ \(need.title): " + (GitLab.fix(for: error, need) ?? error.localizedDescription))
                return false
            }
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let group = try GitLab.group(service)
            var lines = ["· Group \(group), reached at \(service.base.absoluteString)."]
            let ok = await Self.probe(GitLab.groupNeed, &lines) {
                let found = try await service.get(try GitLab.groupPath(service), query: ["with_projects": "false"], as: GroupSettings.Group.self)
                return "\(found.name ?? "?") (\(found.full_path ?? group)), \(found.visibility ?? "?")"
            }
            guard ok else { return try ServiceResult(text: lines.joined(separator: "\n"), structured: ["checks": lines]) }

            // Which token it is and its role, where GitLab says; nothing is said when it does not.
            if let token = try? await service.get(["personal_access_tokens", "self"], as: Token.self) {
                let scopes = token.scopes ?? []
                lines.append("· The token is \(token.name.map { "\"\($0)\"" } ?? "unnamed"), with the scope\(scopes.count == 1 ? "" : "s") \(scopes.isEmpty ? "none" : scopes.joined(separator: ", "))\(token.expires_at.map { ", expiring \($0)" } ?? ", with no expiry date").")
                let extra = scopes.filter { $0 != GitLab.scope }
                if !extra.isEmpty {
                    lines.append("⚠ It also holds \(extra.joined(separator: ", ")), which may do more than read: these tools need only \(GitLab.scope). Make a new token with \(GitLab.scope) alone, and revoke this one.")
                }
                if let user = token.user_id, let member = try? await service.get(try GitLab.groupPath(service, "members", "all", String(user)), as: Member.self) {
                    lines.append("· It acts as \(member.username ?? "user \(user)"), with the \(GitLab.role(member.access_level)) role in the group.")
                    if let level = member.access_level, level < 50 {
                        lines.append("· Below Owner, audit events show only the token's own actions, members' two-factor status is not shown, and the group's approval settings cannot be read.")
                    }
                }
            }
            _ = await Self.probe(GitLab.membersNeed, &lines) {
                let members = try await service.get(try GitLab.groupPath(service, "members", "all"), query: ["per_page": "1"], as: [Member].self)
                guard let first = members.first else { return "the group has no members the token can see" }
                return first.two_factor_enabled == nil
                    ? "listed, without their two-factor status, which GitLab shows only to a token with the Owner role, from GitLab 19.4"
                    : "listed, with their two-factor status"
            }
            var project: Project?
            _ = await Self.probe(GitLab.projectsNeed, &lines) {
                project = try await service.get(try GitLab.groupPath(service, "projects"), query: ["include_subgroups": "true", "archived": "false", "per_page": "1"], as: [Project].self).first
                return project.map { "listed, such as \($0.path_with_namespace ?? "project \($0.id)")" } ?? "the group has no projects the token can see"
            }
            if let project {
                let id = String(project.id)
                _ = await Self.probe(GitLab.branchesNeed, &lines) {
                    _ = try await service.get(["projects", id, "protected_branches"], query: ["per_page": "1"], as: [Item].self)
                    return ""
                }
                _ = await Self.probe(GitLab.rulesNeed, &lines) {
                    _ = try await service.get(["projects", id, "approvals"], as: ApprovalRules.Settings.self)
                    return ""
                }
            } else {
                lines.append("· \(GitLab.branchesNeed.title) and \(GitLab.rulesNeed.title.lowercased()): no project to try them on.")
            }
            _ = await Self.probe(GitLab.mergesNeed, &lines) {
                let merged = try await service.get(try GitLab.groupPath(service, "merge_requests"), query: ["state": "merged", "scope": "all", "per_page": "1"], as: [MergeRequest].self)
                guard let request = merged.first else { return "no merged merge request to read approvals on" }
                _ = try await service.get(["projects", String(request.project_id), "merge_requests", String(request.iid), "approvals"], as: MergedChanges.Approvals.self)
                return "read on \(request.references?.full ?? "!\(request.iid)")"
            }
            _ = await Self.probe(GitLab.groupApprovalNeed, &lines) {
                _ = try await service.get(try GitLab.groupPath(service, "merge_request_approval_setting"), as: GroupSettings.Approval.self)
                return ""
            }
            _ = await Self.probe(GitLab.auditNeed, &lines) {
                _ = try await service.get(try GitLab.groupPath(service, "audit_events"),
                                         query: ["pagination": "keyset", "order_by": "id", "sort": "desc", "per_page": "1"], as: [Item].self)
                return ""
            }
            if let metadata = try? await service.get(["metadata"], as: Metadata.self) {
                lines.append("· GitLab \(metadata.version ?? "?")\(metadata.enterprise == true ? ", Enterprise Edition" : "")\(metadata.plan.map { ", \($0) plan" } ?? "").")
            }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: ["checks": lines])
        }
    }
}
