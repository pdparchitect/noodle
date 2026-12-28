// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import XCTest

/// The OpenAPI checks every adapter's contract tests lean on: they must refuse what the provider's document does not
/// allow, or a passing contract test proves nothing.
final class ProviderContractTests: XCTestCase {
    private let contract = ProviderContract(document: [
        "openapi": "3.0.1",
        "servers": [["url": "https://{site}.example.net/rest/api/3"]],
        "paths": [
            "/issue/{key}": ["get": [
                "parameters": [["$ref": "#/components/parameters/fields"], ["name": "key", "in": "path", "required": true, "schema": ["type": "string"]]],
                "responses": ["200": ["content": ["application/json": ["schema": ["$ref": "#/components/schemas/Issue"]]]]],
            ]],
            "/issue/picker": ["get": [
                "parameters": [["name": "query", "in": "query", "required": true, "schema": ["type": "string"]]],
                "responses": ["200": ["content": ["application/json": ["schema": ["type": "object"]]]]],
            ]],
            "/search": ["post": [
                "requestBody": ["required": true, "content": ["application/json": ["schema": [
                    "type": "object", "required": ["jql"], "additionalProperties": false,
                    "properties": ["jql": ["type": "string"], "maxResults": ["type": "integer", "maximum": 100]]]]]],
                "responses": ["default": ["content": ["application/json": ["schema": ["type": "object"]]]]],
            ]],
        ],
        "components": [
            "parameters": ["fields": ["name": "fields", "in": "query", "schema": ["type": "array", "items": ["type": "string", "enum": ["summary", "status"]]]]],
            "schemas": ["Issue": ["type": "object", "required": ["key"], "properties": [
                "key": ["type": "string"], "resolution": ["type": "string", "nullable": true],
                "assignee": ["oneOf": [["type": "string"], ["type": "integer"]]],
            ]]],
        ],
    ])

    private func request(_ method: String, _ path: String, body: [String: Any]? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://kestrel.example.net/rest/api/3" + path)!)
        request.httpMethod = method
        request.httpBody = body.map { try! JSONSerialization.data(withJSONObject: $0) }
        return request
    }

    func testRequestsMatchTheDocumentsOperationsAndParameters() throws {
        try contract.validateOpenAPIRequest(request("GET", "/issue/OPS-12?fields=summary,status"))
        try contract.validateOpenAPIRequest(request("GET", "/issue/picker?query=vpn"))
        try contract.validateOpenAPIRequest(request("POST", "/search", body: ["jql": "project = OPS", "maxResults": 50]))

        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/issues/OPS-12")), "No such path")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("DELETE", "/issue/OPS-12")), "No such method")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/issue/OPS-12?expand=changelog")), "Undeclared parameter")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/issue/OPS-12?fields=priority")), "Outside the enum")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("GET", "/issue/picker")), "Required parameter missing")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("POST", "/search")), "Required body missing")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("POST", "/search", body: ["jql": "x", "max": 5])), "Unknown body field")
        XCTAssertThrowsError(try contract.validateOpenAPIRequest(request("POST", "/search", body: ["jql": "x", "maxResults": 500])), "Above the maximum")
    }

    func testResponsesMustFitTheDocumentedSchema() throws {
        let issue = request("GET", "/issue/OPS-12")
        XCTAssertNoThrow(try contract.openAPIResponse(for: issue, ["key": "OPS-12", "resolution": NSNull(), "assignee": 7]))
        XCTAssertThrowsError(try contract.openAPIResponse(for: issue, ["resolution": "Done"]), "Missing required key")
        XCTAssertNoThrow(try contract.openAPIResponse("GET", "/issue/OPS-12", ["key": "OPS-12"]))
        XCTAssertThrowsError(try contract.openAPIResponse(for: issue, ["key": 12]), "Wrong type")
        XCTAssertThrowsError(try contract.openAPIResponse(for: issue, ["key": "OPS-12", "assignee": true]), "Fits no oneOf choice")
        XCTAssertThrowsError(try contract.openAPIResponse(for: issue, status: 404, ["key": "OPS-12"]), "No 404 documented")
        XCTAssertNoThrow(try contract.openAPIResponse(for: request("POST", "/search"), status: 400, ["errorMessages": []]), "The default answer covers it")
    }
}
