// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

@testable import BuildInformation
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

    func testOnlyTheEmbeddingApplicationCanSupplyAVersion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("Host.app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        func host(_ id: String, messenger: Bool = false) throws {
            var info = ["CFBundleIdentifier": id, "CFBundleName": "Host", "CFBundleShortVersionString": "27.3"]
            if messenger { info["NoodleApplicationIdentifier"] = id }
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
        }
        let browser = contents.appendingPathComponent("MacOS/noodle-browser")
        let computer = contents.appendingPathComponent("MacOS/noodle-computer")
        let messenger = contents.appendingPathComponent("Helpers/messenger")
        try host("com.apple.dt.Xcode")
        XCTAssertNil(NoodleBuild.application("noodle-computer", at: computer))
        XCTAssertNil(NoodleBuild.application("noodle-browser", at: browser))
        XCTAssertNil(NoodleBuild.application("messenger", at: messenger))
        for suffix in ["", ".local", ".tests"] {
            try host("com.pdparchitect.noodle.computer" + suffix)
            XCTAssertEqual(NoodleBuild.application("noodle-computer", at: computer)?.version, "27.3")
            XCTAssertNil(NoodleBuild.application("noodle-browser", at: browser))
        }
        for suffix in ["", ".local"] {
            try host("com.pdparchitect.noodle.browser" + suffix)
            XCTAssertEqual(NoodleBuild.application("noodle-browser", at: browser)?.version, "27.3")
            XCTAssertNil(NoodleBuild.application("noodle-computer", at: computer))
            XCTAssertNil(NoodleBuild.application("noodle-browser", at: contents.appendingPathComponent("Developer/usr/bin/xctest")))
        }
        #if !os(Windows)
        try FileManager.default.createDirectory(at: browser.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: browser)
        let link = root.appendingPathComponent("shortcut")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: browser)
        XCTAssertEqual(NoodleBuild.application("noodle-browser", at: link)?.version, "27.3")
        #endif
        try host("org.example.instance", messenger: true)
        XCTAssertEqual(NoodleBuild.application("messenger", at: messenger)?.version, "27.3")
        XCTAssertNil(NoodleBuild.application("messenger", at: contents.appendingPathComponent("MacOS/messenger")))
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
