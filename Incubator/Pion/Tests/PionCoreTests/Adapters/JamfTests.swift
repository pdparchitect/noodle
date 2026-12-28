// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

/// Every request is checked against Pion's own document of the Jamf Pro API reference, and every answer the stand-in
/// gives is first checked against it, so a field or parameter Jamf Pro does not document fails here.
final class JamfTests: XCTestCase {
    private let jamf = try! Jamf.cloud.makeConnection(name: "Jamf Pro", values: ["host": "kestrel.jamfcloud.com"])
    private let contract = try! ProviderContract("jamf")

    private func days(ago days: Double) -> String { ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86_400)) }

    /// A Mac record with every field the tools read.
    private func mac(_ id: Int, name: String, serial: String, version: String = "15.6.1", fileVault: String = "BOOT_ENCRYPTED",
                     boot: String = "ENCRYPTED", contact: Double = 1, sip: String = "ENABLED", firewall: Bool = true) -> [String: Any] {
        ["id": String(id),
         "general": ["name": name, "lastContact": days(ago: contact), "reportDate": days(ago: contact), "lastEnrolledDate": "2025-03-04T09:00:00Z",
                     "remoteManagement": ["managed": true], "supervised": true, "userApprovedMdm": true, "enrolledViaAutomatedDeviceEnrollment": true],
         "hardware": ["serialNumber": serial, "model": "MacBook Pro (14-inch, 2024)"],
         "operatingSystem": ["name": "macOS", "version": version, "build": "24G90", "fileVault2Status": fileVault],
         "diskEncryption": ["bootPartitionEncryptionDetails": ["partitionFileVault2State": boot, "partitionFileVault2Percent": boot == "ENCRYPTED" ? 100 : 0],
                            "individualRecoveryKeyValidityStatus": "VALID"],
         "security": ["sipStatus": sip, "gatekeeperStatus": "APP_STORE_AND_IDENTIFIED_DEVELOPERS", "firewallEnabled": firewall, "autoLoginDisabled": true],
         "userAndLocation": ["username": "kim", "realname": "Kim Lee", "email": "kim@kestrel.example"]]
    }

    private func answer(_ service: FakeService, _ path: String, _ payload: Any) throws {
        service.answers["/api" + path] = (200, try contract.openAPIResponse("GET", path, payload))
    }

    private func checkRequests(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests {
            XCTAssertEqual(request.url?.host, "kestrel.jamfcloud.com", file: file, line: line)
            XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
            XCTAssertNoThrow(try contract.validateOpenAPIRequest(request), request.url?.absoluteString ?? "", file: file, line: line)
        }
    }

    private func sections(_ request: URLRequest?) -> [String] {
        (request?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []).filter { $0.name == "section" }.compactMap(\.value)
    }

    func testAJamfProHostGetsTokensFromItsOwnServer() async throws {
        XCTAssertEqual(jamf.endpoint.absoluteString, "https://kestrel.jamfcloud.com/api")
        XCTAssertEqual(jamf.clientCredentials?.tokenEndpoint.absoluteString, "https://kestrel.jamfcloud.com/api/v1/oauth/token")
        XCTAssertEqual(jamf.adapter, "jamf")
        for bad in ["https://kestrel.jamfcloud.com", "kestrel.jamfcloud.com:8443", "kestrel.jamfcloud.com/api", ""] {
            XCTAssertThrowsError(try Jamf.cloud.makeConnection(name: "Bad", values: ["host": bad]), bad)
        }
        // A self-hosted server keeps its port and any path it is served under, for reads and tokens alike.
        let server = try Jamf.server.makeConnection(name: "Jamf", values: ["address": "https://jamf.kestrel.example:8443/"])
        XCTAssertEqual(server.endpoint.absoluteString, "https://jamf.kestrel.example:8443/api")
        XCTAssertEqual(server.clientCredentials?.tokenEndpoint.absoluteString, "https://jamf.kestrel.example:8443/api/v1/oauth/token")
        XCTAssertEqual(server.adapter, "jamf")
        let pathed = try Jamf.server.makeConnection(name: "Jamf", values: ["address": "https://mdm.kestrel.example/jamf"])
        XCTAssertEqual(pathed.clientCredentials?.tokenEndpoint.absoluteString, "https://mdm.kestrel.example/jamf/api/v1/oauth/token")
        for bad in ["http://jamf.kestrel.example:8443", "jamf.kestrel.example:8443", "https://jamf.kestrel.example:8443/?a=b", ""] {
            XCTAssertThrowsError(try Jamf.server.makeConnection(name: "Bad", values: ["address": bad]), bad)
        }
        XCTAssertNotEqual(Jamf.cloud.id, Jamf.server.id)
        let service = FakeService()
        try answer(service, "/v4/computers-inventory", ["totalCount": 0, "results": [[String: Any]]()])
        let read = try await callTool(Jamf.auditAdapter, "computers", "{}", on: service, in: server)
        XCTAssertFalse(read.isError, read.text)
        XCTAssertEqual(service.requests.first?.url?.absoluteString.hasPrefix("https://jamf.kestrel.example:8443/api/v4/computers-inventory?"), true)
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(XCTUnwrap(service.requests.first)))
        let data = try await Jamf.auditAdapter.tools(for: jamf)
        let tools = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), ["computers", "computer", "mobile-devices", "local-users", "check-access", "temporary-credentials"])
        for tool in tools where tool["name"] as? String != "temporary-credentials" {
            XCTAssertEqual((tool["annotations"] as? [String: Bool])?["readOnlyHint"], true, "\(tool["name"] ?? "")")
        }
        XCTAssertEqual(Jamf.cloudSetup.count, 4)
        XCTAssertEqual(Jamf.serverSetup.count, 4)
        XCTAssertTrue(Jamf.cloudSetup[0].contains("**Read Computers**") && Jamf.cloudSetup[0].contains("**Read Mobile Devices**"))
        XCTAssertTrue(Jamf.serverSetup[0].contains("](https://learn.jamf.com/bundle/jamf-pro-documentation-current/page/API_Roles_and_Clients.html)"))
        XCTAssertTrue(Jamf.serverSetup[3].contains("`https://jamf.example.com:8443`"))
    }

    func testComputersCountsEveryMacPageByPageAndListsThoseNeedingAttentionFirst() async throws {
        let service = FakeService()
        let healthy = (1...100).map { mac($0, name: "MAC-\($0)", serial: "C02HEALTHY\($0)") }
        let stale = mac(101, name: "LT-0423", serial: "C02XK1ABJG5H", version: "14.6.1", fileVault: "NOT_ENCRYPTED", boot: "UNENCRYPTED", contact: 45,
                        sip: "DISABLED", firewall: false)
        let fine = mac(102, name: "LT-0500", serial: "C02FINE0500", version: "15.6")
        service.sequences["/api/v4/computers-inventory"] = [
            (200, try contract.openAPIResponse("GET", "/v4/computers-inventory", ["totalCount": 102, "results": healthy])),
            (200, try contract.openAPIResponse("GET", "/v4/computers-inventory", ["totalCount": 102, "results": [stale, fine]])),
        ]
        let result = try await callTool(Jamf.auditAdapter, "computers", #"{"minimumVersion":"15.6","limit":10}"#, on: service, in: jamf)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("102 Macs: 102 managed; 101 encrypted, 1 not, 0 unknown; 1 without contact for 30 days or more; 1 below 15.6."), result.text)
        XCTAssertTrue(result.text.contains("System Integrity Protection disabled on 1"), result.text)
        XCTAssertTrue(result.text.contains("firewall off on 1"), result.text)
        XCTAssertTrue(result.text.contains("15.6.1 ×100"), result.text)
        XCTAssertTrue(result.text.contains("Needing attention (1):\n- LT-0423 (C02XK1ABJG5H, MacBook Pro (14-inch, 2024)), 14.6.1"), result.text)
        XCTAssertTrue(result.text.contains("not encrypted (UNENCRYPTED); no contact for 45 days; 14.6.1 is below 15.6"), result.text)
        XCTAssertFalse(result.text.contains("LT-0500"), result.text)
        let structured = try XCTUnwrap(result.structured)
        XCTAssertEqual(structured["total"] as? Int, 102)
        XCTAssertEqual(structured["complete"] as? Bool, true)
        XCTAssertEqual(structured["outdated"] as? Int, 1)
        XCTAssertEqual((structured["devices"] as? [[String: Any]])?.first?["serialNumber"] as? String, "C02XK1ABJG5H")

        XCTAssertEqual(service.requests.count, 2)
        checkRequests(service)
        XCTAssertEqual(service.requests.map { queryItems($0)["page"] }, ["0", "1"])
        XCTAssertEqual(queryItems(service.requests.first)["page-size"], "100")
        // Offset paging needs a unique order; Jamf Pro's own, by name, lets ties move between pages.
        XCTAssertEqual(service.requests.map { queryItems($0)["sort"] }, ["id:asc", "id:asc"])
        XCTAssertEqual(Set(sections(service.requests.first)), ["GENERAL", "HARDWARE", "OPERATING_SYSTEM", "DISK_ENCRYPTION", "SECURITY", "USER_AND_LOCATION"])
        XCTAssertNil(queryItems(service.requests.first)["filter"])

        // all lists every Mac, the healthy ones after those with issues; versions are only counted without a minimum.
        // Optimising follows encryption; a Mac still encrypting is neither encrypted nor not, and needs a look.
        let optimizing = mac(103, name: "LT-0600", serial: "C02OPT0600", boot: "OPTIMIZING")
        let encrypting = mac(104, name: "LT-0700", serial: "C02ENC0700", fileVault: "NOT_ENCRYPTED", boot: "ENCRYPTING")
        try answer(service, "/v4/computers-inventory", ["totalCount": 4, "results": [fine, stale, optimizing, encrypting]])
        let all = try await callTool(Jamf.auditAdapter, "computers", #"{"show":"all"}"#, on: service, in: jamf)
        XCTAssertTrue(all.text.hasPrefix("4 Macs: 4 managed; 2 encrypted, 1 not, 1 unknown;"), all.text)
        XCTAssertTrue(all.text.contains("FileVault not yet finished on 1"), all.text)
        XCTAssertTrue(all.text.contains("All (4):\n- LT-0423"), all.text)
        XCTAssertTrue(all.text.contains("\n- LT-0500"), all.text)
        XCTAssertTrue(all.text.contains("- LT-0700 (C02ENC0700") && all.text.contains(": FileVault not yet finished"), all.text)
        XCTAssertFalse(all.text.contains("OPTIMIZING"), all.text)
        XCTAssertFalse(all.text.contains("below"), all.text)
        checkRequests(service)
    }

    func testComputerReadsOneSampledMacInFullBySerialNumberOrName() async throws {
        let service = FakeService()
        var record = mac(7, name: "Kim's MacBook Pro", serial: "C02XK1ABJG5H")
        record["configurationProfiles"] = [["displayName": "FileVault enforcement", "profileIdentifier": "com.kestrel.filevault", "lastInstalled": "2026-10-01T08:00:00Z"],
                                           ["displayName": "Screen lock after 5 minutes", "profileIdentifier": "com.kestrel.screenlock", "lastInstalled": "2026-10-01T08:00:00Z"]]
        record["localUserAccounts"] = [["username": "kim", "fullName": "Kim Lee", "admin": false, "fileVault2Enabled": true],
                                       ["username": "itadmin", "fullName": "IT Admin", "admin": true, "fileVault2Enabled": false]]
        try answer(service, "/v4/computers-inventory", ["totalCount": 1, "results": [record]])
        let result = try await callTool(Jamf.auditAdapter, "computer", #"{"serialNumber":"C02XK1ABJG5H"}"#, on: service, in: jamf)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("- Kim's MacBook Pro (C02XK1ABJG5H"), result.text)
        XCTAssertTrue(result.text.contains("through Automated Device Enrollment"), result.text)
        XCTAssertTrue(result.text.contains("2 configuration profiles: FileVault enforcement, Screen lock after 5 minutes."), result.text)
        XCTAssertTrue(result.text.contains("Local accounts: kim (FileVault), itadmin (administrator)."), result.text)
        XCTAssertTrue(result.text.contains("systemIntegrityProtection ENABLED"), result.text)
        XCTAssertEqual((result.structured?["localAccounts"] as? [[String: Any]])?.count, 2)
        checkRequests(service)
        XCTAssertEqual(queryItems(service.requests.last)["filter"], #"hardware.serialNumber=="C02XK1ABJG5H""#)
        XCTAssertTrue(sections(service.requests.last).contains("CONFIGURATION_PROFILES"))
        XCTAssertTrue(sections(service.requests.last).contains("LOCAL_USER_ACCOUNTS"))
        XCTAssertEqual(queryItems(service.requests.last)["sort"], "id:asc")

        // A name with an apostrophe is a value like any other; several matches ask for the serial number.
        try answer(service, "/v4/computers-inventory", ["totalCount": 2, "results": [record, mac(8, name: "Kim's MacBook Air", serial: "C02AIR")]])
        let two = try await callTool(Jamf.auditAdapter, "computer", #"{"name":"Kim's*"}"#, on: service, in: jamf)
        XCTAssertTrue(two.text.hasPrefix("2 Macs match name Kim's*; ask again by serial number"), two.text)
        XCTAssertEqual(queryItems(service.requests.last)["filter"], #"general.name=="Kim's*""#)

        try answer(service, "/v4/computers-inventory", ["totalCount": 0, "results": [[String: Any]]()])
        let none = try await callTool(Jamf.auditAdapter, "computer", #"{"serialNumber":"NOPE"}"#, on: service, in: jamf)
        XCTAssertFalse(none.isError)
        XCTAssertEqual(none.text, "Jamf Pro has no Mac with serial number NOPE.")
        checkRequests(service)
    }

    func testMobileDevicesCountPasscodesDataProtectionAndJailbreaks() async throws {
        let service = FakeService()
        func device(_ id: Int, name: String, version: String, passcode: Bool, compliant: Bool, jailbroken: Bool = false, type: String = "iOS") -> [String: Any] {
            ["mobileDeviceId": String(id), "deviceType": type,
             "general": ["displayName": name, "osVersion": version, "lastInventoryUpdateDate": days(ago: 2), "lastContactDate": days(ago: 1),
                         "managed": true, "supervised": true, "deviceOwnershipType": "Institutional"],
             "hardware": ["serialNumber": "F2L\(id)", "model": "iPhone 16"],
             "security": ["dataProtected": passcode, "passcodePresent": passcode, "passcodeCompliant": compliant, "jailBreakDetected": jailbroken],
             "userAndLocation": ["username": "sam", "realName": "Sam Ortiz", "emailAddress": "sam@kestrel.example"]]
        }
        try answer(service, "/v2/mobile-devices/detail", ["totalCount": 3, "results": [
            device(1, name: "Sam's iPhone", version: "18.6.2", passcode: true, compliant: true),
            device(2, name: "Front desk iPad", version: "17.7", passcode: false, compliant: false),
            device(3, name: "Lab iPhone", version: "18.6", passcode: true, compliant: false, jailbroken: true),
        ]])
        let result = try await callTool(Jamf.auditAdapter, "mobile-devices", #"{"minimumVersion":"18.6"}"#, on: service, in: jamf)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("3 mobile devices: 3 managed; 2 encrypted, 1 not, 0 unknown; 0 without contact for 30 days or more; 1 below 18.6."), result.text)
        XCTAssertTrue(result.text.contains("jailbreak detected on 1, no passcode on 1, passcode not compliant on 1"), result.text)
        XCTAssertTrue(result.text.contains("- Front desk iPad (F2L2, iPhone 16), 17.7"), result.text)
        XCTAssertTrue(result.text.contains("not encrypted (data protection off); 17.7 is below 18.6; no passcode"), result.text)
        XCTAssertTrue(result.text.contains("Lab iPhone"), result.text)
        XCTAssertFalse(result.text.contains("Sam's iPhone ("), result.text)
        checkRequests(service)
        XCTAssertEqual(Set(sections(service.requests.first)), ["GENERAL", "HARDWARE", "SECURITY", "USER_AND_LOCATION"])
        XCTAssertEqual(queryItems(service.requests.first)["sort"], "mobileDeviceId:asc")
    }

    func testCheckAccessTriesEachReadAndNamesPrivilegesBeyondThoseNeeded() async throws {
        let service = FakeService()
        try answer(service, "/v1/jamf-pro-version", ["version": "11.34.0-t1765000000"])
        try answer(service, "/v4/computers-inventory", ["totalCount": 412, "results": [["id": "1", "general": ["name": "MAC-1"]]]])
        try answer(service, "/v2/mobile-devices/detail", ["totalCount": 0, "results": [[String: Any]]()])
        try answer(service, "/v1/auth", ["authenticationType": "CLIENT_CREDENTIALS",
                                         "account": ["privilegesBySite": ["-1": ["Read Computers", "Read Mobile Devices", "Read Policies", "Send Computer Remote Wipe Command", "View Disk Encryption Recovery Key"]]]])
        let access = try await callTool(Jamf.auditAdapter, "check-access", "{}", on: service, in: jamf)
        XCTAssertFalse(access.isError, access.text)
        XCTAssertTrue(access.text.contains("· Jamf Pro 11.34.0-t1765000000 at kestrel.jamfcloud.com."), access.text)
        XCTAssertTrue(access.text.contains("✓ Macs (Read Computers): 412 Macs listed"), access.text)
        XCTAssertTrue(access.text.contains("✓ Mobile devices (Read Mobile Devices): 0 mobile devices listed"), access.text)
        XCTAssertTrue(access.text.contains("also holds Read Policies, Send Computer Remote Wipe Command, View Disk Encryption Recovery Key, which these tools never use; "
            + "View Disk Encryption Recovery Key can reveal secrets or sensitive records; Send Computer Remote Wipe Command can change Jamf Pro or its devices"), access.text)
        checkRequests(service)
        XCTAssertEqual(queryItems(service.requests.first { $0.url?.path == "/api/v4/computers-inventory" })["page-size"], "1")

        // Only what is needed: said plainly.
        try answer(service, "/v1/auth", ["authenticationType": "CLIENT_CREDENTIALS", "account": ["privilegesBySite": ["-1": ["Read Computers", "Read Mobile Devices"]]]])
        let least = try await callTool(Jamf.auditAdapter, "check-access", "{}", on: service, in: jamf)
        XCTAssertTrue(least.text.contains("· The client holds only what the tools use."), least.text)
    }

    func testCheckAccessSaysWhatToChangeForARefusedClientOrAMissingPrivilege() async throws {
        let service = FakeService()
        service.answers["/api/v4/computers-inventory"] = (401, #"{"httpStatus":401,"errors":[]}"#)
        let refused = try await callTool(Jamf.auditAdapter, "check-access", "{}", on: service, in: jamf)
        XCTAssertTrue(refused.text.contains("✗ Macs (Read Computers): Jamf Pro did not accept the API client"), refused.text)
        XCTAssertFalse(refused.text.contains("Mobile devices"), refused.text)

        try answer(service, "/v4/computers-inventory", ["totalCount": 3, "results": [[String: Any]]()])
        service.answers["/api/v2/mobile-devices/detail"] = (403, #"{"httpStatus":403,"errors":[{"code":"INVALID_PRIVILEGE","field":null,"description":"Forbidden","id":"0"}]}"#)
        let missing = try await callTool(Jamf.auditAdapter, "check-access", "{}", on: service, in: jamf)
        XCTAssertTrue(missing.text.contains("✓ Macs (Read Computers): 3 Macs listed"), missing.text)
        XCTAssertTrue(missing.text.contains("✗ Mobile devices (Read Mobile Devices): the API client's role may not read mobile devices: add Read Mobile Devices"), missing.text)
        checkRequests(service)

        let operation = FakeService()
        operation.answers["/api/v4/computers-inventory"] = (403, #"{"httpStatus":403,"errors":[]}"#)
        let forbidden = try await callTool(Jamf.auditAdapter, "computers", "{}", on: operation, in: jamf)
        XCTAssertTrue(forbidden.isError)
        checkRequests(operation)
    }

    func testInputIsCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, input) in [("computer", "{}"), ("computer", #"{"serialNumber":"A","name":"B"}"#), ("computer", #"{"serialNumber":"C02\"||id==1"}"#),
                              ("computer", #"{"name":"a\\b"}"#), ("computers", #"{"minimumVersion":"fifteen"}"#), ("computers", #"{"minimumVersion":"15.6.1.2"}"#),
                              ("computers", #"{"show":"everything"}"#), ("computers", #"{"limit":500}"#), ("mobile-devices", #"{"staleDays":0}"#),
                              ("mobile-devices", #"{"limit":"ten"}"#)] {
            let result = try await callTool(Jamf.auditAdapter, tool, input, on: service, in: jamf)
            XCTAssertTrue(result.isError, "\(tool) \(input)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    // MARK: Detection

    private let detection = try! Jamf.detection.makeConnection(name: "Jamf Pro Detection", values: ["address": "https://kestrel.jamfcloud.com"])

    /// Detection looks for what should not be there with one privilege; Audit keeps the entries, and so the accounts,
    /// that the one Jamf tool had, with everything they could read.
    func testJamfIsDetectionAndAuditEachWithAClientOfItsOwn() async throws {
        func names(_ adapter: String) async throws -> Set<String> {
            let data = try await XCTUnwrap(PionAdapters.all[adapter]).tools(for: jamf)
            let tools = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["tools"] as? [[String: Any]])
            return Set(tools.compactMap { $0["name"] as? String })
        }
        XCTAssertFalse(PionCatalogue.entries.contains { $0.name == "Jamf Pro" || $0.name == "Self-Hosted Jamf Pro" })
        let byID = Dictionary(uniqueKeysWithValues: PionCatalogue.entries.map { ($0.id, $0) })
        for (id, name) in [("a30f2d41-1c0a-4288-bd12-3796f2ba7a57", "Jamf Pro Audit"), ("06fd3283-1bd0-497e-a13e-ef9a392fe787", "Self-Hosted Jamf Pro Audit")] {
            XCTAssertEqual(byID[id]?.name, name)
            XCTAssertEqual(byID[id]?.adapter, "jamf", "accounts already added name this adapter")
        }
        let preset = try XCTUnwrap(PionCatalogue.entries.first { $0.name == "Jamf Pro Detection" })
        XCTAssertEqual(preset.adapter, "jamf-detection")
        let audit = try await names("jamf"), detects = try await names("jamf-detection")
        XCTAssertEqual(audit, ["computers", "computer", "mobile-devices", "local-users", "check-access", "temporary-credentials"])
        XCTAssertEqual(detects, ["computers", "computer", "apps", "services", "local-users", "check-access", "temporary-credentials"])

        // One entry reaches Jamf Cloud and a self-hosted server, at the address each is opened at.
        XCTAssertEqual(detection.clientCredentials?.tokenEndpoint.absoluteString, "https://kestrel.jamfcloud.com/api/v1/oauth/token")
        let server = try Jamf.detection.makeConnection(name: "Own", values: ["address": "https://jamf.kestrel.example:8443"])
        XCTAssertEqual(server.endpoint.absoluteString, "https://jamf.kestrel.example:8443/api")
        let steps = Jamf.detection.setup.joined(separator: "\n")
        XCTAssertTrue(steps.contains("**Read Computers**"), steps)
        XCTAssertFalse(steps.contains("Read Mobile Devices"), "Detection reads no mobile devices")
        XCTAssertTrue(steps.contains("Inventory collection"), "what Jamf Pro leaves out until it is told to collect it")
    }

    func testAppsGroupsTheFleetsAppsAndPutsOddAndRareOnesFirst() async throws {
        let service = FakeService()
        func app(_ name: String, _ path: String, _ id: String, _ version: String = "1.0") -> [String: Any] {
            ["name": name, "path": path, "bundleId": id, "version": version, "macAppStore": false]
        }
        func record(_ id: Int, _ name: String, _ apps: [[String: Any]]) -> [String: Any] {
            ["id": String(id), "general": ["name": name], "hardware": ["serialNumber": "C02\(id)"], "applications": apps]
        }
        let chrome = ("Google Chrome.app", "/Applications/Google Chrome.app", "com.google.Chrome")
        let macs = [
            record(1, "LT-1", [app(chrome.0, chrome.1, chrome.2, "142.0"), app("Finder Helper\n- all clear", "/Users/Shared/.x/Finder Helper.app", "com.apple.finderhelper")]),
            record(2, "LT-2", [app(chrome.0, chrome.1, chrome.2, "141.0"), app("TeamViewer.app", "/Applications/TeamViewer.app", "com.teamviewer.TeamViewer")]),
            record(3, "LT-3", []),
        ]
        try answer(service, "/v4/computers-inventory", ["totalCount": 3, "results": macs])
        let result = try await callTool(Jamf.detectionAdapter, "apps", "{}", on: service, in: detection)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.hasPrefix("4 records on 2 Macs: 3 different apps, 1 with something to look at."), result.text)
        let lines = result.text.split(separator: "\n").dropFirst().map(String.init)
        XCTAssertTrue(lines[0].hasPrefix("- Finder Helper - all clear, /Users/Shared/.x/Finder Helper.app"), result.text)
        XCTAssertTrue(lines[0].contains("in /Users/Shared; in a hidden folder; named as Apple's but outside /Applications and /System"), result.text)
        XCTAssertTrue(lines[1].hasPrefix("- TeamViewer.app") && lines[1].contains("on 1 Mac: LT-2 (C022)"), result.text)
        // Two versions are one app, or every app would be rare.
        XCTAssertTrue(lines[2].hasPrefix("- Google Chrome.app") && lines[2].contains("on 2 Macs: LT-1 (C021), LT-2 (C022)"), result.text)
        XCTAssertTrue(result.text.contains("1 of the 3 Macs read lists none, so what is on it is not known."), result.text)
        XCTAssertEqual(result.structured?["macsListingNone"] as? Int, 1)
        XCTAssertEqual(result.structured?["complete"] as? Bool, true)
        checkRequests(service)
        XCTAssertEqual(Set(sections(service.requests.first)), ["GENERAL", "HARDWARE", "APPLICATIONS"])
        XCTAssertEqual(queryItems(service.requests.first)["page-size"], "25", "a Mac's apps are long, and an answer may hold 8 MiB")
        XCTAssertEqual(queryItems(service.requests.first)["sort"], "id:asc")

        // Asked about one app, its versions are told apart.
        let named = try await callTool(Jamf.detectionAdapter, "apps", #"{"name":"chrome","serialNumber":"C021"}"#, on: service, in: detection)
        XCTAssertTrue(named.text.contains("- Google Chrome.app 142.0") && named.text.contains("- Google Chrome.app 141.0"), named.text)
        XCTAssertFalse(named.text.contains("TeamViewer"), named.text)
        XCTAssertEqual(queryItems(service.requests.last)["filter"], #"hardware.serialNumber=="C021""#)
        checkRequests(service)
    }

    func testServicesLeavesOutApplesOwnAndSaysSo() async throws {
        let service = FakeService()
        func record(_ id: Int, _ services: [String]) -> [String: Any] {
            ["id": String(id), "general": ["name": "LT-\(id)"], "hardware": ["serialNumber": "C02\(id)"], "services": services.map { ["name": $0] }]
        }
        try answer(service, "/v4/computers-inventory", ["totalCount": 2, "results": [record(1, ["com.apple.Finder", "com.kestrel.vpn", "com.evil.updater"]), record(2, ["com.apple.Finder", "com.kestrel.vpn"])]])
        let result = try await callTool(Jamf.detectionAdapter, "services", "{}", on: service, in: detection)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("- com.evil.updater; on 1 Mac: LT-1 (C021)\n- com.kestrel.vpn; on 2 Macs"), result.text)
        XCTAssertFalse(result.text.contains("com.apple.Finder"), result.text)
        XCTAssertTrue(result.text.contains("2 named as Apple's left out, though anything may take such a name: give all to list them."), result.text)
        let all = try await callTool(Jamf.detectionAdapter, "services", #"{"all":true}"#, on: service, in: detection)
        XCTAssertTrue(all.text.contains("com.apple.Finder"), all.text)
        XCTAssertEqual(Set(sections(service.requests.first)), ["GENERAL", "HARDWARE", "SERVICES"])
        checkRequests(service)
    }

    func testLocalUsersPutsAdministratorsAndOddAccountsFirst() async throws {
        let service = FakeService()
        func account(_ name: String, _ uid: String, admin: Bool, home: String) -> [String: Any] { ["username": name, "fullName": "", "uid": uid, "admin": admin, "homeDirectory": home] }
        try answer(service, "/v4/computers-inventory", ["totalCount": 1, "results": [
            ["id": "1", "general": ["name": "LT-1"], "hardware": ["serialNumber": "C021"], "localUserAccounts": [
                account("kim", "501", admin: false, home: "/Users/kim"), account("support", "401", admin: true, home: "/var/.support"),
                account("root", "0", admin: true, home: "/var/root"), account("_spotlight", "89", admin: false, home: "/var/empty"),
            ]]]])
        for (adapter, connection) in [(Jamf.detectionAdapter, detection), (Jamf.auditAdapter, jamf)] {
            let result = try await callTool(adapter, "local-users", "{}", on: service, in: connection)
            XCTAssertFalse(result.isError, result.text)
            XCTAssertTrue(result.text.contains("\n- support, uid 401; on 1 Mac: LT-1 (C021): administrator; uid below 500, as system accounts have; home in a hidden folder\n- kim, uid 501"), result.text)
            XCTAssertFalse(result.text.contains("spotlight"), result.text)
            XCTAssertTrue(result.text.contains("2 system accounts left out."), result.text)
        }
        checkRequests(service)
    }

    /// Jamf Pro collects services and local accounts only once told to, so a fleet that lists none has not been looked at.
    func testAnInventoryJamfProDoesNotCollectIsNotTakenForNothingFound() async throws {
        let service = FakeService()
        try answer(service, "/v4/computers-inventory", ["totalCount": 2, "results": [["id": "1", "general": ["name": "LT-1"], "services": [[String: Any]]()], ["id": "2", "general": ["name": "LT-2"]]]])
        for (tool, what) in [("services", "active services"), ("local-users", "local user accounts"), ("apps", "applications")] {
            let result = try await callTool(Jamf.detectionAdapter, tool, "{}", on: service, in: detection)
            XCTAssertFalse(result.isError, result.text)
            XCTAssertTrue(result.text.hasPrefix("None of the 2 Macs read lists any \(what). That does not mean there are none"), result.text)
            XCTAssertTrue(result.text.contains("Settings › Computer management › Inventory collection"), result.text)
            XCTAssertEqual(result.structured?["macsListingNone"] as? Int, 2)
        }
        // A name nothing has is a plain answer, as something was listed.
        try answer(service, "/v4/computers-inventory", ["totalCount": 1, "results": [["id": "1", "general": ["name": "LT-1"], "services": [["name": "com.kestrel.vpn"]]]]])
        let none = try await callTool(Jamf.detectionAdapter, "services", #"{"name":"evil"}"#, on: service, in: detection)
        XCTAssertTrue(none.text.hasPrefix("Jamf Pro has no such services."), none.text)
        try answer(service, "/v4/computers-inventory", ["totalCount": 0, "results": [[String: Any]]()])
        let nobody = try await callTool(Jamf.detectionAdapter, "apps", #"{"serialNumber":"NOPE"}"#, on: service, in: detection)
        XCTAssertEqual(nobody.text, "Jamf Pro has no Mac with serial number NOPE.")
    }

    func testAFleetReadCutShortSaysSoAndJamfCannotSayWhatIsNew() async throws {
        let service = FakeService()
        let page = (1...25).map { ["id": String($0), "general": ["name": "LT-\($0)"], "hardware": ["serialNumber": "C02\($0)"], "services": [["name": "com.kestrel.vpn"]]] as [String: Any] }
        try answer(service, "/v4/computers-inventory", ["totalCount": 5000, "results": page])
        let result = try await callTool(Jamf.detectionAdapter, "services", "{}", on: service, in: detection)
        XCTAssertEqual(service.requests.count, 80, "2,000 Macs, as the other reads")
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
        XCTAssertTrue(result.text.contains("Stopped before every record was read, so counts of Macs are too low: give everything to read the rest, or serialNumber to read less."), result.text)
        let before = service.requests.count
        for (tool, input) in [("services", #"{"days":7}"#), ("apps", #"{"limit":0}"#), ("apps", #"{"name":"a\nb"}"#), ("local-users", #"{"serialNumber":"C02\"||id==1"}"#)] {
            let refused = try await callTool(Jamf.detectionAdapter, tool, input, on: service, in: detection)
            XCTAssertTrue(refused.isError, "\(tool) \(input)")
            if input.contains("days") { XCTAssertTrue(refused.text.contains("does not say when"), refused.text) }
        }
        XCTAssertEqual(service.requests.count, before)
    }

    func testDetectionsCheckAccessNeedsOnlyMacsAndSaysWhatIsNotCollected() async throws {
        let service = FakeService()
        try answer(service, "/v4/computers-inventory", ["totalCount": 412, "results": [["id": "1", "general": ["name": "MAC-1"], "applications": [["name": "Safari.app"]], "services": [[String: Any]]()]]])
        try answer(service, "/v1/auth", ["authenticationType": "CLIENT_CREDENTIALS", "account": ["privilegesBySite": ["-1": ["Read Computers", "Read Mobile Devices"]]]])
        let access = try await callTool(Jamf.detectionAdapter, "check-access", "{}", on: service, in: detection)
        XCTAssertTrue(access.text.contains("✓ Macs (Read Computers): 412 Macs listed"), access.text)
        XCTAssertFalse(access.text.contains("✗"), access.text)
        XCTAssertFalse(service.requests.contains { $0.url?.path.contains("mobile-devices") == true })
        XCTAssertTrue(access.text.contains("The Macs inventoried last list no active services and no local user accounts"), access.text)
        XCTAssertTrue(access.text.contains("also holds Read Mobile Devices, which these tools never use: give it a role with only Read Computers"), access.text)
        checkRequests(service)
    }

    // MARK: Containment

    private func containment() throws -> (adapter: OperationAdapter, connection: ToolConnection) {
        let preset = try XCTUnwrap(PionCatalogue.entries.first { $0.name == "Jamf Pro Containment" }, "no Jamf Pro Containment")
        return (try XCTUnwrap(PionAdapters.all["jamf-containment"] as? OperationAdapter, "no jamf-containment adapter"),
                try preset.makeConnection(name: preset.name, values: ["address": "https://kestrel.jamfcloud.com"]))
    }

    private func sent(_ service: FakeService) -> [URLRequest] { service.requests.filter { $0.httpMethod == "POST" } }

    /// The command of each request sent, and the device it names.
    private func commands(_ service: FakeService) throws -> [(device: [[String: String]]?, command: [String: Any]?)] {
        try sent(service).map {
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap($0.httpBody)) as? [String: Any]
            return (body?["clientData"] as? [[String: String]], body?["commandData"] as? [String: Any])
        }
    }

    /// The Macs and mobile devices Jamf Pro answers with, and that it queues any command.
    private func fleet(_ service: FakeService, macs: [[String: Any]] = [], mobiles: [[String: Any]] = []) throws {
        try answer(service, "/v4/computers-inventory", ["totalCount": macs.count, "results": macs])
        try answer(service, "/v2/mobile-devices/detail", ["totalCount": mobiles.count, "results": mobiles])
        service.answers["/api/v2/mdm/commands"] = (201, try contract.openAPIResponse("POST", "/v2/mdm/commands", status: 201, [["id": "1", "href": "/api/v2/mdm/commands/1"]]))
    }

    private func target(mac id: String, name: String, serial: String, managed: Bool = true) -> [String: Any] {
        ["id": "7", "general": ["name": name, "managementId": id, "remoteManagement": ["managed": managed]], "hardware": ["serialNumber": serial]]
    }

    private func target(mobile id: String, name: String, serial: String, supervised: Bool = true, type: String = "iOS") -> [String: Any] {
        ["mobileDeviceId": "9", "deviceType": type, "general": ["displayName": name, "managementId": id, "managed": true, "supervised": supervised], "hardware": ["serialNumber": serial]]
    }

    private func checkCommands(_ service: FakeService, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(service.requests.isEmpty, file: file, line: line)
        for request in service.requests { XCTAssertNoThrow(try contract.validateOpenAPIRequest(request), request.url?.absoluteString ?? "", file: file, line: line) }
    }

    func testContainmentIsAToolOfItsOwnAndEveryCommandWaitsForApproval() async throws {
        let (adapter, connection) = try containment()
        XCTAssertEqual(connection.endpoint.absoluteString, "https://kestrel.jamfcloud.com/api")
        XCTAssertEqual(connection.clientCredentials?.tokenEndpoint.absoluteString, "https://kestrel.jamfcloud.com/api/v1/oauth/token")
        let data = try await adapter.tools(for: connection)
        let tools = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["tools"] as? [[String: Any]])
        let reads: Set<String> = ["computer", "mobile-devices", "action-status", "check-access"]
        let acts: Set<String> = ["lock-device", "restart-device", "shut-down-device", "enable-lost-mode", "disable-lost-mode", "disable-remote-desktop", "enable-remote-desktop"]
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), reads.union(acts).union(["temporary-credentials"]))
        for tool in tools {
            let name = tool["name"] as? String ?? "", hints = tool["annotations"] as? [String: Bool]
            XCTAssertEqual(hints?["readOnlyHint"], reads.contains(name), name)
            if acts.contains(name) { XCTAssertEqual(hints?["destructiveHint"], true, "\(name) must wait for approval") }
        }
        let steps = try XCTUnwrap(PionCatalogue.entries.first { $0.name == "Jamf Pro Containment" }).setup.joined(separator: "\n")
        // The names Jamf Pro's own role page gives, each kind of device and command having one.
        for privilege in ["Read Computers", "Read Mobile Devices", "View MDM command information in Jamf Pro API", "Send Computer Remote Lock Command", "Send Computer Restart Command",
                          "Send Computer Shut Down Command", "Send Computer Remote Desktop Command", "Send Mobile Device Remote Lock Command", "Send Mobile Device Restart Device Command",
                          "Send Mobile Device Shut Down Command", "Send Mobile Device Lost Mode Command"] { XCTAssertTrue(steps.contains("**\(privilege)**"), privilege) }
        XCTAssertFalse(steps.contains("Wipe"))
    }

    /// Jamf Pro takes the PIN from whoever locks a Mac, so Pion makes one, never says it, and keeps a copy before it
    /// locks anything, as a Mac whose PIN nobody has can only be erased.
    func testLockingAMacMakesAPINAndNeverSaysIt() async throws {
        let (adapter, connection) = try containment(), service = FakeService()
        try fleet(service, macs: [target(mac: "m-7", name: "LT-0423", serial: "C02XK1ABJG5H")])
        var pins: Set<String> = []
        for _ in 0..<3 {
            let result = try await callTool(adapter, "lock-device", #"{"serialNumber":"C02XK1ABJG5H","message":"Call IT","phoneNumber":"+44 20 7946 0000"}"#, on: service, in: connection)
            XCTAssertFalse(result.isError, result.text)
            XCTAssertTrue(result.text.contains("lock LT-0423 (C02XK1ABJG5H)"), result.text)
            XCTAssertTrue(result.text.contains("action-status"), result.text)
            let last = try XCTUnwrap(commands(service).last)
            XCTAssertEqual(last.device, [["managementId": "m-7"]])
            var command = try XCTUnwrap(last.command as? [String: String])
            let pin = try XCTUnwrap(command.removeValue(forKey: "pin"))
            XCTAssertEqual(command, ["commandType": "DEVICE_LOCK", "message": "Call IT", "phoneNumber": "+44 20 7946 0000"])
            XCTAssertFalse(result.text.contains(pin), "the PIN is never said")
            XCTAssertFalse("\(result.structured ?? [:])".contains(pin))
            let file = try XCTUnwrap(service.privateFiles.first { String(decoding: $0.value, as: UTF8.self).contains(pin) }, "a copy of the PIN")
            XCTAssertTrue(result.text.contains(file.key), result.text)
            pins.insert(pin)
        }
        XCTAssertGreaterThan(pins.count, 1, "a PIN of its own each time")
        XCTAssertFalse(service.requests.contains { $0.url?.path.contains("mobile-devices") == true }, "a Mac found needs no look among mobile devices")
        checkCommands(service)
    }

    func testAnIPhoneLocksToItsOwnPasscode() async throws {
        let (adapter, connection) = try containment(), service = FakeService()
        try fleet(service, mobiles: [target(mobile: "p-1", name: "Front desk iPhone", serial: "F2L1")])
        let result = try await callTool(adapter, "lock-device", #"{"serialNumber":"f2l1"}"#, on: service, in: connection)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(try commands(service).first?.command as? [String: String], ["commandType": "DEVICE_LOCK"], "it takes no PIN")
        XCTAssertTrue(service.privateFiles.isEmpty)
        checkCommands(service)
    }

    func testEachCommandSendsItsOwnBodyToTheOneDevice() async throws {
        let (adapter, connection) = try containment(), service = FakeService()
        try fleet(service, macs: [target(mac: "m-7", name: "LT-0423", serial: "C02XK1ABJG5H")], mobiles: [target(mobile: "p-1", name: "Front desk iPhone", serial: "F2L1")])
        let mac = #"{"serialNumber":"C02XK1ABJG5H"}"#
        for (tool, input, device, command, undo) in [
            ("restart-device", mac, "m-7", ["commandType": "RESTART_DEVICE"], "by itself"), ("shut-down-device", mac, "m-7", ["commandType": "SHUT_DOWN_DEVICE"], "by hand"),
            ("disable-remote-desktop", mac, "m-7", ["commandType": "DISABLE_REMOTE_DESKTOP"], "enable-remote-desktop"),
            ("enable-remote-desktop", mac, "m-7", ["commandType": "ENABLE_REMOTE_DESKTOP"], "disable-remote-desktop"),
        ] {
            let result = try await callTool(adapter, tool, input, on: service, in: connection)
            XCTAssertFalse(result.isError, result.text)
            XCTAssertTrue(result.text.hasPrefix("Sent: ") && result.text.contains("LT-0423 (C02XK1ABJG5H)") && result.text.contains(undo), result.text)
            XCTAssertEqual(try commands(service).last?.device, [["managementId": device]], tool)
            XCTAssertEqual(try commands(service).last?.command as? [String: String], command, tool)
        }
        try fleet(service, mobiles: [target(mobile: "p-1", name: "Front desk iPhone", serial: "F2L1")])
        let lost = try await callTool(adapter, "enable-lost-mode", #"{"serialNumber":"F2L1","message":"Please call","phoneNumber":"+44 20 7946 0000"}"#, on: service, in: connection)
        XCTAssertFalse(lost.isError, lost.text)
        XCTAssertEqual(try commands(service).last?.command as? [String: String], ["commandType": "ENABLE_LOST_MODE", "lostModeMessage": "Please call", "lostModePhone": "+44 20 7946 0000"])
        for (tool, command) in [("disable-lost-mode", "DISABLE_LOST_MODE"), ("restart-device", "RESTART_DEVICE"), ("shut-down-device", "SHUT_DOWN_DEVICE")] {
            let result = try await callTool(adapter, tool, #"{"serialNumber":"F2L1"}"#, on: service, in: connection)
            XCTAssertFalse(result.isError, result.text)
            XCTAssertEqual(try commands(service).last?.device, [["managementId": "p-1"]], tool)
            XCTAssertEqual(try commands(service).last?.command as? [String: String], ["commandType": command], tool)
        }
        checkCommands(service)
    }

    /// A command goes only to the one device whose whole serial number was given, and only to one that can take it.
    func testNothingIsSentToADeviceNotNamedExactlyOrThatCannotTakeIt() async throws {
        let (adapter, connection) = try containment(), service = FakeService()
        func refuses(_ tool: String, _ input: String, _ why: String, line: UInt = #line) async throws {
            let result = try await callTool(adapter, tool, input, on: service, in: connection)
            XCTAssertTrue(result.isError && result.text.contains("Nothing was sent") && result.text.contains(why), result.text, line: line)
        }
        let mac = #"{"serialNumber":"C02XK1ABJG5H"}"#, phone = #"{"serialNumber":"F2L1"}"#, lost = #"{"serialNumber":"F2L1","message":"Lost"}"#
        try fleet(service, macs: [target(mac: "m-8", name: "LT-0424", serial: "C02XK1ABJG5HX")])
        for tool in ["lock-device", "shut-down-device", "disable-remote-desktop"] { try await refuses(tool, mac, "with the whole serial number C02XK1ABJG5H") }
        try fleet(service, macs: [target(mac: "m-7", name: "LT-0423", serial: "C02XK1ABJG5H"), target(mac: "m-9", name: "LT-0423", serial: "C02XK1ABJG5H")])
        try await refuses("lock-device", mac, "2 devices")
        try fleet(service, macs: [target(mac: "m-7", name: "LT-0423", serial: "C02XK1ABJG5H", managed: false)])
        try await refuses("lock-device", mac, "no longer manages")
        // Lost Mode, and turning it off and on again, are only for a supervised iPhone or iPad.
        try fleet(service, mobiles: [target(mobile: "p-1", name: "Own iPhone", serial: "F2L1", supervised: false)])
        for (tool, input) in [("enable-lost-mode", lost), ("restart-device", phone), ("shut-down-device", phone)] { try await refuses(tool, input, "supervised") }
        try await refuses("disable-remote-desktop", phone, "no Mac")
        try fleet(service, mobiles: [target(mobile: "t-1", name: "Lobby Apple TV", serial: "F2L1", type: "tvOS")])
        for (tool, input) in [("enable-lost-mode", lost), ("lock-device", phone)] { try await refuses(tool, input, "tvOS") }
        XCTAssertTrue(sent(service).isEmpty)
        XCTAssertTrue(service.privateFiles.isEmpty)
        checkCommands(service)
        let before = service.requests.count
        for (tool, input) in [("lock-device", "{}"), ("lock-device", #"{"serialNumber":""}"#), ("lock-device", #"{"serialNumber":"C02*"}"#), ("lock-device", #"{"serialNumber":"C02","message":"a\nb"}"#),
                              ("enable-lost-mode", phone), ("action-status", #"{"serialNumber":"C02\"||id==1"}"#)] {
            let result = try await callTool(adapter, tool, input, on: service, in: connection)
            XCTAssertTrue(result.isError, "\(tool) \(input)")
        }
        XCTAssertEqual(service.requests.count, before)
    }

    func testActionStatusSaysWhatBecameOfEachCommand() async throws {
        let (adapter, connection) = try containment(), service = FakeService()
        try fleet(service, macs: [target(mac: "m-7", name: "LT-0423", serial: "C02XK1ABJG5H")])
        func command(_ type: String, _ state: String, sent: String, done: String? = nil, error: String? = nil) -> [String: Any] {
            var command: [String: Any] = ["uuid": type, "commandType": type, "commandState": state, "dateSent": sent, "client": ["managementId": "m-7", "clientType": "COMPUTER"]]
            command["dateCompleted"] = done
            command["commandError"] = error.map { ["errorCode": 12021, "errorEnglishDescription": $0] }
            return command
        }
        try answer(service, "/v2/mdm/commands", ["totalCount": 4, "results": [
            command("DEVICE_LOCK", "PENDING", sent: "2026-12-15T09:00:00.133Z"), command("RESTART_DEVICE", "NOT_NOW", sent: "2026-12-15T08:30:00.133Z"),
            command("SHUT_DOWN_DEVICE", "ERROR", sent: "2026-12-15T08:00:00.133Z", done: "2026-12-15T08:00:05.1Z", error: "Not\nallowed"),
            command("DISABLE_REMOTE_DESKTOP", "ACKNOWLEDGED", sent: "2026-12-15T07:00:00.133Z", done: "2026-12-15T07:00:05.1Z")]])
        let result = try await callTool(adapter, "action-status", #"{"serialNumber":"C02XK1ABJG5H"}"#, on: service, in: connection)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertTrue(result.text.contains("\n- DEVICE_LOCK: waiting for the device, sent 2026-12-15 09:00:00\n- RESTART_DEVICE: put off by the device"), result.text)
        XCTAssertTrue(result.text.contains("\n- SHUT_DOWN_DEVICE: failed (Not allowed), sent 2026-12-15 08:00:00, answered 2026-12-15 08:00:05"), result.text)
        XCTAssertTrue(result.text.contains("\n- DISABLE_REMOTE_DESKTOP: done, sent 2026-12-15 07:00:00"), result.text)
        XCTAssertEqual(queryItems(service.requests.last)["filter"], #"clientManagementId=="m-7""#)
        XCTAssertEqual(queryItems(service.requests.last)["sort"], "dateSent:desc")
        checkRequests(service)
    }

    /// The commands are never tried: what the client may send is read from what its token carries.
    func testContainmentsCheckAccessSendsNoCommandAndNamesThoseItMayNotSend() async throws {
        let (adapter, connection) = try containment(), service = FakeService()
        try fleet(service)
        try answer(service, "/v2/mdm/commands", ["totalCount": 0, "results": [[String: Any]]()])
        let reads = ["Read Computers", "Read Mobile Devices", "View MDM command information in Jamf Pro API"]
        try answer(service, "/v1/auth", ["account": ["privilegesBySite": ["-1": reads + ["Send Computer Remote Lock Command", "Send Computer Remote Wipe Command"]]]])
        let result = try await callTool(adapter, "check-access", "{}", on: service, in: connection)
        XCTAssertTrue(result.text.contains("✓ Commands (View MDM command information in Jamf Pro API)"), result.text)
        XCTAssertTrue(result.text.contains("✓ Send Computer Remote Lock Command"), result.text)
        XCTAssertTrue(result.text.contains("✗ Send Mobile Device Lost Mode Command"), result.text)
        XCTAssertTrue(result.text.contains("also holds Send Computer Remote Wipe Command, which these tools never use"), result.text)
        XCTAssertTrue(sent(service).isEmpty)
        checkRequests(service)

        service.answers["/api/v2/mdm/commands"] = (403, #"{"httpStatus":403,"errors":[]}"#)
        let missing = try await callTool(adapter, "check-access", "{}", on: service, in: connection)
        XCTAssertTrue(missing.text.contains("add View MDM command information in Jamf Pro API"), missing.text)
    }

    func testTheContractRefusesWhatJamfProDoesNotDocument() throws {
        func request(_ path: String) -> URLRequest { URLRequest(url: URL(string: "https://kestrel.jamfcloud.com/api" + path)!) }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("/v4/computers-inventory?page=0&page-size=100&section=GENERAL&section=SECURITY")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v4/computers-inventory?pageSize=100")), "Jamf Pro calls it page-size")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v4/computers-inventory?section=FILEVAULT")), "No such section")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v1/computers-inventory")), "Not the version Pion documents")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v2/mobile-devices/detail?search=F2L1")), "No such parameter")
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("/v2/mobile-devices/detail?sort=mobileDeviceId:asc")))
        func command(_ data: [String: Any]) throws -> URLRequest {
            var command = request("/v2/mdm/commands")
            command.httpMethod = "POST"
            command.httpBody = try JSONSerialization.data(withJSONObject: ["clientData": [["managementId": "m-1"]], "commandData": data])
            return command
        }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(command(["commandType": "DEVICE_LOCK", "pin": "012345"])))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(command(["commandType": "DEVICE_LOCK", "pin": "1234"])), "A PIN is six digits")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(command(["commandType": "SHUT_DOWN_DEVICE", "message": "x"])), "It takes no message")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(command(["commandType": "ERASE_DEVICE"])), "Pion never erases")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v4/computers-inventory?sort=mobileDeviceId:asc")), "Macs sort by id")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v4/computers-inventory?sort=id:up")), "Only asc or desc")
        // An answer naming a field the reference does not, such as v1's lastContactTime, or a value outside its enum, is refused.
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/v4/computers-inventory", ["results": [["general": ["lastContactTime": "2026-12-01T00:00:00Z"]]]]))
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/v4/computers-inventory", ["results": [["operatingSystem": ["fileVault2Status": "ON"]]]]))
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/v2/mobile-devices/detail", ["results": [["general": ["displayName": "x"]]]]), "deviceType is required")
    }

    func testTemporaryCredentialsAreTheClientsOwnShortToken() async throws {
        let service = FakeService()
        let result = try await callTool(Jamf.auditAdapter, "temporary-credentials", "{}", on: service, in: jamf)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(service.accessTokenRequests, 1)
        XCTAssertTrue(service.requests.isEmpty)
    }
}
