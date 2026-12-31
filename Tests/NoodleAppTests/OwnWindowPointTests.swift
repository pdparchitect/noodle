// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import os
import XCTest
@testable import Noodle

private final class PointProbeView: NSView {
    // An AX hit on our own process calls directly into the view on the requesting thread.
    nonisolated let hitThreads = OSAllocatedUnfairLock(initialState: [Bool]())

    nonisolated override func hitTest(_ point: NSPoint) -> NSView? {
        hitThreads.withLock { $0.append(Thread.isMainThread) }
        return nil
    }
}

@MainActor final class OwnWindowPointTests: XCTestCase {
    func testPointingAtOurWindowNeverAsksOurViewFromABackgroundThread() async throws {
        // XCTest creates an application without running it. AppKit only installs the
        // Accessibility handler at launch, so an unguarded hit would otherwise go unnoticed.
        let app = NSApplication.shared
        if !app.isRunning { app.finishLaunching() }
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let display = CGRect(origin: .zero, size: screen.frame.size)
        let frame = CGRect(x: floor(screen.visibleFrame.midX) - 120, y: floor(screen.visibleFrame.midY) - 80,
                           width: 240, height: 160)
        let window = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = PointProbeView(frame: CGRect(origin: .zero, size: frame.size))
        window.contentView = view
        window.level = .floating
        window.orderFrontRegardless()
        window.display()
        await Task.yield()
        let point = CGPoint(x: frame.midX, y: display.height - frame.midY)
        let target = await Task.detached {
            FocusedContextReader.target(at: point, display: display, excluding: [])
        }.value
        XCTAssertEqual(target.window?.id, CGWindowID(window.windowNumber))
        XCTAssertEqual(target.window?.pid, getpid())
        XCTAssertEqual(target.mark, CGRect(x: point.x - 40, y: point.y - 40, width: 80, height: 80))
        let context = FocusedContext(appName: "Noodle", fieldFrame: target.mark, windowFrame: target.source)
        let dropped = await Task.detached { FocusedContextReader.read(target, context: context).0 }.value
        XCTAssertEqual(dropped, context)
        XCTAssertFalse(view.hitThreads.withLock { $0.contains(false) })
    }
}
