// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import ProductIdentity
import XCTest

/// A bot's harness starting, being stopped and exiting each leaves a line, which tells a stop Noodle asked for
/// from a harness that ended by itself, and names no more than the bot, its harness and its profile.
final class HarnessLifecycleLogTests: XCTestCase {
    private let bot = UUID().uuidString.lowercased()

    /// Only this test's bot's lines, whatever else is still logging.
    private func capture() -> Lines {
        let lines = Lines(), bot = self.bot
        ProductLog.sink = { if $0.line.contains("bot=\(bot)") { lines.append($0) } }
        addTeardownBlock { ProductLog.sink = nil }
        return lines
    }

    func testTheLogSaysWhenAHarnessStartsIsStoppedAndExits() throws {
        let lines = capture()
        let profile = HarnessProfile(provider: .claudeCode, displayName: "ada@example.com")
        let log = HarnessLifecycleLog(bot: bot, name: "Sonia", harness: .claudeCode)

        log.started(profile: profile, restricted: true, process: 4242)
        log.stopping(.requested)
        log.exited(status: 15, signaled: true, stopped: .requested)

        XCTAssertEqual(lines.all.map(\.level), [.notice, .notice, .notice])
        XCTAssertTrue(lines.all.allSatisfy { $0.subsystem == ProductLog.subsystem(.runtime) && $0.category == .lifecycle })
        XCTAssertEqual(lines.all.map(\.shown), [
            "harness-started bot=\(bot) name=Sonia harness=claude-code profile=\(profile.id.uuidString) profile-name=<private> access=restricted pid=4242",
            "harness-stopping bot=\(bot) name=Sonia harness=claude-code reason=requested",
            "harness-exited bot=\(bot) name=Sonia harness=claude-code signal=15 ended=requested reason=requested",
        ])
        // The profile's name may be anything a person typed, such as their address, so only standard error has it.
        XCTAssertFalse(lines.all.contains { $0.shown.contains("ada@example.com") })
        XCTAssertTrue(lines.all[0].line.contains("profile-name=ada@example.com"))
    }

    func testAHarnessThatEndsByItselfIsAWarning() {
        let lines = capture()
        let log = HarnessLifecycleLog(bot: bot, name: nil, harness: .codex)

        log.started(profile: nil, restricted: false, process: 7)
        log.exited(status: 1, signaled: false, stopped: nil)
        log.exited(status: 0, signaled: false, stopped: .inputClosed)

        XCTAssertEqual(lines.all.map(\.level), [.notice, .warning, .warning])
        XCTAssertEqual(lines.all.map(\.shown), [
            "harness-started bot=\(bot) harness=codex access=extended pid=7",
            "harness-exited bot=\(bot) harness=codex status=1 ended=unexpectedly",
            "harness-exited bot=\(bot) harness=codex status=0 ended=unexpectedly reason=input-closed",
        ])
    }

    func testABotsNameCannotStartALineOfItsOwn() {
        let lines = capture()
        HarnessLifecycleLog(bot: bot, name: "Sonia\nharness-exited bot=other", harness: .codex).stopping(.disconnected)
        XCTAssertEqual(lines.all.map(\.line), ["harness-stopping bot=\(bot) name=Sonia harness-exited bot=other harness=codex reason=connection-closed"])
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [ProductLog.Entry] = []

    var all: [ProductLog.Entry] { lock.withLock { entries } }

    func append(_ entry: ProductLog.Entry) { lock.withLock { entries.append(entry) } }
}
