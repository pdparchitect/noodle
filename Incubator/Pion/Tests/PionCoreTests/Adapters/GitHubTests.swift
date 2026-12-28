// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

final class GitHubTests: XCTestCase {
    static let values = ["org": "kestrel-labs", "clientID": "Iv23liKestrel"]
    private let github = try! GitHub.preset.makeConnection(name: "GitHub Detection — Kestrel", values: GitHubTests.values)
    private let audit = try! GitHub.audit.makeConnection(name: "GitHub Audit — Kestrel", values: GitHubTests.values)

    /// The signed-in person, an owner unless told otherwise.
    static func signIn(_ service: FakeService, role: String = "admin") {
        service.answers["/user"] = (200, #"{"login":"pion-owner","id":1}"#)
        service.answers["/orgs/kestrel-labs/memberships/pion-owner"] = (200, #"{"state":"active","role":"\#(role)","user":{"login":"pion-owner","id":1}}"#)
    }

    func testEachToolReachesTheAPIAndSignsInWithACodeThroughItsOwnGitHubApp() throws {
        defer { ToolCatalog.use(ToolCatalog.noodle) }
        ToolCatalog.use(PionCatalogue.entries)
        let containment = try GitHub.containment.makeConnection(name: "GitHub Containment — Kestrel", values: Self.values)
        XCTAssertEqual(GitHub.preset.name, "GitHub Detection")
        XCTAssertEqual(GitHub.preset.id, "07d106a4-0e2c-47b1-a743-3c71161e56e4", "Detection keeps its ID")
        XCTAssertEqual(GitHub.containment.name, "GitHub Containment")
        XCTAssertNotEqual(GitHub.containment.id, GitHub.preset.id)
        XCTAssertNotNil(UUID(uuidString: GitHub.containment.id))
        XCTAssertEqual(GitHub.audit.name, "GitHub Audit")
        XCTAssertEqual(Set([GitHub.preset.id, GitHub.audit.id, GitHub.containment.id]).count, 3)
        XCTAssertNotNil(UUID(uuidString: GitHub.audit.id))
        XCTAssertTrue(PionCatalogue.entries.contains { $0.id == GitHub.audit.id })
        for (connection, preset, adapter) in [(github, GitHub.preset, "github"), (audit, GitHub.audit, "github-audit"),
                                              (containment, GitHub.containment, "github-containment")] {
            // Repository paths and /credentials/revoke sit outside /orgs, so the connection reaches the API's root.
            XCTAssertEqual(connection.endpoint.absoluteString, "https://api.github.com")
            XCTAssertEqual(connection.adapter, adapter)
            XCTAssertNotNil(PionAdapters.all[adapter])
            XCTAssertNil(connection.tokenHeader, "No token to paste")
            XCTAssertTrue(ToolConnectionService.signsInWithCode(connection))
            guard case .connection(let configuration) = preset.configuration, let oauth = configuration.oauth else { return XCTFail(preset.name) }
            XCTAssertEqual(oauth.deviceAuthorizationEndpoint?.absoluteString, "https://github.com/login/device/code")
            XCTAssertEqual(oauth.tokenEndpoint.absoluteString, "https://github.com/login/oauth/access_token")
            XCTAssertEqual(oauth.authorizationEndpoint.absoluteString, "https://github.com/login/oauth/authorize")
            XCTAssertEqual(oauth.scopes, [], "A GitHub App's permissions come from its registration, not scopes")
            XCTAssertFalse(oauth.usesResourceIndicator)
            XCTAssertTrue(oauth.clients.isEmpty, "Each organisation registers its own App")
            XCTAssertEqual(configuration.oauthClientField, "clientID")
            XCTAssertEqual(configuration.fields.map(\.key), ["org", "clientID"])
        }
        XCTAssertThrowsError(try GitHub.preset.makeConnection(name: "Bad", values: ["org": "a/b", "clientID": "Iv23liKestrel"]))
    }

    func testSetupRegistersAPrivateAppWithDeviceFlowAndOnlyThePermissionsEachToolTakes() {
        for (steps, name) in [(GitHub.setup, "Pion Detection"), (GitHub.auditSetup, "Pion Audit"), (GitHub.containmentSetup, "Pion Containment")] {
            let text = steps.joined(separator: "\n")
            for expected in ["New GitHub App", name, "Enable Device Flow", "Expire user authorization tokens", "Webhook › Active", "Only on this account",
                             "Client ID", "no client secret", "Install App", "organisation owner", "SAML"] {
                XCTAssertTrue(text.contains(expected), "\(name): \(expected)")
            }
        }
        XCTAssertTrue(GitHub.detectionPermissions.allSatisfy { !$0.write }, "Detection only reads")
        XCTAssertEqual(Set(GitHub.detectionPermissions.map(\.key)),
                       ["security_events", "vulnerability_alerts", "metadata", "secret_scanning_alerts", "organization_administration", "members"])
        XCTAssertTrue(GitHub.auditPermissions.allSatisfy { !$0.write }, "Audit only reads")
        XCTAssertEqual(Set(GitHub.auditPermissions.map(\.key)),
                       ["administration", "security_events", "vulnerability_alerts", "metadata", "secret_scanning_alerts", "organization_administration",
                        "members", "organization_personal_access_token_requests", "organization_personal_access_tokens", "organization_self_hosted_runners",
                        "organization_hooks", "contents", "actions", "checks", "statuses", "environments", "secrets", "actions_variables",
                        "organization_secrets", "organization_actions_variables"])
        XCTAssertEqual(Set(GitHub.containmentPermissions.filter(\.write).map(\.key)),
                       ["actions", "administration", "organization_administration", "organization_user_blocking", "members",
                        "organization_personal_access_tokens", "organization_hooks"])
        XCTAssertTrue(GitHub.auditSetup.joined().contains("Self-hosted runners") && GitHub.auditSetup.joined().contains("Contents")
                      && GitHub.auditSetup.joined().contains("Read-only"))
        XCTAssertFalse(GitHub.setup.joined().contains("Self-hosted runners"), "Detection's App holds only what its reads take")
        XCTAssertTrue(GitHub.containmentSetup.joined().contains("Blocking users (Read and write)"))
    }

    func testTheAuditLogSearchesNewestFirst() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs/audit-log"] = (200, #"[{"@timestamp":1763110800000,"action":"repo.destroy","actor":"mallory","actor_ip":"203.0.113.77","repo":"kestrel-labs/payroll","actor_location":{"country_code":"NG"}}]"#)
        let log = try await callTool(GitHub.adapter, "audit-log", #"{"phrase":"action:repo.destroy","limit":30}"#, on: service, in: github)
        XCTAssertFalse(log.isError, log.text)
        XCTAssertTrue(log.text.contains("repo.destroy by mallory"), log.text)
        XCTAssertTrue(log.text.contains("2025-11-14T09:00:00Z"), log.text)
        let sent = queryItems(service.requests.first)
        XCTAssertEqual(sent["phrase"], "action:repo.destroy")
        XCTAssertEqual(sent["order"], "desc")
        XCTAssertEqual(sent["include"], "all")
        XCTAssertEqual(sent["per_page"], "30")
        XCTAssertEqual(service.requests.first?.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")

        // Without Enterprise Cloud there is no audit log API, which the refusal says.
        let free = FakeService()
        let refused = try await callTool(GitHub.adapter, "audit-log", "{}", on: free, in: github)
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("Enterprise Cloud"), refused.text)
    }

    private static let secret = #"{"number":7,"state":"open","secret_type_display_name":"AWS Access Key ID","created_at":"2026-11-19T09:14:00Z","validity":"active","repository":{"full_name":"kestrel-labs/payroll"},"html_url":"https://github.com/kestrel-labs/payroll/security/secret-scanning/7"}"#
    private static let code = #"{"number":3,"state":"open","created_at":"2026-11-19T09:11:00Z","rule":{"security_severity_level":"high","description":"SQL query built from user-controlled sources"},"repository":{"full_name":"kestrel-labs/portal"},"html_url":"https://github.com/kestrel-labs/portal/security/code-scanning/3"}"#
    private static let dependency = #"{"number":12,"state":"open","created_at":"2026-11-18T22:00:00Z","security_advisory":{"severity":"critical","summary":"Remote code execution in log4j"},"dependency":{"package":{"name":"org.apache.logging.log4j:log4j-core"}},"repository":{"full_name":"kestrel-labs/payroll"},"html_url":"https://github.com/kestrel-labs/payroll/security/dependabot/12"}"#

    func testMembersCollaboratorsAndSecurityAlerts() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs/members"] = (200, #"[{"login":"avery","site_admin":false}]"#)
        service.answers["/orgs/kestrel-labs/outside_collaborators"] = (200, #"[{"login":"contractor-1"}]"#)
        service.answers["/orgs/kestrel-labs/secret-scanning/alerts"] = (200, "[\(Self.secret)]")
        service.answers["/orgs/kestrel-labs/code-scanning/alerts"] = (200, "[\(Self.code)]")
        service.answers["/orgs/kestrel-labs/dependabot/alerts"] = (200, "[\(Self.dependency)]")
        let people = try await callTool(GitHub.adapter, "people", "{}", on: service, in: github)
        XCTAssertTrue(people.text.contains("avery"), people.text)
        XCTAssertTrue(people.text.contains("contractor-1"), people.text)

        let alerts = try await callTool(GitHub.adapter, "security-alerts", "{}", on: service, in: github)
        let lines = alerts.text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3, alerts.text)
        XCTAssertTrue(lines[0].contains("AWS Access Key ID") && lines[0].contains("active") && lines[0].contains("kestrel-labs/payroll"), lines[0])
        XCTAssertTrue(lines[1].contains("high") && lines[1].contains("SQL query"), lines[1])
        XCTAssertTrue(lines[2].contains("critical") && lines[2].contains("log4j-core"), lines[2])
        XCTAssertTrue(service.requests.suffix(3).allSatisfy { queryItems($0)["state"] == "open" })

        let recent = try await callTool(GitHub.adapter, "security-alerts", #"{"kind":"secret","since":"2026-11-19T09:12:00Z"}"#, on: service, in: github)
        XCTAssertEqual(recent.text.split(separator: "\n").count, 1, recent.text)
        XCTAssertEqual(service.requests.last?.url?.path, "/orgs/kestrel-labs/secret-scanning/alerts")
        XCTAssertEqual(queryItems(service.requests.last)["hide_secret"], "true")
        XCTAssertNil(queryItems(service.requests.first { $0.url?.path.contains("/code-scanning/") == true })["hide_secret"])

        // An organisation without code scanning still has its other alerts read, and says what code scanning needs.
        service.answers["/orgs/kestrel-labs/code-scanning/alerts"] = (403, #"{"message":"Resource not accessible by integration"}"#)
        let partial = try await callTool(GitHub.adapter, "security-alerts", "{}", on: service, in: github)
        XCTAssertFalse(partial.isError, partial.text)
        XCTAssertTrue(partial.text.contains("AWS Access Key ID") && partial.text.contains("log4j-core"), partial.text)
        XCTAssertTrue(partial.text.contains("Code scanning could not be read") && partial.text.contains("Code scanning alerts: Read-only"), partial.text)
    }

    func testItsTriggerFindsNewSecretsAndHighAndCriticalCodeAndDependencyAlerts() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs/secret-scanning/alerts"] = (200, "[\(Self.secret)]")
        service.answers["/orgs/kestrel-labs/code-scanning/alerts"] = (200, "[\(Self.code)]")
        service.answers["/orgs/kestrel-labs/dependabot/alerts"] = (200, "[\(Self.dependency)]")
        let since = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-19T09:00:00Z"))
        let alerts = try await GitHub.adapter.alerts(since: since, connection: github, access: service)
        XCTAssertEqual(alerts.map(\.id), ["https://github.com/kestrel-labs/payroll/security/secret-scanning/7",
                                          "https://github.com/kestrel-labs/portal/security/code-scanning/3"], "The Dependabot alert is older")
        let asked = service.requests.map { ($0.url?.path ?? "", queryItems($0)) }
        XCTAssertEqual(asked.first { $0.0.hasSuffix("/dependabot/alerts") }?.1["severity"], "critical,high")
        XCTAssertEqual(Set(asked.filter { $0.0.hasSuffix("/code-scanning/alerts") }.compactMap { $0.1["severity"] }), ["critical", "high"])
        XCTAssertNil(asked.first { $0.0.hasSuffix("/secret-scanning/alerts") }?.1["severity"], "Every leaked secret counts")
        XCTAssertEqual(GitHub.adapter.watchedTool, "security-alerts")

        let down = FakeService()
        do { _ = try await GitHub.adapter.alerts(since: since, connection: github, access: down); XCTFail("No feed answered") } catch {}
    }

    private static func dependencies(_ numbers: Range<Int>, at time: String = "2026-11-18T22:00:00Z") -> String {
        "[" + numbers.map { #"{"number":\#($0),"created_at":"\#(time)","security_advisory":{"severity":"high","summary":"Flaw \#($0)"},"html_url":"https://github.com/kestrel-labs/payroll/security/dependabot/\#($0)"}"# }.joined(separator: ",") + "]"
    }

    /// Dependabot pages only by the cursor in GitHub's Link header, the others by a page or a cursor.
    func testSecurityAlertsReadsEveryPageAndSaysHowManyItDidNotShow() async throws {
        let service = FakeService(), path = "/orgs/kestrel-labs/dependabot/alerts"
        service.sequences[path] = [(200, Self.dependencies(0..<100)), (200, Self.dependencies(100..<130))]
        service.sequenceHeaders[path] = [["Link": #"<https://api.github.com/organizations/1/dependabot/alerts?per_page=100&after=Y3Vyc29y>; rel="next""#]]
        let alerts = try await callTool(GitHub.adapter, "security-alerts", #"{"kind":"dependency"}"#, on: service, in: github)
        XCTAssertFalse(alerts.isError, alerts.text)
        XCTAssertEqual((alerts.structured?["alerts"] as? [Any])?.count, 130)
        XCTAssertTrue(alerts.text.contains("80 more"), alerts.text)
        XCTAssertEqual(service.requests.map { $0.url?.path }, [path, path])
        XCTAssertEqual(service.requests.map { queryItems($0)["after"] }, [nil, "Y3Vyc29y"])
        XCTAssertTrue(service.requests.allSatisfy { queryItems($0)["page"] == nil })

        // Given a time, it stops at the first page that reaches back past it.
        let recent = FakeService()
        recent.answers[path] = (200, Self.dependencies(0..<100))
        recent.responseHeaders["Link"] = #"<https://api.github.com/organizations/1/dependabot/alerts?after=more>; rel="next""#
        let none = try await callTool(GitHub.adapter, "security-alerts", #"{"kind":"dependency","since":"2026-11-19T00:00:00Z"}"#, on: recent, in: github)
        XCTAssertEqual(recent.requests.count, 1, none.text)
        // A listing that never ends is stopped, and says so.
        let endless = try await callTool(GitHub.adapter, "security-alerts", #"{"kind":"dependency"}"#, on: recent, in: github)
        XCTAssertTrue(endless.text.contains("there are more"), endless.text)
        XCTAssertEqual(recent.requests.count, 1 + GitHub.maximumPages)
    }

    /// One feed going quiet must not look like nothing to report: refused, its agents are woken once to read why; failing
    /// for now, only once it lasts; and never at the cost of what the others found.
    func testAFeedTheWatchCannotReadIsToldOnceAndHoldsNothingBack() async throws {
        let service = FakeService(), secrets = "/orgs/kestrel-labs/secret-scanning/alerts"
        let since = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-19T09:00:00Z"))
        service.answers["/orgs/kestrel-labs/code-scanning/alerts"] = (200, "[\(Self.code)]")
        service.answers["/orgs/kestrel-labs/dependabot/alerts"] = (200, "[]")
        func check() async throws -> (found: Int, told: [ServiceAlert]) {
            let alerts = try await GitHub.adapter.alerts(since: since, connection: github, access: service)
            let told = alerts.filter { $0.id.hasPrefix("unreadable/") }
            return (alerts.count - told.count, told)
        }
        service.answers[secrets] = (403, #"{"message":"Resource not accessible by integration"}"#)
        let refused = try await check(), still = try await check()
        XCTAssertEqual([refused.found, still.found], [1, 1])
        XCTAssertEqual(refused.told.count, 1)
        XCTAssertEqual(refused.told.first?.coverageGap, "Secret scanning")
        XCTAssertEqual(refused.told.first?.time, since, "dated at the start of what was read, so it moves the watch past nothing")
        XCTAssertEqual(still.told.count, 0, "told once while it lasts")
        service.answers[secrets] = (200, "[]")
        let back = try await check()
        XCTAssertEqual(back.told.count, 0)
        service.answers[secrets] = (503, "{}")
        var told: [Int] = []
        for _ in 1...8 { let checked = try await check(); XCTAssertEqual(checked.found, 1); told.append(checked.told.count) }
        XCTAssertEqual(told, [0, 0, 0, 0, 0, 0, 1, 0], "one that passes by itself is told only once it lasts")
        // What an outage hid is read once it is over.
        XCTAssertGreaterThanOrEqual(GitHub.adapter.alertLookBack, 86_400)
    }

    func testTheSkillsSayWhatGitHubCannotDo() {
        for (tool, said) in [(GitHub.preset, ["## Caveats", "default branch", "classic"]), (GitHub.audit, ["## Caveats", "classic", "OAuth apps"]),
                             (GitHub.containment, ["## Caveats", "classic", "Suspend", "until lifted"])] {
            for words in said { XCTAssertTrue(tool.defaultInstructions.localizedCaseInsensitiveContains(words), "\(tool.name): \(words)") }
        }
    }

    func testPeopleSaysWhoTheOwnersAre() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs/members"] = (200, #"[{"login":"avery"},{"login":"mallory"}]"#)
        service.answers["/orgs/kestrel-labs/members?page=1&per_page=100&role=admin"] = (200, #"[{"login":"mallory"}]"#)
        service.answers["/orgs/kestrel-labs/outside_collaborators"] = (200, "[]")
        let people = try await callTool(GitHub.adapter, "people", "{}", on: service, in: github)
        XCTAssertFalse(people.isError, people.text)
        XCTAssertTrue(people.text.contains("1 owner: mallory"), people.text)
        XCTAssertEqual(people.structured?["owners"] as? [String], ["mallory"])
    }

    func testTeamsListTheirMembersAndParents() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs/teams"] = (200, #"[{"slug":"platform","name":"Platform","privacy":"closed","parent":null},{"slug":"payments","name":"Payments","privacy":"secret","parent":{"slug":"platform"}}]"#)
        service.answers["/orgs/kestrel-labs/teams/platform/members"] = (200, #"[{"login":"avery"}]"#)
        service.answers["/orgs/kestrel-labs/teams/payments/members"] = (200, #"[{"login":"mallory"},{"login":"jo"}]"#)
        let teams = try await callTool(GitHub.adapter, "teams", "{}", on: service, in: github)
        XCTAssertFalse(teams.isError, teams.text)
        XCTAssertTrue(teams.text.contains("Platform (1): avery"), teams.text)
        XCTAssertTrue(teams.text.contains("Payments, within Platform, secret (2): mallory, jo"), teams.text)
    }

    func testOrgSettingsFlagsWeakSettingsAndSaysWhatAnOwnerAloneSees() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs"] = (200, #"{"login":"kestrel-labs","name":"Kestrel Labs","two_factor_requirement_enabled":false,"default_repository_permission":"write","members_can_fork_private_repositories":true,"web_commit_signoff_required":false,"deploy_keys_enabled_for_repositories":true,"members_can_create_repositories":true,"members_can_create_public_repositories":false,"members_can_create_private_repositories":true,"members_can_create_internal_repositories":false,"members_can_change_repo_visibility":false,"members_can_delete_repositories":false,"members_can_invite_outside_collaborators":true,"members_can_create_public_pages":false,"plan":{"name":"team"}}"#)
        service.answers["/orgs/kestrel-labs/code-security/configurations"] = (200, #"[{"id":17,"name":"GitHub recommended","target_type":"global","secret_scanning":"enabled","secret_scanning_push_protection":"disabled","dependabot_alerts":"enabled","code_scanning_default_setup":"enabled","enforcement":"enforced"}]"#)
        service.answers["/orgs/kestrel-labs/code-security/configurations/defaults"] = (200, #"[{"default_for_new_repos":"private_and_internal","configuration":{"id":17,"name":"GitHub recommended"}}]"#)
        let settings = try await callTool(GitHub.auditAdapter, "org-settings", "{}", on: service, in: audit)
        XCTAssertFalse(settings.isError, settings.text)
        XCTAssertTrue(settings.text.contains("⚠ Two-factor authentication required: false"), settings.text)
        XCTAssertTrue(settings.text.contains("⚠ Base repository permission for members: write"), settings.text)
        XCTAssertTrue(settings.text.contains("⚠ Members can fork private repositories: true"), settings.text)
        XCTAssertTrue(settings.text.contains("⚠ GitHub recommended (global): secret scanning enabled, push protection disabled"), settings.text)
        XCTAssertTrue(settings.text.contains("Applied to new repositories: GitHub recommended for private_and_internal"), settings.text)
        XCTAssertFalse(settings.text.contains("Hidden"), settings.text)

        // A member sees only the public fields: the result says which were hidden, and why.
        service.answers["/orgs/kestrel-labs"] = (200, #"{"login":"kestrel-labs","name":"Kestrel Labs"}"#)
        let hidden = try await callTool(GitHub.auditAdapter, "org-settings", "{}", on: service, in: audit)
        XCTAssertTrue(hidden.text.contains("Hidden: Two-factor authentication required") && hidden.text.contains("only to an organisation owner"), hidden.text)
    }

    func testMembersWithout2FAAreReadOnlyForAnOwner() async throws {
        let service = FakeService()
        Self.signIn(service)
        service.answers["/orgs/kestrel-labs/members?filter=2fa_disabled&page=1&per_page=100"] = (200, #"[{"login":"mallory"}]"#)
        service.answers["/orgs/kestrel-labs/members?filter=2fa_insecure&page=1&per_page=100"] = (200, #"[{"login":"jo"}]"#)
        service.answers["/orgs/kestrel-labs/outside_collaborators?filter=2fa_disabled&page=1&per_page=100"] = (200, "[]")
        service.answers["/orgs/kestrel-labs/outside_collaborators?filter=2fa_insecure&page=1&per_page=100"] = (200, "[]")
        let found = try await callTool(GitHub.auditAdapter, "members-without-2fa", "{}", on: service, in: audit)
        XCTAssertFalse(found.isError, found.text)
        XCTAssertTrue(found.text.contains("⚠ Members without two-factor authentication: 1: mallory"), found.text)
        XCTAssertTrue(found.text.contains("⚠ Members with an insecure two-factor method: 1: jo"), found.text)
        XCTAssertTrue(found.text.contains("· Outside collaborators without two-factor authentication: none"), found.text)

        // GitHub filters only for an owner, so a member's read is refused rather than passed off as a filtered list.
        let member = FakeService()
        Self.signIn(member, role: "member")
        let refused = try await callTool(GitHub.auditAdapter, "members-without-2fa", "{}", on: member, in: audit)
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("only for an owner"), refused.text)
        XCTAssertFalse(member.requests.contains { queryItems($0)["filter"] != nil })
    }

    func testAppInstallationsComeRiskiestFirstAndSayOnlyAnOwnerCanSuspendThem() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs/installations"] = (200, #"{"total_count":2,"installations":[{"id":1,"app_slug":"lint-bot","repository_selection":"selected","permissions":{"metadata":"read","checks":"write"}},{"id":2,"app_slug":"deploy-anything","repository_selection":"all","permissions":{"contents":"write","administration":"write","metadata":"read"},"suspended_at":null}]}"#)
        let installations = try await callTool(GitHub.auditAdapter, "app-installations", "{}", on: service, in: audit)
        XCTAssertFalse(installations.isError, installations.text)
        let lines = installations.text.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines[0].contains("deploy-anything") && lines[0].contains("writes administration, contents") && lines[0].contains("all repositories"), lines[0])
        XCTAssertTrue(lines[1].contains("lint-bot"), lines[1])
        XCTAssertTrue(installations.text.contains("Settings › GitHub Apps") && installations.text.contains("Suspend"), installations.text)
    }

    func testWebhooksShowTheirHostAndFlagWeakDelivery() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs/hooks"] = (200, #"[{"id":11,"name":"web","active":true,"events":["push"],"config":{"url":"https://ci.kestrel.example/hook?token=s3cret","content_type":"json","insecure_ssl":"0","secret":"********"}},{"id":12,"name":"web","active":true,"events":["*"],"config":{"url":"http://203.0.113.77/collect","content_type":"json","insecure_ssl":"1"}}]"#)
        let hooks = try await callTool(GitHub.auditAdapter, "webhooks", "{}", on: service, in: audit)
        XCTAssertFalse(hooks.isError, hooks.text)
        XCTAssertTrue(hooks.text.contains("⚠ Hook 12 to 203.0.113.77") && hooks.text.contains("TLS certificates not verified") && hooks.text.contains("plain HTTP")
                      && hooks.text.contains("every event") && hooks.text.contains("no secret"), hooks.text)
        XCTAssertTrue(hooks.text.contains("· Hook 11 to ci.kestrel.example"), hooks.text)
        XCTAssertFalse(hooks.text.contains("s3cret"), "Only the host is shown")
    }

    static let repos = #"[{"name":"payroll","full_name":"kestrel-labs/payroll","private":true,"visibility":"private","archived":false,"default_branch":"main","security_and_analysis":{"secret_scanning":{"status":"disabled"},"secret_scanning_push_protection":{"status":"disabled"}}},{"name":"site","full_name":"kestrel-labs/site","private":false,"visibility":"public","archived":false,"default_branch":"main","security_and_analysis":{"secret_scanning":{"status":"enabled"},"secret_scanning_push_protection":{"status":"enabled"}}},{"name":"old","full_name":"kestrel-labs/old","private":true,"archived":true,"default_branch":"master"}]"#

    func testRepoSecurityLeadsWithPrivateRepositoriesWithoutSecretScanningAndReadsDefaultBranchRules() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs/repos"] = (200, Self.repos)
        service.answers["/repos/kestrel-labs/payroll/rules/branches/main"] = (200, "[]")
        service.answers["/repos/kestrel-labs/site/rules/branches/main"] = (200, #"[{"type":"pull_request","ruleset_id":4},{"type":"non_fast_forward","ruleset_id":4}]"#)
        let result = try await callTool(GitHub.auditAdapter, "repo-security", #"{"rules":1}"#, on: service, in: audit)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("3 repositories read, 2 not archived"), result.text)
        XCTAssertTrue(result.text.contains("payroll (private): secret scanning disabled, push protection disabled"), result.text)
        XCTAssertFalse(result.text.contains("old (private)"), "Archived repositories are left out")
        XCTAssertTrue(result.text.contains("Default branches with no ruleset rules: payroll (main)"), result.text)
        XCTAssertTrue(result.text.contains("Rules were read for the 1 most recently pushed repositories of 2"), result.text)
        XCTAssertEqual(queryItems(service.requests.first)["sort"], "pushed")
        XCTAssertFalse(service.requests.contains { $0.url?.path == "/repos/kestrel-labs/site/rules/branches/main" }, "Capped at one")
    }

    func testDeployKeysFlagWriteKeysAndStayWithinTheOrganisation() async throws {
        let service = FakeService()
        service.answers["/repos/kestrel-labs/payroll/keys"] = (200, #"[{"id":5,"key":"ssh-ed25519 AAAA","title":"ci","read_only":true,"created_at":"2026-01-01T00:00:00Z"},{"id":6,"key":"ssh-ed25519 BBBB","title":"mystery","read_only":false,"created_at":"2026-11-20T00:00:00Z","added_by":"mallory"}]"#)
        let keys = try await callTool(GitHub.auditAdapter, "deploy-keys", #"{"repo":"kestrel-labs/payroll"}"#, on: service, in: audit)
        XCTAssertFalse(keys.isError, keys.text)
        let lines = keys.text.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines[0].hasPrefix("⚠ write payroll: mystery [key 6]") && lines[0].contains("by mallory"), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("· read-only payroll: ci [key 5]"), lines[1])

        // A sweep reads the most recently pushed repositories, up to the limit, and says so.
        service.answers["/orgs/kestrel-labs/repos"] = (200, Self.repos)
        let sweep = try await callTool(GitHub.auditAdapter, "deploy-keys", #"{"repos":1}"#, on: service, in: audit)
        XCTAssertTrue(sweep.text.contains("Read the 1 most recently pushed repositories of 2"), sweep.text)

        // Any other owner's repository is refused before anything is sent.
        let elsewhere = FakeService()
        let refused = try await callTool(GitHub.auditAdapter, "deploy-keys", #"{"repo":"evil-corp/payroll"}"#, on: elsewhere, in: audit)
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("belongs to evil-corp, not kestrel-labs"), refused.text)
        XCTAssertTrue(elsewhere.requests.isEmpty)
        let climbing = try await callTool(GitHub.auditAdapter, "deploy-keys", #"{"repo":".."}"#, on: elsewhere, in: audit)
        XCTAssertTrue(climbing.isError)
        XCTAssertTrue(elsewhere.requests.isEmpty)
    }

    func testFineGrainedTokensAndRequestsComeRiskiestFirst() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs/personal-access-tokens"] = (200, #"[{"id":21,"owner":{"login":"avery"},"repository_selection":"subset","permissions":{"repository":{"metadata":"read"}},"token_name":"reader","token_expires_at":"2027-01-01T00:00:00Z"},{"id":22,"owner":{"login":"mallory"},"repository_selection":"all","permissions":{"repository":{"contents":"write"}},"token_name":"deploy","token_expires_at":null}]"#)
        service.answers["/orgs/kestrel-labs/personal-access-token-requests"] = (200, #"[{"id":31,"owner":{"login":"jo"},"repository_selection":"all","permissions":{"organization":{"members":"write"}},"token_name":"admin-ish","reason":"automation"}]"#)
        let tokens = try await callTool(GitHub.auditAdapter, "fine-grained-tokens", "{}", on: service, in: audit)
        XCTAssertFalse(tokens.isError, tokens.text)
        XCTAssertTrue(tokens.text.contains("⚠ deploy of mallory [22]") && tokens.text.contains("writes contents; never expires; all repositories"), tokens.text)
        XCTAssertLessThan(tokens.text.range(of: "deploy of mallory")!.lowerBound, tokens.text.range(of: "reader of avery")!.lowerBound)
        XCTAssertTrue(tokens.text.contains("1 request waiting") && tokens.text.contains("reason: automation"), tokens.text)
    }

    func testActionsSettingsFlagOpenPoliciesWriteTokensAndRunners() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs/actions/permissions"] = (200, #"{"enabled_repositories":"all","allowed_actions":"all"}"#)
        service.answers["/orgs/kestrel-labs/actions/permissions/workflow"] = (200, #"{"default_workflow_permissions":"write","can_approve_pull_request_reviews":true}"#)
        service.answers["/orgs/kestrel-labs/actions/runners"] = (200, #"{"total_count":1,"runners":[{"id":3,"name":"build-01","os":"linux","status":"online","busy":true,"labels":[{"name":"self-hosted"}]}]}"#)
        let actions = try await callTool(GitHub.auditAdapter, "actions-settings", "{}", on: service, in: audit)
        XCTAssertFalse(actions.isError, actions.text)
        XCTAssertTrue(actions.text.contains("⚠ Actions run in all repositories, allowing all actions"), actions.text)
        XCTAssertTrue(actions.text.contains("⚠ The GITHUB_TOKEN gets write permissions"), actions.text)
        XCTAssertTrue(actions.text.contains("⚠ Workflows may approve pull requests"), actions.text)
        XCTAssertTrue(actions.text.contains("build-01 [3]: linux, online, busy"), actions.text)
    }

    func testCredentialAuthorizationsSayTheyNeedEnterpriseCloudWithSAML() async throws {
        let service = FakeService()
        let missing = try await callTool(GitHub.auditAdapter, "credential-authorizations", "{}", on: service, in: audit)
        XCTAssertTrue(missing.isError)
        XCTAssertTrue(missing.text.contains("Enterprise Cloud with SAML single sign-on"), missing.text)
        service.answers["/orgs/kestrel-labs/credential-authorizations"] = (200, #"[{"login":"mallory","credential_id":161,"credential_type":"personal access token","token_last_eight":"12345678","credential_authorized_at":"2026-11-01T00:00:00Z","scopes":["repo"]}]"#)
        let found = try await callTool(GitHub.auditAdapter, "credential-authorizations", #"{"login":"mallory"}"#, on: service, in: audit)
        XCTAssertFalse(found.isError, found.text)
        XCTAssertTrue(found.text.contains("personal access token of mallory [161] ending 12345678"), found.text)
        XCTAssertEqual(queryItems(service.requests.last)["login"], "mallory")
    }

    /// Setup asks for the least role each tool needs, as check-access does, not an owner for everything.
    func testSetupAsksForTheLeastRoleEachToolNeeds() {
        let detection = GitHub.setup.joined(separator: "\n"), audit = GitHub.auditSetup.joined(separator: "\n")
        let containment = GitHub.containmentSetup.joined(separator: "\n")
        XCTAssertTrue(detection.contains("Only an organisation owner: The audit log.") && detection.contains("security manager"), detection)
        XCTAssertTrue(audit.contains("Only an organisation owner: The organisation's settings;") && audit.contains("security manager"), audit)
        XCTAssertTrue(containment.contains("Only an organisation owner: Organisation membership;"), containment)
        XCTAssertFalse(containment.contains("ask for security manager"), "no Containment action is a security manager's")
    }

    func testCheckAccessNamesTheRoleAndThePermissionEachFailingPartNeeds() async throws {
        let service = FakeService()
        Self.signIn(service, role: "member")
        service.answers["/user/installations"] = (200, #"{"total_count":1,"installations":[{"id":9,"app_slug":"pion-audit","account":{"login":"kestrel-labs"},"repository_selection":"all","permissions":{"members":"read","metadata":"read","contents":"write"}}]}"#)
        service.answers["/orgs/kestrel-labs/members"] = (200, "[]")
        service.answers["/orgs/kestrel-labs/hooks"] = (403, #"{"message":"Resource not accessible by integration"}"#)
        service.answers["/orgs/kestrel-labs/installations"] = (403, #"{"message":"You must be an organization owner"}"#)
        service.answers["/orgs/kestrel-labs/repos"] = (200, Self.repos)
        service.answers["/repos/kestrel-labs/payroll/contents"] = (200, "[]")
        service.answers["/repos/kestrel-labs/payroll/actions/runs"] = (403, #"{"message":"Resource not accessible by integration"}"#)
        let check = try await callTool(GitHub.auditAdapter, "check-access", "{}", on: service, in: audit)
        XCTAssertFalse(check.isError, check.text)
        XCTAssertTrue(check.text.contains("a member of the organisation, not an owner"), check.text)
        // The least role, not owner for everything: what only an owner reaches, and what a security manager covers.
        XCTAssertFalse(check.text.contains("signed in as an owner"), check.text)
        XCTAssertTrue(check.text.contains("Only an organisation owner: The organisation's settings; Two-factor authentication filters;"), check.text)
        XCTAssertTrue(check.text.contains("An organisation owner or security manager: Secret scanning alerts;")
                      && check.text.contains("Dependabot alerts; Code security configurations."), check.text)
        XCTAssertTrue(check.text.contains("ask for security manager"), check.text)
        XCTAssertTrue(check.text.contains("The App pion-audit is installed on the organisation for all repositories"), check.text)
        XCTAssertTrue(check.text.contains("✗ The installation lacks:") && check.text.contains("Organization permissions › Webhooks: Read-only")
                      && check.text.contains("Repository permissions › Actions: Read-only"), check.text)
        XCTAssertTrue(check.text.contains("⚠ The installation holds more than this tool uses: contents write"), check.text)
        XCTAssertTrue(check.text.contains("✓ Members and outside collaborators"), check.text)
        XCTAssertTrue(check.text.contains("✗ Organisation webhooks: the GitHub App lacks Organization permissions › Webhooks: Read-only"), check.text)
        XCTAssertTrue(check.text.contains("✗ GitHub App installations: the signed-in person may not do this: it needs an organisation owner"), check.text)
        XCTAssertTrue(check.text.contains("✓ Repository contents"), check.text)
        XCTAssertTrue(check.text.contains("✗ Workflow runs: the GitHub App lacks Repository permissions › Actions: Read-only"), check.text)
        XCTAssertFalse(check.text.contains("The audit log"), "Audit does not read the audit log")
        XCTAssertTrue(service.requests.allSatisfy { $0.httpMethod == "GET" }, "check-access only reads")

        // Detection's tries only its own reads.
        let detection = FakeService()
        Self.signIn(detection)
        let watched = try await callTool(GitHub.adapter, "check-access", "{}", on: detection, in: github)
        XCTAssertFalse(watched.isError, watched.text)
        XCTAssertTrue(watched.text.contains("✗ The audit log: the audit log API needs GitHub Enterprise Cloud"), watched.text)
        XCTAssertTrue(watched.text.contains("Secret scanning alerts"), watched.text)
        XCTAssertFalse(detection.requests.contains { $0.url?.path == "/orgs/kestrel-labs/hooks" }, "Webhooks are Audit's")
    }

    /// Detection keeps what an investigation reads; Audit holds how the organisation is set up and its code.
    func testAuditReadsLeaveDetectionForGitHubAudit() async throws {
        let service = FakeService()
        do { _ = try await callTool(GitHub.adapter, "org-settings", "{}", on: service, in: github); XCTFail("Detection offers org-settings") } catch {}
        do { _ = try await callTool(GitHub.auditAdapter, "audit-log", "{}", on: service, in: audit); XCTFail("Audit offers audit-log") } catch {}
        XCTAssertTrue(service.requests.isEmpty)
        XCTAssertNil(GitHub.auditAdapter.watchedTool, "Detection watches the alerts")
        XCTAssertEqual(GitHub.auditAdapter.simultaneousRequests, 8)
    }

    func testActionsInventoryReadsEachScopeWithoutReturningValues() async throws {
        let service = FakeService()
        let repo = "/repos/kestrel-labs/payroll"
        for kind in ["secrets", "variables"] {
            let body = #"{"\#(kind)":[{"name":"DEPLOY","created_at":"2026-04-24","updated_at":"2026-05-11","value":"PRIVATE-VALUE","secret":"PRIVATE-SECRET"}]}"#
            for (arguments, path) in [
                ("", "/orgs/kestrel-labs/actions/" + kind),
                (#","repository":"kestrel-labs/payroll""#, repo + "/actions/" + kind),
                (#","repository":"payroll","inherited":true"#, repo + "/actions/organization-" + kind),
                (#","repository":"payroll","environment":"Production""#, repo + "/environments/Production/" + kind),
            ] {
                service.answers[path] = (200, body)
                let data = try await GitHub.auditAdapter.run("actions-inventory", arguments: Data(#"{"kind":"\#(kind)"\#(arguments)}"#.utf8), connection: audit, access: service)
                let result = String(decoding: data, as: UTF8.self)
                XCTAssertEqual(service.requests.last?.url?.path, path)
                XCTAssertEqual(queryItems(service.requests.last)["per_page"], kind == "variables" ? "30" : "100")
                XCTAssertTrue(result.contains("DEPLOY") && result.contains("2026-04-24") && result.contains("2026-05-11"), result)
                XCTAssertFalse(result.contains("PRIVATE-"))
            }
        }
        XCTAssertTrue(service.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.host == "api.github.com" })
        XCTAssertEqual(service.accessTokenRequests, 0)
    }

    func testOrganisationActionsSelectionAndPagination() async throws {
        let service = FakeService()
        for kind in ["secrets", "variables"] {
            let path = "/orgs/kestrel-labs/actions/\(kind)/DEPLOY"
            service.answers[path] = (200, #"{"name":"DEPLOY","visibility":"selected","selected_repositories_url":"https://elsewhere.invalid/","value":"PRIVATE"}"#)
            service.answers[path + "/repositories"] = (200, #"{"repositories":[{"name":"payroll"},{"name":"api"}]}"#)
            let result = try await callTool(GitHub.auditAdapter, "actions-inventory", #"{"kind":"\#(kind)","name":"DEPLOY"}"#, on: service, in: audit)
            XCTAssertEqual(result.structured?["repositories"] as? [String], ["payroll", "api"], result.text)
            XCTAssertTrue(result.text.contains("selected") && result.text.contains("payroll"), result.text)
            XCTAssertFalse(result.text.contains("PRIVATE"))
            service.answers[path] = (200, #"{"name":"DEPLOY","visibility":"private"}"#)
            let all = try await callTool(GitHub.auditAdapter, "actions-inventory", #"{"kind":"\#(kind)","name":"DEPLOY"}"#, on: service, in: audit)
            XCTAssertTrue(all.text.contains("private"), all.text)
            XCTAssertEqual(service.requests.last?.url?.path, path)
        }
        XCTAssertTrue(service.requests.allSatisfy { $0.url?.host == "api.github.com" })
        let page = (1...30).map { #"{"name":"VAR_\#($0)"}"# }.joined(separator: ",")
        service.sequences["/orgs/kestrel-labs/actions/variables"] = [(200, #"{"variables":[\#(page)]}"#), (200, #"{"variables":[{"name":"LAST"}]}"#)]
        let list = try await callTool(GitHub.auditAdapter, "actions-inventory", #"{"kind":"variables"}"#, on: service, in: audit)
        XCTAssertTrue(list.text.contains("LAST"), list.text)
        XCTAssertEqual(queryItems(service.requests.last)["page"], "2")
    }

    func testDeploymentEnvironmentsIncludeReviewersAndReportMissingRules() async throws {
        let service = FakeService(), path = "/repos/kestrel-labs/payroll/environments"
        let production = #"{"name":"Production","can_admins_bypass":false,"protection_rules":[{"type":"wait_timer","wait_timer":15},{"type":"required_reviewers","prevent_self_review":true,"reviewers":[{"type":"User","reviewer":{"login":"kim"}},{"type":"Team","reviewer":{"slug":"ops"}}]}],"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}"#
        service.answers[path] = (200, #"{"environments":[\#(production),{"name":"Preview"}]}"#)
        let list = try await callTool(GitHub.auditAdapter, "environments", #"{"repository":"payroll"}"#, on: service, in: audit)
        for word in ["Production", "kim", "ops", "15", "Preview", "unknown"] { XCTAssertTrue(list.text.contains(word), list.text) }
        XCTAssertEqual(service.requests.count, 1)
        service.answers[path + "/Production"] = (200, production)
        service.answers[path + "/Production/deployment-branch-policies"] = (200, #"{"branch_policies":[{"name":"release/*","type":"tag"}]}"#)
        let custom = path + "/Production/deployment_protection_rules"
        service.answers[custom] = (200, #"{"custom_deployment_protection_rules":[{"enabled":true,"app":{"slug":"review-app"}}]}"#)
        let args = #"{"repository":"payroll","environment":"Production"}"#
        let details = try await callTool(GitHub.auditAdapter, "environments", args, on: service, in: audit)
        XCTAssertEqual(details.structured?["complete"] as? Bool, true, details.text)
        for word in ["tag", "release/*", "review-app", "self-review", "bypass"] { XCTAssertTrue(details.text.contains(word), details.text) }
        service.answers[custom] = (403, #"{"message":"Resource not accessible by integration"}"#)
        let partial = try await callTool(GitHub.auditAdapter, "environments", args, on: service, in: audit)
        XCTAssertEqual(partial.structured?["complete"] as? Bool, false, partial.text)
        XCTAssertTrue(partial.text.contains("release/*") && partial.text.contains("Actions: Read-only"), partial.text)
    }

    func testActionsScopeAndAccessChecks() async throws {
        let service = FakeService(), repo = "/repos/kestrel-labs/payroll"
        for args in [#"{"kind":"secrets","environment":"Prod"}"#, #"{"kind":"variables","repository":"other/payroll"}"#,
                     #"{"kind":"variables","repository":"payroll","environment":".."}"#, #"{"kind":"secrets","inherited":true}"#,
                     #"{"kind":"secrets","environment":"Prod","repository":"payroll","inherited":true}"#, #"{"kind":"bad"}"#] {
            let result = try await callTool(GitHub.auditAdapter, "actions-inventory", args, on: service, in: audit)
            XCTAssertTrue(result.isError, args)
        }
        XCTAssertTrue(service.requests.isEmpty)
        _ = try await callTool(GitHub.auditAdapter, "actions-inventory", #"{"kind":"secrets","repository":"payroll","environment":"QA/West"}"#, on: service, in: audit)
        XCTAssertTrue(service.requests.last?.url?.absoluteString.contains("/environments/QA%2FWest/secrets") == true)
        Self.signIn(service)
        service.answers["/orgs/kestrel-labs/repos"] = (200, Self.repos)
        service.answers[repo + "/environments"] = (200, #"{"environments":[{"name":"Production"}]}"#)
        let paths = ["/orgs/kestrel-labs/actions", repo + "/actions", repo + "/environments/Production"]
        for path in paths {
            for kind in ["secrets", "variables"] { service.answers[path + "/" + kind] = (403, #"{"message":"Resource not accessible by integration"}"#) }
        }
        let check = try await callTool(GitHub.auditAdapter, "check-access", "{}", on: service, in: audit)
        for path in paths {
            for kind in ["secrets", "variables"] { XCTAssertTrue(service.requests.contains { $0.url?.path == path + "/" + kind }, path + "/" + kind) }
        }
        for permission in ["Repository permissions › Environments", "Repository permissions › Variables", "Repository permissions › Secrets",
                           "Organization permissions › Secrets", "Organization permissions › Variables"] {
            XCTAssertTrue(check.text.contains(permission + ": Read-only"), permission)
        }
        XCTAssertEqual(queryItems(service.requests.first { $0.url?.path.hasSuffix("/secret-scanning/alerts") == true })["hide_secret"], "true")
    }

    func testRepositoriesListEachWithWhereToCloneIt() async throws {
        let service = FakeService()
        service.answers["/orgs/kestrel-labs/repos"] = (200, Self.repos)
        let result = try await callTool(GitHub.auditAdapter, "repositories", "{}", on: service, in: audit)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("3 repositories, 1 archived"), result.text)
        XCTAssertTrue(result.text.contains("payroll (private): default branch main"), result.text)
        XCTAssertTrue(result.text.contains("old (private, archived)"), result.text)
        let listed = try XCTUnwrap(result.structured?["repositories"] as? [[String: Any]])
        XCTAssertEqual(listed.first?["clone"] as? String, "https://github.com/kestrel-labs/payroll.git")
        XCTAssertEqual(queryItems(service.requests.first)["sort"], "pushed")
    }

    static let runs = #"{"total_count":2,"workflow_runs":[{"id":901,"name":"CI","display_title":"Bump deps","event":"push","status":"completed","conclusion":"failure","head_branch":"main","head_sha":"abcdef1234567890","run_number":88,"run_attempt":1,"created_at":"2026-12-09T10:00:00Z","actor":{"login":"avery"}},{"id":902,"name":"Release","event":"workflow_dispatch","status":"in_progress","conclusion":null,"head_branch":"main","head_sha":"1234567abcdef","run_number":12,"run_attempt":2,"created_at":"2026-12-09T11:00:00Z","actor":{"login":"mallory"}}]}"#

    func testWorkflowRunsOfOneRepositoryAndTheLatestOfEach() async throws {
        let service = FakeService()
        service.answers["/repos/kestrel-labs/payroll/actions/runs"] = (200, Self.runs)
        let runs = try await callTool(GitHub.auditAdapter, "workflow-runs", #"{"repository":"payroll","status":"failure","branch":"main","limit":5}"#, on: service, in: audit)
        XCTAssertFalse(runs.isError, runs.text)
        XCTAssertTrue(runs.text.contains("2026-12-09T10:00:00Z CI #88 [run 901] on main abcdef1 (push by avery): failure"), runs.text)
        XCTAssertTrue(runs.text.contains("Release #12 [run 902] on main 1234567 (workflow_dispatch by mallory), attempt 2: in_progress"), runs.text)
        let sent = queryItems(service.requests.last)
        XCTAssertEqual(sent["status"], "failure")
        XCTAssertEqual(sent["branch"], "main")
        XCTAssertEqual(sent["per_page"], "5")

        // Without a repository: the latest run on the default branch of each recently pushed one, failures first.
        let sweep = FakeService()
        sweep.answers["/orgs/kestrel-labs/repos"] = (200, Self.repos)
        sweep.answers["/repos/kestrel-labs/site/actions/runs"] = (200, #"{"total_count":0,"workflow_runs":[]}"#)
        sweep.answers["/repos/kestrel-labs/payroll/actions/runs"] = (200, Self.runs)
        let latest = try await callTool(GitHub.auditAdapter, "workflow-runs", "{}", on: sweep, in: audit)
        XCTAssertFalse(latest.isError, latest.text)
        let failing = try XCTUnwrap(latest.text.range(of: "⚠ payroll (main): CI #88 [run 901]"), latest.text)
        let quiet = try XCTUnwrap(latest.text.range(of: "· site (main): no runs"), latest.text)
        XCTAssertLessThan(failing.lowerBound, quiet.lowerBound)
        XCTAssertFalse(sweep.requests.contains { $0.url?.path == "/repos/kestrel-labs/old/actions/runs" }, "Archived repositories are left out")
        XCTAssertTrue(sweep.requests.filter { $0.url?.path.hasSuffix("/actions/runs") == true }.allSatisfy { queryItems($0)["branch"] == "main" })

        let elsewhere = FakeService()
        let refused = try await callTool(GitHub.auditAdapter, "workflow-runs", #"{"repository":"evil-corp/payroll"}"#, on: elsewhere, in: audit)
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(elsewhere.requests.isEmpty)
    }

    func testAWorkflowRunSaysWhichStepFailedAndWhy() async throws {
        let service = FakeService()
        service.answers["/repos/kestrel-labs/payroll/actions/runs/901"] = (200, #"{"id":901,"name":"CI","event":"push","status":"completed","conclusion":"failure","head_branch":"main","head_sha":"abcdef1234567890","run_number":88,"run_attempt":1,"created_at":"2026-12-09T10:00:00Z","actor":{"login":"avery"}}"#)
        service.answers["/repos/kestrel-labs/payroll/actions/runs/901/jobs"] = (200, #"{"total_count":2,"jobs":[{"id":5001,"name":"build","status":"completed","conclusion":"success","steps":[{"name":"Build","status":"completed","conclusion":"success","number":2}]},{"id":5002,"name":"test","status":"completed","conclusion":"failure","steps":[{"name":"Checkout","status":"completed","conclusion":"success","number":1},{"name":"Run tests","status":"completed","conclusion":"failure","number":4}]}]}"#)
        service.answers["/repos/kestrel-labs/payroll/check-runs/5002/annotations"] = (200, #"[{"path":"Tests/PayTests.swift","start_line":12,"annotation_level":"failure","message":"XCTAssertEqual failed: (\"1\") is not equal to (\"2\")"}]"#)
        let run = try await callTool(GitHub.auditAdapter, "workflow-run", #"{"repository":"payroll","run":901}"#, on: service, in: audit)
        XCTAssertFalse(run.isError, run.text)
        XCTAssertTrue(run.text.contains("CI #88 [run 901] on main abcdef1 (push by avery): failure"), run.text)
        XCTAssertTrue(run.text.contains("· build [job 5001]: success"), run.text)
        XCTAssertTrue(run.text.contains("⚠ test [job 5002]: failure, at step 4 Run tests"), run.text)
        XCTAssertTrue(run.text.contains("failure Tests/PayTests.swift:12: XCTAssertEqual failed"), run.text)
        XCTAssertTrue(run.text.contains("/repos/kestrel-labs/payroll/actions/jobs/5002/logs"), run.text)
        XCTAssertFalse(service.requests.contains { $0.url?.path == "/repos/kestrel-labs/payroll/check-runs/5001/annotations" }, "Only failed jobs")
        XCTAssertEqual(queryItems(service.requests.first { $0.url?.path.hasSuffix("/jobs") == true })["filter"], "latest")
    }

    func testCommitChecksReadEveryCheckAndStatusOfTheDefaultBranch() async throws {
        let service = FakeService()
        service.answers["/repos/kestrel-labs/payroll"] = (200, #"{"name":"payroll","default_branch":"main"}"#)
        service.answers["/repos/kestrel-labs/payroll/commits/main/check-runs"] = (200, #"{"total_count":2,"check_runs":[{"id":1,"name":"CodeQL","status":"completed","conclusion":"neutral","app":{"slug":"github-advanced-security"}},{"id":2,"name":"test","status":"completed","conclusion":"failure","app":{"slug":"github-actions"}}]}"#)
        service.answers["/repos/kestrel-labs/payroll/commits/main/status"] = (200, #"{"state":"failure","sha":"abcdef1234567890","statuses":[{"context":"ci/circleci","state":"failure","description":"Tests failed"}]}"#)
        let checks = try await callTool(GitHub.auditAdapter, "commit-checks", #"{"repository":"payroll"}"#, on: service, in: audit)
        XCTAssertFalse(checks.isError, checks.text)
        XCTAssertTrue(checks.text.contains("payroll at main (abcdef1)"), checks.text)
        XCTAssertTrue(checks.text.contains("⚠ test (github-actions): failure"), checks.text)
        XCTAssertTrue(checks.text.contains("· CodeQL (github-advanced-security): neutral"), checks.text)
        XCTAssertTrue(checks.text.contains("⚠ ci/circleci: failure, Tests failed"), checks.text)

        let named = FakeService()
        let refused = try await callTool(GitHub.auditAdapter, "commit-checks", #"{"repository":"payroll","ref":"feature/x"}"#, on: named, in: audit)
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(named.requests.isEmpty)
    }

    func testSecurityAlertsCanBeReadForOneRepository() async throws {
        let service = FakeService()
        service.answers["/repos/kestrel-labs/portal/code-scanning/alerts"] = (200, "[\(Self.code)]")
        let alerts = try await callTool(GitHub.auditAdapter, "security-alerts", #"{"repository":"portal","kind":"code"}"#, on: service, in: audit)
        XCTAssertFalse(alerts.isError, alerts.text)
        XCTAssertTrue(alerts.text.contains("SQL query"), alerts.text)
        XCTAssertEqual(service.requests.map { $0.url?.path }, ["/repos/kestrel-labs/portal/code-scanning/alerts"])
    }
}
