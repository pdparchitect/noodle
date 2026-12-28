// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Bitbucket Cloud: one workspace's settings and repositories with their visibility, its members and owners, what
/// protects each repository's main branch, and the pull requests merged over a period with who wrote, approved and
/// merged each, as evidence for an audit. Read with an Atlassian account's email and an API token with Bitbucket
/// scopes, sent as Basic auth to api.bitbucket.org; Bitbucket no longer takes app passwords, and its access tokens
/// may not read permissions. Every request only reads. check-access tries each read once.
///
/// Bitbucket keeps branch restrictions behind an admin scope, admin:repository:bitbucket, and Admin on the repository:
/// the setup asks for them only for branch-restrictions, and check-access says when they are missing or held.
///
/// The tool's guide is Incubator/Pion/docs/tools/bitbucket.md. Change it with the setup steps, scopes or operations here.
public enum Bitbucket {
    public static let preset = ToolDefinition(
        id: "06353aed-077e-4203-ad57-50fe85fd9fc9", name: "Bitbucket",
        summary: "A Bitbucket Cloud workspace's repositories, members, branch restrictions and merged pull requests with their approvals, read-only.",
        defaultInstructions: """
        Use Bitbucket for change-management and access evidence from Bitbucket Cloud. repositories reads the workspace's \
        settings and lists every repository with its visibility, main branch and fork policy, public ones first. \
        members lists who belongs to the workspace and who owns it. branch-restrictions reads what protects the main \
        branch of one repository, or of the most recently updated ones: required approvals, who may push and merge, \
        force pushes and deletion, and whether merge checks are enforced or only warn. merged-pull-requests lists one \
        repository's pull requests merged in a period with who wrote, approved and merged each, and flags those merged \
        without another person's approval, approved by their own author or merged by their author. Record each \
        population and sample as evidence, citing the repository, the period and the pull request numbers. These \
        tools only read. When a tool is refused, run check-access and tell the champion exactly what it says to change.

        ## Caveats

        - Without the Premium plan, merge checks only warn: anyone with write access can still merge. \
        branch-restrictions says whether they are enforced.
        - An approval withdrawn before the merge is not shown.
        - A private repository the account has no access to is left out without a word: compare the count with the \
        champion's list.
        - branch-restrictions needs admin access to each repository, which the champion may have chosen not to give: \
        those are then unknown, not unprotected.
        - When members were added and last active is missing for a workspace run from Atlassian Administration. Periods \
        are in UTC.
        """,
        iconName: "atlassian",
        configuration: .connection(.init(endpointTemplate: "https://api.bitbucket.org/2.0", fields: [workspaceField],
            tokenHeader: "Authorization", tokenScheme: "Basic",
            composedToken: ComposedToken(first: "Email", second: "API token", format: .basic), adapter: "bitbucket")),
        setup: setup)

    static let workspaceField = ToolField(key: "workspace", title: "Workspace ID", placeholder: "kestrel", kind: .identifier)

    /// Only reading scopes: the workspace and its members' roles, repositories, and pull requests.
    static let scopes = ["read:workspace:bitbucket", "read:repository:bitbucket", "read:pullrequest:bitbucket"]
    /// The scope Bitbucket asks for to read branch restrictions, an admin one, for branch-restrictions alone.
    static let restrictionsScope = "admin:repository:bitbucket"

    static let setup = [
        "Give Pion an Atlassian account of its own, such as pion@example.com, and add it to the workspace as a member, not an owner: under **Workspace settings › User groups**, at `bitbucket.org/<workspace>/workspace/settings/groups`, put it in a group with **Read** on the repositories to audit, or give it **Read** on each one under **Repository settings › Repository permissions**, at `bitbucket.org/<workspace>/<repository>/admin/permissions`.",
        "Signed in as it, open [id.atlassian.com › Security › API tokens](https://id.atlassian.com/manage-profile/security/api-tokens), choose **Create API token with scopes**, give it an expiry, choose **Bitbucket**, and only the scopes \(scopes.map { "`\($0)`" }.joined(separator: ", ")). Leave out every write, admin and delete scope. Bitbucket no longer takes app passwords.",
        "Branch restrictions are optional: Bitbucket shows them only to a token with `\(restrictionsScope)` whose account has **Admin** on the repository, which also lets it change the repository's settings. Pion only reads them; without them branch-restrictions alone fails, and the restrictions can be checked by hand at `bitbucket.org/<workspace>/<repository>/admin/branch-restrictions`.",
        "Enter the account's email and the token here, and the **Workspace ID**: the part after `bitbucket.org/` in the workspace's address. Then ask an agent to run check-access.",
    ]

    public static let adapter = OperationAdapter(operations: [Repositories(), Members(), BranchRestrictions(), MergedPullRequests(), CheckAccess()])

    // MARK: What Bitbucket answers

    struct Account: Codable, Sendable { let uuid: String?, display_name: String?, nickname: String? }
    struct Named: Codable, Sendable { let name: String? }
    struct Project: Codable, Sendable { let key: String?, name: String? }
    struct Workspace: Decodable, Sendable {
        let slug: String?, name: String?, is_private: Bool?, is_privacy_enforced: Bool?, forking_mode: String?, enforced_signed_commits: Bool?
    }
    struct Repository: Decodable, Sendable {
        let full_name: String?, name: String?, is_private: Bool?, fork_policy: String?, created_on: String?, updated_on: String?
        let mainbranch: Named?, project: Project?

        /// The slug Bitbucket puts after the workspace in the repository's full name.
        var slug: String? { full_name?.split(separator: "/").last.map(String.init) }
    }
    struct Membership: Decodable, Sendable { let permission: String?, user: Account?, added_on: String?, last_accessed: String? }
    /// One page of a list, with Bitbucket's link to the next.
    struct Page<Item: Decodable>: Decodable { let values: [Item]?; let next: String? }

    // MARK: Inputs

    /// A repository's slug, as in bitbucket.org/<workspace>/<slug>.
    static func repository(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespaces).lowercased()
        guard value.range(of: #"^[a-z0-9._-]{1,128}$"#, options: .regularExpression) != nil, value != ".", value != ".." else {
            throw ServiceError.input("Give the repository by its slug, as in bitbucket.org/<workspace>/<slug>, such as api.")
        }
        return value
    }

    /// A period of whole days, from `since` through `until`, both included: 90 days to today when left out. Days are
    /// read as Jira's are.
    static func period(since: String?, until: String?) throws -> (start: Date, end: Date, text: String) {
        let last = try until.map(Jira.day) ?? Jira.dayFormat.date(from: Jira.dayFormat.string(from: Date()))!
        let start = try since.map(Jira.day) ?? last.addingTimeInterval(-90 * 86_400)
        guard start <= last else { throw ServiceError.input("since must not be after until.") }
        return (start, last.addingTimeInterval(86_400), "\(Jira.dayFormat.string(from: start)) to \(Jira.dayFormat.string(from: last))")
    }

    // MARK: Reading

    /// Up to `limit` items of a list, from its first page on, a page of up to 100 at a time; and whether more remain.
    /// Only the next page's number is taken from Bitbucket's link, so every page is asked of the same path and query,
    /// page size included: page numbers count pages of that size.
    static func list<Item: Decodable>(_ path: [String], query: [String: String?] = [:], limit: Int, on service: ServiceClient) async throws -> (items: [Item], more: Bool) {
        var items: [Item] = [], page: String?, more = false
        // Bitbucket takes between 10 and 100 to a page.
        let query = query.merging(["pagelen": String(min(100, max(10, limit)))]) { $1 }
        repeat {
            let answer = try await service.get(path, query: query.merging(["page": page]) { $1 }, as: Page<Item>.self)
            items += answer.values ?? []
            more = answer.next != nil && !(answer.values ?? []).isEmpty
            page = more ? answer.next.flatMap { URLComponents(string: $0)?.queryItems?.first { $0.name == "page" }?.value } : nil
        } while page != nil && items.count < limit
        return (Array(items.prefix(limit)), more || items.count > limit)
    }

    /// A person as results name them.
    static func who(_ account: Account?) -> String? { account.flatMap { $0.display_name ?? $0.nickname ?? $0.uuid } }

    /// The day of a time Bitbucket gives, such as 2026-11-03T10:15:00.123456+00:00, for lines.
    static func day(_ time: String?) -> String { time.map { String($0.prefix(10)) } ?? "?" }
}

extension Bitbucket {
    struct Repositories: ServiceOperation {
        struct Input: Decodable, Sendable { let limit: Int? }
        static let name = "repositories"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The workspace's settings, whether it keeps everything private, how its repositories may be forked and whether commits must be signed, and every repository with its visibility, project, main branch, fork policy and when it was created and last updated, public ones first."
        static let input = JSONSchema.object([
            "limit": .integer("How many repositories, at most, most recently updated first. 300 when left out.", minimum: 1, maximum: 1_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 300, maximum: 1_000, "Ask for between 1 and 1,000 repositories.")
            let workspace = try service.setting("workspace")
            let settings = try await service.get(["workspaces", workspace], as: Workspace.self)
            let found: (items: [Repository], more: Bool) = try await Bitbucket.list(["repositories", workspace], query: ["sort": "-updated_on"], limit: limit, on: service)
            struct Kept: Encodable {
                let fullName: String?, name: String?, isPrivate: Bool?, project: String?, mainBranch: String?, forkPolicy: String?, created: String?, updated: String?
            }
            let all = found.items.map { Kept(fullName: $0.full_name, name: $0.name, isPrivate: $0.is_private, project: $0.project?.key,
                                             mainBranch: $0.mainbranch?.name, forkPolicy: $0.fork_policy, created: $0.created_on, updated: $0.updated_on) }
            let publicOnes = all.filter { $0.isPrivate == false }
            let kept = publicOnes + all.filter { $0.isPrivate != false }
            var text = "Workspace \(settings.name ?? workspace) (\(settings.slug ?? workspace)): \(settings.is_private == false ? "public" : "private")"
            if let enforced = settings.is_privacy_enforced { text += enforced ? ", keeps every repository private" : ", allows public repositories" }
            if let forking = settings.forking_mode { text += forking == "internal_only" ? ", forks stay inside the workspace" : ", forking unrestricted" }
            if let signed = settings.enforced_signed_commits { text += signed ? ", signed commits required" : ", signed commits not required" }
            text += ".\n\(AccessCheck.count(kept.count, "repository", "repositories"))" + (found.more ? ", the most recently updated; more exist: raise limit or ask for everything." : ".")
            text += publicOnes.isEmpty ? " None is public." : " Public: \(publicOnes.compactMap(\.fullName).joined(separator: ", "))."
            for repository in kept.prefix(50) {
                text += "\n\(repository.isPrivate == false ? "PUBLIC" : "private") \(repository.fullName ?? repository.name ?? "?")"
                    + " — project \(repository.project ?? "none"), main branch \(repository.mainBranch ?? "?"), forks \(repository.forkPolicy ?? "?")"
                    + ", created \(Bitbucket.day(repository.created)), updated \(Bitbucket.day(repository.updated))"
            }
            if kept.count > 50 { text += "\n… \(kept.count - 50) more in the structured result." }
            struct Result: Encodable {
                let workspace: String, isPrivate: Bool?, privacyEnforced: Bool?, forkingMode: String?, signedCommitsRequired: Bool?
                let repositories: [Kept], complete: Bool
            }
            return try ServiceResult(text: text, structured: Result(
                workspace: settings.slug ?? workspace, isPrivate: settings.is_private, privacyEnforced: settings.is_privacy_enforced,
                forkingMode: settings.forking_mode, signedCommitsRequired: settings.enforced_signed_commits, repositories: kept, complete: !found.more))
        }
    }

    struct Members: ServiceOperation {
        struct Input: Decodable, Sendable { let permission: String?, limit: Int? }
        static let name = "members"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Who belongs to the workspace and with which role, owners first, with when each was added and last active where Bitbucket still keeps it."
        static let input = JSONSchema.object([
            "permission": .string("Only members with this role. Everyone when left out.", oneOf: ["owner", "member"]),
            "limit": .integer("How many members, at most. 500 when left out.", minimum: 1, maximum: 2_000),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 500, maximum: 2_000, "Ask for between 1 and 2,000 members.")
            let permission = try input.permission.map { try ServiceInput.oneOf($0, ["owner", "member"], "permission") }
            let workspace = try service.setting("workspace")
            let found: (items: [Membership], more: Bool) = try await Bitbucket.list(["workspaces", workspace, "permissions"],
                query: ["q": permission.map { "permission=\"\($0)\"" }], limit: limit, on: service)
            struct Kept: Encodable { let name: String?, uuid: String?, permission: String?, added: String?, lastAccessed: String? }
            let order = ["owner": 0, "create-project": 1, "collaborator": 2, "member": 3]
            let kept = found.items.map { Kept(name: Bitbucket.who($0.user), uuid: $0.user?.uuid, permission: $0.permission, added: $0.added_on, lastAccessed: $0.last_accessed) }
                .sorted { (order[$0.permission ?? ""] ?? 9, $0.name ?? "") < (order[$1.permission ?? ""] ?? 9, $1.name ?? "") }
            let owners = kept.filter { $0.permission == "owner" }
            var text = "\(AccessCheck.count(kept.count, "member", "members")) of \(workspace)\(permission.map { " with the \($0) role" } ?? "")"
            text += found.more ? "; more exist: raise limit or ask for everything." : "."
            if permission == nil { text += " \(AccessCheck.count(owners.count, "owner", "owners")): \(owners.isEmpty ? "none listed" : owners.compactMap(\.name).joined(separator: ", "))." }
            for member in kept.prefix(100) {
                text += "\n\(member.permission ?? "?"): \(member.name ?? "?")" + (member.added.map { ", added \(Bitbucket.day($0))" } ?? "")
                    + (member.lastAccessed.map { ", last active \(Bitbucket.day($0))" } ?? "")
            }
            if kept.count > 100 { text += "\n… \(kept.count - 100) more in the structured result." }
            if !kept.isEmpty, kept.allSatisfy({ $0.added == nil && $0.lastAccessed == nil }) {
                text += "\nBitbucket gives no dates added or last active: a workspace administered in Atlassian Administration keeps them there."
            }
            struct Result: Encodable { let workspace: String, members: [Kept], complete: Bool }
            return try ServiceResult(text: text, structured: Result(workspace: workspace, members: kept, complete: !found.more))
        }
    }
}

extension Bitbucket {
    struct Restriction: Decodable, Sendable {
        struct Group: Decodable, Sendable { let name: String?, slug: String? }
        let kind: String, branch_match_kind: String?, branch_type: String?, pattern: String?, value: Int?, users: [Account]?, groups: [Group]?

        /// Who it names, people and groups.
        var names: [String] { (users ?? []).compactMap(Bitbucket.who) + (groups ?? []).compactMap { $0.name ?? $0.slug }.map { "group \($0)" } }

        /// Whether it applies to `branch`, by its glob, or by the branching model's development or production branch.
        func applies(to branch: String, development: String?, production: String?) -> Bool {
            if branch_match_kind == "branching_model" {
                return (branch_type == "development" && development == branch) || (branch_type == "production" && production == branch)
            }
            let glob = "^" + NSRegularExpression.escapedPattern(for: pattern ?? "").replacingOccurrences(of: "\\*", with: ".*") + "$"
            return branch.range(of: glob, options: .regularExpression) != nil
        }
    }

    /// What protects one branch, from the restrictions that apply to it.
    struct Protection: Encodable, Sendable {
        let requiredApprovals: Int?, defaultReviewerApprovals: Int?, reviewGroupApprovals: Int?, passingBuilds: Int?
        /// Who may push or merge, when a restriction limits it; nil when anyone with write access may.
        let pushLimitedTo: [String]?, mergeLimitedTo: [String]?
        let forcePushBlocked: Bool, deletionBlocked: Bool, noChangesRequested: Bool, approvalsResetOnChange: Bool, mergeChecksEnforced: Bool

        init(_ restrictions: [Restriction]) {
            func value(_ kind: String) -> Int? { restrictions.filter { $0.kind == kind }.compactMap(\.value).max() }
            func has(_ kinds: String...) -> Bool { restrictions.contains { kinds.contains($0.kind) } }
            func who(_ kind: String) -> [String]? {
                let these = restrictions.filter { $0.kind == kind }
                return these.isEmpty ? nil : Array(Set(these.flatMap(\.names))).sorted()
            }
            requiredApprovals = value("require_approvals_to_merge"); defaultReviewerApprovals = value("require_default_reviewer_approvals_to_merge")
            reviewGroupApprovals = value("require_review_group_approvals_to_merge"); passingBuilds = value("require_passing_builds_to_merge")
            pushLimitedTo = who("push"); mergeLimitedTo = who("restrict_merges")
            forcePushBlocked = has("force"); deletionBlocked = has("delete"); noChangesRequested = has("require_no_changes_requested")
            approvalsResetOnChange = has("reset_pullrequest_approvals_on_change", "smart_reset_pullrequest_approvals")
            mergeChecksEnforced = has("enforce_merge_checks")
        }

        /// What an auditor would ask about, said plainly.
        var gaps: [String] {
            var gaps: [String] = []
            if [requiredApprovals, defaultReviewerApprovals, reviewGroupApprovals].allSatisfy({ ($0 ?? 0) < 1 }) { gaps.append("no approval required to merge") }
            else if !mergeChecksEnforced { gaps.append("merge checks only warn: they block a merge only with Premium's Prevent a merge with unresolved merge checks") }
            if pushLimitedTo == nil { gaps.append("anyone with write access may push to it directly") }
            if !forcePushBlocked { gaps.append("force pushes allowed") }
            if !deletionBlocked { gaps.append("it may be deleted") }
            return gaps
        }

        var line: String {
            var parts = ["\(requiredApprovals ?? 0) approvals required"]
            if let defaultReviewerApprovals { parts.append("\(defaultReviewerApprovals) from default reviewers") }
            if let reviewGroupApprovals { parts.append("\(reviewGroupApprovals) from review groups") }
            if let passingBuilds { parts.append("\(passingBuilds) passing builds") }
            parts.append(pushLimitedTo.map { $0.isEmpty ? "nobody may push" : "push only by \($0.joined(separator: ", "))" } ?? "push by anyone with write")
            if let mergeLimitedTo { parts.append(mergeLimitedTo.isEmpty ? "nobody may merge" : "merge only by \(mergeLimitedTo.joined(separator: ", "))") }
            parts.append(forcePushBlocked ? "no force push" : "force push allowed")
            parts.append(deletionBlocked ? "no deletion" : "deletion allowed")
            if noChangesRequested { parts.append("no open change requests") }
            if approvalsResetOnChange { parts.append("approvals reset on change") }
            parts.append(mergeChecksEnforced ? "merge checks enforced" : "merge checks not enforced")
            return parts.joined(separator: ", ")
        }
    }

    struct BranchRestrictions: ServiceOperation {
        struct Input: Decodable, Sendable { let repository: String?, limit: Int? }
        static let name = "branch-restrictions"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "What protects the main branch of one repository, or of the most recently updated ones: approvals required to merge, who may push and merge, whether force pushes and deletion are blocked and whether merge checks are enforced or only warn, with every restriction on each repository; led by repositories whose main branch has gaps. Bitbucket shows restrictions only with the admin:repository:bitbucket scope and Admin on the repository."
        static let input = JSONSchema.object([
            "repository": .string("One repository's slug, as in bitbucket.org/<workspace>/<slug>. The most recently updated repositories when left out."),
            "limit": .integer("Without a repository, how many repositories, at most. 10 when left out.", minimum: 1, maximum: 25),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 10, maximum: 25, "Ask for between 1 and 25 repositories.")
            let slug = try input.repository.map(Bitbucket.repository)
            let workspace = try service.setting("workspace")
            var repositories: [Repository] = [], more = false
            if let slug {
                repositories = [try await service.get(["repositories", workspace, slug], as: Repository.self)]
            } else {
                let found: (items: [Repository], more: Bool) = try await Bitbucket.list(["repositories", workspace], query: ["sort": "-updated_on"], limit: limit, on: service)
                (repositories, more) = (found.items, found.more)
            }
            struct Kept: Encodable {
                let repository: String, mainBranch: String?, protection: Protection?, gaps: [String], restrictions: [String], note: String?
            }
            var kept: [Kept] = []
            for repository in repositories {
                guard let slug = repository.slug else { continue }
                let name = repository.full_name ?? slug
                let restrictions: [Restriction]
                do {
                    let found: (items: [Restriction], more: Bool) = try await Bitbucket.list(["repositories", workspace, slug, "branch-restrictions"], limit: ReadLimit.most(500), on: service)
                    restrictions = found.items
                } catch ServiceError.rejected, ServiceError.forbidden {
                    kept.append(Kept(repository: name, mainBranch: repository.mainbranch?.name, protection: nil, gaps: [], restrictions: [],
                                     note: "Bitbucket would not show its restrictions: the token needs \(Bitbucket.restrictionsScope) and the account Admin on it."))
                    continue
                }
                let described = restrictions.map { restriction in
                    let target = restriction.branch_match_kind == "branching_model" ? "\(restriction.branch_type ?? "?") branches" : restriction.pattern ?? "?"
                    let who = restriction.names
                    return "\(restriction.kind) on \(target)" + (restriction.value.map { " (\($0))" } ?? "") + (who.isEmpty ? "" : ": \(who.joined(separator: ", "))")
                }
                guard let main = repository.mainbranch?.name else {
                    kept.append(Kept(repository: name, mainBranch: nil, protection: nil, gaps: [], restrictions: described, note: "It has no main branch."))
                    continue
                }
                // A restriction by branch type needs the repository's branching model to say whether it covers the main branch.
                var development: String?, production: String?, note: String?
                if restrictions.contains(where: { $0.branch_match_kind == "branching_model" }) {
                    // A branch of the model that follows the main branch is the main branch, whatever name it gives.
                    struct Target: Decodable {
                        let name: String?; let use_mainbranch: Bool?
                        func branch(_ main: String) -> String? { use_mainbranch == true ? main : name }
                    }
                    struct Model: Decodable { let development: Target?; let production: Target? }
                    if let model = try? await service.get(["repositories", workspace, slug, "effective-branching-model"], as: Model.self) {
                        development = model.development?.branch(main); production = model.production?.branch(main)
                    } else {
                        note = "Its branching model could not be read, so restrictions by branch type are not counted for the main branch."
                    }
                }
                let protection = Protection(restrictions.filter { $0.applies(to: main, development: development, production: production) })
                kept.append(Kept(repository: name, mainBranch: main, protection: protection, gaps: protection.gaps, restrictions: described, note: note))
            }
            kept.sort { ($0.protection == nil ? 2 : $0.gaps.isEmpty ? 1 : 0, $0.repository) < ($1.protection == nil ? 2 : $1.gaps.isEmpty ? 1 : 0, $1.repository) }
            let read = kept.filter { $0.protection != nil }
            var text = "\(AccessCheck.count(repositories.count, "repository", "repositories"))" + (slug == nil ? ", the most recently updated" : "")
                + ": \(read.filter { !$0.gaps.isEmpty }.count) of \(read.count) read have gaps on the main branch."
            if more { text += " More repositories exist: raise limit or ask for everything, or name one." }
            for item in kept {
                text += "\n\(item.repository)" + (item.mainBranch.map { " (\($0))" } ?? "")
                if let protection = item.protection { text += ": \(protection.line)." }
                if !item.gaps.isEmpty { text += " Gaps: \(item.gaps.joined(separator: "; "))." }
                if let note = item.note { text += " \(note)" }
            }
            struct Result: Encodable { let repositories: [Kept], complete: Bool }
            return try ServiceResult(text: text, structured: Result(repositories: kept, complete: !more))
        }
    }
}

extension Bitbucket {
    struct MergedPullRequests: ServiceOperation {
        struct Input: Decodable, Sendable { let repository: String, since: String?, until: String?, limit: Int? }
        static let name = "merged-pull-requests"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "One repository's pull requests merged in a period, each with its author, who merged it and when, its branches and who approved it and when; flags those merged without another person's approval, approved by their own author or merged by their author."
        static let input = JSONSchema.object([
            "repository": .string("The repository's slug, as in bitbucket.org/<workspace>/<slug>."),
            "since": .string("The first day, YYYY-MM-DD, in UTC. 90 days before until when left out."),
            "until": .string("The last day, YYYY-MM-DD, included. Today when left out."),
            "limit": .integer("How many pull requests, at most, earliest merged first. 50 when left out.", minimum: 1, maximum: 100),
        ], required: ["repository"])

        struct Listed: Decodable { let id: Int; let closed_on: String?; let updated_on: String? }
        struct Participant: Decodable { let user: Account?; let role: String?; let approved: Bool?; let state: String?; let participated_on: String? }
        struct Branch: Decodable { let branch: Named? }
        struct Detail: Decodable {
            let id: Int, title: String?, state: String?, author: Account?, closed_by: Account?
            let created_on: String?, closed_on: String?, updated_on: String?, source: Branch?, destination: Branch?, participants: [Participant]?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 50, maximum: 100, "Ask for between 1 and 100 pull requests.")
            let slug = try Bitbucket.repository(input.repository)
            let period = try Bitbucket.period(since: input.since, until: input.until)
            let workspace = try service.setting("workspace")
            let path = ["repositories", workspace, slug, "pullrequests"]
            // A pull request merged in the period was last updated in it or since; Bitbucket filters on that, newest first,
            // and the merge time picks those of the period.
            let found: (items: [Listed], more: Bool) = try await Bitbucket.list(path, query: [
                "state": "MERGED", "q": "updated_on >= \(Jira.dayFormat.string(from: period.start))", "sort": "-updated_on",
            ], limit: ReadLimit.most(1_000), on: service)
            let inPeriod = found.items.compactMap { item -> (Int, Date)? in
                guard let merged = ServiceAlert.time(item.closed_on ?? item.updated_on), merged >= period.start, merged < period.end else { return nil }
                return (item.id, merged)
            }.sorted { $0.1 < $1.1 }
            struct Approval: Encodable { let by: String?, byId: String?, at: String? }
            struct Kept: Encodable {
                let id: Int, title: String?, author: String?, authorId: String?, mergedBy: String?, merged: String?, created: String?
                let source: String?, destination: String?, approvals: [Approval], changesRequestedBy: [String]
                let mergedWithoutApproval: Bool, selfApproved: Bool, mergedByAuthor: Bool
            }
            var kept: [Kept] = []
            for (id, _) in inPeriod.prefix(limit) {
                let pull = try await service.get(path + [String(id)], as: Detail.self)
                let author = pull.author?.uuid
                let approvals = (pull.participants ?? []).filter { $0.approved == true || $0.state == "approved" }
                    .map { Approval(by: Bitbucket.who($0.user), byId: $0.user?.uuid, at: $0.participated_on) }
                let others = approvals.filter { $0.byId == nil || $0.byId != author }
                kept.append(Kept(id: pull.id, title: pull.title, author: Bitbucket.who(pull.author), authorId: author, mergedBy: Bitbucket.who(pull.closed_by),
                                 merged: pull.closed_on ?? pull.updated_on, created: pull.created_on,
                                 source: pull.source?.branch?.name, destination: pull.destination?.branch?.name, approvals: approvals,
                                 changesRequestedBy: (pull.participants ?? []).filter { $0.state == "changes_requested" }.compactMap { Bitbucket.who($0.user) },
                                 mergedWithoutApproval: others.isEmpty, selfApproved: author != nil && approvals.contains { $0.byId == author },
                                 mergedByAuthor: author != nil && pull.closed_by?.uuid == author))
            }
            var text = "\(AccessCheck.count(inPeriod.count, "pull request", "pull requests")) of \(workspace)/\(slug) merged \(period.text)"
            text += inPeriod.count > kept.count ? ", the first \(kept.count) read: narrow the period, raise limit or ask for everything to see the rest." : "."
            if found.more { text += " Bitbucket listed more than 1,000 updated since the start, so some merged in the period may be missing: narrow the period." }
            for (flag, title) in [(\Kept.mergedWithoutApproval, "Merged without another person's approval"), (\Kept.selfApproved, "Approved by their own author"),
                                  (\Kept.mergedByAuthor, "Merged by their own author")] {
                let these = kept.filter { $0[keyPath: flag] }.map { "#\($0.id)" }
                if !these.isEmpty { text += " \(title): \(these.joined(separator: ", "))." }
            }
            for pull in kept.prefix(50) {
                let approvers = pull.approvals.map { "\($0.by ?? "?") \(Bitbucket.day($0.at))" }
                text += "\n#\(pull.id) \(pull.title ?? "") [\(pull.source ?? "?") → \(pull.destination ?? "?")] by \(pull.author ?? "?"), merged by \(pull.mergedBy ?? "?") on \(Bitbucket.day(pull.merged))"
                    + "; approved by " + (approvers.isEmpty ? "nobody" : approvers.joined(separator: ", "))
            }
            if kept.count > 50 { text += "\n… \(kept.count - 50) more in the structured result." }
            struct Result: Encodable { let repository: String, period: String, matched: Int, pullRequests: [Kept], complete: Bool }
            return try ServiceResult(text: text, structured: Result(repository: "\(workspace)/\(slug)", period: period.text, matched: inPeriod.count,
                                                                    pullRequests: kept, complete: !found.more && inPeriod.count == kept.count))
        }
    }
}

extension Bitbucket {
    static let fixes = AccessCheck.Fixes(
        rejected: "Bitbucket did not accept the email and API token: the token is wrong, expired or revoked; the email is not the token's own Atlassian account; the token was made without Bitbucket scopes; or it is an app password, which Bitbucket no longer takes. Create an API token with scopes for Bitbucket, \(scopes.joined(separator: ", ")), and enter the email and token again in Settings › Tools.",
        forbidden: "the token lacks this read's scope, or the account may not see it: create the token with \(scopes.joined(separator: ", ")), and give the account Read on the repositories to audit.",
        rateLimited: "Bitbucket is rate limiting this account: wait before trying again.",
        notFound: "Bitbucket found no such workspace the account can see: enter the part after bitbucket.org/ in the workspace's address as the Workspace ID in Settings › Tools, and make the account a member of it.")

    /// Tries each read once with harmless input: the workspace, its members, its repositories, one repository's merged
    /// pull requests and its branch restrictions. Then says whose token it is and their role, as Bitbucket reports it.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Tries each thing this tool reads once, the workspace, its members, its repositories, a repository's pull requests and its branch restrictions, and says what works and, for what does not, what to change; and whose token it is and whether their role could change the workspace, which these tools never do. It sends only reads."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(Bitbucket.fixes)
            let workspace = try service.setting("workspace")
            check.note("Workspace \(workspace), read at \(service.base.absoluteString).")
            guard await check.probe("The workspace (read:workspace:bitbucket)", {
                let found = try await service.get(["workspaces", workspace], as: Workspace.self)
                return "\(found.name ?? workspace), \(found.is_private == false ? "public" : "private")"
            }) else { return try check.result() }
            // Whose token it is and their role, which says nothing when Bitbucket does not answer.
            if let mine = try? await service.get(["user", "workspaces", workspace, "permission"], as: Membership.self) {
                check.note("The token belongs to \(Bitbucket.who(mine.user) ?? "?"), \(mine.permission.map { "with the \($0) role" } ?? "whose role Bitbucket does not say").")
                if mine.permission == "owner" || mine.permission == "create-project" {
                    check.note("That role may change the workspace, which these tools never do: a member with Read on the repositories is enough.")
                }
            }
            await check.probe("Members (read:workspace:bitbucket)") {
                let found: (items: [Membership], more: Bool) = try await Bitbucket.list(["workspaces", workspace, "permissions"], limit: 10, on: service)
                return found.items.isEmpty ? "it works, but lists no member" : "it lists members and their roles"
            }
            var first: Repository?
            await check.probe("Repositories (read:repository:bitbucket)") {
                let found: (items: [Repository], more: Bool) = try await Bitbucket.list(["repositories", workspace], query: ["sort": "-updated_on"], limit: 10, on: service)
                first = found.items.first { $0.slug != nil }
                return first.map { "it lists repositories, such as \($0.full_name ?? "?")" }
                    ?? "it works, but the account sees no repository: give it Read on the repositories to audit"
            }
            guard let slug = first?.slug else { return try finish(check) }
            await check.probe("Pull requests (read:pullrequest:bitbucket)") {
                let _: (items: [MergedPullRequests.Listed], more: Bool) = try await Bitbucket.list(
                    ["repositories", workspace, slug, "pullrequests"], query: ["state": "MERGED"], limit: 10, on: service)
                return "it reads \(first?.full_name ?? slug)'s merged pull requests"
            }
            do {
                let _: (items: [Restriction], more: Bool) = try await Bitbucket.list(["repositories", workspace, slug, "branch-restrictions"], limit: 10, on: service)
                check.pass("Branch restrictions (\(Bitbucket.restrictionsScope))",
                           "readable; that scope and Admin on the repository could change its settings, which these tools never do")
            } catch ServiceError.rejected, ServiceError.forbidden {
                check.fail("Branch restrictions (optional)",
                           "Bitbucket shows them only to a token with \(Bitbucket.restrictionsScope) whose account has Admin on the repository. Without them only branch-restrictions fails; everything else works.")
            } catch {
                check.fail("Branch restrictions", check.fix(for: error))
            }
            return try finish(check)
        }

        private func finish(_ check: AccessCheck) throws -> ServiceResult {
            var check = check
            check.note("Atlassian does not say which scopes a token holds: create it with \(Bitbucket.scopes.joined(separator: ", ")) alone, adding \(Bitbucket.restrictionsScope) only for branch restrictions.")
            return try check.result()
        }
    }
}
