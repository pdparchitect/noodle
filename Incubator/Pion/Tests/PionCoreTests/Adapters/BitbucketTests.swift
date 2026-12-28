// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// Every request is checked against Pion's own description of the Bitbucket Cloud reads it sends, written from
/// Atlassian's reference, and every answer a test gives is checked against it first.
final class BitbucketTests: XCTestCase {
    private let bitbucket = try! Bitbucket.preset.makeConnection(name: "Bitbucket", values: ["workspace": "kestrel"])
    private let contract = try! ProviderContract("bitbucket")

    /// An answer for `path`, below /2.0, checked against the contract for its status.
    private func answer(_ path: String, status: Int = 200, _ payload: Any) throws -> (Int, String) {
        (status, try contract.openAPIResponse("GET", path, status: status, payload))
    }

    private func refusal(_ path: String, _ status: Int, _ message: String) throws -> (Int, String) {
        try answer(path, status: status, ["type": "error", "error": ["message": message]])
    }

    private func assertRequestsFitTheContract(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
            do { try contract.validateOpenAPIRequest(request) } catch { XCTFail("\(request.url!): \(error)", file: file, line: line) }
        }
    }

    private static let people = ["ada": "Ada Lovelace", "grace": "Grace Hopper", "linus": "Linus Torvalds", "pion": "Pion Audit"]
    private func user(_ id: String) -> [String: Any] {
        ["type": "user", "uuid": "{\(id)}", "display_name": Self.people[id]!, "nickname": id, "account_id": "557058:\(id)"]
    }

    private func workspace(privacyEnforced: Bool = true) -> [String: Any] {
        ["type": "workspace", "uuid": "{ws}", "name": "Kestrel", "slug": "kestrel", "is_private": true, "is_privacy_enforced": privacyEnforced,
         "forking_mode": "internal_only", "enforced_signed_commits": false]
    }

    private func repository(_ slug: String, isPrivate: Bool = true, main: String = "main", updated: String = "2026-11-30T10:00:00.000000+00:00") -> [String: Any] {
        ["type": "repository", "uuid": "{\(slug)}", "full_name": "kestrel/\(slug)", "name": slug, "is_private": isPrivate, "fork_policy": "no_public_forks",
         "created_on": "2024-03-01T09:00:00.000000+00:00", "updated_on": updated, "mainbranch": ["type": "branch", "name": main],
         "project": ["type": "project", "key": "CORE", "name": "Core"]]
    }

    private func membership(_ id: String, _ permission: String, dates: Bool = true) -> [String: Any] {
        var item: [String: Any] = ["type": "workspace_membership", "permission": permission, "user": user(id),
                                   "workspace": ["type": "workspace", "slug": "kestrel"]]
        if dates { item["added_on"] = "2025-02-01T09:00:00+00:00"; item["last_accessed"] = "2026-11-28T17:00:00.000000+00:00" }
        return item
    }

    private func restriction(_ id: Int, _ kind: String, pattern: String = "main", value: Int? = nil, users: [String] = [],
                             groups: [String] = [], branchType: String? = nil) -> [String: Any] {
        var item: [String: Any] = ["type": "branchrestriction", "id": id, "kind": kind, "branch_match_kind": branchType == nil ? "glob" : "branching_model",
                                   "pattern": branchType == nil ? pattern : "", "value": value.map { $0 as Any } ?? NSNull(),
                                   "users": users.map(user), "groups": groups.map { ["type": "group", "name": $0, "slug": $0.lowercased().replacingOccurrences(of: " ", with: "-")] }]
        if let branchType { item["branch_type"] = branchType }
        return item
    }

    private func participant(_ id: String, approved: Bool, state: String? = nil, at: String? = nil) -> [String: Any] {
        ["type": "participant", "user": user(id), "role": "REVIEWER", "approved": approved,
         "state": state.map { $0 as Any } ?? (approved ? "approved" as Any : NSNull()), "participated_on": at.map { $0 as Any } ?? NSNull()]
    }

    private func pullRequest(_ id: Int, by author: String, mergedBy: String, merged: String, participants: [[String: Any]]) -> [String: Any] {
        ["type": "pullrequest", "id": id, "title": "Change \(id)", "state": "MERGED", "author": user(author), "closed_by": user(mergedBy),
         "created_on": "2026-01-02T09:00:00.000000+00:00", "updated_on": merged, "closed_on": merged,
         "source": ["branch": ["name": "feature/\(id)"], "commit": ["hash": "abc1234"]], "destination": ["branch": ["name": "main"]],
         "participants": participants]
    }

    func testTheConnectionReachesBitbucketWithBasicAuth() async throws {
        XCTAssertEqual(bitbucket.endpoint.absoluteString, "https://api.bitbucket.org/2.0")
        XCTAssertEqual(bitbucket.tokenHeader, "Authorization")
        guard case .connection(let configuration) = Bitbucket.preset.configuration else { return XCTFail() }
        XCTAssertEqual(configuration.tokenScheme, "Basic")
        XCTAssertEqual(configuration.adapter, "bitbucket")
        XCTAssertEqual(try configuration.composedToken?.compose("pion@kestrel.example", "ATATT3x"),
                       Data("pion@kestrel.example:ATATT3x".utf8).base64EncodedString())
        XCTAssertEqual(Bitbucket.scopes, ["read:workspace:bitbucket", "read:repository:bitbucket", "read:pullrequest:bitbucket"])
        XCTAssertTrue(Bitbucket.setup.joined().contains("https://id.atlassian.com/manage-profile/security/api-tokens"))
        let tools = try JSONSerialization.jsonObject(with: try await Bitbucket.adapter.tools(for: bitbucket)) as? [String: Any]
        let names = ((tools?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }.sorted()
        XCTAssertEqual(names, ["branch-restrictions", "check-access", "members", "merged-pull-requests", "repositories"])
    }

    func testRepositoriesReadsTheSettingsAndEveryRepositoryPageByPage() async throws {
        let service = FakeService()
        service.answers["/2.0/workspaces/kestrel"] = try answer("/workspaces/kestrel", workspace(privacyEnforced: false))
        service.sequences["/2.0/repositories/kestrel"] = [
            try answer("/repositories/kestrel", ["pagelen": 100, "page": 1, "values": [repository("api"), repository("site", isPrivate: false)],
                                                 "next": "https://api.bitbucket.org/2.0/repositories/kestrel?pagelen=100&sort=-updated_on&page=2"]),
            try answer("/repositories/kestrel", ["pagelen": 100, "page": 2, "values": [repository("legacy", main: "master")]]),
        ]
        let result = try await callTool(Bitbucket.adapter, "repositories", "{}", on: service, in: bitbucket)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.count, 3)
        let first = queryItems(service.requests[1]), second = queryItems(service.requests[2])
        XCTAssertEqual(first["sort"], "-updated_on")
        XCTAssertEqual(first["pagelen"], "100")
        XCTAssertNil(first["page"])
        XCTAssertEqual(second["page"], "2")
        XCTAssertEqual(second["sort"], "-updated_on")
        XCTAssertTrue(result.text.hasPrefix("Workspace Kestrel (kestrel): private, allows public repositories, forks stay inside the workspace, signed commits not required."), result.text)
        XCTAssertTrue(result.text.contains("3 repositories. Public: kestrel/site."), result.text)
        XCTAssertTrue(result.text.contains("\nPUBLIC kestrel/site — project CORE, main branch main, forks no_public_forks, created 2024-03-01, updated 2026-11-30\nprivate kestrel/api"), result.text)
        let repositories = try XCTUnwrap(result.structured?["repositories"] as? [[String: Any]])
        XCTAssertEqual(repositories.map { $0["fullName"] as? String }, ["kestrel/site", "kestrel/api", "kestrel/legacy"])
        XCTAssertEqual(repositories[2]["mainBranch"] as? String, "master")
        XCTAssertEqual(result.structured?["privacyEnforced"] as? Bool, false)
        XCTAssertEqual(result.structured?["complete"] as? Bool, true)
    }

    func testRepositoriesSaysWhenMoreExistThanTheLimit() async throws {
        let service = FakeService()
        service.answers["/2.0/workspaces/kestrel"] = try answer("/workspaces/kestrel", workspace())
        service.answers["/2.0/repositories/kestrel"] = try answer("/repositories/kestrel", ["pagelen": 10, "values": [repository("api"), repository("web")],
                                                                                           "next": "https://api.bitbucket.org/2.0/repositories/kestrel?page=2"])
        let result = try await callTool(Bitbucket.adapter, "repositories", #"{"limit":2}"#, on: service, in: bitbucket)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(queryItems(service.requests.last)["pagelen"], "10")
        XCTAssertEqual(service.requests.count, 2)
        XCTAssertTrue(result.text.contains("keeps every repository private"), result.text)
        XCTAssertTrue(result.text.contains("2 repositories, the most recently updated; more exist: raise limit or ask for everything. None is public."), result.text)
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
    }

    /// Page numbers count pages of the size asked, so every page asks for the same size, whatever is left of the limit.
    func testEveryPageAsksForTheSameSizeSoNoneRepeatsOrIsSkipped() async throws {
        let service = FakeService()
        service.answers["/2.0/workspaces/kestrel"] = try answer("/workspaces/kestrel", workspace())
        service.sequences["/2.0/repositories/kestrel"] = [
            try answer("/repositories/kestrel", ["pagelen": 100, "page": 1, "values": (1...100).map { repository("r\($0)") },
                                                 "next": "https://api.bitbucket.org/2.0/repositories/kestrel?pagelen=100&sort=-updated_on&page=2"]),
            try answer("/repositories/kestrel", ["pagelen": 100, "page": 2, "values": (101...200).map { repository("r\($0)") },
                                                 "next": "https://api.bitbucket.org/2.0/repositories/kestrel?pagelen=100&sort=-updated_on&page=3"]),
        ]
        let result = try await callTool(Bitbucket.adapter, "repositories", #"{"limit":150}"#, on: service, in: bitbucket)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.count, 3)
        XCTAssertEqual(service.requests.dropFirst().map { queryItems($0)["pagelen"] }, ["100", "100"])
        XCTAssertEqual(queryItems(service.requests[2])["page"], "2")
        let names = try XCTUnwrap(result.structured?["repositories"] as? [[String: Any]]).compactMap { $0["fullName"] as? String }
        XCTAssertEqual(names, (1...150).map { "kestrel/r\($0)" })
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
    }

    func testMembersListsOwnersFirstWithWhenTheyWereAddedAndLastActive() async throws {
        let service = FakeService()
        service.answers["/2.0/workspaces/kestrel/permissions"] = try answer("/workspaces/kestrel/permissions", ["pagelen": 100, "values": [
            membership("linus", "member"), membership("grace", "owner"), membership("ada", "collaborator"), membership("pion", "member"),
        ]])
        let result = try await callTool(Bitbucket.adapter, "members", "{}", on: service, in: bitbucket)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertNil(queryItems(service.requests.first)["q"])
        XCTAssertTrue(result.text.hasPrefix("4 members of kestrel. 1 owner: Grace Hopper."), result.text)
        XCTAssertTrue(result.text.contains("\nowner: Grace Hopper, added 2025-02-01, last active 2026-11-28\ncollaborator: Ada Lovelace"), result.text)
        let members = try XCTUnwrap(result.structured?["members"] as? [[String: Any]])
        XCTAssertEqual(members.map { $0["name"] as? String }, ["Grace Hopper", "Ada Lovelace", "Linus Torvalds", "Pion Audit"])
        XCTAssertEqual(members[0]["uuid"] as? String, "{grace}")

        service.requests = []
        service.answers["/2.0/workspaces/kestrel/permissions"] = try answer("/workspaces/kestrel/permissions", ["pagelen": 10, "values": [
            membership("grace", "owner", dates: false)]])
        let owners = try await callTool(Bitbucket.adapter, "members", #"{"permission":"owner"}"#, on: service, in: bitbucket)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(queryItems(service.requests.first)["q"], #"permission="owner""#)
        XCTAssertTrue(owners.text.hasPrefix("1 member of kestrel with the owner role."), owners.text)
        XCTAssertTrue(owners.text.contains("administered in Atlassian Administration keeps them there"), owners.text)
    }

    func testBranchRestrictionsSaysWhatProtectsTheMainBranchOfOneRepository() async throws {
        let service = FakeService()
        service.answers["/2.0/repositories/kestrel/api"] = try answer("/repositories/kestrel/api", repository("api"))
        service.answers["/2.0/repositories/kestrel/api/branch-restrictions"] = try answer("/repositories/kestrel/api/branch-restrictions", ["pagelen": 100, "values": [
            restriction(1, "require_approvals_to_merge", value: 2),
            restriction(2, "push", users: ["grace"], groups: ["Release managers"]),
            restriction(3, "force", pattern: "*"),
            restriction(4, "delete", branchType: "production"),
            restriction(5, "enforce_merge_checks"),
            restriction(6, "require_approvals_to_merge", pattern: "release/*", value: 1),
        ]])
        service.answers["/2.0/repositories/kestrel/api/effective-branching-model"] = try answer("/repositories/kestrel/api/effective-branching-model", [
            "type": "effective_repo_branching_model", "development": ["name": "develop", "use_mainbranch": false],
            "production": ["name": "main", "use_mainbranch": true, "branch": ["type": "branch", "name": "main"]]])
        let result = try await callTool(Bitbucket.adapter, "branch-restrictions", #"{"repository":"API"}"#, on: service, in: bitbucket)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.map(\.url!.path), ["/2.0/repositories/kestrel/api", "/2.0/repositories/kestrel/api/branch-restrictions",
                                                           "/2.0/repositories/kestrel/api/effective-branching-model"])
        XCTAssertTrue(result.text.hasPrefix("1 repository: 0 of 1 read have gaps on the main branch."), result.text)
        XCTAssertTrue(result.text.hasSuffix("kestrel/api (main): 2 approvals required, push only by Grace Hopper, group Release managers, no force push, no deletion, merge checks enforced."), result.text)
        let repositories = try XCTUnwrap(result.structured?["repositories"] as? [[String: Any]])
        let protection = try XCTUnwrap(repositories.first?["protection"] as? [String: Any])
        XCTAssertEqual(protection["requiredApprovals"] as? Int, 2)
        XCTAssertEqual(protection["forcePushBlocked"] as? Bool, true)
        XCTAssertEqual(protection["deletionBlocked"] as? Bool, true, "The production branch follows the main branch")
        XCTAssertEqual(repositories.first?["gaps"] as? [String], [])
        XCTAssertEqual((repositories.first?["restrictions"] as? [String])?.count, 6)
        XCTAssertEqual((repositories.first?["restrictions"] as? [String])?[3], "delete on production branches")
    }

    func testBranchRestrictionsCountsApprovalsFromReviewGroups() async throws {
        let service = FakeService()
        service.answers["/2.0/repositories/kestrel/docs"] = try answer("/repositories/kestrel/docs", repository("docs"))
        service.answers["/2.0/repositories/kestrel/docs/branch-restrictions"] = try answer("/repositories/kestrel/docs/branch-restrictions", ["pagelen": 100, "values": [
            restriction(1, "require_review_group_approvals_to_merge", value: 1, groups: ["Security"]),
            restriction(2, "push", users: ["grace"]), restriction(3, "force"), restriction(4, "delete"), restriction(5, "enforce_merge_checks"),
        ]])
        let result = try await callTool(Bitbucket.adapter, "branch-restrictions", #"{"repository":"docs"}"#, on: service, in: bitbucket)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(result.text.hasSuffix("kestrel/docs (main): 0 approvals required, 1 from review groups, push only by Grace Hopper, no force push, no deletion, merge checks enforced."), result.text)
        let repositories = try XCTUnwrap(result.structured?["repositories"] as? [[String: Any]])
        XCTAssertEqual(repositories.first?["gaps"] as? [String], [])
        XCTAssertEqual((repositories.first?["protection"] as? [String: Any])?["reviewGroupApprovals"] as? Int, 1)
    }

    func testBranchRestrictionsUsesTheBranchingModelAndSaysWhatItCouldNotRead() async throws {
        let service = FakeService()
        service.answers["/2.0/repositories/kestrel"] = try answer("/repositories/kestrel", ["pagelen": 10, "values": [
            repository("legacy"), repository("web"), repository("app")]])
        service.answers["/2.0/repositories/kestrel/web/branch-restrictions"] = try answer("/repositories/kestrel/web/branch-restrictions", ["pagelen": 10, "values": []])
        service.answers["/2.0/repositories/kestrel/legacy/branch-restrictions"] = try refusal("/repositories/kestrel/legacy/branch-restrictions", 403,
                                                                                              "Your credentials lack one or more required privilege scopes.")
        service.answers["/2.0/repositories/kestrel/app/branch-restrictions"] = try answer("/repositories/kestrel/app/branch-restrictions", ["pagelen": 10, "values": [
            restriction(1, "require_default_reviewer_approvals_to_merge", value: 1, branchType: "production"),
            restriction(2, "push", branchType: "production"),
            restriction(3, "force", branchType: "production"), restriction(4, "delete", branchType: "production"),
        ]])
        service.answers["/2.0/repositories/kestrel/app/effective-branching-model"] = try answer("/repositories/kestrel/app/effective-branching-model", [
            "type": "effective_repo_branching_model", "development": ["name": "main", "use_mainbranch": true],
            "production": ["name": "main", "use_mainbranch": false]])
        let result = try await callTool(Bitbucket.adapter, "branch-restrictions", #"{"limit":3}"#, on: service, in: bitbucket)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(queryItems(service.requests.first)["sort"], "-updated_on")
        XCTAssertTrue(result.text.hasPrefix("3 repositories, the most recently updated: 2 of 2 read have gaps on the main branch."), result.text)
        XCTAssertTrue(result.text.contains("kestrel/web (main): 0 approvals required, push by anyone with write, force push allowed, deletion allowed, merge checks not enforced. Gaps: no approval required to merge; anyone with write access may push to it directly; force pushes allowed; it may be deleted."), result.text)
        XCTAssertTrue(result.text.contains("kestrel/app (main): 0 approvals required, 1 from default reviewers, nobody may push, no force push, no deletion, merge checks not enforced. Gaps: merge checks only warn"), result.text)
        XCTAssertTrue(result.text.hasSuffix("kestrel/legacy (main) Bitbucket would not show its restrictions: the token needs admin:repository:bitbucket and the account Admin on it."), result.text)
        let repositories = try XCTUnwrap(result.structured?["repositories"] as? [[String: Any]])
        XCTAssertEqual(repositories.map { $0["repository"] as? String }, ["kestrel/app", "kestrel/web", "kestrel/legacy"])
        XCTAssertNil(repositories[2]["protection"])
    }

    func testMergedPullRequestsReadsEachApprovalAndFlagsWhatAnAuditorAsks() async throws {
        let service = FakeService()
        let path = "/repositories/kestrel/api/pullrequests"
        func listed(_ id: Int, _ closed: String, updated: String? = nil) -> [String: Any] {
            ["type": "pullrequest", "id": id, "title": "Change \(id)", "state": "MERGED", "closed_on": closed, "updated_on": updated ?? closed]
        }
        service.answers["/2.0" + path] = try answer(path, ["pagelen": 100, "values": [
            listed(7, "2026-02-03T10:00:00.000000+00:00"), listed(5, "2026-01-20T10:00:00.123456+00:00"),
            listed(4, "2026-01-10T09:00:00+00:00"), listed(3, "2026-01-05T08:00:00.000000+00:00"),
            listed(2, "2025-12-30T23:00:00.000000+00:00", updated: "2026-01-02T08:00:00.000000+00:00"),
        ]])
        service.answers["/2.0\(path)/3"] = try answer(path + "/3", pullRequest(3, by: "ada", mergedBy: "grace", merged: "2026-01-05T08:00:00.000000+00:00",
            participants: [participant("grace", approved: true, at: "2026-01-04T16:00:00.000000+00:00")]))
        service.answers["/2.0\(path)/4"] = try answer(path + "/4", pullRequest(4, by: "ada", mergedBy: "ada", merged: "2026-01-10T09:00:00+00:00",
            participants: [participant("ada", approved: true, at: "2026-01-10T08:59:00+00:00"),
                           participant("linus", approved: false, state: "changes_requested", at: "2026-01-09T10:00:00+00:00")]))
        service.answers["/2.0\(path)/5"] = try answer(path + "/5", pullRequest(5, by: "linus", mergedBy: "grace", merged: "2026-01-20T10:00:00.123456+00:00",
            participants: [participant("grace", approved: false)]))
        let result = try await callTool(Bitbucket.adapter, "merged-pull-requests", #"{"repository":"api","since":"2026-01-01","until":"2026-01-31"}"#,
                                        on: service, in: bitbucket)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        let list = queryItems(service.requests.first)
        XCTAssertEqual(list["state"], "MERGED")
        XCTAssertEqual(list["q"], "updated_on >= 2026-01-01")
        XCTAssertEqual(list["sort"], "-updated_on")
        XCTAssertEqual(list["pagelen"], "100")
        XCTAssertEqual(service.requests.dropFirst().map(\.url!.path), ["/2.0\(path)/3", "/2.0\(path)/4", "/2.0\(path)/5"])
        XCTAssertTrue(result.text.hasPrefix("3 pull requests of kestrel/api merged 2026-01-01 to 2026-01-31."), result.text)
        XCTAssertTrue(result.text.contains("Merged without another person's approval: #4, #5. Approved by their own author: #4. Merged by their own author: #4."), result.text)
        XCTAssertTrue(result.text.contains("\n#3 Change 3 [feature/3 → main] by Ada Lovelace, merged by Grace Hopper on 2026-01-05; approved by Grace Hopper 2026-01-04"), result.text)
        XCTAssertTrue(result.text.contains("\n#5 Change 5 [feature/5 → main] by Linus Torvalds, merged by Grace Hopper on 2026-01-20; approved by nobody"), result.text)
        let pulls = try XCTUnwrap(result.structured?["pullRequests"] as? [[String: Any]])
        XCTAssertEqual(pulls.map { $0["id"] as? Int }, [3, 4, 5])
        XCTAssertEqual(pulls.map { $0["mergedWithoutApproval"] as? Bool }, [false, true, true])
        XCTAssertEqual(pulls.map { $0["selfApproved"] as? Bool }, [false, true, false])
        XCTAssertEqual(pulls.map { $0["mergedByAuthor"] as? Bool }, [false, true, false])
        XCTAssertEqual(pulls[1]["changesRequestedBy"] as? [String], ["Linus Torvalds"])
        XCTAssertEqual(result.structured?["matched"] as? Int, 3)
        XCTAssertEqual(result.structured?["complete"] as? Bool, true)

        service.requests = []
        let first = try await callTool(Bitbucket.adapter, "merged-pull-requests", #"{"repository":"api","since":"2026-01-01","until":"2026-01-31","limit":1}"#,
                                       on: service, in: bitbucket)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(first.text.hasPrefix("3 pull requests of kestrel/api merged 2026-01-01 to 2026-01-31, the first 1 read: narrow the period, raise limit or ask for everything to see the rest."), first.text)
        XCTAssertEqual(service.requests.count, 2)
        XCTAssertEqual(first.structured?["complete"] as? Bool, false)
    }

    func testCheckAccessTriesEachReadAndSaysWhoseTokenItIs() async throws {
        let service = FakeService()
        service.answers["/2.0/workspaces/kestrel"] = try answer("/workspaces/kestrel", workspace())
        service.answers["/2.0/user/workspaces/kestrel/permission"] = try answer("/user/workspaces/kestrel/permission", membership("pion", "member", dates: false))
        service.answers["/2.0/workspaces/kestrel/permissions"] = try answer("/workspaces/kestrel/permissions", ["pagelen": 10, "values": [membership("grace", "owner")]])
        service.answers["/2.0/repositories/kestrel"] = try answer("/repositories/kestrel", ["pagelen": 10, "values": [repository("api")]])
        service.answers["/2.0/repositories/kestrel/api/pullrequests"] = try answer("/repositories/kestrel/api/pullrequests", ["pagelen": 10, "values": []])
        service.answers["/2.0/repositories/kestrel/api/branch-restrictions"] = try answer("/repositories/kestrel/api/branch-restrictions", ["pagelen": 10, "values": []])
        let access = try await callTool(Bitbucket.adapter, "check-access", "{}", on: service, in: bitbucket)
        XCTAssertFalse(access.isError, access.text)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(access.text.contains("· Workspace kestrel, read at https://api.bitbucket.org/2.0."), access.text)
        XCTAssertTrue(access.text.contains("✓ The workspace (read:workspace:bitbucket): Kestrel, private"), access.text)
        XCTAssertTrue(access.text.contains("· The token belongs to Pion Audit, with the member role."), access.text)
        XCTAssertTrue(access.text.contains("✓ Members (read:workspace:bitbucket): it lists members and their roles"), access.text)
        XCTAssertTrue(access.text.contains("✓ Repositories (read:repository:bitbucket): it lists repositories, such as kestrel/api"), access.text)
        XCTAssertTrue(access.text.contains("✓ Pull requests (read:pullrequest:bitbucket): it reads kestrel/api's merged pull requests"), access.text)
        XCTAssertTrue(access.text.contains("✓ Branch restrictions (admin:repository:bitbucket): readable"), access.text)
        XCTAssertFalse(access.text.contains("✗"), access.text)
        XCTAssertFalse(access.text.contains("may change the workspace"), access.text)
        XCTAssertEqual(queryItems(service.requests.first { $0.url!.path.hasSuffix("/pullrequests") })["state"], "MERGED")

        service.answers["/2.0/user/workspaces/kestrel/permission"] = try answer("/user/workspaces/kestrel/permission", membership("pion", "owner", dates: false))
        let owner = try await callTool(Bitbucket.adapter, "check-access", "{}", on: service, in: bitbucket)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(owner.text.contains("with the owner role.\n· That role may change the workspace"), owner.text)
    }

    func testCheckAccessSaysWhatToChangeForARefusedTokenOrMissingScope() async throws {
        let service = FakeService()
        service.answers["/2.0/workspaces/kestrel"] = try refusal("/workspaces/kestrel", 401, "Invalid credentials")
        let refused = try await callTool(Bitbucket.adapter, "check-access", "{}", on: service, in: bitbucket)
        assertRequestsFitTheContract(service)
        XCTAssertFalse(refused.isError, refused.text)
        XCTAssertTrue(refused.text.contains("✗ The workspace (read:workspace:bitbucket): Bitbucket did not accept the email and API token"), refused.text)
        XCTAssertTrue(refused.text.contains("(it said: Invalid credentials)"), refused.text)
        XCTAssertFalse(refused.text.contains("Members"), refused.text)
        XCTAssertEqual(service.requests.count, 1)

        service.answers["/2.0/workspaces/kestrel"] = try refusal("/workspaces/kestrel", 404, "No workspace with identifier 'kestrel'.")
        let missing = try await callTool(Bitbucket.adapter, "check-access", "{}", on: service, in: bitbucket)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(missing.text.contains("✗ The workspace (read:workspace:bitbucket): Bitbucket found no such workspace"), missing.text)

        service.answers["/2.0/workspaces/kestrel"] = try answer("/workspaces/kestrel", workspace())
        service.answers["/2.0/user/workspaces/kestrel/permission"] = try refusal("/user/workspaces/kestrel/permission", 403, "Forbidden")
        service.answers["/2.0/workspaces/kestrel/permissions"] = try refusal("/workspaces/kestrel/permissions", 403,
                                                                             "Your credentials lack one or more required privilege scopes.")
        service.answers["/2.0/repositories/kestrel"] = try answer("/repositories/kestrel", ["pagelen": 10, "values": [repository("api")]])
        service.answers["/2.0/repositories/kestrel/api/pullrequests"] = try refusal("/repositories/kestrel/api/pullrequests", 403,
                                                                                    "Your credentials lack one or more required privilege scopes.")
        service.answers["/2.0/repositories/kestrel/api/branch-restrictions"] = try refusal("/repositories/kestrel/api/branch-restrictions", 403, "Forbidden")
        let forbidden = try await callTool(Bitbucket.adapter, "check-access", "{}", on: service, in: bitbucket)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(forbidden.text.contains("✓ The workspace"), forbidden.text)
        XCTAssertFalse(forbidden.text.contains("The token belongs to"), forbidden.text)
        XCTAssertTrue(forbidden.text.contains("✗ Members (read:workspace:bitbucket): the token lacks this read's scope"), forbidden.text)
        XCTAssertTrue(forbidden.text.contains("✓ Repositories (read:repository:bitbucket)"), forbidden.text)
        XCTAssertTrue(forbidden.text.contains("✗ Pull requests (read:pullrequest:bitbucket): the token lacks this read's scope"), forbidden.text)
        XCTAssertTrue(forbidden.text.contains("✗ Branch restrictions (optional): Bitbucket shows them only to a token with admin:repository:bitbucket"), forbidden.text)
        XCTAssertTrue(forbidden.text.hasSuffix("adding admin:repository:bitbucket only for branch restrictions."), forbidden.text)

        service.answers["/2.0/repositories/kestrel"] = try answer("/repositories/kestrel", ["pagelen": 10, "values": []])
        let none = try await callTool(Bitbucket.adapter, "check-access", "{}", on: service, in: bitbucket)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(none.text.contains("the account sees no repository: give it Read on the repositories to audit"), none.text)
        XCTAssertFalse(none.text.contains("Pull requests"), none.text)
    }

    func testInputIsCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, input, said) in [
            ("repositories", #"{"limit":0}"#, "between 1 and 1,000"),
            ("members", #"{"permission":"admin"}"#, "permission is one of owner, member"),
            ("members", #"{"limit":2001}"#, "between 1 and 2,000"),
            ("branch-restrictions", #"{"repository":"../../user"}"#, "Give the repository by its slug"),
            ("branch-restrictions", #"{"limit":26}"#, "between 1 and 25"),
            ("merged-pull-requests", #"{}"#, "repository is required"),
            ("merged-pull-requests", #"{"repository":"api","since":"2026/01/01"}"#, "Give days as YYYY-MM-DD"),
            ("merged-pull-requests", #"{"repository":"api","since":"2026-03-01","until":"2026-01-01"}"#, "since must not be after until"),
            ("merged-pull-requests", #"{"repository":"api","limit":101}"#, "between 1 and 100"),
            ("merged-pull-requests", #"{"repository":"kestrel/api"}"#, "Give the repository by its slug"),
        ] {
            let result = try await callTool(Bitbucket.adapter, tool, input, on: service, in: bitbucket)
            XCTAssertTrue(result.isError, "\(tool) \(input)")
            XCTAssertTrue(result.text.contains(said), "\(tool) \(input): \(result.text)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    /// The contract checks would catch the adapter using a path, parameter, value or field Bitbucket does not document.
    func testTheContractCatchesWrongPathsParametersAndFields() async throws {
        let service = FakeService()
        service.answers["/2.0/repositories/kestrel/api/pullrequests"] = try answer("/repositories/kestrel/api/pullrequests", ["values": []])
        _ = try await callTool(Bitbucket.adapter, "merged-pull-requests", #"{"repository":"api"}"#, on: service, in: bitbucket)
        let sent = try XCTUnwrap(service.requests.first)
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(sent))

        func changed(_ path: String? = nil, rename: (String, String)? = nil, value: (String, String)? = nil) throws -> URLRequest {
            var request = sent
            var components = try XCTUnwrap(URLComponents(url: sent.url!, resolvingAgainstBaseURL: false))
            if let path { components.path = "/2.0" + path }
            components.queryItems = components.queryItems?.map { item in
                if let rename, item.name == rename.0 { return URLQueryItem(name: rename.1, value: item.value) }
                if let value, item.name == value.0 { return URLQueryItem(name: item.name, value: value.1) }
                return item
            }
            request.url = components.url
            return request
        }
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed("/repositories/kestrel/api/pull-requests")), "Bitbucket's path is pullrequests")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed(rename: ("pagelen", "limit"))), "Bitbucket pages with pagelen")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed(rename: ("q", "query"))))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed(value: ("state", "CLOSED"))), "No such state")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed(value: ("pagelen", "500"))), "Pages hold at most 100")
        var delete = sent
        delete.httpMethod = "DELETE"
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(delete))
        XCTAssertThrowsError(try answer("/repositories/kestrel/api/pullrequests/4", ["id": 4, "merged_by": user("ada")]), "Bitbucket names it closed_by")
        XCTAssertThrowsError(try answer("/repositories/kestrel/api/pullrequests/4", ["id": 4, "participants": [["user": user("ada"), "approved": "yes"]]]))
        XCTAssertThrowsError(try answer("/repositories/kestrel/api/branch-restrictions", ["values": [["kind": "require_approvals", "branch_match_kind": "glob", "pattern": "main"]]]))
        XCTAssertThrowsError(try answer("/workspaces/kestrel/permissions", ["values": [["type": "workspace_membership", "role": "owner"]]]), "Bitbucket names it permission")
        XCTAssertThrowsError(try answer("/repositories/kestrel", ["values": [["full_name": "kestrel/api", "visibility": "private"]]]), "Bitbucket gives is_private")
    }
}
