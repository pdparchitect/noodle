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
        summary: "A GitHub organisation's settings, two-factor gaps, App installations, webhooks, repository security, deploy keys, fine-grained tokens, Actions settings and SAML authorizations, and its repositories, workflow runs, commit checks and security alerts, read-only, with a token to clone its code.",
        defaultInstructions: """
        Use GitHub Audit to review how a GitHub organisation is set up and what its repositories hold. org-settings \
        reads the two-factor requirement, base repository permission, what members may create and fork, and the code \
        security configurations; members-without-2fa lists members and outside collaborators without two-factor \
        authentication or with an insecure method; app-installations lists other GitHub Apps installed, riskiest \
        first; webhooks lists where the organisation sends events; repo-security reads each repository's secret \
        scanning and push protection and its default branch's rules; deploy-keys lists deploy keys, write keys first; \
        fine-grained-tokens lists fine-grained personal access tokens with access and pending requests; \
        actions-settings reads Actions policy, the default GITHUB_TOKEN permissions and self-hosted runners; \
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
        + ["Contents lets the token Pion gives agents clone the code of the repositories the App is installed on; install it only on those agents should read.",
           "SAML credential authorizations need GitHub Enterprise Cloud; secret scanning and code scanning on private repositories need GitHub's paid Secret Protection and Code Security."]

    /// What Audit's check-access tries, in its order; see GitHub.roles(_:).
    static let auditNeeds: [Need] = [membersNeed, teamsNeed] + AlertKind.allCases.map(\.need) + [
        orgNeed, twoFactorNeed, codeSecurityNeed, installationsNeed, hooksNeed, reposNeed, deployKeysNeed, contentsNeed,
        runsReadNeed, rulesNeed, checksNeed, statusesNeed, tokensNeed, tokenRequestsNeed, actionsNeed, runnersNeed, ssoNeed,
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
                lines.append(await GitHub.probe(GitHub.tokensNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "personal-access-tokens"), query: one, as: [CellValue].self) })
                lines.append(await GitHub.probe(GitHub.tokenRequestsNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "personal-access-token-requests"), query: one, as: [CellValue].self) })
                lines.append(await GitHub.probe(GitHub.actionsNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "actions", "permissions"), as: [String: CellValue].self) })
                lines.append(await GitHub.probe(GitHub.runnersNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "actions", "runners"), query: one, as: [String: CellValue].self) })
                lines.append(await GitHub.probe(GitHub.ssoNeed) { _ = try await GitHub.get(service, try GitHub.orgPath(service, "credential-authorizations"), query: one, as: [CellValue].self) })
                return lines
            }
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
