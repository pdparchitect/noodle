// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// GitHub Audit: how one organisation is set up and what its repositories hold, read through a private GitHub App of its
/// own, so the App that may read code is not Detection's and is installed only on the repositories the organisation
/// picks. Besides the organisation's settings, people and alerts (GitHub.swift), it reads the repositories, their
/// workflow runs and the checks and statuses on a commit. Its temporary-credentials token clones code with git.
///
/// A job's log is not read here: GitHub answers it with a redirect to another host, which no tool adapter reaches, so
/// workflow-run gives the failed steps and their annotations, and the log's address for the token.
extension GitHub {
    public static let audit = ToolDefinition(
        id: "dfe72004-d3ea-4a5d-81e8-d834a4f02c8b", name: "GitHub Audit",
        summary: "A GitHub organisation's settings, two-factor gaps, App installations, webhooks, repository security, deploy keys, fine-grained tokens, Actions settings, environments, secret and variable names, SAML authorizations, repositories, workflow runs, commit checks and security alerts, read-only, with a token to clone its code.",
        defaultInstructions: """
        Use GitHub Audit to review how a GitHub organisation is set up and what its repositories hold. org-settings \
        reads the two-factor requirement, base repository permission, what members may create and fork, and the code \
        security configurations; members-without-2fa lists members and outside collaborators without two-factor \
        authentication or with an insecure method; app-installations lists other GitHub Apps installed, riskiest \
        first; webhooks lists where the organisation sends events; repo-security reads each repository's secret \
        scanning and push protection and its default branch's rules; deploy-keys lists deploy keys, write keys first; \
        fine-grained-tokens lists fine-grained personal access tokens with access and pending requests; \
        actions-settings reads Actions policy, the default GITHUB_TOKEN permissions and self-hosted runners; \
        environments lists deployment rules and reviewers. Give an environment for its branch and tag patterns and custom rules. \
        actions-inventory lists Actions secret or variable names and dates. Check the organisation, the repository, its inherited \
        entries and each relevant environment separately. Give an organisation entry's name for its selected repositories. \
        Use these reads through Pion. Do not use a personal GitHub CLI login or request temporary credentials for this inventory. \
        credential-authorizations lists credentials authorized for SAML single sign-on (Enterprise Cloud); people and \
        teams say who holds what. repositories lists the repositories with their visibility, default branch and last \
        push, and the address to clone each; workflow-runs lists a repository's Actions runs, or the latest on each \
        recently pushed repository's default branch, failures first; workflow-run gives one run's jobs, the step each \
        failed at and the errors it reported; commit-checks reads every check and status on a commit or the default \
        branch, other CI and code scanning included; security-alerts lists open secret scanning, code scanning and \
        Dependabot alerts, for the organisation or one repository. To read or analyse code, clone it: \
        temporary-credentials, held for the champion's approval, saves a token that reads only what this App may, on \
        the repositories it is installed on. Clone https://github.com/ORGANISATION/NAME.git with git, giving the token \
        as the password of the user x-access-token through a credential helper or http.extraHeader, never in the \
        remote's address, where git would keep it; delete the clone when done. The same token fetches a job's whole \
        log from the address workflow-run gives. The organisation's settings need the signed-in person to be an \
        organisation owner; repositories and alerts, a security manager. When a tool is refused or something seems \
        missing, run check-access and tell the champion exactly what it says to change; it names the least role \
        each part needs, so ask for that, never owner for what a security manager reaches. Silence is not proof: every result says when it stopped before reading everything. Record each \
        finding as evidence, citing the repository, commit, file and time. These operations only read: recommend \
        changes to the champion, or use GitHub Containment, with the target, why, and how to undo it.

        ## Caveats

        - Actions inventory omits values. A matching name or update date cannot identify a key or prove rotation or use. \
        Treat an inaccessible scope as unknown. Run check-access on GitHub Audit if access is missing.
        - Classic personal access tokens cannot be listed, except those authorized for SAML single sign-on on \
        Enterprise Cloud, through credential-authorizations: say so in an audit of tokens, as they can reach every \
        repository their owner can.
        - Which OAuth apps the organisation allows, and the webhooks they made, cannot be read: ask the champion \
        to check them in the organisation's settings on GitHub.
        - security-alerts lists open alerts only, code scanning's on default branches, and the newest 1,000 of each kind \
        unless you ask for everything.
        """,
        iconName: "github",
        configuration: .connection(.init(endpointTemplate: "https://\(host)", fields: fields, oauth: oauth,
                                         oauthClientField: "clientID", adapter: "github-audit")),
        setup: auditSetup)

    static let auditSetup = appSteps("Pion Audit", permissions: auditPermissions, needs: auditNeeds)
        + ["For an existing Pion Audit App, review **Permissions & events** and approve changes under **Settings › GitHub Apps › Configure**. Run **check-access** on GitHub Audit.",
           "Actions inventory shows names and dates only. GitHub sends variable values to Pion. An agent with approved temporary credentials can read variable values directly. Grant Variables and Environments only where you accept that access.",
           "Contents lets the token Pion gives agents clone the code of the repositories the App is installed on; install it only on those agents should read.",
           "SAML credential authorizations need GitHub Enterprise Cloud; secret scanning and code scanning on private repositories need GitHub's paid Secret Protection and Code Security."]

    static let environmentsNeed = Need(title: "Deployment environments and rules", permission: actionsRead, role: "someone who can read the repository")
    static let repoSecretsNeed = Need(title: "Repository Actions secrets", permission: secretsRead, role: "a repository collaborator")
    static let repoVariablesNeed = Need(title: "Repository Actions variables", permission: variablesRead, role: "a repository collaborator")
    static let orgSecretsNeed = Need(title: "Organisation Actions secrets", permission: orgSecretsRead, role: "someone with access to the organisation's Actions secrets")
    static let orgVariablesNeed = Need(title: "Organisation Actions variables", permission: orgVariablesRead, role: "someone with access to the organisation's Actions variables")
    static let environmentSecretsNeed = Need(title: "Environment secrets", permission: environmentsRead, role: "a repository collaborator")
    static let environmentVariablesNeed = Need(title: "Environment variables", permission: environmentsRead, role: "a repository collaborator")

    /// What Audit's check-access tries, in its order; see GitHub.roles(_:).
    static let auditNeeds: [Need] = [membersNeed, teamsNeed] + AlertKind.allCases.map(\.need) + [
        orgNeed, twoFactorNeed, codeSecurityNeed, installationsNeed, hooksNeed, reposNeed, deployKeysNeed, contentsNeed,
        runsReadNeed, rulesNeed, checksNeed, statusesNeed, orgSecretsNeed, orgVariablesNeed, environmentsNeed, repoSecretsNeed, repoVariablesNeed,
        environmentSecretsNeed, environmentVariablesNeed, tokensNeed, tokenRequestsNeed, actionsNeed, runnersNeed, ssoNeed,
    ]

    /// Paced, as the repository reads ask once for each repository and GitHub limits requests at once.
    public static let auditAdapter = OperationAdapter(operations: operations, job: .audit, simultaneousRequests: 8)

    struct AuditCheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = CheckAccess.summary
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            try await GitHub.checkAccess(service, wanted: GitHub.auditPermissions, needs: GitHub.auditNeeds) {
                var lines = await GitHub.sharedProbes(service)
                let one: [String: String?] = ["per_page": "1"]
                lines.append(await GitHub.probe(GitHub.orgNeed) {
                    let settings = try await GitHub.get(service, try GitHub.orgPath(service), as: [String: CellValue].self)
                    if settings["two_factor_requirement_enabled"] == nil { throw ServiceError.forbidden("owner-only fields hidden") }
                })
                lines.append(await GitHub.probe(GitHub.twoFactorNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "members"), query: ["per_page": "1", "filter": "2fa_disabled"], as: [Person].self) })
                lines.append(await GitHub.probe(GitHub.codeSecurityNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "code-security", "configurations"), query: one, as: [CellValue].self) })
                lines.append(await GitHub.probe(GitHub.installationsNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "installations"), query: one, as: [String: CellValue].self) })
                lines.append(await GitHub.probe(GitHub.hooksNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "hooks"), query: one, as: [CellValue].self) })
                var first: Repository?
                lines.append(await GitHub.probe(GitHub.reposNeed) { first = try await GitHub.get(service, try GitHub.orgPath(service, "repos"), query: ["per_page": "1", "sort": "pushed"], as: [Repository].self).first })
                if let first {
                    lines.append(await GitHub.probe(GitHub.deployKeysNeed) { _ = try await GitHub.get(service, try GitHub.repoPath(first.name, service, "keys"), query: one, as: [CellValue].self) })
                    lines.append(await GitHub.probe(GitHub.contentsNeed) { _ = try await GitHub.get(service, try GitHub.repoPath(first.name, service, "contents"), as: CellValue.self) })
                    lines.append(await GitHub.probe(GitHub.runsReadNeed) { _ = try await GitHub.get(service, try GitHub.repoPath(first.name, service, "actions", "runs"), query: one, as: [String: CellValue].self) })
                    if let branch = first.default_branch {
                        lines.append(await GitHub.probe(GitHub.rulesNeed) { _ = try await GitHub.get(service, try GitHub.repoPath(first.name, service, "rules", "branches", branch), as: [CellValue].self) })
                        lines.append(await GitHub.probe(GitHub.checksNeed) { _ = try await GitHub.get(service, try GitHub.repoPath(first.name, service, "commits", branch, "check-runs"), query: one, as: [String: CellValue].self) })
                        lines.append(await GitHub.probe(GitHub.statusesNeed) { _ = try await GitHub.get(service, try GitHub.repoPath(first.name, service, "commits", branch, "status"), as: [String: CellValue].self) })
                    }
                }
                lines += try await ActionsInventory.probes(service, repository: first?.name)
                lines.append(await GitHub.probe(GitHub.tokensNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "personal-access-tokens"), query: one, as: [CellValue].self) })
                lines.append(await GitHub.probe(GitHub.tokenRequestsNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "personal-access-token-requests"), query: one, as: [CellValue].self) })
                lines.append(await GitHub.probe(GitHub.actionsNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "actions", "permissions"), as: [String: CellValue].self) })
                lines.append(await GitHub.probe(GitHub.runnersNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "actions", "runners"), query: one, as: [String: CellValue].self) })
                lines.append(await GitHub.probe(GitHub.ssoNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "credential-authorizations"), query: one, as: [CellValue].self) })
                return lines
            }
        }
    }

    // MARK: Actions inventory

    struct ActionsInventory: ServiceOperation {
        struct Input: Decodable, Sendable { let kind: String, repository: String?, environment: String?, inherited: Bool?, name: String? }
        static let name = "actions-inventory"
        static let jobs: Set<ToolJob> = [.audit]
        static let capped = true
        static let summary = "GitHub Actions secrets or variables by name, creation and update dates, without values. Choose one scope per call. For an organisation entry, give its name to see which repositories it covers."
        static let kinds = ["secrets", "variables"]
        static let input = JSONSchema.object([
            "kind": .string("Which inventory to read.", oneOf: kinds),
            "repository": .string("Repository name. Omit for the organisation's own definitions."),
            "environment": .string("With repository, only entries defined on this environment."),
            "inherited": .boolean("With repository alone, list organisation entries available to that repository instead of local definitions."),
            "name": .string("For the organisation only, read one entry and its selected repositories."),
        ], required: ["kind"])

        // A variable response includes its plaintext value. Keep only these fields in every result and probe.
        struct Entry: Codable {
            let name: String, created_at: String?, updated_at: String?, visibility: String?
        }

        static func target(_ service: ServiceClient, kind: String, repository: String?, environment: String?, inherited: Bool = false) throws -> (path: [String], need: Need) {
            guard let repository else {
                guard environment == nil, !inherited else { throw ServiceError.input("Give a repository for environment or inherited entries.") }
                return (try GitHub.orgPath(service, "actions", kind), kind == "secrets" ? orgSecretsNeed : orgVariablesNeed)
            }
            if let environment {
                guard !inherited else { throw ServiceError.input("Ask for inherited entries and environment entries separately.") }
                return (try GitHub.repoPath(repository, service, "environments", environment, kind), kind == "secrets" ? environmentSecretsNeed : environmentVariablesNeed)
            }
            return (try GitHub.repoPath(repository, service, "actions", inherited ? "organization-" + kind : kind), kind == "secrets" ? repoSecretsNeed : repoVariablesNeed)
        }

        static func probes(_ service: ServiceClient, repository: String?) async throws -> [String] {
            var lines = [String]()
            func check(_ repo: String?, environment: String? = nil) async throws {
                for kind in kinds {
                    let target = try target(service, kind: kind, repository: repo, environment: environment)
                    lines.append(await GitHub.probe(target.need) {
                        _ = try await GitHub.list(service, target.path, key: kind, size: 1, pages: 1, as: Entry.self)
                    })
                }
            }
            try await check(nil)
            guard let repository else { return lines + ["· No repository available to check deployment environments or repository and environment inventories."] }
            var first: String?
            lines.append(await GitHub.probe(environmentsNeed) {
                first = try await GitHub.list(service, try GitHub.repoPath(repository, service, "environments"), key: "environments",
                                              size: 1, pages: 1, as: Environments.Environment.self).items.first?.name
            })
            try await check(repository)
            if let first { try await check(repository, environment: first) }
            else { lines.append("· No environment available on \(repository) to check environment secrets or variables.") }
            return lines
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let kind = try ServiceInput.oneOf(input.kind, Self.kinds, "kind")
            let inherited = input.inherited == true
            let target = try Self.target(service, kind: kind, repository: input.repository, environment: input.environment, inherited: inherited)
            let org = try GitHub.org(service)
            let scope = input.repository.map { repo in
                input.environment.map { "\(repo) environment \($0)" } ?? (inherited ? "organisation entries available to \(repo)" : "repository \(repo)")
            } ?? "organisation \(org)"
            let entries: Listing<Entry>
            var repositories: [String]?
            if let name = input.name {
                guard input.repository == nil, name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil else {
                    throw ServiceError.input("Give an organisation secret or variable name without a repository.")
                }
                let path = target.path + [name]
                let entry = try await GitHub.read(target.need) { try await GitHub.get(service, path, as: Entry.self) }
                var more = false
                if entry.visibility == "selected" {
                    let selected = try await GitHub.read(target.need) {
                        try await GitHub.list(service, path + ["repositories"], key: "repositories", as: Repository.self)
                    }
                    repositories = selected.items.map(\.name)
                    more = selected.more
                }
                entries = Listing(items: [entry], more: more)
            } else {
                entries = try await GitHub.read(target.need) {
                    try await GitHub.list(service, target.path, key: kind, size: kind == "variables" ? 30 : 100, as: Entry.self)
                }
            }
            var lines = ["Actions \(kind) for \(scope) (\(entries.items.count)). Values omitted."]
            for entry in entries.items.prefix(100) {
                lines.append("- \(entry.name), created \(entry.created_at ?? "unknown"), updated \(entry.updated_at ?? "unknown")"
                             + (entry.visibility.map { ", repositories \($0)" } ?? ""))
            }
            if let repositories { lines.append("Selected repositories (\(repositories.count)) " + repositories.prefix(100).joined(separator: ", ")) }
            if entries.items.count > 100 || (repositories?.count ?? 0) > 100 { lines.append("More entries in the structured result.") }
            if entries.more { lines.append("Stopped before the end. Ask for everything to read the rest.") }
            struct Result: Encodable { let kind: String, scope: String, entries: [Entry], repositories: [String]?, complete: Bool }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: Result(kind: kind, scope: scope, entries: entries.items,
                                                                                          repositories: repositories, complete: !entries.more))
        }
    }

    struct Environments: ServiceOperation {
        struct Input: Decodable, Sendable { let repository: String, environment: String? }
        static let name = "environments"
        static let jobs: Set<ToolJob> = [.audit]
        static let capped = true
        static let summary = "Deployment environments, required reviewers, self-review, wait times, admin bypass and branch policy. Give one environment for its branch and tag patterns and custom protection rules."
        static let input = JSONSchema.object([
            "repository": .string("Repository name."),
            "environment": .string("One environment in detail. Omit to list all environments."),
        ], required: ["repository"])

        struct Environment: Codable {
            struct Policy: Codable { let protected_branches: Bool?, custom_branch_policies: Bool? }
            struct Rule: Codable {
                struct Reviewer: Codable {
                    struct Identity: Codable { let login: String?, slug: String?, name: String? }
                    let type: String?, reviewer: Identity?
                }
                let type: String, wait_timer: Int?, prevent_self_review: Bool?, reviewers: [Reviewer]?
            }
            let name: String, created_at: String?, updated_at: String?, can_admins_bypass: Bool?
            let protection_rules: [Rule]?, deployment_branch_policy: Policy?

            var line: String {
                var parts = [String]()
                if let rules = protection_rules {
                    if rules.isEmpty { parts.append("no standard rules listed") }
                    for rule in rules {
                        switch rule.type {
                        case "wait_timer": parts.append("wait \(rule.wait_timer.map(String.init) ?? "unknown") minutes")
                        case "required_reviewers":
                            let names = rule.reviewers?.map { person in
                                person.reviewer?.login ?? person.reviewer?.slug ?? person.reviewer?.name ?? "unknown"
                            }
                            parts.append("required reviewers " + (names?.joined(separator: ", ") ?? "unknown"))
                            parts.append("self-review " + (rule.prevent_self_review.map { $0 ? "blocked" : "allowed" } ?? "unknown"))
                        case "branch_policy": parts.append("branch policy")
                        default: parts.append(rule.type)
                        }
                    }
                } else { parts.append("protection rules unknown") }
                if deployment_branch_policy?.protected_branches == true { parts.append("protected branches only") }
                if deployment_branch_policy?.custom_branch_policies == true { parts.append("selected branches or tags") }
                parts.append("admin bypass " + (can_admins_bypass.map { $0 ? "allowed" : "blocked" } ?? "unknown"))
                return "- \(name) — " + parts.joined(separator: ", ")
            }
        }
        struct Pattern: Codable { let name: String, type: String? }
        struct Custom: Codable {
            struct App: Codable { let slug: String? }
            let id: Int?, app: App?, enabled: Bool?
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let path = try GitHub.repoPath(input.repository, service, "environments")
            let environments: Listing<Environment>
            var patterns: Listing<Pattern>?, custom: [Custom]?, failures = [String]()
            if let name = input.environment {
                let endpoint = path + [name]
                let item = try await GitHub.read(environmentsNeed) { try await GitHub.get(service, endpoint, as: Environment.self) }
                environments = Listing(items: [item])
                if item.deployment_branch_policy?.custom_branch_policies == true {
                    let branches = await GitHub.attempt(environmentsNeed) {
                        try await GitHub.list(service, endpoint + ["deployment-branch-policies"], key: "branch_policies", as: Pattern.self)
                    }
                    patterns = branches.value
                    if let failure = branches.failure { failures.append("Branch and tag patterns unknown. " + failure) }
                }
                struct Rules: Decodable { let custom_deployment_protection_rules: [Custom] }
                let rules = await GitHub.attempt(environmentsNeed) {
                    try await GitHub.get(service, endpoint + ["deployment_protection_rules"], as: Rules.self)
                }
                custom = rules.value?.custom_deployment_protection_rules
                if let failure = rules.failure { failures.append("Custom protection rules unknown. " + failure) }
            } else {
                environments = try await GitHub.read(environmentsNeed) { try await GitHub.list(service, path, key: "environments") }
            }
            var lines = ["\(GitHub.plural(environments.items.count, "environment")) in \(input.repository)."]
            lines += environments.items.prefix(100).map(\.line)
            if let patterns { lines += patterns.items.prefix(100).map { "- \($0.type ?? "pattern") \($0.name)" } }
            if let custom { lines += custom.map { "- Custom rule " + ($0.app?.slug ?? $0.id.map(String.init) ?? "unknown") } }
            if environments.items.count > 100 || (patterns?.items.count ?? 0) > 100 { lines.append("More entries in the structured result.") }
            let more = environments.more || patterns?.more == true
            if more { lines.append("Stopped before the end. Ask for everything to read the rest.") }
            struct Result: Encodable {
                let repository: String, environments: [Environment], patterns: [Pattern]?, customRules: [Custom]?, failures: [String], complete: Bool
            }
            return try ServiceResult(text: (lines + failures).joined(separator: "\n"), structured: Result(repository: input.repository,
                environments: environments.items, patterns: patterns?.items, customRules: custom, failures: failures, complete: failures.isEmpty && !more))
        }
    }

    // MARK: Repositories and their runs

    struct Repositories: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "repositories"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The organisation's repositories, most recently pushed first: each one's visibility, default branch, language, when it was last pushed and whether it is archived, with the address to clone it. It reads up to 1,000 and says when it stopped."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let org = try GitHub.org(service)
            let repos = try await GitHub.repositories(service)
            let archived = repos.items.filter { $0.archived == true }.count
            var lines = ["\(GitHub.plural(repos.items.count, "repository")), \(archived) archived\(repos.more ? "; stopped after \(GitHub.maximumPages * 100), there are more" : "")."]
            lines += repos.items.prefix(100).map { repo in
                let about = [repo.default_branch.map { "default branch \($0)" }, repo.pushed_at.map { "last pushed \($0)" }, repo.language].compactMap { $0 }
                return "\(repo.name) (\(repo.shownVisibility)\(repo.archived == true ? ", archived" : ""))\(about.isEmpty ? "" : ": " + about.joined(separator: ", "))"
            }
            if repos.items.count > 100 { lines.append("… \(repos.items.count - 100) more in the structured result.") }
            struct Kept: Encodable {
                let name: String, visibility: String, defaultBranch: String?, language: String?, pushed: String?, archived: Bool, clone: String
            }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: ["repositories": repos.items.map {
                Kept(name: $0.name, visibility: $0.shownVisibility, defaultBranch: $0.default_branch, language: $0.language, pushed: $0.pushed_at,
                     archived: $0.archived == true, clone: "https://github.com/\(org)/\($0.name).git")
            }])
        }
    }

    /// One Actions workflow run, as GitHub lists it.
    struct ActionsRun: Codable, Sendable {
        struct Actor: Codable, Sendable { let login: String? }
        let id: Int
        let name: String?, event: String?, status: String?, conclusion: String?, head_branch: String?, head_sha: String?, created_at: String?
        let run_number: Int?, run_attempt: Int?
        let actor: Actor?

        var outcome: String { conclusion ?? status ?? "?" }
        var failed: Bool { GitHub.failedConclusions.contains(conclusion ?? "") }
        var title: String {
            "\(name ?? "Workflow") #\(run_number.map(String.init) ?? "?") [run \(id)] on \(head_branch ?? "?") \(head_sha.map { String($0.prefix(7)) } ?? "?")"
                + " (\(event ?? "?") by \(actor?.login ?? "?"))\((run_attempt ?? 1) > 1 ? ", attempt \(run_attempt!)" : "")"
        }
    }

    /// What GitHub concludes when a run, job or check did not pass.
    static let failedConclusions: Set<String> = ["failure", "timed_out", "startup_failure", "action_required"]

    struct WorkflowRuns: ServiceOperation {
        struct Input: Decodable, Sendable { let repository: String?, status: String?, branch: String?, limit: Int?, repos: Int? }
        static let name = "workflow-runs"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "One repository's GitHub Actions workflow runs, newest first, each with its workflow, branch, commit, event, who started it and how it ended; or, without a repository, the latest run on the default branch of each of the most recently pushed repositories, failures first."
        static let statuses = ["completed", "action_required", "cancelled", "failure", "neutral", "skipped", "stale", "success", "timed_out",
                               "in_progress", "queued", "requested", "waiting", "pending"]
        static let input = JSONSchema.object([
            "repository": .string("The repository, by name. Without it, the latest run of each recently pushed repository."),
            "status": .string("Only runs with this status or conclusion.", oneOf: statuses),
            "branch": .string("Only runs on this branch."),
            "limit": .integer("How many runs of the repository, at most (20 when left out).", minimum: 1, maximum: 100),
            "repos": .integer("Without a repository: how many of the most recently pushed repositories to read (20 when left out).", minimum: 1, maximum: 100),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let status = try input.status.map { try ServiceInput.oneOf($0, Self.statuses, "status") }
            let branch = try input.branch.map { value -> String in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (1...255).contains(trimmed.count), !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                    throw ServiceError.input("Nothing was sent: \"\(value)\" is not a branch name.")
                }
                return trimmed
            }
            struct Runs: Decodable { let workflow_runs: [ActionsRun]? }
            if let repository = input.repository {
                let limit = try ReadLimit.listed(input.limit, 20, maximum: 100, "Ask for between 1 and 100 runs.")
                let path = try GitHub.repoPath(repository, service, "actions", "runs")
                let found: Listing<ActionsRun> = try await GitHub.read(GitHub.runsReadNeed) {
                    try await GitHub.list(service, path, query: ["status": status, "branch": branch], key: "workflow_runs", size: min(100, limit), pages: (limit + 99) / 100)
                }
                var text = found.items.isEmpty ? "No workflow runs match." : found.items.map { "\($0.created_at ?? "?") \($0.title): \($0.outcome)" }.joined(separator: "\n")
                if found.more { text += "\nMore runs match than the \(found.items.count) read: narrow by status or branch, or ask for everything." }
                struct Kept: Encodable { let runs: [ActionsRun]; let complete: Bool }
                return try ServiceResult(text: text, structured: Kept(runs: found.items, complete: !found.more))
            }
            let cap = try ReadLimit.listed(input.repos, 20, maximum: 100, "Read between 1 and 100 repositories.")
            let repos = try await GitHub.repositories(service, pages: ReadLimit.most(2))
            let live = repos.items.filter { $0.archived != true && $0.default_branch != nil }
            let checked = Array(live.prefix(cap))
            let answers = await GitHub.each(checked) { repo -> ActionsRun? in
                let path = try GitHub.repoPath(repo.name, service, "actions", "runs")
                return try await GitHub.read(GitHub.runsReadNeed) {
                    try await GitHub.get(service, path, query: ["status": status, "branch": branch ?? repo.default_branch, "per_page": "1"], as: Runs.self)
                }.workflow_runs?.first
            }
            var found: [(repo: Repository, run: ActionsRun?)] = [], failed: [String] = []
            for (repo, answer) in answers {
                switch answer {
                case .success(let run): found.append((repo, run))
                case .failure(let error): failed.append("\(repo.name): \(error.localizedDescription)")
                }
            }
            if found.isEmpty, case .failure(let error)? = answers.first?.1 { throw error }
            let ranked = found.sorted { ($0.run?.failed == true ? 0 : $0.run == nil ? 2 : 1) < ($1.run?.failed == true ? 0 : $1.run == nil ? 2 : 1) }
            var lines = ranked.map { repo, run in
                let place = "\(repo.name) (\(branch ?? repo.default_branch ?? "?"))"
                guard let run else { return "· \(place): no runs" }
                return "\(run.failed ? "⚠" : "·") \(place): \(run.title): \(run.outcome), \(run.created_at ?? "?")"
            }
            lines.append("Read the latest run of the \(checked.count) most recently pushed repositories of \(live.count)\(repos.more ? " and more" : "").")
            if !failed.isEmpty { lines.append("Could not be read: " + failed.joined(separator: "; ")) }
            struct Kept: Encodable { let repository: String; let run: ActionsRun? }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: ["latest": ranked.map { Kept(repository: $0.repo.name, run: $0.run) }])
        }
    }

    struct WorkflowRun: ServiceOperation {
        struct Input: Decodable, Sendable { let repository: String, run: Int }
        static let name = "workflow-run"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "One workflow run of a repository: how it ended, each of its jobs with the step a failed job stopped at, and the errors and warnings failed jobs reported, by file and line; with where each failed job's whole log is."
        static let input = JSONSchema.object([
            "repository": .string("The repository, by name."),
            "run": .integer("The run's ID, as workflow-runs gives it.", minimum: 1),
        ], required: ["repository", "run"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            guard input.run > 0 else { throw ServiceError.input("Give the run's ID, as workflow-runs gives it.") }
            let id = String(input.run)
            struct Step: Codable { let name: String?, conclusion: String?, number: Int? }
            struct Job: Codable { let id: Int, name: String?, status: String?, conclusion: String?, steps: [Step]? }
            struct Jobs: Decodable { let jobs: [Job]? }
            struct Annotation: Codable { let path: String?, start_line: Int?, annotation_level: String?, message: String? }
            let (run, jobs) = try await GitHub.read(GitHub.runsReadNeed) {
                (try await GitHub.get(service, try GitHub.repoPath(input.repository, service, "actions", "runs", id), as: ActionsRun.self),
                 try await GitHub.get(service, try GitHub.repoPath(input.repository, service, "actions", "runs", id, "jobs"),
                                      query: ["filter": "latest", "per_page": "100"], as: Jobs.self).jobs ?? [])
            }
            var lines = ["\(run.title): \(run.outcome), \(run.created_at ?? "?")"]
            var notes: [String: [Annotation]] = [:]
            for job in jobs {
                let failed = GitHub.failedConclusions.contains(job.conclusion ?? "")
                let step = failed ? job.steps?.first { GitHub.failedConclusions.contains($0.conclusion ?? "") } : nil
                lines.append("\(failed ? "⚠" : "·") \(job.name ?? "job") [job \(job.id)]: \(job.conclusion ?? job.status ?? "?")"
                             + (step.map { ", at step \($0.number.map(String.init) ?? "?") \($0.name ?? "")" } ?? ""))
                guard failed else { continue }
                // An Actions job is also a check run of the same ID, which holds what the job reported.
                let read = await GitHub.attempt(GitHub.checksNeed) {
                    try await GitHub.get(service, try GitHub.repoPath(input.repository, service, "check-runs", String(job.id), "annotations"),
                                         query: ["per_page": "50"], as: [Annotation].self)
                }
                if let annotations = read.value {
                    notes[String(job.id)] = annotations
                    lines += annotations.prefix(10).map { note in
                        let message = (note.message ?? "").split(separator: "\n").first.map { String($0.prefix(300)) } ?? ""
                        return "    \(note.annotation_level ?? "note") \(note.path ?? "?"):\(note.start_line.map(String.init) ?? "?"): \(message)"
                    }
                    if annotations.count > 10 { lines.append("    … \(annotations.count - 10) more in the structured result.") }
                } else if let failure = read.failure { lines.append("    " + failure) }
                lines.append("    Its whole log: GET https://\(GitHub.host)/\(try GitHub.repoPath(input.repository, service, "actions", "jobs", String(job.id), "logs").joined(separator: "/")) with temporary-credentials' token, which answers with a redirect to the log.")
            }
            if jobs.isEmpty { lines.append("The run has no jobs.") }
            struct Kept: Encodable { let run: ActionsRun; let jobs: [Job]; let annotations: [String: [Annotation]] }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: Kept(run: run, jobs: jobs, annotations: notes))
        }
    }

    struct CommitChecks: ServiceOperation {
        struct Input: Decodable, Sendable { let repository: String, ref: String? }
        static let name = "commit-checks"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Every check run and commit status on one commit of a repository, or on its default branch: GitHub Actions, code scanning and other CI alike, led by those that failed."
        static let input = JSONSchema.object([
            "repository": .string("The repository, by name."),
            "ref": .string("A commit SHA, or a branch or tag without a slash. The default branch when left out."),
        ], required: ["repository"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let repository = try GitHub.repository(input.repository, service)
            let ref: String
            if let given = input.ref?.trimmingCharacters(in: .whitespacesAndNewlines) {
                guard (1...255).contains(given.count), given != ".", given != "..", given.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else {
                    throw ServiceError.input("Nothing was sent: give a commit SHA, such as abcdef1, or a branch or tag without a slash; for a branch with one, give its latest commit's SHA.")
                }
                ref = given
            } else {
                struct Repo: Decodable { let default_branch: String? }
                let found = try await GitHub.read(GitHub.reposNeed) { try await GitHub.get(service, try GitHub.repoPath(repository, service), as: Repo.self) }
                guard let branch = found.default_branch else { throw ServiceError.input("\(repository) has no default branch: it may be empty. Give a ref.") }
                ref = branch
            }
            struct App: Codable { let slug: String? }
            struct Check: Codable { let name: String?, status: String?, conclusion: String?, head_sha: String?, completed_at: String?, app: App? }
            struct Checks: Decodable { let total_count: Int?, check_runs: [Check]? }
            struct Status: Codable { let context: String?, state: String?, description: String? }
            struct Combined: Decodable { let state: String?, sha: String?, statuses: [Status]? }
            let checks = await GitHub.attempt(GitHub.checksNeed) {
                try await GitHub.get(service, try GitHub.repoPath(repository, service, "commits", ref, "check-runs"), query: ["per_page": "100"], as: Checks.self)
            }
            let statuses = await GitHub.attempt(GitHub.statusesNeed) {
                try await GitHub.get(service, try GitHub.repoPath(repository, service, "commits", ref, "status"), as: Combined.self)
            }
            if checks.value == nil, statuses.value == nil {
                throw ServiceError.input([checks.failure, statuses.failure].compactMap { $0 }.joined(separator: " "))
            }
            let runs = checks.value?.check_runs ?? [], states = statuses.value?.statuses ?? []
            let sha = statuses.value?.sha ?? runs.first?.head_sha
            var lines = ["\(repository) at \(ref)\(sha.map { " (\($0.prefix(7)))" } ?? ""): \(GitHub.plural(runs.count, "check run")), \(GitHub.plural(states.count, "status"))"
                         + (statuses.value?.state.map { ", combined status \($0)" } ?? "") + "."]
            let failing = { (run: Check) in GitHub.failedConclusions.contains(run.conclusion ?? "") }
            lines += runs.sorted { (failing($0) ? 0 : 1) < (failing($1) ? 0 : 1) }.map {
                "\(failing($0) ? "⚠" : "·") \($0.name ?? "check") (\($0.app?.slug ?? "?")): \($0.conclusion ?? $0.status ?? "?")"
            }
            let bad = { (status: Status) in ["failure", "error"].contains(status.state ?? "") }
            lines += states.sorted { (bad($0) ? 0 : 1) < (bad($1) ? 0 : 1) }.map {
                "\(bad($0) ? "⚠" : "·") \($0.context ?? "status"): \($0.state ?? "?")\($0.description.map { ", \($0)" } ?? "")"
            }
            if let total = checks.value?.total_count, total > runs.count { lines.append("Showing \(runs.count) of \(total) check runs.") }
            lines += [checks.failure, statuses.failure].compactMap { $0 }
            struct Kept: Encodable { let ref: String; let sha: String?; let checks: [Check]; let statuses: [Status] }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: Kept(ref: ref, sha: sha, checks: runs, statuses: states))
        }
    }
}
