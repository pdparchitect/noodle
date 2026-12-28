// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import AppletCore

final class WindowTests: XCTestCase {
    func decode(_ text: String) throws -> NoodletWindowOptions { try JSONDecoder().decode(NoodletWindowOptions.self, from: Data(text.utf8)) }
    func testWindowCompatibilityAndInvalidBounds() throws {
        let defaults = try decode("{}")
        XCTAssertEqual(defaults.type, .standard)
        XCTAssertTrue(defaults.resizable)
        XCTAssertFalse(defaults.rememberFrame)
        XCTAssertEqual(defaults.size(), CGSize(width:900,height:620))
        for text in [#"{"type":"unknown"}"#, #"{"background":"unknown"}"#, #"{"width":119}"#, #"{"minWidth":500,"maxWidth":400}"#, #"{"height":700,"maxHeight":500}"#] {
            XCTAssertThrowsError(try decode(text).validate())
        }
        let options = try decode(#"{"type":"floating","background":"translucent","resizable":false,"rememberFrame":true,"width":320,"height":350,"minWidth":260,"maxWidth":480}"#)
        try options.validate()
        XCTAssertEqual(options.size(width:200).width, 260)
        XCTAssertEqual(options.size(width:900).width, 480)
        XCTAssertEqual(try JSONDecoder().decode(NoodletWindowOptions.self, from: JSONEncoder().encode(options)).background, .translucent)
    }
    func testClosingQuitsUnlessTheManifestSaysHide() throws {
        XCTAssertEqual(try decode("{}").close, .quit)
        let hide = try decode(#"{"close":"hide"}"#)
        XCTAssertEqual(hide.close, .hide)
        XCTAssertEqual(try JSONDecoder().decode(NoodletWindowOptions.self, from: JSONEncoder().encode(hide)).close, .hide)
        XCTAssertThrowsError(try decode(#"{"close":"ask"}"#))
    }
    func testTitlebarCanDropTheNativeButtons() throws {
        XCTAssertEqual(try decode("{}").titlebar, .visible)
        XCTAssertEqual(try decode(#"{"titlebar":true}"#).titlebar, .visible)
        XCTAssertEqual(try decode(#"{"titlebar":false}"#).titlebar, .hidden)
        XCTAssertEqual(try decode(#"{"titlebar":"none"}"#).titlebar, .none)
        XCTAssertEqual(try decode(#"{"titlebar":"tall"}"#).titlebar, .tall)
        XCTAssertThrowsError(try decode(#"{"titlebar":"tall","type":"preview"}"#).validate())
        XCTAssertThrowsError(try decode(#"{"titlebar":"unknown"}"#))
        // Options written back out as JSON keep each value in its manifest form.
        for text in [#"{"titlebar":true}"#, #"{"titlebar":false}"#, #"{"titlebar":"tall"}"#, #"{"titlebar":"none"}"#] {
            let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(decode(text))) as! [String: Any]
            let original = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
            XCTAssertEqual(json["titlebar"] as? NSObject, original["titlebar"] as? NSObject, text)
        }
    }
    func testCornerRadiusNeedsTheNoodletsOwnTitlebar() throws {
        XCTAssertNil(try decode("{}").cornerRadius)
        let square = try decode(#"{"titlebar":"none","cornerRadius":0}"#)
        try square.validate()
        XCTAssertEqual(square.cornerRadius, 0)
        try decode(#"{"titlebar":"none","type":"floating","cornerRadius":12.5}"#).validate()
        for text in [#"{"cornerRadius":0}"#, #"{"titlebar":false,"cornerRadius":0}"#,
                     #"{"titlebar":"none","type":"preview","cornerRadius":0}"#,
                     #"{"titlebar":"none","cornerRadius":-1}"#, #"{"titlebar":"none","cornerRadius":101}"#] {
            XCTAssertThrowsError(try decode(text).validate(), text)
        }
    }
}
