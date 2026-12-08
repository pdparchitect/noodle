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
        let read = try await callTool(Jamf.adapter, "computers", "{}", on: service, in: server)
        XCTAssertFalse(read.isError, read.text)
        XCTAssertEqual(service.requests.first?.url?.absoluteString.hasPrefix("https://jamf.kestrel.example:8443/api/v4/computers-inventory?"), true)
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(XCTUnwrap(service.requests.first)))
        let data = try await Jamf.adapter.tools(for: jamf)
        let tools = try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), ["computers", "computer", "mobile-devices", "check-access", "temporary-credentials"])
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
        let result = try await callTool(Jamf.adapter, "computers", #"{"minimumVersion":"15.6","limit":10}"#, on: service, in: jamf)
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
        let all = try await callTool(Jamf.adapter, "computers", #"{"show":"all"}"#, on: service, in: jamf)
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
        let result = try await callTool(Jamf.adapter, "computer", #"{"serialNumber":"C02XK1ABJG5H"}"#, on: service, in: jamf)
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
        let two = try await callTool(Jamf.adapter, "computer", #"{"name":"Kim's*"}"#, on: service, in: jamf)
        XCTAssertTrue(two.text.hasPrefix("2 Macs match name Kim's*; ask again by serial number"), two.text)
        XCTAssertEqual(queryItems(service.requests.last)["filter"], #"general.name=="Kim's*""#)

        try answer(service, "/v4/computers-inventory", ["totalCount": 0, "results": [[String: Any]]()])
        let none = try await callTool(Jamf.adapter, "computer", #"{"serialNumber":"NOPE"}"#, on: service, in: jamf)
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
        let result = try await callTool(Jamf.adapter, "mobile-devices", #"{"minimumVersion":"18.6"}"#, on: service, in: jamf)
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
        let access = try await callTool(Jamf.adapter, "check-access", "{}", on: service, in: jamf)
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
        let least = try await callTool(Jamf.adapter, "check-access", "{}", on: service, in: jamf)
        XCTAssertTrue(least.text.contains("· The client holds only what the tools read."), least.text)
    }

    func testCheckAccessSaysWhatToChangeForARefusedClientOrAMissingPrivilege() async throws {
        let service = FakeService()
        service.answers["/api/v4/computers-inventory"] = (401, #"{"httpStatus":401,"errors":[]}"#)
        let refused = try await callTool(Jamf.adapter, "check-access", "{}", on: service, in: jamf)
        XCTAssertTrue(refused.text.contains("✗ Macs (Read Computers): Jamf Pro did not accept the API client"), refused.text)
        XCTAssertFalse(refused.text.contains("Mobile devices"), refused.text)

        try answer(service, "/v4/computers-inventory", ["totalCount": 3, "results": [[String: Any]]()])
        service.answers["/api/v2/mobile-devices/detail"] = (403, #"{"httpStatus":403,"errors":[{"code":"INVALID_PRIVILEGE","field":null,"description":"Forbidden","id":"0"}]}"#)
        let missing = try await callTool(Jamf.adapter, "check-access", "{}", on: service, in: jamf)
        XCTAssertTrue(missing.text.contains("✓ Macs (Read Computers): 3 Macs listed"), missing.text)
        XCTAssertTrue(missing.text.contains("✗ Mobile devices (Read Mobile Devices): the API client's role may not read mobile devices: add Read Mobile Devices"), missing.text)
        checkRequests(service)

        let operation = FakeService()
        operation.answers["/api/v4/computers-inventory"] = (403, #"{"httpStatus":403,"errors":[]}"#)
        let forbidden = try await callTool(Jamf.adapter, "computers", "{}", on: operation, in: jamf)
        XCTAssertTrue(forbidden.isError)
        checkRequests(operation)
    }

    func testInputIsCheckedBeforeAnythingIsSent() async throws {
        let service = FakeService()
        for (tool, input) in [("computer", "{}"), ("computer", #"{"serialNumber":"A","name":"B"}"#), ("computer", #"{"serialNumber":"C02\"||id==1"}"#),
                              ("computer", #"{"name":"a\\b"}"#), ("computers", #"{"minimumVersion":"fifteen"}"#), ("computers", #"{"minimumVersion":"15.6.1.2"}"#),
                              ("computers", #"{"show":"everything"}"#), ("computers", #"{"limit":500}"#), ("mobile-devices", #"{"staleDays":0}"#),
                              ("mobile-devices", #"{"limit":"ten"}"#)] {
            let result = try await callTool(Jamf.adapter, tool, input, on: service, in: jamf)
            XCTAssertTrue(result.isError, "\(tool) \(input)")
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testTheContractRefusesWhatJamfProDoesNotDocument() throws {
        func request(_ path: String) -> URLRequest { URLRequest(url: URL(string: "https://kestrel.jamfcloud.com/api" + path)!) }
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("/v4/computers-inventory?page=0&page-size=100&section=GENERAL&section=SECURITY")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v4/computers-inventory?pageSize=100")), "Jamf Pro calls it page-size")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v4/computers-inventory?section=FILEVAULT")), "No such section")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v1/computers-inventory")), "Not the version Pion documents")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v2/mobile-devices/detail?filter=managed==true")), "Pion sends no filter there")
        XCTAssertNoThrow(try contract.validateOpenAPIRequest(request("/v2/mobile-devices/detail?sort=mobileDeviceId:asc")))
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v4/computers-inventory?sort=mobileDeviceId:asc")), "Macs sort by id")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("/v4/computers-inventory?sort=id:up")), "Only asc or desc")
        // An answer naming a field the reference does not, such as v1's lastContactTime, or a value outside its enum, is refused.
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/v4/computers-inventory", ["results": [["general": ["lastContactTime": "2026-12-01T00:00:00Z"]]]]))
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/v4/computers-inventory", ["results": [["operatingSystem": ["fileVault2Status": "ON"]]]]))
        XCTAssertThrowsError(try contract.openAPIResponse("GET", "/v2/mobile-devices/detail", ["results": [["general": ["displayName": "x"]]]]), "deviceType is required")
    }

    func testTemporaryCredentialsAreTheClientsOwnShortToken() async throws {
        let service = FakeService()
        let result = try await callTool(Jamf.adapter, "temporary-credentials", "{}", on: service, in: jamf)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(service.accessTokenRequests, 1)
        XCTAssertTrue(service.requests.isEmpty)
    }
}
