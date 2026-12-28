// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
@testable import PionCore
import XCTest

/// The coverage here is explicit: EC2 DescribeInstances, Config ListDiscoveredResources/BatchGetResourceConfig,
/// Cloud Asset assets.list and Resource Graph Resources. Other adapter operations still need contract coverage.
final class CloudAPIContractTests: XCTestCase {
    private let aws = try! AWS.preset.makeConnection(name: "AWS", values: [
        "startURL": "https://example.awsapps.com/start", "role": "SecurityAudit", "region": "eu-west-1"])
    private let google = try! GoogleCloud.preset.makeConnection(name: "Google", values: [
        "level": "projects", "id": "example-prod", "clientID": "1234.apps.googleusercontent.com"])
    private let azure = try! Azure.preset.makeConnection(name: "Azure", values: [
        "tenant": "11111111-1111-1111-1111-111111111111", "subscription": "22222222-2222-2222-2222-222222222222",
        "clientID": "33333333-3333-3333-3333-333333333333"])

    func testEC2RequestsAndDecodedNetworkAddressesMatchTheSDKModel() async throws {
        let model = try ProviderContract("ec2"), service = FakeService()
        // SDK field names, not wire XML: the official model supplies every serialized element name.
        service.answers["action:DescribeInstances"] = (200, try model.awsResponse("DescribeInstances", [
            "Reservations": [["Instances": [[
                "InstanceId": "i-0abc1234def567890", "PrivateDnsName": "web.internal", "PublicDnsName": "web.example.com",
                "State": ["Code": 16, "Name": "running"],
                "NetworkInterfaces": [["NetworkInterfaceId": "eni-0123456789abcdef0", "PrivateIpAddresses": [
                    ["PrivateIpAddress": "10.0.0.5", "Primary": true], ["PrivateIpAddress": "10.0.0.6", "Primary": false]],
                    "Ipv6Addresses": [["Ipv6Address": "2001:db8::5"]]]],
            ]]]], "NextToken": "next-page",
        ]))
        for input in [#"{"limit":20,"nextToken":"previous"}"#, #"{"ip":"203.0.113.5"}"#,
                      #"{"instanceId":"i-0abc1234def567890"}"#] {
            let result = try await callTool(AWS.adapter, "ec2-instances", input, on: service, in: aws)
            XCTAssertFalse(result.isError, result.text)
            try model.validateAWSRequest(XCTUnwrap(service.requests.last), operation: "DescribeInstances")
            let item = try XCTUnwrap((result.structured?["instances"] as? [[String: Any]])?.first)
            XCTAssertEqual(item["publicDNS"] as? String, "web.example.com")
            let nic = try XCTUnwrap((item["networkInterfaces"] as? [[String: Any]])?.first)
            XCTAssertEqual(nic["privateIPs"] as? [String], ["10.0.0.5", "10.0.0.6"])
            XCTAssertEqual(nic["ipv6"] as? [String], ["2001:db8::5"])
        }
        var wrongCase = try XCTUnwrap(service.requests.first)
        var components = try XCTUnwrap(URLComponents(url: wrongCase.url!, resolvingAgainstBaseURL: false))
        components.queryItems = components.queryItems?.map { $0.name == "MaxResults" ? URLQueryItem(name: "maxResults", value: $0.value) : $0 }
        wrongCase.url = components.url
        XCTAssertThrowsError(try model.validateAWSRequest(wrongCase, operation: "DescribeInstances"))
    }

    func testConfigRequestsAndResponsesMatchTheSDKModels() async throws {
        let model = try ProviderContract("config"), service = FakeService()
        service.answers["StarlingDoveService.ListDiscoveredResources"] = (200, try model.awsResponse("ListDiscoveredResources", [
            "resourceIdentifiers": [["resourceType": "AWS::RDS::DBInstance", "resourceId": "db-1", "resourceName": "orders"]],
            "nextToken": "next-page",
        ]))
        service.answers["StarlingDoveService.BatchGetResourceConfig"] = (200, try model.awsResponse("BatchGetResourceConfig", [
            "baseConfigurationItems": [["resourceType": "AWS::RDS::DBInstance", "resourceId": "db-1",
                "accountId": "111111111111", "awsRegion": "eu-west-1", "configurationItemCaptureTime": 1_796_256_000,
                "configuration": #"{"endpoint":{"address":"orders.internal","port":5432}}"#]],
            "unprocessedResourceKeys": [],
        ]))
        let result = try await callTool(AWS.adapter, "find-resources", #"{"resourceType":"AWS::RDS::DBInstance","resourceName":"orders","nextToken":"previous","limit":10}"#, on: service, in: aws)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(service.requests.count, 2)
        try model.validateAWSRequest(service.requests[0], operation: "ListDiscoveredResources")
        try model.validateAWSRequest(service.requests[1], operation: "BatchGetResourceConfig")
        let item = try XCTUnwrap((result.structured?["resources"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["configurationItemCaptureTime"] as? Int, 1_796_256_000)
        let config = try XCTUnwrap(item["configuration"] as? [String: Any])
        XCTAssertEqual((config["endpoint"] as? [String: Any])?["address"] as? String, "orders.internal")
    }

    func testConfigAcceptsAnEmptyResponseWithItsOptionalListOmitted() async throws {
        let model = try ProviderContract("config"), service = FakeService()
        service.answers["StarlingDoveService.ListDiscoveredResources"] = (200, try model.awsResponse("ListDiscoveredResources", [:]))
        let result = try await callTool(AWS.adapter, "find-resources", #"{"resourceType":"AWS::EC2::Instance"}"#, on: service, in: aws)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual((result.structured?["identifiers"] as? [Any])?.count, 0)
        XCTAssertEqual(service.requests.count, 1)
    }

    func testConfigTreatsAnOmittedOptionalConfigurationListAsMissingDetails() async throws {
        let model = try ProviderContract("config"), service = FakeService()
        service.answers["StarlingDoveService.ListDiscoveredResources"] = (200, try model.awsResponse("ListDiscoveredResources", [
            "resourceIdentifiers": [["resourceType": "AWS::EC2::Instance", "resourceId": "i-0abc1234def567890"]],
        ]))
        service.answers["StarlingDoveService.BatchGetResourceConfig"] = (200, try model.awsResponse("BatchGetResourceConfig", [:]))
        let result = try await callTool(AWS.adapter, "find-resources", #"{"resourceType":"AWS::EC2::Instance"}"#, on: service, in: aws)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(result.structured?["missingConfiguration"] as? [String], ["i-0abc1234def567890"])
        XCTAssertNil(result.structured?["configurationError"], "An optional list omitted by the provider is not malformed data.")
        XCTAssertEqual(result.structured?["complete"] as? Bool, false)
    }

    func testGoogleMethodParametersScopesAndResponseMatchDiscoveryDocument() async throws {
        let model = try ProviderContract("cloudasset"), service = FakeService()
        let response: [String: Any] = ["readTime": "2026-12-03T00:00:00Z", "nextPageToken": "next-page", "assets": [[
            "name": "//compute.googleapis.com/projects/example-prod/zones/europe-west2-a/instances/web",
            "assetType": "compute.googleapis.com/Instance", "resource": ["version": "v1", "location": "europe-west2-a", "data": [
                "networkInterfaces": [["networkIP": "10.0.0.5", "accessConfigs": [["natIP": "203.0.113.5"]]]],
            ]],
        ]]]
        try model.validateGoogleResponse(response)
        service.answers["/v1/projects/example-prod/assets"] = (200, AWSTests.body(response))
        let result = try await callTool(GoogleCloud.adapter, "find-resources", #"{"assetTypes":["compute.googleapis.com/Instance"],"pageSize":10,"pageToken":"previous"}"#, on: service, in: google)
        XCTAssertFalse(result.isError, result.text)
        try model.validateGoogleRequest(XCTUnwrap(service.requests.first))
        let scopes = (model.document["method"] as! [String: Any])["scopes"] as! [String]
        XCTAssertTrue(scopes.contains(GoogleCloud.assetsScope), "The actual OAuth scope must be accepted by assets.list.")
        let item = try XCTUnwrap((result.structured?["resources"] as? [[String: Any]])?.first)
        let data = try XCTUnwrap((item["resource"] as? [String: Any])?["data"] as? [String: Any])
        XCTAssertEqual((data["networkInterfaces"] as? [[String: Any]])?.first?["networkIP"] as? String, "10.0.0.5")
    }

    func testGoogleAcceptsAnEmptyResponseWithOptionalAssetsOmitted() async throws {
        let model = try ProviderContract("cloudasset"), service = FakeService()
        try model.validateGoogleResponse([:])
        service.answers["/v1/projects/example-prod/assets"] = (200, "{}")
        let result = try await callTool(GoogleCloud.adapter, "find-resources", #"{"assetTypes":["compute.googleapis.com/Instance"],"pageSize":10}"#, on: service, in: google)
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual((result.structured?["resources"] as? [Any])?.count, 0)
    }

    func testAzureRequestAndResponseMatchTheOpenAPIVersionInUse() async throws {
        let model = try ProviderContract("resourcegraph"), service = FakeService()
        let response: [String: Any] = ["totalRecords": 2, "count": 1, "resultTruncated": "true", "$skipToken": "next-page", "data": [
            "columns": [["name": "id", "type": "string"], ["name": "properties", "type": "object"]],
            "rows": [["vm-1", ["fqdn": "web.example.com"]]],
        ]]
        try model.validateAzureResponse(response)
        service.answers["/providers/Microsoft.ResourceGraph/resources"] = (200, AWSTests.body(response))
        let result = try await callTool(Azure.adapter, "resource-graph", #"{"query":"Resources | project id, properties | order by id asc","pageSize":10,"pageToken":"previous"}"#, on: service, in: azure)
        XCTAssertFalse(result.isError, result.text)
        try model.validateAzureRequest(XCTUnwrap(service.requests.first))
        XCTAssertEqual(result.structured?["nextPageToken"] as? String, "next-page")
        let row = try XCTUnwrap((result.structured?["rows"] as? [[String: Any]])?.first)
        XCTAssertEqual((row["properties"] as? [String: Any])?["fqdn"] as? String, "web.example.com")
    }

    func testContractChecksRejectBrokenFixturesAndMutatedRequests() async throws {
        let awsModel = try ProviderContract("config")
        XCTAssertThrowsError(try awsModel.awsResponse("ListDiscoveredResources", ["resourceIdentifiers": "wrong type"]))
        XCTAssertThrowsError(try awsModel.awsResponse("ListDiscoveredResources", ["unknownProperty": true]))
        let googleModel = try ProviderContract("cloudasset")
        XCTAssertThrowsError(try googleModel.validateGoogleResponse(["assets": "wrong type"]))
        let azureModel = try ProviderContract("resourcegraph")
        XCTAssertThrowsError(try azureModel.validateAzureResponse(["totalRecords": 0, "data": [:]]), "count and resultTruncated are required upstream.")
        XCTAssertThrowsError(try azureModel.validateAzureResponse(["totalRecords": 0, "count": 0, "resultTruncated": true, "data": [:]]))

        let service = FakeService()
        service.answers["StarlingDoveService.ListDiscoveredResources"] = (200, try awsModel.awsResponse("ListDiscoveredResources", ["resourceIdentifiers": []]))
        _ = try await callTool(AWS.adapter, "find-resources", #"{"resourceType":"AWS::EC2::Instance"}"#, on: service, in: aws)
        var request = try XCTUnwrap(service.requests.first)
        XCTAssertNoThrow(try awsModel.validateAWSRequest(request, operation: "ListDiscoveredResources"))
        var body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        body["limit"] = 101
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        XCTAssertThrowsError(try awsModel.validateAWSRequest(request, operation: "ListDiscoveredResources"))
        body["limit"] = 10; body["resourceType"] = "AWS::Invented::Resource"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        XCTAssertThrowsError(try awsModel.validateAWSRequest(request, operation: "ListDiscoveredResources"))
        body["resourceType"] = "AWS::EC2::Instance"; body["misspelledParameter"] = true
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        XCTAssertThrowsError(try awsModel.validateAWSRequest(request, operation: "ListDiscoveredResources"))
    }
}
