// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CommandOutput
import Foundation
import XCTest

final class CommandOutputTests: XCTestCase {
    private struct Person: Encodable { var name: String; var joined: Date }

    func testADocumentIsAnObjectWithItsVersionAndISODates() throws {
        let text = try CommandOutput.document(["people": [["name": "Ada", "joined": Date(timeIntervalSince1970: 0)]]])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 1)
        XCTAssertEqual(((object["people"] as? [[String: Any]])?.first?["joined"]) as? String, "1970-01-01T00:00:00Z")
        let encoded = try CommandOutput.document(Person(name: "Ada", joined: Date(timeIntervalSince1970: 0)))
        XCTAssertTrue(encoded.contains(#""joined" : "1970-01-01T00:00:00Z""#), encoded)
        XCTAssertTrue(encoded.contains(#""version" : 1"#), encoded)
    }

    func testAFailureSaysWhatAndACodeWithTheStatusThatGoesWithIt() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(CommandOutput.error("No.", code: .notRunning).utf8)) as? [String: Any])
        XCTAssertEqual(object["error"] as? String, "No.")
        XCTAssertEqual(object["code"] as? String, "not-running")
        XCTAssertEqual(CommandOutput.Code.notRunning.status, 69)
        XCTAssertEqual(CommandOutput.Code.invalid.status, 64)
        XCTAssertEqual(CommandOutput.Code.refused.status, 1)
    }

    func testRefusalsAreCodedByWhatTheySay() {
        XCTAssertEqual(CommandOutput.Code(refusal: "There is nobody called Zed on Home."), .notFound)
        XCTAssertEqual(CommandOutput.Code(refusal: "That user is no longer on this Hub."), .notFound)
        XCTAssertEqual(CommandOutput.Code(refusal: "Only the Hub itself makes admins."), .notAllowed)
        XCTAssertEqual(CommandOutput.Code(refusal: "Extended access is not allowed on this Hub."), .notAllowed)
        XCTAssertEqual(CommandOutput.Code(refusal: "Bea is on Home already, with other settings."), .refused)
        XCTAssertEqual(CommandOutput.Code(refusal: "Use ncomputerctl remove <name>."), .invalid)
        XCTAssertEqual(CommandOutput.Code(refusal: "ncomputerctl has no command go."), .invalid)
    }

    func testJSONIsTakenFromWhereverItIs() {
        var arguments = ["user", "--json", "list"]
        XCTAssertTrue(CommandOutput.json(&arguments))
        XCTAssertEqual(arguments, ["user", "list"])
        XCTAssertFalse(CommandOutput.json(&arguments))
    }
}
