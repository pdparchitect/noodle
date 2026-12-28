// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity
import XCTest

final class DiagnosticScrubberTests: XCTestCase {
    private let token = "rS1bLZ7nT2kD0vY8wQ9mH4eX6pJ3"
    private let requestID = "126aa281-5d6c-42f2-8fcf-ae843ee8d340"

    func testMasksTheTokenInPlaceAndKeepsTheRequestID() {
        XCTAssertEqual(DiagnosticScrubber.text("requestId=\(requestID). Failed with \(token)."),
                       "requestId=\(requestID). Failed with [redacted].")
        XCTAssertEqual(DiagnosticScrubber.text("Authorization: Bearer short"), "Authorization: Bearer [redacted]")
    }

    func testScrubsNestedJSONAndKeepsValidatedDiagnosticIDs() throws {
        let traceID = "92873a5ef6b9654f0cb91f986cc7899e"
        let raw = Data(#"{"requestId":"\#(traceID)","result":[{"access_token":"\#(requestID)","password":"short","message":"failed with \#(token)","status":403}]}"#.utf8)
        let clean = try XCTUnwrap(DiagnosticScrubber.json(raw))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: clean) as? [String: Any])
        XCTAssertEqual(object["requestId"] as? String, traceID)
        let result = try XCTUnwrap((object["result"] as? [[String: Any]])?.first)
        XCTAssertEqual(result["access_token"] as? String, "[redacted]")
        XCTAssertEqual(result["password"] as? String, "[redacted]")
        XCTAssertEqual(result["message"] as? String, "failed with [redacted]")
        XCTAssertEqual(result["status"] as? Int, 403)

        let message: ProductLog.Message = "provider failure \(scrubbedJSON: raw)"
        XCTAssertTrue(message.line.contains(traceID))
        XCTAssertFalse(message.line.contains(token))
        XCTAssertFalse(message.line.contains("short"))
    }

    func testOmitsMalformedAndOversizedJSON() {
        XCTAssertNil(DiagnosticScrubber.json(Data(#"{"password":"secret""#.utf8)))
        XCTAssertNil(DiagnosticScrubber.json(Data(repeating: 65, count: 32 * 1024 + 1)))
    }
}
