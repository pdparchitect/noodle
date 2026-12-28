// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import ProductIdentity
import XCTest

/// Every app logs the same way: under its part's subsystem, in one of a few categories, with detail left out
/// until asked for and private values kept out of what the unified log shows.
final class ProductLogTests: XCTestCase {
    /// Only this test's lines, whatever else is still logging.
    private func capture() -> Entries {
        let entries = Entries(), marker = self.marker
        ProductLog.sink = { if $0.line.hasPrefix(marker) { entries.append($0) } }
        let detail = ProductLog.detail
        addTeardownBlock {
            ProductLog.sink = nil
            ProductLog.detail = detail
        }
        return entries
    }

    private let marker = "test \(UUID()):"

    func testEachPartHasItsOwnSubsystemUnderTheProduct() {
        // A test runner is Noodle, as any process without a product's Bundle ID is.
        XCTAssertEqual(ProductLog.subsystem(.app), "com.pdparchitect.noodle")
        XCTAssertEqual(ProductLog.subsystem(.hub), "com.pdparchitect.noodle.hub")
        XCTAssertEqual(ProductLog.subsystem(.runtime), "com.pdparchitect.noodle.runtime")
        XCTAssertEqual(ProductLog(.computer, .display).subsystem, "com.pdparchitect.noodle.computer")
        let subsystems = ProductLog.Part.allCases.map { ProductLog.subsystem($0) }
        XCTAssertEqual(Set(subsystems).count, subsystems.count)
        XCTAssertTrue(subsystems.allSatisfy { $0.hasPrefix(ProductIdentity.current.identifier) })
    }

    /// Code apps share logs under the app that runs it, as its Bundle ID says.
    func testSharedCodeLogsUnderTheAppRunningIt() {
        XCTAssertEqual(ProductLog.Part.identify("com.pdparchitect.noodle.computer"), .computer)
        XCTAssertEqual(ProductLog.Part.identify("com.pdparchitect.noodle.browser.local"), .browser)
        XCTAssertEqual(ProductLog.Part.identify("com.pdparchitect.noodle.hub.agent-host"), .hub)
        XCTAssertEqual(ProductLog.Part.identify("com.pdparchitect.noodle"), .app)
        XCTAssertEqual(ProductLog.Part.identify("com.pdparchitect.noodle.local"), .app)
        XCTAssertEqual(ProductLog.Part.identify("com.pdparchitect.noodlex.hub"), .app)
        XCTAssertEqual(ProductLog.Part.identify(nil), .app)
        XCTAssertEqual(ProductLog.Part.identify("com.pdparchitect.pion.hub", in: .pion), .hub)
    }

    func testTheCategoriesAreAFixedFew() {
        XCTAssertEqual(ProductLog.Category.allCases.map(\.rawValue),
                       ["lifecycle", "access", "link", "bots", "audit", "notifications", "calls", "noodlets", "tools", "display"])
    }

    func testTheSinkTakesEachLineAndWhatTheLogShowsOfIt() throws {
        let entries = capture()
        let name = "Ada", times = 3, token = "secret-token"
        ProductLog(.hub, .access).warning("\(marker) \(name, privacy: .public) was refused \(times) times with \(token)")
        let entry = try XCTUnwrap(entries.all.first)
        XCTAssertEqual(entries.all.count, 1)
        XCTAssertEqual(entry.subsystem, "com.pdparchitect.noodle.hub")
        XCTAssertEqual(entry.category, .access)
        XCTAssertEqual(entry.level, .warning)
        XCTAssertEqual(entry.line, "\(marker) Ada was refused 3 times with secret-token")
        XCTAssertEqual(entry.shown, "<private> Ada was refused 3 times with <private>")
    }

    func testDetailIsLeftOutUntilTurnedOn() {
        XCTAssertNil(ProcessInfo.processInfo.environment["NOODLE_LOG_DETAIL"], "the test needs detail off by default")
        XCTAssertFalse(ProductLog.detailByDefault)
        let entries = capture()
        ProductLog.detail = false
        let log = ProductLog(.app, .lifecycle)
        var built = false
        func line() -> ProductLog.Message { built = true; return "\(marker) built" }
        log.debug(line())
        log.info(line())
        XCTAssertFalse(built, "A line left out is never put together.")
        log.notice("\(marker) notice")
        log.error("\(marker) error")
        XCTAssertEqual(entries.all.map(\.level), [.notice, .error])

        ProductLog.detail = true
        log.debug("\(marker) debug")
        log.info("\(marker) info")
        XCTAssertEqual(entries.all.map(\.level), [.notice, .error, .debug, .info])
    }
}

private final class Entries: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [ProductLog.Entry] = []

    var all: [ProductLog.Entry] { lock.withLock { entries } }

    func append(_ entry: ProductLog.Entry) { lock.withLock { entries.append(entry) } }
}
