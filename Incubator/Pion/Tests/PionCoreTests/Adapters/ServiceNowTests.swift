// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
@testable import PionCore
import XCTest

/// Every request is checked against Pion's own OpenAPI document of the Table API reads, written from ServiceNow's
/// reference, and every answer the stand-in gives for a success is built through it, so a parameter ServiceNow does
/// not take, or a field the adapter asks for that the document does not describe, fails here.
final class ServiceNowTests: XCTestCase {
    private let instance = try! ServiceNow.preset.makeConnection(name: "ServiceNow", values: ["instance": "kestrel.service-now.com"])
    private let contract = try! ProviderContract("servicenow")
    private let changeID = "9d385017c611228701d22104cc95c371", requesterID = "5137153cc611227c000bbd1bd8cd2005"

    /// A field as ServiceNow gives it with sysparm_display_value=all.
    private func field(_ display: String, _ value: String? = nil) -> [String: String] { ["display_value": display, "value": value ?? display] }

    private func answer(_ table: String, _ records: [[String: Any]], total: Int? = nil, on service: FakeService) throws {
        service.answers["/api/now/table/" + table] = (200, try contract.openAPIResponse("GET", "/table/" + table, ["result": records]))
        if let total { service.responseHeaders["X-Total-Count"] = String(total) }
    }

    /// An answer given once for `table`, with its own count, before those of `answer`.
    private func answerOnce(_ table: String, _ records: [[String: Any]], total: Int, on service: FakeService) throws {
        let path = "/api/now/table/" + table
        service.sequences[path, default: []].append((200, try contract.openAPIResponse("GET", "/table/" + table, ["result": records])))
        service.sequenceHeaders[path, default: []].append(["X-Total-Count": String(total)])
    }

    private func refuse(_ table: String, _ status: Int, _ message: String, on service: FakeService) throws {
        service.answers["/api/now/table/" + table] = (status, try contract.openAPIResponse("GET", "/table/" + table, status: status,
            ["error": ["message": message, "detail": NSNull()], "status": "failure"]))
    }

    /// Every request sent so far is an operation of the document, with parameters it takes.
    private func assertContract(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
            XCTAssertNoThrow(try contract.validateOpenAPIRequest(request), request.url!.absoluteString, file: file, line: line)
        }
    }

    private var change: [String: Any] {
        ["sys_id": field(changeID), "number": field("CHG0030002"), "short_description": field("Rotate the payments database key"),
         "type": field("Emergency", "emergency"), "risk": field("High", "2"), "approval": field("Not Yet Requested", "not requested"),
         "state": field("Closed", "3"), "requested_by": field("Ana Silva", requesterID), "assigned_to": field("Ben Ode", "62826bf03710200044e0bfc8bcbe5df1"),
         "opened_at": field("11/02/2026 09:00:00", "2026-11-02 09:00:00"), "start_date": field("", ""), "end_date": field("", ""),
         "work_start": field("11/02/2026 09:30:00", "2026-11-02 09:30:00"), "work_end": field("11/02/2026 10:00:00", "2026-11-02 10:00:00"),
         "closed_at": field("11/03/2026 08:00:00", "2026-11-03 08:00:00"), "close_code": field("Successful", "successful")]
    }

    private func approval(_ id: String, _ approver: String, _ approverID: String, _ state: String, decided: String) -> [String: Any] {
        ["sys_id": field(id), "approver": field(approver, approverID), "state": field(state.capitalized, state),
         "sysapproval": field("CHG0030002", changeID), "sys_created_on": field("x", "2026-11-02 09:05:00"), "sys_updated_on": field("x", decided)]
    }

    private var incident: [String: Any] {
        ["sys_id": field("d1b2c3d4e5f60718293a4b5c6d7e8f90"), "number": field("INC0010042"), "short_description": field("Payments API down"),
         "priority": field("1 - Critical", "1"), "state": field("Resolved", "6"), "category": field("Software", "software"),
         "caller_id": field("Ana Silva", requesterID), "assigned_to": field("Ben Ode", "62826bf03710200044e0bfc8bcbe5df1"),
         "assignment_group": field("Platform", "8a5055c9c61122780043563ef53438e3"), "opened_at": field("x", "2026-11-02 09:00:00"),
         "resolved_at": field("x", "2026-11-02 13:00:00"), "closed_at": field("", ""), "close_code": field("Solved (Permanently)")]
    }

    func testThePresetSendsTheUsersPasswordWithBasicAuthToItsInstanceOnly() throws {
        XCTAssertEqual(instance.endpoint.absoluteString, "https://kestrel.service-now.com/api/now")
        XCTAssertEqual(instance.tokenHeader, "Authorization")
        XCTAssertEqual(instance.tokenScheme, "Basic")
        XCTAssertEqual(instance.adapter, "servicenow")
        guard case .connection(let configuration) = ServiceNow.preset.configuration else { return XCTFail() }
        XCTAssertEqual(try configuration.composedToken?.compose("pion.integration", "s3cret"), Data("pion.integration:s3cret".utf8).base64EncodedString())
        for address in ["https://kestrel.service-now.com", "kestrel", "kestrel.service-now.com/api"] {
            XCTAssertThrowsError(try ServiceNow.preset.makeConnection(name: "ServiceNow", values: ["instance": address]), address)
        }
        XCTAssertTrue(ServiceNow.setup.contains { $0.contains("`/sys_user.do?sys_id=-1`") }, "the step links the new-user form")
        XCTAssertTrue(ServiceNow.setup.contains { $0.contains("sn_change_read") && $0.contains("sn_incident_read") && $0.contains("snc_read_only") })
    }

    func testChangeRequestsClosedInAPeriodNameThoseClosedWithoutApproval() async throws {
        let service = FakeService()
        var approved = change, standard = change
        approved["number"] = field("CHG0030001"); approved["type"] = field("Normal", "normal"); approved["approval"] = field("Approved", "approved")
        standard["number"] = field("CHG0030003"); standard["type"] = field("Standard", "standard")
        try answer("change_request", [approved, change, standard], total: 3, on: service)
        let result = try await callTool(ServiceNow.adapter, "change-requests", #"{"from":"2026-09-01","to":"2026-11-30"}"#, on: service, in: instance)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("3 change requests closed 2026-09-01 to 2026-11-30 (1 emergency, 1 normal, 1 standard shown)."), result.text)
        XCTAssertTrue(result.text.contains("Closed without approval: CHG0030002."), result.text)
        XCTAssertTrue(result.text.contains("CHG0030002 [Emergency, risk High, approval Not Yet Requested, Closed, Successful] Rotate the payments database key — requested by Ana Silva, assigned to Ben Ode, opened 2026-11-02 09:00:00, worked 2026-11-02 09:30:00–2026-11-02 10:00:00, closed 2026-11-03 08:00:00"), result.text)
        XCTAssertFalse(result.text.contains("planned"), "an empty plan is left out")
        XCTAssertEqual(result.structured?["unapproved"] as? [String], ["CHG0030002"])
        let sent = queryItems(service.requests.first)
        XCTAssertEqual(sent["sysparm_query"], "closed_at>=2026-09-01 00:00:00^closed_at<=2026-11-30 23:59:59^ORDERBYclosed_at")
        XCTAssertEqual(sent["sysparm_display_value"], "all")
        XCTAssertEqual(sent["sysparm_exclude_reference_link"], "true")
        XCTAssertEqual(sent["sysparm_limit"], "100")
        XCTAssertNil(sent["sysparm_offset"])

        try answer("change_request", [approved, change, standard], total: 40, on: service)
        let next = try await callTool(ServiceNow.adapter, "change-requests", #"{"from":"2026-09-01","to":"2026-11-30","dates":"opened","type":"emergency","limit":3,"offset":10}"#, on: service, in: instance)
        XCTAssertFalse(next.isError, next.text)
        XCTAssertTrue(next.text.hasSuffix(" Showing 11–13 of 40 change requests; ask again with offset 13 for more."), next.text)
        let paged = queryItems(service.requests.last)
        XCTAssertEqual(paged["sysparm_query"], "opened_at>=2026-09-01 00:00:00^opened_at<=2026-11-30 23:59:59^type=emergency^ORDERBYopened_at")
        XCTAssertEqual(paged["sysparm_offset"], "10")
        XCTAssertEqual(paged["sysparm_limit"], "3")

        // ServiceNow pages before its read ACLs drop records, so the next page starts after the rows this one covered.
        try answer("change_request", [approved, change], total: 40, on: service)
        let short = try await callTool(ServiceNow.adapter, "change-requests", #"{"limit":3,"offset":10}"#, on: service, in: instance)
        XCTAssertTrue(short.text.hasSuffix(" Showing 11–13 of 40 change requests, 1 of them hidden from the user by ServiceNow's access rules (check-access says which role to give); ask again with offset 13 for more."), short.text)
        try answer("change_request", [], total: 40, on: service)
        let hidden = try await callTool(ServiceNow.adapter, "change-requests", #"{"limit":3,"offset":10}"#, on: service, in: instance)
        XCTAssertTrue(hidden.text.hasSuffix(" Showing 11–13 of 40 change requests, 3 of them hidden from the user by ServiceNow's access rules (check-access says which role to give); ask again with offset 13 for more."), hidden.text)
        try answer("change_request", [approved, change], total: 38, on: service)
        let last = try await callTool(ServiceNow.adapter, "change-requests", #"{"limit":3,"offset":36}"#, on: service, in: instance)
        XCTAssertFalse(last.text.contains("Showing") || last.text.contains("hidden"), "a last page shown whole says nothing more: \(last.text)")
        assertContract(service)
    }

    func testChangeApprovalsNameAnApproverWhoRequestedTheChange() async throws {
        let service = FakeService()
        try answer("change_request", [change], on: service)
        try answer("sysapproval_approver", [
            approval("a1b2c3d4e5f60718293a4b5c6d7e8f90", "Ana Silva", requesterID, "approved", decided: "2026-11-02 09:10:00"),
            approval("b1b2c3d4e5f60718293a4b5c6d7e8f90", "Cleo Park", "c1b2c3d4e5f60718293a4b5c6d7e8f90", "rejected", decided: "2026-11-02 11:00:00"),
        ], total: 2, on: service)
        let result = try await callTool(ServiceNow.adapter, "change-approvals", #"{"number":"chg0030002"}"#, on: service, in: instance)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("Ana Silva: Approved, asked 2026-11-02 09:05:00, last changed 2026-11-02 09:10:00"), result.text)
        XCTAssertTrue(result.text.contains("Cleo Park: Rejected"), result.text)
        XCTAssertTrue(result.text.contains("Approved by the person who requested it: Ana Silva."), result.text)
        XCTAssertEqual(result.structured?["selfApproved"] as? [String], ["Ana Silva"])
        XCTAssertEqual(queryItems(service.requests.first)["sysparm_query"], "number=CHG0030002")
        XCTAssertEqual(queryItems(service.requests.last)["sysparm_query"], "sysapproval=\(changeID)^ORDERBYsys_created_on")
        assertContract(service)

        let none = FakeService()
        try answer("change_request", [], on: none)
        let missing = try await callTool(ServiceNow.adapter, "change-approvals", #"{"number":"CHG0099999"}"#, on: none, in: instance)
        XCTAssertFalse(missing.isError, missing.text)
        XCTAssertEqual(missing.text, "ServiceNow has no change request CHG0099999 the user may read.")
        XCTAssertEqual(none.requests.count, 1, "no approvals asked for without a change")
        assertContract(none)

        // A read ACL on approvals drops them all from a 200, after ServiceNow counted them.
        let hidden = FakeService()
        try answer("change_request", [change], on: hidden)
        try answerOnce("sysapproval_approver", [], total: 2, on: hidden)
        let refused = try await callTool(ServiceNow.adapter, "change-approvals", #"{"number":"CHG0030002"}"#, on: hidden, in: instance)
        XCTAssertTrue(refused.text.contains("ServiceNow counts 2 approval records for this change but let the user read none of them, so this says nothing of its approval; the user may not read approvals"), refused.text)
        XCTAssertFalse(refused.text.contains("No approval records"), refused.text)
        try answer("change_request", [change], on: hidden)
        try answerOnce("sysapproval_approver", [approval("a1b2c3d4e5f60718293a4b5c6d7e8f90", "Ana Silva", requesterID, "approved", decided: "2026-11-02 09:10:00")], total: 3, on: hidden)
        let some = try await callTool(ServiceNow.adapter, "change-approvals", #"{"number":"CHG0030002"}"#, on: hidden, in: instance)
        XCTAssertTrue(some.text.hasSuffix("ServiceNow counts 3 approval records; 1 are shown, the rest hidden from the user by ServiceNow's access rules."), some.text)
        assertContract(hidden)
    }

    func testIncidentsOfAPriorityWithTheirTimeline() async throws {
        let service = FakeService()
        try answer("incident", [incident], total: 1, on: service)
        let result = try await callTool(ServiceNow.adapter, "incidents", #"{"from":"2026-11-01","to":"2026-11-30","priority":2}"#, on: service, in: instance)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("1 incident opened 2026-11-01 to 2026-11-30 at priority 2 or more urgent."), result.text)
        XCTAssertTrue(result.text.contains("INC0010042 [1 - Critical, Resolved, Software] Payments API down — opened 2026-11-02 09:00:00, resolved 2026-11-02 13:00:00 (4 h), assigned to Ben Ode"), result.text)
        XCTAssertEqual(queryItems(service.requests.first)["sysparm_query"], "opened_at>=2026-11-01 00:00:00^opened_at<=2026-11-30 23:59:59^priority<=2^ORDERBYopened_at")
        assertContract(service)
    }

    func testInactiveUsersAreActiveMadeBeforeTheCutOffAndNotSignedInSince() async throws {
        let service = FakeService()
        try answer("sys_user", [
            ["sys_id": field("e1b2c3d4e5f60718293a4b5c6d7e8f90"), "user_name": field("dora.lee"), "name": field("Dora Lee"), "email": field("dora@kestrel.example"),
             "active": field("true"), "last_login_time": field("x", "2026-03-01 08:00:00"), "locked_out": field("false"),
             "web_service_access_only": field("false"), "sys_created_on": field("x", "2024-01-10 10:00:00")],
            ["sys_id": field("f1b2c3d4e5f60718293a4b5c6d7e8f90"), "user_name": field("svc.backup"), "name": field("Backup"), "email": field("", ""),
             "active": field("true"), "last_login_time": field("", ""), "locked_out": field("true"),
             "web_service_access_only": field("true"), "sys_created_on": field("x", "2025-05-01 10:00:00")],
        ], total: 2, on: service)
        let result = try await callTool(ServiceNow.adapter, "inactive-users", #"{"days":180}"#, on: service, in: instance)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("dora.lee (Dora Lee, dora@kestrel.example): last signed in 2026-03-01 08:00:00, made 2024-01-10 10:00:00"), result.text)
        XCTAssertTrue(result.text.contains("svc.backup (Backup): never signed in, made 2025-05-01 10:00:00; web service only"), result.text)
        XCTAssertTrue(result.text.contains("; locked out"), result.text)
        let query = try XCTUnwrap(queryItems(service.requests.first)["sysparm_query"])
        let cutoff = String(try XCTUnwrap(result.structured?["cutoff"] as? String))
        XCTAssertEqual(query, "active=true^sys_created_on<\(cutoff)^last_login_time<\(cutoff)^ORlast_login_timeISEMPTY^ORDERBYlast_login_time")
        assertContract(service)
    }

    func testInputIsCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, input) in [("change-requests", #"{"from":"2026-13-01"}"#), ("change-requests", #"{"from":"2026-12-01","to":"2026-11-01"}"#),
                              ("change-requests", #"{"limit":500}"#), ("change-requests", #"{"type":"major"}"#), ("change-requests", #"{"offset":-1}"#),
                              ("change-approvals", #"{"number":"CHG0030001^ORnumber!=x"}"#), ("change-approvals", #"{"number":""}"#),
                              ("incidents", #"{"priority":0}"#), ("incidents", #"{"to":"yesterday"}"#), ("inactive-users", #"{"days":10}"#)] {
            let result = try await callTool(ServiceNow.adapter, tool, input, on: service, in: instance)
            XCTAssertTrue(result.isError, "\(tool) \(input): \(result.text)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testARefusedReadSaysWhichRoleToGive() async throws {
        let service = FakeService()
        try refuse("incident", 403, "User Not Authorized", on: service)
        let result = try await callTool(ServiceNow.adapter, "incidents", "{}", on: service, in: instance)
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("ServiceNow refused incidents (it said: User Not Authorized): the user may not read incidents: give it sn_incident_read"), result.text)
        assertContract(service)
    }

    /// One record in each table, all counted 3.
    private func readable(on service: FakeService) throws {
        try answer("change_request", [change], total: 3, on: service)
        try answer("sysapproval_approver", [approval("a1b2c3d4e5f60718293a4b5c6d7e8f90", "Cleo Park", "c1b2c3d4e5f60718293a4b5c6d7e8f90", "approved", decided: "2026-11-02 09:10:00")], on: service)
        try answer("incident", [incident], on: service)
        try answer("sys_user", [["user_name": field("dora.lee"), "last_login_time": field("x", "2026-12-07 08:00:00")]], on: service)
    }

    func testCheckAccessTriesEachTableAndListsTheUsersRoles() async throws {
        let service = FakeService()
        try readable(on: service)
        try answer("sys_user_has_role", ["sn_change_read", "sn_incident_read", "snc_read_only"].map { ["role": field($0, "0123456789abcdef0123456789abcdef")] }, on: service)
        let access = try await callTool(ServiceNow.adapter, "check-access", "{}", on: service, in: instance)
        XCTAssertFalse(access.isError, access.text)
        for line in ["· Instance kestrel.service-now.com.", "✓ Change requests (change_request): ServiceNow counts 3", "✓ Approvals (sysapproval_approver): ServiceNow counts 3",
                     "✓ Incidents (incident): ServiceNow counts 3", "✓ Users and their last sign-in (sys_user): ServiceNow counts 3",
                     "· The user holds sn_change_read, sn_incident_read, snc_read_only."] {
            XCTAssertTrue(access.text.contains(line), "\(line)\n\(access.text)")
        }
        XCTAssertFalse(access.text.contains("may change"), access.text)
        XCTAssertEqual(queryItems(service.requests.last)["sysparm_query"], "user=javascript:gs.getUserID()")
        XCTAssertTrue(service.requests.allSatisfy { queryItems($0)["sysparm_limit"] == "1" || $0.url!.path.hasSuffix("sys_user_has_role") })
        assertContract(service)

        try answer("sys_user_has_role", ["itil", "snc_internal"].map { ["role": field($0, "0123456789abcdef0123456789abcdef")] }, on: service)
        let broad = try await callTool(ServiceNow.adapter, "check-access", "{}", on: service, in: instance)
        XCTAssertTrue(broad.text.contains("itil may change ServiceNow, which these tools never do, and it does not hold snc_read_only"), broad.text)
        try answer("sys_user_has_role", ["approver_user", "snc_internal"].map { ["role": field($0, "0123456789abcdef0123456789abcdef")] }, on: service)
        let approver = try await callTool(ServiceNow.adapter, "check-access", "{}", on: service, in: instance)
        XCTAssertTrue(approver.text.contains("approver_user may change ServiceNow"), approver.text)
        assertContract(service)
    }

    func testCheckAccessCallsATableReadableOnlyWhenItReadARecord() async throws {
        let service = FakeService()
        try readable(on: service)
        // A read ACL drops every record from a 200, after ServiceNow counted them; an empty table proves nothing.
        try answerOnce("sysapproval_approver", [], total: 5, on: service)
        try answerOnce("incident", [], total: 0, on: service)
        let access = try await callTool(ServiceNow.adapter, "check-access", "{}", on: service, in: instance)
        XCTAssertFalse(access.isError, access.text)
        XCTAssertTrue(access.text.contains("✗ Approvals (sysapproval_approver): ServiceNow counts 5 but let the user read none, so the user may not read approvals"), access.text)
        XCTAssertTrue(access.text.contains("· Incidents (incident): there was nothing to read, so whether the user may read it is unknown"), access.text)
        XCTAssertFalse(access.text.contains("✓ Approvals") || access.text.contains("✓ Incidents"), access.text)
        XCTAssertTrue(access.text.contains("✓ Users and their last sign-in (sys_user)"), access.text)
        assertContract(service)
    }

    func testCheckAccessSaysWhatToChangeForARefusedPasswordOrAMissingRole() async throws {
        let service = FakeService()
        try refuse("change_request", 401, "User Not Authenticated", on: service)
        let wrong = try await callTool(ServiceNow.adapter, "check-access", "{}", on: service, in: instance)
        XCTAssertTrue(wrong.text.contains("✗ Change requests (change_request): ServiceNow did not accept the user ID and password"), wrong.text)
        XCTAssertTrue(wrong.text.contains("(it said: User Not Authenticated)"), wrong.text)
        XCTAssertEqual(service.requests.count, 1, "a refused password is tried once")
        assertContract(service)

        let role = FakeService()
        try readable(on: role)
        try refuse("sysapproval_approver", 403, "User Not Authorized", on: role)
        // A user whose last sign-in the role may not read: ServiceNow leaves the field out.
        try answer("sys_user", [["user_name": field("dora.lee")]], on: role)
        let missing = try await callTool(ServiceNow.adapter, "check-access", "{}", on: role, in: instance)
        XCTAssertTrue(missing.text.contains("✓ Change requests (change_request)"), missing.text)
        XCTAssertTrue(missing.text.contains("✗ Approvals (sysapproval_approver): the user may not read approvals"), missing.text)
        XCTAssertTrue(missing.text.contains("give it itil, with snc_read_only, or have an administrator add a read ACL on sysapproval_approver"), missing.text)
        XCTAssertTrue(missing.text.contains("✓ Incidents (incident)"), missing.text)
        XCTAssertTrue(missing.text.contains("✗ Users and their last sign-in (sys_user): ServiceNow left out last_login_time, so the user may not read users or their last sign-in"), missing.text)
        XCTAssertFalse(missing.text.contains("The user holds"), missing.text)
        XCTAssertTrue(missing.text.contains("· ServiceNow did not let the user read its own roles, so Pion cannot say whether it holds more than it needs"), missing.text)
        assertContract(role)
    }

    func testTheContractRefusesWhatServiceNowDoesNotTake() async throws {
        let service = FakeService()
        try answer("incident", [], on: service)
        _ = try await callTool(ServiceNow.adapter, "incidents", "{}", on: service, in: instance)
        let sent = try XCTUnwrap(service.requests.first)
        func changed(_ path: String? = nil, _ edit: (inout [URLQueryItem]) -> Void) -> URLRequest {
            var request = sent, components = URLComponents(url: sent.url!, resolvingAgainstBaseURL: false)!
            if let path { components.path = path }
            var items = components.queryItems ?? []
            edit(&items)
            components.queryItems = items
            request.url = components.url
            return request
        }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(sent))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed { $0 = $0.map { $0.name == "sysparm_fields" ? URLQueryItem(name: "fields", value: $0.value) : $0 } }), "a wrong parameter name")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed { $0 = $0.map { $0.name == "sysparm_fields" ? URLQueryItem(name: $0.name, value: $0.value! + ",u_secret") : $0 } }), "a field the document does not describe")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed { $0 = $0.map { $0.name == "sysparm_display_value" ? URLQueryItem(name: $0.name, value: "both") : $0 } }), "a value outside the enum")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed("/api/now/table/incident_task") { _ in }), "a table the document does not read")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(changed("/api/now/v1/table/incident") { _ in }), "a versioned path the document does not cover")
        var write = sent
        write.httpMethod = "PATCH"
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(write), "no writes")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/table/incident", ["result": [["number": field("INC1"), "u_secret": field("x")]]]), "an undocumented field")
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/table/incident", ["records": []]), "the wrong envelope")
    }
}
