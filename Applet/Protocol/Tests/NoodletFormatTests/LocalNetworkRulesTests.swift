// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodletFormat
import XCTest

/// Pages without the Local Network permission reach the internet, never this machine or its network, however the
/// address is written.
final class LocalNetworkRulesTests: XCTestCase {
    private func blocks(_ url: String) throws -> Bool {
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(NoodletManifest.localNetworkRules.utf8)) as? [[String: [String: String]]])
        return try rules.contains { rule in
            let filter = try NSRegularExpression(pattern: try XCTUnwrap(rule["trigger"]?["url-filter"]))
            return filter.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
        }
    }

    func testThisMachineAndItsNetworkAreBlockedWithOrWithoutAFinalDot() throws {
        for url in ["http://localhost/", "http://localhost./", "http://localhost.:8080/", "http://app.localhost./",
                    "http://printer.local/", "http://printer.local.:631/", "http://127.0.0.1/", "http://192.168.1.1./"] {
            XCTAssertTrue(try blocks(url), url)
        }
        for url in ["https://example.com/", "https://localhost.example.com/", "https://local.example/", "https://localhosts.dev/"] {
            XCTAssertFalse(try blocks(url), url)
            XCTAssertFalse(NoodletManifest.isLocalNetwork(url), url)
        }
        XCTAssertTrue(NoodletManifest.isLocalNetwork("HTTP://LOCALHOST./"), "As the rules have it, in any case")
    }
}
