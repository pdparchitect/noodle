// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BuildInformation
import Foundation
import XCTest

final class BuildInformationTests: XCTestCase {
    func testOnlyStandaloneQueriesSkipTheCommand() {
        XCTAssertTrue(NoodleBuild.requestsVersion(["version"]))
        XCTAssertTrue(NoodleBuild.requestsVersion(["--version"]))
        XCTAssertFalse(NoodleBuild.requestsVersion(["remove", "version"]))
        XCTAssertFalse(NoodleBuild.requestsVersion(["run", "--version"]))
        XCTAssertFalse(NoodleBuild.requestsVersion([]))
    }

    func testProductVersionsAndBuild() throws {
        #if NOODLE_RELEASE_STAMP
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for (product, name) in [(NoodleBuild.server, "Server"), (.computer, "Computer"), (.browser, "Browser"), (.terminal, "Terminal")] {
            let version = try String(contentsOf: root.appendingPathComponent("\(name)/VERSION"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertEqual(product.version, version)
            XCTAssertTrue(product.description.contains("Noodle \(name) \(version)"))
            XCTAssertTrue(product.description.contains("release, commit "))
            XCTAssertTrue(product.description.contains("built "))
            XCTAssertTrue(product.description.contains("tree "))
        }
        #else
        for product in [NoodleBuild.server, .computer, .browser, .terminal, .messenger] {
            XCTAssertTrue(product.description.contains("development"))
            XCTAssertFalse(product.description.contains("release"))
        }
        #endif
    }

    func testStartupKeepsPathsOnTwoLines() {
        let path = URL(fileURLWithPath: "/tmp/data\nextra")
        let log = NoodleBuild.server.startup("noodled", configuration: path, data: path, socket: path, capabilities: "sandbox enabled")
        XCTAssertEqual(log.split(separator: "\n").count, 2)
        for field in ["Noodle Server", "kernel", "CPUs", "RAM", "account", "config", "data", "socket", "sandbox enabled"] {
            XCTAssertTrue(log.contains(field), field)
        }
    }
}
