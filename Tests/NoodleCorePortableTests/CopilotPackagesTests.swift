// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if !os(Windows)
import Foundation
@testable import NoodleCore
import XCTest

final class CopilotPackagesTests: XCTestCase {
    private var root: URL!
    private var cache: URL { CopilotLaunch.cacheHome(root: root) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("copilot-packages-\(UUID())").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    @discardableResult private func unpack(_ version: String) throws -> URL {
        let folder = cache.appendingPathComponent("pkg/darwin-arm64/\(version)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("index.js"))
        return folder
    }

    private var unpacked: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: cache.appendingPathComponent("pkg/darwin-arm64").path)) ?? []).sorted()
    }

    /// The first bot to start removes old versions, by number and not by name: the newest two stay, and what is not a
    /// finished version is left to Copilot.
    func testAStartWithNoOtherBotRemovesOldVersions() throws {
        for version in ["1.0.9", "1.0.10", "1.0.11", ".extracting-1.0.12-1-1-1", "notes"] { try unpack(version) }
        let held = try CopilotPackages.prepare(cacheHome: cache) { try unpack("1.0.12") }
        defer { close(held.lock) }
        XCTAssertEqual(held.folder.lastPathComponent, "1.0.12")
        XCTAssertEqual(unpacked, [".extracting-1.0.12-1-1-1", "1.0.11", "1.0.12", "notes"])
    }

    /// The person's own Copilot may be older than the copies Noodle installed: its package stays.
    func testTheVersionInUseStaysHoweverOld() throws {
        for version in ["1.0.8", "1.0.10", "1.0.11"] { try unpack(version) }
        let held = try CopilotPackages.prepare(cacheHome: cache) { try unpack("1.0.9") }
        defer { close(held.lock) }
        XCTAssertEqual(unpacked, ["1.0.10", "1.0.11", "1.0.9"])
    }

    /// A running bot may be on any version, and loads parts of it as it goes, so nothing is removed until all ended.
    func testNothingIsRemovedWhileABotRuns() throws {
        for version in ["1.0.9", "1.0.10", "1.0.11"] { try unpack(version) }
        let running = try CopilotPackages.hold(cacheHome: cache)
        let second = try CopilotPackages.prepare(cacheHome: cache) { try unpack("1.0.12") }
        XCTAssertEqual(unpacked, ["1.0.10", "1.0.11", "1.0.12", "1.0.9"])
        close(second.lock)
        let third = try CopilotPackages.prepare(cacheHome: cache) { try unpack("1.0.12") }
        XCTAssertEqual(unpacked.count, 4, "The first bot still runs")
        close(third.lock)
        close(running)
        close(try CopilotPackages.prepare(cacheHome: cache) { try unpack("1.0.12") }.lock)
        XCTAssertEqual(unpacked, ["1.0.11", "1.0.12"])
    }

    /// A start that fails lets go of the lock, or no later one would remove anything.
    func testAFailedStartLetsGo() throws {
        struct Failure: Error {}
        for version in ["1.0.9", "1.0.10", "1.0.11"] { try unpack(version) }
        XCTAssertThrowsError(try CopilotPackages.prepare(cacheHome: cache) { throw Failure() })
        XCTAssertEqual(unpacked.count, 3)
        close(try CopilotPackages.prepare(cacheHome: cache) { try unpack("1.0.11") }.lock)
        XCTAssertEqual(unpacked, ["1.0.10", "1.0.11"])
    }

    /// A link where a version should be is not followed or removed.
    func testALinkIsLeftAlone() throws {
        for version in ["1.0.10", "1.0.11"] { try unpack(version) }
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: cache.appendingPathComponent("pkg/darwin-arm64/1.0.9"), withDestinationURL: elsewhere)
        close(try CopilotPackages.prepare(cacheHome: cache) { try unpack("1.0.11") }.lock)
        XCTAssertEqual(unpacked, ["1.0.10", "1.0.11", "1.0.9"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: elsewhere.path))
    }
}
#endif
