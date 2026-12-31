// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleCore
import XCTest
@testable import Noodle
@testable import NoodleRuntime
@testable import NoodleRuntimeSettings

@MainActor final class AgentActivityTests: XCTestCase {
    /// A tool's page shows a run of the same quiet line, such as a check that found nothing, as one line saying how many
    /// and since when, so they never bury the rest; a line with output under it is never folded.
    func testARunOfTheSameQuietLineShowsAsOneSayingHowManyAndSinceWhen() {
        let log = ActivityLog(), start = Date(timeIntervalSince1970: 1_800_000_000)
        log.record(.init(title: "Found 1 new alert; woke Lead"), at: start)
        for round in 1...3 { log.record(.init(title: "Checked for alerts: nothing new"), at: start.addingTimeInterval(300 * Double(round))) }
        log.record(.init(title: "Could not check for alerts", detail: "HTTP 500"), at: start.addingTimeInterval(1_200))
        log.record(.init(title: "Could not check for alerts", detail: "HTTP 500"), at: start.addingTimeInterval(1_500))
        log.record(.init(title: "Checked for alerts: nothing new"), at: start.addingTimeInterval(1_800))
        let shown = ActivityEntry.collapsingRepeats(log.entries)
        XCTAssertEqual(shown.count, 5, shown.map(\.text).joined())
        XCTAssertTrue(shown[1].text.contains("Checked for alerts: nothing new (3 times since "), shown[1].text)
        XCTAssertEqual(shown[1].id, log.entries[3].id, "The run shows as its latest line")
        XCTAssertFalse(shown[4].text.contains("times"), shown[4].text)
        XCTAssertEqual(ActivityEntry.collapsingRepeats([]), [])
    }

    func testAppleStatusesAndToolResultsReachWindowLog() {
        let log = ActivityLog()
        func feed(_ update: [String: Any]) {
            let message: [String: Any] = ["method": "session/update", "params": ["sessionId": "apple", "update": update]]
            AgentActivityParser.events(message, provider: .apple).forEach { log.record($0) }
        }
        feed(["sessionUpdate": "noodle_activity", "title": "Loaded AGENTS.md and skill catalogue"])
        feed(["sessionUpdate": "tool_call", "toolCallId": "call", "title": "Bash", "status": "in_progress", "rawInput": ["command": "cat missing.txt"]])
        feed(["sessionUpdate": "tool_call_update", "toolCallId": "call", "title": "Bash", "status": "failed",
              "content": [["type": "content", "content": ["type": "text", "text": "Duration: 0.10s\nExit status: 1\nFile not found"]]]])
        feed(["sessionUpdate": "noodle_activity", "title": "Retrying an empty model reply (1/2)"])
        XCTAssertEqual(log.entries.count, 4)
        XCTAssertTrue(log.text.contains("Bash: started"))
        XCTAssertTrue(log.text.contains("cat missing.txt"))
        XCTAssertTrue(log.text.contains("Bash: failed"))
        XCTAssertTrue(log.text.contains("File not found"))
        XCTAssertTrue(log.text.contains("Duration: 0.10s"))
        XCTAssertFalse(log.text.contains("Reasoning summary"))
        let status: [String: Any] = ["method": "session/update", "params": ["update": ["sessionUpdate": "noodle_activity", "title": "Apple only"]]]
        XCTAssertTrue(AgentActivityParser.events(status, provider: .fx).isEmpty)
        let hiddenRoots = "skill discovery warning: inventory incomplete because root \"/Users/me/.claude/skills\" could not be read, so an unknown number of skills may be missing; fix access to the root and reload skills"
        let notice: [String: Any] = ["method": "session/update", "params": ["update": ["sessionUpdate": "agent_message_chunk",
            "content": ["type": "text", "text": hiddenRoots]]]]
        XCTAssertTrue(AgentActivityParser.events(notice, provider: .fx).isEmpty)
        XCTAssertEqual(AgentActivityParser.events(notice, provider: .grokBuild).first?.detail, hiddenRoots)
    }

    func testStreamCoalescingCompletionAndLifecycleBoundaries() {
        let log = ActivityLog()
        let id = UUID()
        log.record(.init(agentID: id, phase: .working, detail: "Working"))
        log.record(.init(title: "Output", detail: "Hello ", streamID: "text", appending: true))
        log.record(.init(title: "Output", detail: "world", streamID: "text", appending: true))
        XCTAssertEqual(log.entries.count, 2)
        XCTAssertEqual(log.entries.last?.detail, "Hello world")
        log.record(.init(title: "Output", detail: "Hello world!", streamID: "text"))
        XCTAssertEqual(log.entries.count, 2)
        log.record(.init(agentID: id, phase: .ready, detail: "Ready"))
        let revision = log.revision
        log.record(.init(agentID: id, phase: .ready, detail: "Ready"))
        XCTAssertEqual(log.revision, revision)
        log.record(.init(title: "Output", detail: "Next turn", streamID: "text", appending: true))
        XCTAssertEqual(log.entries.last?.detail, "Next turn")
        XCTAssertTrue(log.text.contains("Hello world!"))
        log.clear()
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertEqual(log.byteCount, 0)
        XCTAssertEqual(log.status, "Ready")
    }

    func testLogBoundsEntriesAndBytesIncludingMultibyteOutput() {
        let log = ActivityLog(entryLimit: 3, byteLimit: 4096)
        for index in 0..<10 { log.record(.init(title: "Event \(index)")) }
        XCTAssertEqual(log.entries.map(\.title), ["Event 7", "Event 8", "Event 9"])
        for _ in 0..<50 {
            log.record(.init(title: "Output", detail: String(repeating: "🙂", count: 5000), streamID: "output", appending: true))
        }
        XCTAssertLessThanOrEqual(log.byteCount, 4096)
        XCTAssertEqual(log.byteCount, log.entries.reduce(0) { $0 + $1.byteCount })
        XCTAssertFalse(log.entries.isEmpty)
    }

    func testAgentBuffersAreIsolatedAndDeletedAgentsAreForgotten() {
        let store = ActivityStore(), first = UUID(), second = UUID()
        store.log(for: first).record(.init(title: "First"))
        store.log(for: second).record(.init(title: "Second"))
        XCTAssertFalse(store.log(for: first).text.contains("Second"))
        store.retain([second])
        XCTAssertTrue(store.log(for: first).entries.isEmpty)
        XCTAssertTrue(store.log(for: second).text.contains("Second"))
    }

    func testCodexCommandOutputAndFinalTextShareTheirStreamingRows() {
        let log = ActivityLog()
        func feed(_ method: String, _ params: [String: Any]) {
            for event in AgentActivityParser.events(["method": method, "params": params], provider: .codex) { log.record(event) }
        }
        feed("item/started", ["turnId": "t", "item": ["id": "c", "type": "commandExecution", "command": "swift test"]])
        feed("item/commandExecution/outputDelta", ["turnId": "t", "itemId": "c", "delta": "Passed"])
        feed("item/completed", ["turnId": "t", "item": ["id": "c", "type": "commandExecution", "command": "swift test", "exitCode": 0, "aggregatedOutput": "Passed\n"]])
        feed("item/agentMessage/delta", ["turnId": "t", "itemId": "a", "delta": "All good"])
        feed("item/completed", ["turnId": "t", "item": ["id": "a", "type": "agentMessage", "text": "All good."]])
        XCTAssertEqual(log.entries.count, 3)
        XCTAssertEqual(log.entries[0].title, "Command completed (exit 0)")
        XCTAssertEqual(log.entries[1].detail, "Passed\n")
        XCTAssertEqual(log.entries[2].detail, "All good.")
    }

    func testACPToolUpdatesAndAppleWorkingAreReadable() {
        let message: [String: Any] = ["method": "session/update", "params": ["sessionId": "s", "update": [
            "sessionUpdate": "tool_call", "toolCallId": "c", "title": "Read", "status": "completed",
            "content": [["type": "content", "content": ["type": "text", "text": "file contents"]]]]]]
        for provider in [HarnessProvider.fx, .grokBuild] {
            let events = AgentActivityParser.events(message, provider: provider)
            XCTAssertEqual(events.first?.title, "Read: completed")
            XCTAssertEqual(events.first?.detail, "file contents")
        }
        let working: [String: Any] = ["method": "session/update", "params": ["update": [
            "sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "Working"]]]]
        let log = ActivityLog()
        for _ in 0..<4 { AgentActivityParser.events(working, provider: .apple).forEach { log.record($0) } }
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries[0].title, "Working")
    }

    func testMuseStableSchemaDeltasAndFinalSnapshots() {
        let log = ActivityLog()
        func feed(_ method: String, _ fields: [String: Any]) {
            var params = fields
            params["sessionId"] = "s"
            params["viewCursor"] = "cursor"
            AgentActivityParser.events(["method": method, "params": params], provider: .muse).forEach { log.record($0) }
        }
        feed("item/started", ["item": ["itemId": "tool", "kind": "toolCall", "status": "inProgress", "revision": 1, "tool": "bash", "args": "{\"command\":\"pwd\"}"]])
        feed("item/delta", ["itemId": "tool", "field": "output", "delta": "/workspace"])
        feed("item/completed", ["item": ["itemId": "tool", "kind": "toolCall", "status": "failed", "revision": 2,
                                            "tool": "bash", "args": "{\"command\":\"pwd\"}", "visibleOutput": "/workspace\n", "failureReason": "Timed out"]])
        feed("item/delta", ["itemId": "reply", "delta": "Done"])
        feed("item/completed", ["item": ["itemId": "reply", "kind": "agentMessage", "status": "completed", "revision": 2, "text": "Done."]])
        XCTAssertEqual(log.entries.count, 3)
        XCTAssertEqual(log.entries[0].title, "bash: failed")
        XCTAssertTrue(log.entries[0].detail.contains("Timed out"))
        XCTAssertEqual(log.entries[1].detail, "/workspace\n")
        XCTAssertEqual(log.entries[2].detail, "Done.")
        feed("item/completed", ["item": ["itemId": "future", "kind": "newKind", "status": "completed", "revision": 1, "fallbackText": "New action"]])
        XCTAssertEqual(log.entries.last?.detail, "New action")
        feed("view/gap", [:])
        XCTAssertEqual(log.entries.last?.title, "Some activity was not delivered by Muse")
    }

    func testClaudeToolsAndResultsExcludePrivateOrNonTextBlocks() {
        let assistant: [String: Any] = ["type": "assistant", "message": ["content": [
            ["type": "thinking", "thinking": "private reasoning", "signature": "opaque"],
            ["type": "text", "text": "Checking"],
            ["type": "tool_use", "name": "Bash", "input": ["command": "pwd"]]]]]
        let events = AgentActivityParser.events(assistant, provider: .claudeCode)
        XCTAssertEqual(events.map(\.title), ["Output", "Bash: started"])
        XCTAssertTrue(events.last?.detail.contains("pwd") == true)
        let result: [String: Any] = ["type": "user", "message": ["content": [["type": "tool_result", "is_error": true,
            "content": [["type": "text", "text": "failed"], ["type": "image", "data": "image bytes"]]]]]]
        let output = AgentActivityParser.events(result, provider: .claudeCode)
        XCTAssertEqual(output.first?.title, "Tool failed")
        XCTAssertEqual(output.first?.detail, "failed")
        for provider in HarnessProvider.allCases {
            XCTAssertTrue(AgentActivityParser.events(["id": 1, "result": ["apiKey": "secret"]], provider: provider).isEmpty)
            XCTAssertTrue(AgentActivityParser.events(["method": "auth/updated", "params": ["token": "secret"]], provider: provider).isEmpty)
        }
    }

    func testCoordinatorDropsOldRuntimeActivityAfterRestart() throws {
        let f = try RuntimeCoordinatorFixture()
        defer { f.cleanUp() }
        let agent = try f.agent(), first = try f.start(agent)
        let event: [String: Any] = ["method": "item/agentMessage/delta", "params": ["itemId": "a", "delta": "current"]]
        first.launch.onActivity(event)
        let log = f.runtime.activity.log(for: agent.id)
        XCTAssertTrue(log.text.contains("current"))
        f.runtime.restart(agent: agent, repository: f.repository)
        let revision = log.revision
        first.launch.onActivity(event)
        XCTAssertEqual(log.revision, revision)
        f.factory.processes.last?.launch.onActivity(event)
        XCTAssertGreaterThan(log.revision, revision)
    }

    func testNativeWindowReuseCloseReopenAndDeletion() async throws {
        _ = NSApplication.shared
        let registry = ActivityWindows(), log = ActivityLog()
        var agent = AgentRecord(displayName: "Activity fixture")
        log.record(.init(agentID: agent.id, phase: .working, detail: "Working"))
        log.record(.init(title: "Reading files"))
        log.record(.init(title: "Running command", detail: "swift test --filter AgentActivity"))
        log.record(.init(title: "Tool output", detail: "Executed 14 tests, with 0 failures."))
        let first = registry.show(agent: agent, log: log)
        let panel = try XCTUnwrap(first.window)
        let originalFrame = panel.frame
        panel.zoom(nil)
        panel.miniaturize(nil)
        panel.toggleFullScreen(nil)
        XCTAssertEqual(panel.frame, originalFrame)
        XCTAssertFalse(panel.isMiniaturized)
        XCTAssertFalse(panel.styleMask.contains(.fullScreen))
        XCTAssertTrue(registry.show(agent: agent, log: log) === first)
        XCTAssertEqual(registry.controllers.count, 1)
        XCTAssertTrue(first.output.textView.string.contains("Reading files"))
        if let path = ProcessInfo.processInfo.environment["NOODLE_ACTIVITY_PREVIEW_PATH"], let content = first.window?.contentView {
            content.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
        }
        agent.displayName = "Renamed"
        registry.synchronize(agents: [agent])
        XCTAssertEqual(first.window?.title, "Renamed - Activity")
        let preview = try XCTUnwrap(panel.contentView as? AnnotationPreviewFrame)
        XCTAssertEqual(preview.filename, "Renamed - Activity")
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let close = try XCTUnwrap(descendants(preview).compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == "Close Activity"
        })
        close.performClick(nil)
        XCTAssertTrue(registry.controllers.isEmpty)
        let second = registry.show(agent: agent, log: log)
        XCTAssertFalse(first === second)
        XCTAssertTrue(second.output.textView.string.contains("Reading files"))
        registry.synchronize(agents: [])
        XCTAssertTrue(registry.controllers.isEmpty)
    }

    /// A bot kept on a Noodle Hub: its window shows what the Hub sends, a line that grew in place, until it closes. Opening it
    /// again while it is open follows nothing more, and Clear clears only the window.
    func testAHubBotsWindowShowsWhatItsHubSendsUntilItCloses() async throws {
        _ = NSApplication.shared
        let registry = ActivityWindows(), agent = AgentRecord(displayName: "Kept on a Hub")
        let line = UUID(), date = Date(timeIntervalSince1970: 1_800_000_000)
        let closed = expectation(description: "The Hub is no longer followed"), again = expectation(description: "Followed twice")
        again.isInverted = true
        let controller = registry.show(agent: agent) { log in
            log.show(id: line, date: date, title: "Reply", detail: "Good ")
            log.show(id: line, date: date, title: "Reply", detail: "Good evening.")
            try? await Task.sleep(for: .seconds(60))
            closed.fulfill()
        }
        for _ in 0..<100 where controller.log.entries.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(controller.log.entries.map(\.id), [line])
        XCTAssertEqual(controller.log.entries.map(\.detail), ["Good evening."])
        controller.refresh()
        XCTAssertTrue(controller.output.textView.string.contains("Good evening."))
        XCTAssertTrue(registry.show(agent: agent) { _ in again.fulfill() } === controller)

        let menu = controller.makeContextMenu()
        let clear = try XCTUnwrap(menu.items.first { $0.title == "Clear" })
        XCTAssertTrue(clear.isEnabled)
        menu.performActionForItem(at: menu.index(of: clear))
        XCTAssertTrue(controller.log.entries.isEmpty)
        XCTAssertFalse(controller.output.textView.string.contains("Good evening."))
        controller.log.show(id: UUID(), date: date, title: "Done", detail: "")
        controller.refresh()
        XCTAssertTrue(controller.output.textView.string.contains("Done"))

        controller.close()
        await fulfillment(of: [closed, again], timeout: 5)
        XCTAssertTrue(registry.controllers.isEmpty)
    }

    func testOpeningActivityScrollsToLatest() throws {
        _ = NSApplication.shared
        let agent = AgentRecord(displayName: "Scroller")
        let log = ActivityLog(entryLimit: 200)
        for index in 0..<200 { log.record(.init(title: "Line \(index)", detail: "A short line of output")) }
        let registry = ActivityWindows()
        let controller = registry.show(agent: agent, log: log)
        defer { controller.close() }
        XCTAssertTrue(controller.output.isAtBottom)
        let range = (controller.output.textView.string as NSString).range(of: "Line 10")
        controller.output.textView.setSelectedRange(range)
        controller.output.textView.scrollRangeToVisible(range)
        XCTAssertFalse(controller.output.isAtBottom)
        controller.window?.orderOut(nil)
        XCTAssertTrue(registry.show(agent: agent, log: log) === controller)
        XCTAssertTrue(controller.output.isAtBottom)
    }

    func testLogTintsTimesDimsOutputAndSpacesEntries() throws {
        _ = NSApplication.shared
        let log = ActivityLog()
        log.record(.init(title: "Bash: started", detail: "ls -la"))
        log.record(.init(title: "Tool result", detail: "total 0"))
        let controller = ActivityWindows().show(agent: AgentRecord(displayName: "Reader"), log: log)
        defer { controller.close() }
        let storage = try XCTUnwrap(controller.output.textView.textStorage)
        let text = storage.string as NSString
        XCTAssertEqual(storage.string, log.text, "Copying keeps the plain text")
        func color(at location: Int) -> NSColor? { storage.attribute(.foregroundColor, at: location, effectiveRange: nil) as? NSColor }
        func weight(at location: Int) -> CGFloat? {
            (storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont)
                .flatMap { ($0.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat }
        }
        let title = text.range(of: "Bash: started").location, output = text.range(of: "ls -la").location
        XCTAssertEqual(color(at: 1), .systemTeal)
        XCTAssertEqual(color(at: title - 2), .systemTeal, "The closing bracket is part of the time")
        XCTAssertEqual(color(at: title), .labelColor)
        XCTAssertGreaterThan(try XCTUnwrap(weight(at: title)), try XCTUnwrap(weight(at: output)))
        XCTAssertEqual(color(at: output), .secondaryLabelColor)
        let second = text.range(of: "Tool result").location
        let style = storage.attribute(.paragraphStyle, at: second, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.paragraphSpacingBefore, 6)
        XCTAssertEqual((storage.attribute(.paragraphStyle, at: title, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacingBefore ?? 0, 0)
    }

    func testActivityTitleFollowsHubHeaderEvenWithoutLines() throws {
        _ = NSApplication.shared
        let log = ActivityLog()
        log.show(activityTitle: "Claude Code · Spare (temporary)", modelID: nil, fallbackLogin: "Claude Code · Spare")
        let controller = ActivityWindowController(log: log)
        defer { controller.close() }
        controller.updateTitle("Alfred")
        controller.refresh()
        let frame = try XCTUnwrap(controller.window?.contentView as? AnnotationPreviewFrame)
        XCTAssertEqual(frame.filename, "Alfred - Activity")
        XCTAssertEqual(frame.kindLabel, "Claude Code · Spare (temporary)")
        log.show(activityTitle: "Claude Code", modelID: nil, fallbackLogin: nil)
        controller.refresh()
        XCTAssertEqual(frame.kindLabel, "Claude Code")
        log.show(activityTitle: nil, modelID: nil, fallbackLogin: nil)
        controller.refresh()
        XCTAssertEqual(frame.kindLabel, "")
        XCTAssertTrue(log.entries.isEmpty)
    }

    func testActivityTitleFitsTheNarrowestWindowAsTheModelChanges() throws {
        _ = NSApplication.shared
        let log = ActivityLog()
        let controller = ActivityWindowController(log: log)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let frame = try XCTUnwrap(window.contentView as? AnnotationPreviewFrame)
        window.setContentSize(window.minSize)
        controller.updateTitle("Alfred")
        log.start(.codex)
        controller.refresh()
        XCTAssertEqual(frame.kindLabel, "Codex")

        let model = String(repeating: "Extended model ", count: 10)
        log.report(model: "first", displayName: model, reason: nil)
        log.fallbackLogin = "Codex · Work"
        controller.refresh()
        frame.layoutSubtreeIfNeeded()
        let labels = frame.subviews.flatMap(\.subviews).compactMap { $0 as? NSTextField }
        let name = try XCTUnwrap(labels.first { $0.stringValue == "Alfred - Activity" })
        let runtime = try XCTUnwrap(labels.first { $0.stringValue == log.activityTitle })
        XCTAssertTrue(runtime.stringValue.contains(model))
        XCTAssertTrue(runtime.stringValue.hasSuffix("(temporary)"))
        XCTAssertGreaterThan(name.frame.width, 50)
        XCTAssertLessThan(name.frame.maxX, runtime.frame.minX)
        XCTAssertLessThanOrEqual(runtime.frame.maxX, frame.bounds.maxX)
        XCTAssertEqual(runtime.toolTip, log.activityTitle)

        log.fallbackLogin = nil
        log.report(model: "second", displayName: "Small", reason: nil)
        controller.refresh()
        XCTAssertEqual(frame.kindLabel, "Codex · Small")
        log.end()
        controller.refresh()
        XCTAssertEqual(frame.kindLabel, "")
        XCTAssertNil(runtime.toolTip)
    }

    func testFollowLatestButtonShowsOnlyAwayFromBottom() throws {
        _ = NSApplication.shared
        let agent = AgentRecord(displayName: "Follower")
        let log = ActivityLog(entryLimit: 200)
        for index in 0..<200 { log.record(.init(title: "Line \(index)", detail: "A short line of output")) }
        let controller = ActivityWindows().show(agent: agent, log: log)
        defer { controller.close() }
        let output = controller.output
        XCTAssertTrue(output.latestButton.isHidden)
        output.textView.scrollRangeToVisible((output.textView.string as NSString).range(of: "Line 10"))
        XCTAssertFalse(output.latestButton.isHidden)
        let button = try XCTUnwrap(output.latestButton.contentView as? NSButton)
        XCTAssertEqual(button.accessibilityLabel(), "Follow Latest")
        let frame = output.latestButton.frame
        XCTAssertEqual(frame.midX, output.bounds.midX, accuracy: 1)
        XCTAssertEqual(output.isFlipped ? output.bounds.maxY - frame.maxY : frame.minY, 16, accuracy: 1)
        button.performClick(nil)
        XCTAssertTrue(output.isAtBottom)
        XCTAssertTrue(output.latestButton.isHidden)
    }

    /// The log's I-beam covers the whole area, so the scroller and Follow Latest above it set the arrow themselves.
    /// A scroller subclass that doesn't say it can overlay forces the legacy, always-shown scroller.
    func testScrollerStillOverlaysAndHides() throws {
        _ = NSApplication.shared
        let controller = ActivityWindows().show(agent: AgentRecord(displayName: "Overlay"), log: ActivityLog())
        defer { controller.close() }
        let scroller = try XCTUnwrap(controller.output.verticalScroller)
        XCTAssertTrue(type(of: scroller).isCompatibleWithOverlayScrollers)
        XCTAssertTrue(controller.output.autohidesScrollers)
    }

    func testOverlayScrollerThumbHasSymmetricRoundedEnds() throws {
        _ = NSApplication.shared
        let log = ActivityLog()
        for index in 0..<200 { log.record(.init(title: "Line \(index)", detail: "A short line of output")) }
        let controller = ActivityWindowController(log: log)
        defer { controller.close() }
        let content = try XCTUnwrap(controller.window?.contentView)
        let output = controller.output
        output.scrollerStyle = .overlay
        controller.refresh()
        content.layoutSubtreeIfNeeded()
        output.contentView.scroll(to: NSPoint(x: 0, y: 1800))
        output.reflectScrolledClipView(output.contentView)
        output.flashScrollers()
        content.display()

        let scroller = try XCTUnwrap(output.verticalScroller)
        let thumb = scroller.convert(scroller.rect(for: .knob), to: content)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(content.bounds.width),
            pixelsHigh: Int(content.bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        content.cacheDisplay(in: content.bounds, to: bitmap)

        let left = Int(thumb.minX), right = Int(thumb.maxX) - 1
        let top = Int(content.bounds.maxY - thumb.maxY)
        func red(_ x: Int, _ y: Int) throws -> CGFloat {
            try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)).redComponent
        }
        let centerY = top + Int(thumb.height / 2)
        let contrast = try abs(red((left + right) / 2, centerY) - red(left - 2, centerY))
        XCTAssertGreaterThan(contrast, 0.05, "The overlay thumb was drawn")
        for row in top..<(top + Int(thumb.width / 2)) {
            XCTAssertEqual(try red(left, row), try red(right, row), accuracy: contrast * 0.15)
        }
    }

    func testScrollerAndFollowLatestShowTheArrowCursor() throws {
        _ = NSApplication.shared
        let log = ActivityLog(entryLimit: 200)
        for index in 0..<200 { log.record(.init(title: "Line \(index)", detail: "A short line of output")) }
        let controller = ActivityWindows().show(agent: AgentRecord(displayName: "Pointer"), log: log)
        defer { controller.close() }
        let output = controller.output
        output.textView.scrollRangeToVisible((output.textView.string as NSString).range(of: "Line 10"))
        let button = try XCTUnwrap(output.latestButton.contentView as? NSButton)
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .cursorUpdate, location: .zero, modifierFlags: [], timestamp: 0,
                                                         windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        for view in [try XCTUnwrap(output.verticalScroller), button] as [NSView] {
            XCTAssertTrue(view.trackingAreas.contains { $0.options.contains(.cursorUpdate) }, "\(type(of: view)) asks for cursor updates")
            NSCursor.iBeam.set()
            view.cursorUpdate(with: event)
            XCTAssertEqual(NSCursor.current, NSCursor.arrow, "\(type(of: view)) shows the arrow")
        }
    }

    func testNativeLogKeepsSelectionAndScrollPositionWhileAppendingAndEvicting() throws {
        _ = NSApplication.shared
        let log = ActivityLog(entryLimit: 80)
        for index in 0..<80 { log.record(.init(title: "Line \(index)", detail: "A short line of output")) }
        let controller = ActivityWindowController(log: log)
        defer { controller.close() }
        controller.showWindow(nil)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        controller.refresh()
        let output = controller.output
        let text = output.textView.string as NSString
        let range = text.range(of: "Line 40")
        output.textView.setSelectedRange(range)
        output.textView.scrollRangeToVisible(range)
        XCTAssertFalse(output.isAtBottom)
        log.record(.init(title: "Line 80"))
        controller.refresh()
        let selected = (output.textView.string as NSString).substring(with: output.textView.selectedRange())
        XCTAssertEqual(selected, "Line 40")
        XCTAssertFalse(output.isAtBottom)
        let menu = try XCTUnwrap(output.textView.activityMenu?())
        let follow = try XCTUnwrap(menu.item(withTitle: "Follow Latest"))
        XCTAssertTrue(follow.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(follow.action), to: follow.target, from: follow))
        XCTAssertEqual(output.textView.selectedRange().length, 0)
        XCTAssertTrue(output.isAtBottom)
        output.textView.setSelectedRange(NSRange(location: 0, length: 4))
        XCTAssertFalse(output.isFollowing)
        output.follow()
        XCTAssertTrue(output.isFollowing)
        log.record(.init(title: "Line 81"))
        controller.refresh()
        XCTAssertTrue(output.isAtBottom)
        let clear = try XCTUnwrap(controller.makeContextMenu().item(withTitle: "Clear"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(clear.action), to: clear.target, from: clear))
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertTrue(output.textView.string.isEmpty)
    }
}
