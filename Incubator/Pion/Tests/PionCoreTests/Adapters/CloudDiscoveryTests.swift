// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

final class CloudDiscoveryTests: XCTestCase {
    private let aws = try! AWS.preset.makeConnection(name: "AWS", values: [
        "startURL": "https://example.awsapps.com/start", "role": "SecurityAudit", "region": "eu-west-1"])
    private let google = try! GoogleCloud.preset.makeConnection(name: "Google", values: [
        "level": "projects", "id": "example-prod", "clientID": "1234.apps.googleusercontent.com"])
    private let azure = try! Azure.preset.makeConnection(name: "Azure", values: [
        "tenant": "11111111-1111-1111-1111-111111111111", "subscription": "22222222-2222-2222-2222-222222222222",
        "clientID": "33333333-3333-3333-3333-333333333333"])

    func testEC2InventoryListsWithoutAKnownTargetAndResumesWithAllNetworkAddresses() async throws {
        let service = FakeService()
        service.answers["action:DescribeInstances"] = (200, """
        <DescribeInstancesResponse><reservationSet><item><instancesSet><item>
        <instanceId>i-0abc1234def567890</instanceId><privateDnsName>web.internal</privateDnsName><dnsName>web.example.com</dnsName>
        <networkInterfaceSet><item><networkInterfaceId>eni-1</networkInterfaceId><subnetId>subnet-1</subnetId>
        <privateIpAddressesSet><item><privateIpAddress>10.0.0.9</privateIpAddress></item><item><privateIpAddress>10.0.0.10</privateIpAddress></item></privateIpAddressesSet>
        <ipv6AddressesSet><item><ipv6Address>2001:db8::9</ipv6Address></item></ipv6AddressesSet></item></networkInterfaceSet>
        </item></instancesSet></item></reservationSet><nextToken>continue</nextToken></DescribeInstancesResponse>
        """)
        let result = try await callTool(AWS.adapter, "ec2-instances", #"{"nextToken":"previous","limit":20}"#, on: service, in: aws)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(queryItems(service.requests.first)["NextToken"], "previous")
        XCTAssertEqual(queryItems(service.requests.first)["MaxResults"], "20")
        XCTAssertEqual(result.structured?["nextPageToken"] as? String, "continue")
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
        let item = try XCTUnwrap((result.structured?["instances"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["privateDNS"] as? String, "web.internal")
        XCTAssertEqual(item["publicDNS"] as? String, "web.example.com")
        let nic = try XCTUnwrap((item["networkInterfaces"] as? [[String: Any]])?.first)
        XCTAssertEqual(nic["privateIPs"] as? [String], ["10.0.0.9", "10.0.0.10"])
        XCTAssertEqual(nic["ipv6"] as? [String], ["2001:db8::9"])
    }

    func testAWSInventoryKeepsGenericConfigurationAndReportsMissingDetails() async throws {
        let service = FakeService()
        service.answers["StarlingDoveService.ListDiscoveredResources"] = (200, #"{"resourceIdentifiers":[{"resourceType":"AWS::RDS::DBInstance","resourceId":"db-1"},{"resourceType":"AWS::RDS::DBInstance","resourceId":"db-2"}],"nextToken":"more"}"#)
        service.answers["StarlingDoveService.BatchGetResourceConfig"] = (200, #"{"baseConfigurationItems":[{"resourceType":"AWS::RDS::DBInstance","resourceId":"db-1","configuration":"{\"endpoint\":{\"address\":\"db.internal\",\"port\":5432},\"storageEncrypted\":true}"}],"unprocessedResourceKeys":[{"resourceType":"AWS::RDS::DBInstance","resourceId":"db-2"}]}"#)
        let result = try await callTool(AWS.adapter, "find-resources", #"{"resourceType":"AWS::RDS::DBInstance","nextToken":"prior"}"#, on: service, in: aws)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(result.structured?["nextPageToken"] as? String, "more")
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
        let item = try XCTUnwrap((result.structured?["resources"] as? [[String: Any]])?.first)
        let config = try XCTUnwrap(item["configuration"] as? [String: Any])
        XCTAssertEqual((config["endpoint"] as? [String: Any])?["address"] as? String, "db.internal")
        XCTAssertTrue(result.text.contains("AWS Config"), result.text)
        XCTAssertTrue(result.text.contains("db-2"), result.text)
        XCTAssertEqual(service.requests.count, 2)
    }

    func testGoogleInventoryKeepsResourcePropertiesAndCanContinueWithoutSkippingMatches() async throws {
        let service = FakeService()
        service.answers["/v1/projects/example-prod/assets"] = (200, #"{"assets":[{"name":"//compute.googleapis.com/projects/example-prod/zones/europe-west2-a/instances/web","assetType":"compute.googleapis.com/Instance","resource":{"location":"europe-west2-a","data":{"status":"RUNNING","networkInterfaces":[{"networkIP":"10.0.0.9","accessConfigs":[{"natIP":"203.0.113.9"}]}],"labels":{"team":"security"}}}}],"nextPageToken":"next"}"#)
        let result = try await callTool(GoogleCloud.adapter, "find-resources", #"{"assetTypes":["compute.googleapis.com/Instance"],"pageToken":"prior","pageSize":1}"#, on: service, in: google)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(queryItems(service.requests.first)["pageToken"], "prior")
        XCTAssertEqual(queryItems(service.requests.first)["pageSize"], "1")
        XCTAssertEqual(service.requests.count, 1)
        XCTAssertEqual(result.structured?["nextPageToken"] as? String, "next")
        let item = try XCTUnwrap((result.structured?["resources"] as? [[String: Any]])?.first)
        let data = try XCTUnwrap((item["resource"] as? [String: Any])?["data"] as? [String: Any])
        XCTAssertEqual((data["networkInterfaces"] as? [[String: Any]])?.first?["networkIP"] as? String, "10.0.0.9")
        XCTAssertEqual((data["labels"] as? [String: String])?["team"], "security")
    }

    func testAzureQueryCanReturnAResumablePageWithNestedProperties() async throws {
        let service = FakeService()
        service.answers["/providers/Microsoft.ResourceGraph/resources"] = (200, #"{"totalRecords":20,"$skipToken":"next","resultTruncated":"true","data":{"columns":[{"name":"properties"}],"rows":[[{"fqdn":"web.example.com"}]]}}"#)
        let result = try await callTool(Azure.adapter, "resource-graph", #"{"query":"Resources | project id, properties","pageToken":"prior","pageSize":1}"#, on: service, in: azure)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(service.requests.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: service.requests[0].httpBody!) as? [String: Any])
        let options = try XCTUnwrap(body["options"] as? [String: Any])
        XCTAssertEqual(options["$skipToken"] as? String, "prior")
        XCTAssertEqual(options["$top"] as? Int, 1)
        XCTAssertEqual(result.structured?["nextPageToken"] as? String, "next")
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
        let row = try XCTUnwrap((result.structured?["rows"] as? [[String: Any]])?.first)
        XCTAssertEqual((row["properties"] as? [String: Any])?["fqdn"] as? String, "web.example.com")
    }

    func testAWSKeepsDiscoveredIdentifiersWhenConfigurationsAreRefused() async throws {
        let service = FakeService()
        service.answers["StarlingDoveService.ListDiscoveredResources"] = (200, #"{"resourceIdentifiers":[{"resourceType":"AWS::EC2::Instance","resourceId":"i-1"}]}"#)
        service.answers["StarlingDoveService.BatchGetResourceConfig"] = (403, #"{"__type":"AccessDeniedException","message":"denied"}"#)
        let result = try await callTool(AWS.adapter, "find-resources", #"{"resourceType":"AWS::EC2::Instance"}"#, on: service, in: aws)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(result.structured?["missingConfiguration"] as? [String], ["i-1"])
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
        XCTAssertEqual((result.structured?["identifiers"] as? [[String: Any]])?.first?["resourceId"] as? String, "i-1")
        XCTAssertTrue(result.text.contains("config:BatchGetResourceConfig"), result.text)
    }

    func testDiscoveryRejectsInvalidPageSizesBeforeContactingAnyCloud() async throws {
        let service = FakeService()
        for (adapter, tool, input, connection) in [
            (AWS.adapter, "ec2-instances", #"{"limit":0}"#, aws),
            (AWS.adapter, "ec2-instances", #"{"instanceId":"i-0abc1234def567890","nextToken":"page"}"#, aws),
            (AWS.adapter, "find-resources", #"{"resourceType":"AWS::EC2::Instance","limit":101}"#, aws),
            (GoogleCloud.adapter, "find-resources", #"{"assetTypes":["compute.googleapis.com/Instance"],"pageSize":101}"#, google),
            (Azure.adapter, "resource-graph", #"{"query":"Resources","pageSize":0}"#, azure),
        ] {
            let result = try await callTool(adapter, tool, input, on: service, in: connection)
            XCTAssertTrue(result.isError, result.text)
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testGoogleContinuesPastAnEmptyFilteredPageAndKeepsAllNestedProperties() async throws {
        let service = FakeService()
        let path = "/v1/projects/example-prod/assets"
        service.sequences[path] = [
            (200, #"{"assets":[{"name":"unrelated","assetType":"compute.googleapis.com/Instance"}],"nextPageToken":"second"}"#),
            (200, #"{"assets":[{"name":"web","assetType":"compute.googleapis.com/Instance","resource":{"data":{"networkInterfaces":[{"networkIP":"10.0.0.1","ipv6AccessConfigs":[{"externalIpv6":"2001:db8::1"}]}]}},"updateTime":"2026-12-03T00:00:00Z"}]}"#),
        ]
        let first = try await callTool(GoogleCloud.adapter, "find-resources", #"{"assetTypes":["compute.googleapis.com/Instance"],"name":"web","pageSize":1}"#, on: service, in: google)
        XCTAssertEqual(first.structured?["nextPageToken"] as? String, "second")
        XCTAssertEqual(first.structured?["complete"] as? Bool, false)
        let second = try await callTool(GoogleCloud.adapter, "find-resources", #"{"assetTypes":["compute.googleapis.com/Instance"],"name":"web","pageSize":1,"pageToken":"second"}"#, on: service, in: google)
        XCTAssertEqual(second.structured?["complete"] as? Bool, true)
        XCTAssertNil(second.structured?["nextPageToken"])
        XCTAssertEqual(queryItems(service.requests.last)["pageToken"], "second")
        let item = try XCTUnwrap((second.structured?["resources"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["updateTime"] as? String, "2026-12-03T00:00:00Z")
        let data = try XCTUnwrap((item["resource"] as? [String: Any])?["data"] as? [String: Any])
        let nic = try XCTUnwrap((data["networkInterfaces"] as? [[String: Any]])?.first)
        XCTAssertEqual((nic["ipv6AccessConfigs"] as? [[String: Any]])?.first?["externalIpv6"] as? String, "2001:db8::1")
    }

    func testAzureResumesAfterAFullPageWithoutLosingNestedRows() async throws {
        let service = FakeService()
        let rows = (0..<100).map { #"["resource-\#($0)",{"addresses":[{"ip":"10.0.0.\#($0)"}]}]"# }.joined(separator: ",")
        service.sequences["/providers/Microsoft.ResourceGraph/resources"] = [
            (200, #"{"totalRecords":101,"$skipToken":"last","resultTruncated":"true","data":{"columns":[{"name":"id"},{"name":"properties"}],"rows":[\#(rows)]}}"#),
            (200, #"{"totalRecords":101,"data":{"columns":[{"name":"id"},{"name":"properties"}],"rows":[["resource-100",{"addresses":[{"ip":"10.0.0.100"}]}]]}}"#),
        ]
        let first = try await callTool(Azure.adapter, "resource-graph", #"{"query":"Resources | project id, properties | order by id asc","pageSize":100}"#, on: service, in: azure)
        XCTAssertEqual((first.structured?["rows"] as? [[String: Any]])?.count, 100)
        XCTAssertEqual(first.structured?["nextPageToken"] as? String, "last")
        let second = try await callTool(Azure.adapter, "resource-graph", #"{"query":"Resources | project id, properties | order by id asc","pageSize":100,"pageToken":"last"}"#, on: service, in: azure)
        XCTAssertNil(second.structured?["nextPageToken"])
        XCTAssertEqual(second.structured?["complete"] as? Bool, true)
        let row = try XCTUnwrap((second.structured?["rows"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["id"] as? String, "resource-100")
        let properties = try XCTUnwrap(row["properties"] as? [String: Any])
        XCTAssertEqual((properties["addresses"] as? [[String: Any]])?.first?["ip"] as? String, "10.0.0.100")
    }
}
