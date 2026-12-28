// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// Every request is checked against Pion's own document of the GitLab reads it makes, written from GitLab's REST API
/// documentation, and every answer a test gives is checked against it first.
final class GitLabTests: XCTestCase {
    private let gitlab = try! GitLab.cloud.makeConnection(name: "GitLab", values: ["group": "kestrel-labs"])
    private let contract = try! ProviderContract("gitlab")
    private let group = "/api/v4/groups/kestrel-labs"

    /// A 200 answer for `path`, an address under /api/v4, checked against the document.
    private func answer(_ path: String, _ payload: Any) throws -> (Int, String) {
        (200, try contract.openAPIResponse("GET", String(path.dropFirst("/api/v4".count)), payload))
    }

    private func assertRequestsFitTheContract(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
            do { try contract.validateOpenAPIRequest(request) } catch { XCTFail("\(request.url!): \(error)", file: file, line: line) }
        }
    }

    private func person(_ id: Int, _ username: String) -> [String: Any] {
        ["id": id, "username": username, "name": username.capitalized, "state": "active", "web_url": "https://gitlab.com/" + username]
    }

    private func member(_ id: Int, _ username: String, level: Int, twoFactor: Bool? = true, state: String = "active") -> [String: Any] {
        var member: [String: Any] = ["id": id, "username": username, "name": username.capitalized, "state": state, "access_level": level,
                                     "created_at": "2026-01-05T09:00:00.000Z", "created_by": person(1, "ada"), "expires_at": NSNull()]
        if let twoFactor { member["two_factor_enabled"] = twoFactor }
        return member
    }

    private func project(_ id: Int, _ path: String, defaultBranch: String = "main") -> [String: Any] {
        ["id": id, "path_with_namespace": path, "default_branch": defaultBranch,
         "web_url": "https://gitlab.com/" + path, "empty_repo": false, "only_allow_merge_if_pipeline_succeeds": true,
         "only_allow_merge_if_all_discussions_are_resolved": false]
    }

    private func access(_ level: Int, _ description: String) -> [String: Any] {
        ["access_level": level, "access_level_description": description, "user_id": NSNull(), "group_id": NSNull(), "deploy_key_id": NSNull()]
    }

    private func branch(_ name: String, push: [[String: Any]], merge: [[String: Any]], forcePush: Bool = false, codeOwners: Bool = false) -> [String: Any] {
        ["name": name, "push_access_levels": push, "merge_access_levels": merge, "allow_force_push": forcePush,
         "code_owner_approval_required": codeOwners]
    }

    private func mergeRequest(_ iid: Int, author: [String: Any], merger: [String: Any]) -> [String: Any] {
        ["iid": iid, "project_id": 101, "title": "Change \(iid)", "author": author, "merge_user": merger, "merged_by": merger,
         "merged_at": "2026-02-0\(iid - 6)T10:00:00.000Z", "target_branch": "main",
         "web_url": "https://gitlab.com/kestrel-labs/api/-/merge_requests/\(iid)", "references": ["full": "kestrel-labs/api!\(iid)"]]
    }

    private func setting(_ value: Bool, locked: Bool = false, from level: String? = nil) -> [String: Any] {
        ["value": value, "locked": locked, "inherited_from": level ?? NSNull()]
    }

    private func approvals(_ iid: Int, by people: [[String: Any]]) -> [String: Any] {
        ["approved_by": people.map { ["user": $0, "approved_at": "2026-02-01T09:00:00Z"] }]
    }

    func testBothEntriesReachTheRESTAPIWithAPrivateTokenHeader() async throws {
        XCTAssertEqual(gitlab.endpoint.absoluteString, "https://gitlab.com/api/v4")
        XCTAssertEqual(gitlab.tokenHeader, "PRIVATE-TOKEN")
        guard case .connection(let configuration) = GitLab.cloud.configuration else { return XCTFail() }
        XCTAssertNil(configuration.tokenScheme)
        XCTAssertNil(configuration.composedToken)
        let server = try GitLab.server.makeConnection(name: "GitLab", values: ["host": "gitlab.example.com", "group": "4512"])
        XCTAssertEqual(server.endpoint.absoluteString, "https://gitlab.example.com/api/v4")
        XCTAssertEqual(server.tokenHeader, "PRIVATE-TOKEN")
        XCTAssertThrowsError(try GitLab.cloud.makeConnection(name: "GitLab", values: ["group": "kestrel-labs/platform"]), "A subgroup is given by its ID")
        XCTAssertTrue(GitLab.cloudSetup.joined().contains("https://gitlab.com/-/user_settings/personal_access_tokens?name=Pion&scopes=read_api"))
        XCTAssertTrue(GitLab.cloudSetup.joined().contains("https://gitlab.com/groups/<group>/-/settings/access_tokens"))
        XCTAssertTrue(GitLab.serverSetup.joined().contains("https://<host>/-/user_settings/personal_access_tokens"))
        let tools = try JSONSerialization.jsonObject(with: try await GitLab.adapter.tools(for: gitlab)) as? [String: Any]
        let listed = (tools?["tools"] as? [[String: Any]]) ?? []
        XCTAssertEqual(listed.compactMap { $0["name"] as? String }.sorted(),
                       ["approval-rules", "audit-events", "branch-protection", "check-access", "group-settings", "members", "merged-changes"])
        XCTAssertTrue(listed.allSatisfy { ($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true })
    }

    func testGroupSettingsSaysWhatTheGroupRequiresAndItsApprovalSettings() async throws {
        let service = FakeService()
        service.answers[group] = try answer(group, [
            "id": 4512, "name": "Kestrel Labs", "full_path": "kestrel-labs", "web_url": "https://gitlab.com/groups/kestrel-labs",
            "visibility": "private", "require_two_factor_authentication": false, "require_two_factor_authentication_from_ancestor": false,
            "two_factor_grace_period": 48, "project_creation_level": "maintainer", "subgroup_creation_level": "owner", "membership_lock": false,
            "share_with_group_lock": true, "prevent_sharing_groups_outside_hierarchy": true, "prevent_forking_outside_group": false,
            "request_access_enabled": false, "parent_id": NSNull(),
            "default_branch_protection_defaults": ["allowed_to_push": [["access_level": 30]], "allow_force_push": false, "allowed_to_merge": [["access_level": 40]]],
        ])
        service.answers[group + "/merge_request_approval_setting"] = try answer(group + "/merge_request_approval_setting", [
            "allow_author_approval": setting(true), "allow_committer_approval": setting(false, locked: true, from: "instance"),
            "allow_overrides_to_approver_list_per_merge_request": setting(false), "retain_approvals_on_push": setting(false),
            "require_reauthentication_to_approve": setting(true),
        ])
        let result = try await callTool(GitLab.adapter, "group-settings", "{}", on: service, in: gitlab)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(queryItems(service.requests.first)["with_projects"], "false")
        XCTAssertTrue(result.text.hasPrefix("Kestrel Labs (kestrel-labs), private group."), result.text)
        XCTAssertTrue(result.text.contains("⚠ Two-factor authentication is not required of the group's members."), result.text)
        XCTAssertTrue(result.text.contains("⚠ New projects' default branch: push by Developer, merge by Maintainer, force push not allowed."), result.text)
        XCTAssertTrue(result.text.contains("· Forking outside the group is allowed."), result.text)
        XCTAssertTrue(result.text.contains("⚠ Authors may approve their own merge requests."), result.text)
        XCTAssertTrue(result.text.contains("· Committers may not approve merge requests they added commits to (locked, set by the instance)."), result.text)
        XCTAssertTrue(result.text.contains("· Approvals are removed when new commits are pushed."), result.text)
        XCTAssertTrue(result.text.contains("· Approvers must authenticate again to approve."), result.text)
        let author = (result.structured?["approvalSettings"] as? [String: Any])?["allow_author_approval"] as? [String: Any]
        XCTAssertEqual(author?["value"] as? Bool, true)

        service.answers[group + "/merge_request_approval_setting"] = (403, #"{"message":"403 Forbidden"}"#)
        let free = try await callTool(GitLab.adapter, "group-settings", "{}", on: service, in: gitlab)
        XCTAssertFalse(free.isError, free.text)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(free.text.contains("· Group approval settings not read: GitLab refused group approval settings (it said: 403 Forbidden)"), free.text)
        XCTAssertTrue(free.text.contains("the group needs GitLab Premium or Ultimate"), free.text)

        // Settings in a form GitLab does not document, as its generated API description has them, are said so, and the
        // group's own evidence is kept. The document refuses this answer, so it is given raw.
        XCTAssertThrowsError(try answer(group + "/merge_request_approval_setting", ["allow_author_approval": true]))
        service.answers[group + "/merge_request_approval_setting"] = (200, #"{"allow_author_approval":true}"#)
        let odd = try await callTool(GitLab.adapter, "group-settings", "{}", on: service, in: gitlab)
        XCTAssertFalse(odd.isError, odd.text)
        XCTAssertTrue(odd.text.contains("⚠ Two-factor authentication is not required"), odd.text)
        XCTAssertTrue(odd.text.contains("⚠ Group approval settings not read: GitLab's answer was not in the form its documentation gives."), odd.text)
    }

    func testMembersReadsEveryPageWithRolesAndTwoFactorStatus() async throws {
        let service = FakeService()
        let first = [member(1, "ada", level: 50)] + (2...100).map { member($0, "dev\($0)", level: 30) }
        service.sequences[group + "/members/all"] = [
            try answer(group + "/members/all", first),
            try answer(group + "/members/all", [member(101, "grace", level: 40, twoFactor: false), member(102, "linus", level: 30, state: "blocked")]),
        ]
        service.sequenceHeaders[group + "/members/all"] = [["X-Next-Page": "2"], ["X-Next-Page": ""]]
        let result = try await callTool(GitLab.adapter, "members", "{}", on: service, in: gitlab)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.map { queryItems($0)["page"] }, ["1", "2"])
        XCTAssertEqual(queryItems(service.requests.first)["per_page"], "100")
        XCTAssertTrue(result.text.hasPrefix("102 members of kestrel-labs, inherited ones included: 1 Owner, 1 Maintainer, 100 Developer."), result.text)
        XCTAssertTrue(result.text.contains("⚠ Without two-factor authentication (1): grace"), result.text)
        XCTAssertTrue(result.text.contains("⚠ Members whose account is not active (1): linus (blocked)"), result.text)
        XCTAssertTrue(result.text.contains("ada (Ada): Owner, added 2026-01-05T09:00:00.000Z by ada"), result.text)
        let members = try XCTUnwrap(result.structured?["members"] as? [[String: Any]])
        XCTAssertEqual(members.count, 102)
        XCTAssertEqual(members.first { $0["username"] as? String == "grace" }?["role"] as? String, "Maintainer")

        let owners = FakeService()
        owners.answers[group + "/members/all"] = try answer(group + "/members/all", [member(1, "ada", level: 50, twoFactor: nil), member(2, "dev2", level: 30, twoFactor: nil)])
        let high = try await callTool(GitLab.adapter, "members", #"{"minimumRole":"maintainer","limit":20}"#, on: owners, in: gitlab)
        XCTAssertFalse(high.isError, high.text)
        assertRequestsFitTheContract(owners)
        XCTAssertEqual(queryItems(owners.requests.first)["per_page"], "20")
        XCTAssertTrue(high.text.hasPrefix("1 member of kestrel-labs with Maintainer or above, inherited ones included: 1 Owner."), high.text)
        XCTAssertTrue(high.text.contains("GitLab did not say who has two-factor authentication: it tells only a token with the Owner role"), high.text)
    }

    func testBranchProtectionFlagsDefaultBranchesLeftOpen() async throws {
        let service = FakeService()
        service.answers[group + "/projects"] = try answer(group + "/projects", [
            project(101, "kestrel-labs/api"), project(102, "kestrel-labs/platform/web"), project(103, "kestrel-labs/infra"), project(104, "kestrel-labs/secret"),
        ])
        service.answers["/api/v4/projects/101/protected_branches"] = try answer("/api/v4/projects/101/protected_branches", [
            branch("main", push: [access(0, "No one")], merge: [access(40, "Maintainers")], codeOwners: true)])
        service.answers["/api/v4/projects/102/protected_branches"] = try answer("/api/v4/projects/102/protected_branches", [
            branch("release/*", push: [access(40, "Maintainers")], merge: [access(40, "Maintainers")])])
        service.answers["/api/v4/projects/103/protected_branches"] = try answer("/api/v4/projects/103/protected_branches", [
            branch("ma*", push: [access(30, "Developers + Maintainers")], merge: [access(30, "Developers + Maintainers")], forcePush: true)])
        service.answers["/api/v4/projects/104/protected_branches"] = (403, #"{"message":"403 Forbidden"}"#)
        let result = try await callTool(GitLab.adapter, "branch-protection", "{}", on: service, in: gitlab)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        let listing = queryItems(service.requests.first)
        XCTAssertEqual(listing["include_subgroups"], "true")
        XCTAssertEqual(listing["archived"], "false")
        XCTAssertEqual(listing["with_shared"], "false")
        XCTAssertEqual(listing["per_page"], "50")
        XCTAssertTrue(result.text.hasPrefix("4 projects: 2 with the default branch protected, 1 without, 1 open to direct pushes, 1 allowing force push."), result.text)
        XCTAssertTrue(result.text.contains("· kestrel-labs/api (default main): main: push No one; merge Maintainers; force push off; code owners must approve; pipelines must succeed to merge"), result.text)
        XCTAssertTrue(result.text.contains("⚠ kestrel-labs/platform/web (default main): main not protected; also protected: release/*"), result.text)
        XCTAssertTrue(result.text.contains("— default branch main is not protected"), result.text)
        XCTAssertTrue(result.text.contains("Developers + Maintainers may push to main directly; force push to main is allowed"), result.text)
        XCTAssertTrue(result.text.contains("✗ kestrel-labs/secret: GitLab refused protected branches (it said: 403 Forbidden): the token may not read this: it needs the read_api scope and at least the Reporter role"), result.text)
        let projects = try XCTUnwrap(result.structured?["projects"] as? [[String: Any]])
        XCTAssertEqual(projects.map { $0["defaultProtected"] as? Bool }, [true, false, true, nil])

        let refused = FakeService()
        refused.answers[group + "/projects"] = try answer(group + "/projects", [project(104, "kestrel-labs/secret")])
        refused.answers["/api/v4/projects/104/protected_branches"] = (403, #"{"message":"403 Forbidden"}"#)
        let none = try await callTool(GitLab.adapter, "branch-protection", #"{"search":"secret","limit":5}"#, on: refused, in: gitlab)
        XCTAssertTrue(none.isError)
        XCTAssertTrue(none.text.contains("at least the Reporter role"), none.text)
        XCTAssertEqual(queryItems(refused.requests.first)["search"], "secret")
        assertRequestsFitTheContract(refused)
    }

    func testApprovalRulesFlagsWeakSettingsAndSaysWhenThePlanLacksThem() async throws {
        let service = FakeService()
        service.answers[group + "/projects"] = try answer(group + "/projects", [project(101, "kestrel-labs/api"), project(102, "kestrel-labs/web")])
        service.answers["/api/v4/projects/101/approvals"] = try answer("/api/v4/projects/101/approvals", [
            "reset_approvals_on_push": true, "disable_overriding_approvers_per_merge_request": true,
            "merge_requests_author_approval": false, "merge_requests_disable_committers_approval": true, "require_reauthentication_to_approve": false])
        service.answers["/api/v4/projects/101/approval_rules"] = try answer("/api/v4/projects/101/approval_rules", [[
            "name": "Security", "rule_type": "regular", "approvals_required": 2, "eligible_approvers": [person(1, "ada"), person(2, "grace")],
            "protected_branches": [], "applies_to_all_protected_branches": true]])
        service.answers["/api/v4/projects/102/approvals"] = try answer("/api/v4/projects/102/approvals", [
            "reset_approvals_on_push": false, "disable_overriding_approvers_per_merge_request": false, "merge_requests_author_approval": true,
            "merge_requests_disable_committers_approval": false])
        service.answers["/api/v4/projects/102/approval_rules"] = try answer("/api/v4/projects/102/approval_rules", [[
            "name": "Release", "rule_type": "regular", "approvals_required": 2, "eligible_approvers": [person(3, "linus")],
            "protected_branches": [["name": "main"]], "applies_to_all_protected_branches": false]])
        let result = try await callTool(GitLab.adapter, "approval-rules", "{}", on: service, in: gitlab)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertTrue(result.text.hasPrefix("2 projects: 2 require an approval, 1 with nothing flagged."), result.text)
        XCTAssertTrue(result.text.contains("· kestrel-labs/api: Security needs 2 of 2 eligible on all protected branches"), result.text)
        XCTAssertTrue(result.text.contains("⚠ kestrel-labs/web: Release needs 2 of 1 eligible on main — authors may approve their own merge requests; committers may approve; approvals stay after new commits; rules may be changed on each merge request; Release needs 2 approvals but only 1 person can give them"), result.text)

        let free = FakeService()
        free.answers[group + "/projects"] = try answer(group + "/projects", [project(101, "kestrel-labs/api")])
        free.answers["/api/v4/projects/101/approvals"] = (403, #"{"message":"403 Forbidden"}"#)
        let refused = try await callTool(GitLab.adapter, "approval-rules", "{}", on: free, in: gitlab)
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("at least the Developer role in the group, and the group needs GitLab Premium or Ultimate"), refused.text)
        assertRequestsFitTheContract(free)
    }

    func testMergedChangesFlagsMergesWithoutAnIndependentApproval() async throws {
        let service = FakeService()
        let ada = person(2, "ada"), grace = person(3, "grace"), linus = person(4, "linus")
        service.answers[group + "/merge_requests"] = try answer(group + "/merge_requests", [
            mergeRequest(7, author: ada, merger: grace), mergeRequest(8, author: linus, merger: linus), mergeRequest(9, author: ada, merger: ada),
        ])
        let approved: [(Int, [[String: Any]])] = [(7, [grace]), (8, [linus]), (9, [])]
        for (iid, people) in approved {
            let path = "/api/v4/projects/101/merge_requests/\(iid)/approvals"
            service.answers[path] = try answer(path, approvals(iid, by: people))
        }
        let result = try await callTool(GitLab.adapter, "merged-changes", #"{"since":"2026-01-01","until":"2026-03-31","targetBranch":"main"}"#,
                                        on: service, in: gitlab)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        let sent = queryItems(service.requests.first)
        XCTAssertEqual(sent["state"], "merged")
        XCTAssertEqual(sent["scope"], "all")
        XCTAssertEqual(sent["merged_after"], "2026-01-01T00:00:00Z")
        XCTAssertEqual(sent["merged_before"], "2026-03-31T23:59:59Z")
        XCTAssertEqual(sent["order_by"], "merged_at")
        XCTAssertEqual(sent["sort"], "asc")
        XCTAssertEqual(sent["target_branch"], "main")
        XCTAssertEqual(service.requests.count, 4)
        XCTAssertTrue(result.text.hasPrefix("3 merge requests merged into main from 2026-01-01 to 2026-03-31 in kestrel-labs: 1 with no approval, 1 approved only by their author, 2 merged by their author."), result.text)
        XCTAssertTrue(result.text.contains("⚠ kestrel-labs/api!8 Change 8: approved only by its author — by linus, merged 2026-02-02T10:00:00.000Z by linus"), result.text)
        XCTAssertTrue(result.text.contains("⚠ kestrel-labs/api!9 Change 9: no approval — by ada"), result.text)
        XCTAssertFalse(result.text.contains("api!7 "), result.text)
        let kept = try XCTUnwrap(result.structured?["mergeRequests"] as? [[String: Any]])
        XCTAssertEqual(kept.first?["approvers"] as? [String], ["grace"])
        XCTAssertNil(kept.first?["finding"])
    }

    func testAuditEventsReadsAPeriodByCursorAndSaysWhoChangedWhat() async throws {
        let service = FakeService()
        let path = group + "/audit_events"
        let changed: [String: Any] = [
            "id": 2, "author_id": 2, "entity_id": 4512, "entity_type": "Group", "event_name": "member_access_level_updated", "created_at": "2026-02-03T10:00:00.000Z",
            "details": ["change": "access level", "from": "Developer", "to": "Owner", "author_name": "Ada", "target_details": "grace",
                        "ip_address": "203.0.113.5", "entity_path": "kestrel-labs"]]
        let forced: [String: Any] = [
            "id": 1, "author_id": 4, "entity_id": 103, "entity_type": "Project", "event_name": "protected_branch_updated", "created_at": "2026-02-02T10:00:00.000Z",
            "details": ["custom_message": "Changed allow force push from false to true", "author_name": "Linus", "entity_path": "kestrel-labs/infra"]]
        let next = "https://gitlab.com/api/v4/groups/kestrel-labs/audit_events?pagination=keyset&per_page=100&order_by=id&sort=desc&cursor=eyJpZCI6IjIifQ"
        service.sequences[path] = [try answer(path, [changed]), try answer(path, [forced])]
        service.sequenceHeaders[path] = [["Link": "<\(next)>; rel=\"next\""], [:]]
        let result = try await callTool(GitLab.adapter, "audit-events", #"{"since":"2026-02-01","until":"2026-02-28","event":"member"}"#, on: service, in: gitlab)
        XCTAssertFalse(result.isError, result.text)
        assertRequestsFitTheContract(service)
        XCTAssertEqual(service.requests.count, 2)
        let first = queryItems(service.requests.first), second = queryItems(service.requests.last)
        XCTAssertEqual(first["created_after"], "2026-02-01T00:00:00Z")
        XCTAssertEqual(first["created_before"], "2026-02-28T23:59:59Z")
        XCTAssertEqual(first["pagination"], "keyset")
        XCTAssertEqual(first["order_by"], "id")
        XCTAssertEqual(first["sort"], "desc")
        XCTAssertEqual(first["per_page"], "100")
        XCTAssertNil(first["cursor"])
        XCTAssertNil(first["page"])
        XCTAssertEqual(second["cursor"], "eyJpZCI6IjIifQ")
        XCTAssertEqual(second["created_after"], "2026-02-01T00:00:00Z")
        XCTAssertTrue(result.text.hasPrefix("1 audit event in kestrel-labs from 2026-02-01 to 2026-02-28 named like member, of 2 read."), result.text)
        XCTAssertTrue(result.text.contains("2026-02-03T10:00:00.000Z member_access_level_updated by Ada from 203.0.113.5 on kestrel-labs: access level: Developer → Owner"), result.text)

        // A limit reached with a next page left says there are more.
        let capped = FakeService()
        capped.sequences[path] = [try answer(path, [changed])]
        capped.sequenceHeaders[path] = [["Link": "<\(next)>; rel=\"next\""]]
        let one = try await callTool(GitLab.adapter, "audit-events", #"{"limit":1}"#, on: capped, in: gitlab)
        XCTAssertFalse(one.isError, one.text)
        assertRequestsFitTheContract(capped)
        XCTAssertEqual(capped.requests.count, 1)
        XCTAssertTrue(one.text.contains("Stopped after 1 events; there are more"), one.text)
        XCTAssertTrue(one.text.contains("member_access_level_updated by Ada"), one.text)

        let all = FakeService()
        all.answers[path] = try answer(path, [forced])
        let month = try await callTool(GitLab.adapter, "audit-events", "{}", on: all, in: gitlab)
        assertRequestsFitTheContract(all)
        XCTAssertTrue(month.text.contains("protected_branch_updated by Linus on kestrel-labs/infra: Changed allow force push from false to true"), month.text)

        let refusing = FakeService()
        refusing.answers[path] = (403, #"{"message":"403 Forbidden"}"#)
        let refused = try await callTool(GitLab.adapter, "audit-events", "{}", on: refusing, in: gitlab)
        assertRequestsFitTheContract(refusing)
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("at least the Owner role in the group, and the group needs GitLab Premium or Ultimate"), refused.text)
    }

    func testInputsAreCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, arguments, said) in [
            ("merged-changes", #"{"since":"01/02/2026"}"#, "Give days as YYYY-MM-DD"),
            ("merged-changes", #"{"since":"2026-02-30"}"#, "Give days as YYYY-MM-DD"),
            ("merged-changes", #"{"since":"2026-03-01","until":"2026-02-01"}"#, "since must not be after until."),
            ("merged-changes", #"{"limit":301}"#, "Ask for between 1 and 300 merge requests."),
            ("merged-changes", #"{"targetBranch":"main\" OR 1"}"#, "without quotes"),
            ("audit-events", #"{"limit":0}"#, "Ask for between 1 and 1000 events."),
            ("members", #"{"minimumRole":"admin"}"#, "minimumRole is one of"),
            ("members", #"{"limit":"ten"}"#, "limit has the wrong type."),
            ("branch-protection", #"{"limit":101}"#, "Ask for between 1 and 100 projects."),
            ("approval-rules", #"{"search":""}"#, "Give a query of up to 100 characters."),
        ] {
            let result = try await callTool(GitLab.adapter, tool, arguments, on: service, in: gitlab)
            XCTAssertTrue(result.isError, "\(tool) \(arguments)")
            XCTAssertTrue(result.text.contains(said), "\(tool) \(arguments): \(result.text)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testCheckAccessTriesEachReadAndSaysWhatTheTokenHolds() async throws {
        let service = FakeService()
        service.answers[group] = try answer(group, ["id": 4512, "name": "Kestrel Labs", "full_path": "kestrel-labs", "visibility": "private"])
        service.answers["/api/v4/personal_access_tokens/self"] = try answer("/api/v4/personal_access_tokens/self", [
            "name": "Pion", "scopes": ["read_api", "api"], "user_id": 77, "active": true, "expires_at": "2027-06-01"])
        service.answers[group + "/members/all/77"] = try answer(group + "/members/all/77", member(77, "group_4512_bot", level: 50, twoFactor: nil))
        service.answers[group + "/members/all"] = try answer(group + "/members/all", [member(1, "ada", level: 50)])
        service.answers[group + "/projects"] = try answer(group + "/projects", [project(101, "kestrel-labs/api")])
        service.answers["/api/v4/projects/101/protected_branches"] = try answer("/api/v4/projects/101/protected_branches", [])
        service.answers["/api/v4/projects/101/approvals"] = try answer("/api/v4/projects/101/approvals", ["reset_approvals_on_push": true])
        service.answers[group + "/merge_requests"] = try answer(group + "/merge_requests", [mergeRequest(7, author: person(2, "ada"), merger: person(3, "grace"))])
        service.answers["/api/v4/projects/101/merge_requests/7/approvals"] = try answer("/api/v4/projects/101/merge_requests/7/approvals", approvals(7, by: []))
        service.answers[group + "/merge_request_approval_setting"] = try answer(group + "/merge_request_approval_setting", ["allow_author_approval": setting(false)])
        service.answers[group + "/audit_events"] = try answer(group + "/audit_events", [])
        service.answers["/api/v4/metadata"] = try answer("/api/v4/metadata", ["version": "19.7.0-ee", "enterprise": true, "plan": "premium"])
        let access = try await callTool(GitLab.adapter, "check-access", "{}", on: service, in: gitlab)
        XCTAssertFalse(access.isError, access.text)
        assertRequestsFitTheContract(service)
        for line in [
            "· Group kestrel-labs, reached at https://gitlab.com/api/v4.",
            "✓ The group: Kestrel Labs (kestrel-labs), private",
            "· The token is \"Pion\", with the scopes read_api, api, expiring 2027-06-01.",
            "⚠ It also holds api, which may do more than read: these tools need only read_api.",
            "· It acts as group_4512_bot, with the Owner role in the group.",
            "✓ Members: listed, with their two-factor status",
            "✓ Projects: listed, such as kestrel-labs/api",
            "✓ Protected branches",
            "✓ Approval rules",
            "✓ Merge requests and their approvals: read on kestrel-labs/api!7",
            "✓ Group approval settings",
            "✓ Audit events",
            "· GitLab 19.7.0-ee, Enterprise Edition, premium plan.",
        ] {
            XCTAssertTrue(access.text.contains(line), "\(line)\n\(access.text)")
        }
        XCTAssertFalse(access.text.contains("✗"), access.text)
        XCTAssertFalse(access.text.contains("Below Owner"), access.text)
        let audit = queryItems(service.requests.first { $0.url!.path.hasSuffix("/audit_events") })
        XCTAssertEqual(audit["pagination"], "keyset")
        XCTAssertNil(audit["page"])
    }

    func testCheckAccessSaysWhatToChangeForARefusedTokenOrAMissingRoleOrPlan() async throws {
        let rejected = FakeService()
        rejected.answers[group] = (401, #"{"message":"401 Unauthorized"}"#)
        let wrong = try await callTool(GitLab.adapter, "check-access", "{}", on: rejected, in: gitlab)
        XCTAssertFalse(wrong.isError, wrong.text)
        XCTAssertTrue(wrong.text.contains("✗ The group: GitLab did not accept the token: it is wrong, expired or revoked"), wrong.text)
        XCTAssertEqual(rejected.requests.count, 1)
        assertRequestsFitTheContract(rejected)

        let missing = FakeService()
        missing.answers[group] = (404, #"{"message":"404 Group Not Found"}"#)
        let lost = try await callTool(GitLab.adapter, "check-access", "{}", on: missing, in: gitlab)
        XCTAssertTrue(lost.text.contains("✗ The group: GitLab found no such group or project that the token can see"), lost.text)
        XCTAssertEqual(missing.requests.count, 1)
        assertRequestsFitTheContract(missing)

        let developer = FakeService()
        developer.answers[group] = try answer(group, ["id": 4512, "name": "Kestrel Labs", "full_path": "kestrel-labs", "visibility": "private"])
        developer.answers["/api/v4/personal_access_tokens/self"] = try answer("/api/v4/personal_access_tokens/self", ["name": "Pion", "scopes": ["read_api"], "user_id": 78])
        developer.answers[group + "/members/all/78"] = try answer(group + "/members/all/78", member(78, "pion", level: 30, twoFactor: nil))
        developer.answers[group + "/members/all"] = try answer(group + "/members/all", [member(1, "ada", level: 50, twoFactor: nil)])
        developer.answers[group + "/projects"] = try answer(group + "/projects", [])
        developer.answers[group + "/merge_requests"] = try answer(group + "/merge_requests", [])
        developer.answers[group + "/merge_request_approval_setting"] = (403, #"{"message":"403 Forbidden"}"#)
        developer.answers[group + "/audit_events"] = (403, #"{"message":"403 Forbidden"}"#)
        let role = try await callTool(GitLab.adapter, "check-access", "{}", on: developer, in: gitlab)
        XCTAssertFalse(role.isError, role.text)
        assertRequestsFitTheContract(developer)
        XCTAssertTrue(role.text.contains("· It acts as pion, with the Developer role in the group."), role.text)
        XCTAssertTrue(role.text.contains("· Below Owner, audit events show only the token's own actions"), role.text)
        XCTAssertFalse(role.text.contains("It also holds"), role.text)
        XCTAssertTrue(role.text.contains("✓ Members: listed, without their two-factor status"), role.text)
        XCTAssertTrue(role.text.contains("· Protected branches and approval rules: no project to try them on."), role.text)
        XCTAssertTrue(role.text.contains("✓ Merge requests and their approvals: no merged merge request to read approvals on"), role.text)
        XCTAssertTrue(role.text.contains("✗ Audit events: the token may not read this: it needs the read_api scope and at least the Owner role in the group, and the group needs GitLab Premium or Ultimate."), role.text)
        XCTAssertTrue(role.text.contains("✗ Group approval settings: the token may not read this"), role.text)
    }

    func testTheContractCatchesWhatGitLabDoesNotTakeOrAnswer() throws {
        func request(_ address: String, method: String = "GET") -> URLRequest {
            var request = URLRequest(url: URL(string: "https://gitlab.com" + address)!)
            request.httpMethod = method
            return request
        }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request(group + "/merge_requests?state=merged&merged_after=2026-01-01T00:00:00Z")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request(group + "/merge_requests?state=merged&merged_since=2026-01-01")), "No such parameter")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request(group + "/merge_requests?state=landed")), "Outside the state enum")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request(group + "/protected_branch")), "No such path")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/api/v4/projects/101/approvals", method: "POST")), "Only reads are pinned")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request(group + "/audit_events?page=2")), "Audit events are read by cursor")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request(group + "/audit_events?pagination=keyset&sort=asc")), "Keyset paging is newest first")
        let members = "/groups/kestrel-labs/members/all", settings = "/groups/kestrel-labs/merge_request_approval_setting"
        XCTAssertThrowsError(try contract.openAPIResponse("GET", members, [["id": 1, "access_level": 30, "two_factor": true]]), "Undocumented field")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", members, [["id": 1, "access_level": "30"]]), "A role is a number")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/projects/101/protected_branches", [["name": "main", "allow_force_push": "yes"]]), "Wrong type")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", settings, ["allow_author_approval": true]), "Each setting is an object")
        XCTAssertNoThrow(try contract.openAPIResponse("GET", settings, ["allow_author_approval": setting(true, from: "group")]))
    }
}
