// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import XCTest
import NoodleCore
@testable import Noodle

final class ScreenPointTests: XCTestCase {
    private let display = CGRect(x: -6000, y: -500, width: 6000, height: 4000)

    func testArrowStopsAtOutlineAndFollowsCurve() throws {
        for end in [CGPoint(x: 0, y: 140), CGPoint(x: 0, y: -140), CGPoint(x: 29, y: 0),
                    CGPoint(x: -320, y: 120), CGPoint(x: 2800, y: -700)] {
            let mark = CGRect(x: end.x - 8, y: end.y - 8, width: 16, height: 16)
            let arc = try XCTUnwrap(PointArc(from: .zero, to: end, mark: mark))
            let outer = mark.insetBy(dx: -1.25, dy: -1.25)
            XCTAssertFalse(NSBezierPath(roundedRect: outer, xRadius: 7.25, yRadius: 7.25).contains(arc.tip))
            let inside = outer.insetBy(dx: -0.1, dy: -0.1)
            XCTAssertTrue(NSBezierPath(roundedRect: inside, xRadius: 7.35, yRadius: 7.35).contains(arc.tip))

            // Extend the drawn shaft to its tip. Projection along the drag is linear.
            func projection(_ p: CGPoint) -> CGFloat { p.x * end.x + p.y * end.y }
            let t = (projection(arc.tip) - projection(arc.start)) / (projection(arc.shaftEnd) - projection(arc.start))
            let dx = (1 - t) * (arc.control.x - arc.start.x) + t * (arc.shaftEnd.x - arc.control.x)
            let dy = (1 - t) * (arc.control.y - arc.start.y) + t * (arc.shaftEnd.y - arc.control.y)
            let ax = arc.tip.x - (arc.left.x + arc.right.x) / 2
            let ay = arc.tip.y - (arc.left.y + arc.right.y) / 2
            XCTAssertEqual(ax / hypot(ax, ay), dx / hypot(dx, dy), accuracy: 1e-6)
            XCTAssertEqual(ay / hypot(ax, ay), dy / hypot(dx, dy), accuracy: 1e-6)
            XCTAssertGreaterThan(projection(arc.start), 0)
            XCTAssertGreaterThan(projection(arc.shaftEnd), projection(arc.start))
        }
        XCTAssertNil(PointArc(from: .zero, to: CGPoint(x: 0, y: 15), mark: nil))
    }

    func testFrontWindowWinsWithoutReadingContent() {
        let point = CGPoint(x: -900, y: 50)
        func window(_ id: Int, _ rect: CGRect) -> [String: Any] {
            [kCGWindowNumber as String: NSNumber(value: id), kCGWindowOwnerPID as String: NSNumber(value: 12),
             kCGWindowBounds as String: rect.dictionaryRepresentation, kCGWindowLayer as String: 0]
        }
        var systemOverlay = window(9, display)
        systemOverlay[kCGWindowLayer as String] = 23
        let windows = [systemOverlay, window(1, display), window(2, .zero), window(3, display), window(4, display)]
        XCTAssertEqual(ScreenPoint.window(at: point, in: windows, excluding: [1], display: display, systemHit: { _ in nil })?.id, 3)
        let control = CGRect(x: -950, y: 0, width: 100, height: 100)
        XCTAssertNil(ScreenPoint.window(at: point, in: windows, excluding: [], display: display, systemHit: { _ in control }))
        XCTAssertEqual(ScreenPoint.window(at: point, in: windows, excluding: [], display: display, systemHit: { _ in display })?.id, 1)
        var menu = window(10, control)
        menu[kCGWindowLayer as String] = Int(CGWindowLevelForKey(.mainMenuWindow))
        XCTAssertNil(ScreenPoint.window(at: point, in: [menu] + windows, excluding: [], display: display, systemHit: { _ in nil }))
        XCTAssertNil(ScreenPoint.window(at: .zero, in: windows, excluding: [], display: display, systemHit: { _ in nil }))
    }

    func testWindowClipsElementAndIsKeptAtNativeSize() {
        let frame = CGRect(x: -100, y: 0, width: 400, height: 300)
        let target = ScreenPoint(point: .init(x: -80, y: 55), display: display,
            window: .init(id: 1, pid: 2, frame: frame), element: .init(x: -150, y: 40, width: 200, height: 20))
        XCTAssertEqual(target.mark, CGRect(x: -100, y: 40, width: 150, height: 20))
        XCTAssertEqual(target.crop(scale: 2), frame)
    }

    func testDesktopAndUndifferentiatedContentGetASquare() {
        for element in [nil, display, CGRect.zero] {
            let target = ScreenPoint(point: .init(x: -1, y: -499), display: display, window: nil, element: element)
            XCTAssertEqual(target.mark, CGRect(x: -80, y: -500, width: 80, height: 80))
            XCTAssertEqual(target.crop(scale: 2), CGRect(x: -1200, y: -500, width: 1200, height: 1200))
        }
    }

    func testLargeWindowCropFollowsPointerEvenNearCorners() {
        for point in [CGPoint(x: -5999, y: 3499), CGPoint(x: -3200, y: 800)] {
            let target = ScreenPoint(point: point, display: display, window: .init(id: 5, pid: 12, frame: display), element: nil)
            let crop = target.crop(scale: 1)
            XCTAssertTrue(display.contains(crop))
            XCTAssertTrue(crop.contains(target.mark))
            XCTAssertEqual(crop.size, CGSize(width: 2400, height: 2400))
            if point.y == 800 { XCTAssertEqual(crop.midX, point.x); XCTAssertEqual(crop.midY, point.y) }
        }
    }

    func testCommentPrefersSideWithRoomAndUsesVerticalSpaceOnNarrowScreens() {
        let size = CGSize(width: 350, height: 460)
        XCTAssertEqual(ScreenPoint.commentEdge(at: .init(x: -5, y: 500), size: size, visible: display), .minX)
        XCTAssertEqual(ScreenPoint.commentEdge(at: .init(x: -5990, y: 10), size: size, visible: display), .maxX)
        let narrow = CGRect(x: 0, y: 0, width: 600, height: 1050)
        XCTAssertEqual(ScreenPoint.commentEdge(at: .init(x: 300, y: 100), size: size, visible: narrow), .maxY)
    }
}

@MainActor final class ScreenPointInteractionTests: XCTestCase {
    func testOnlyMissingPermissionsAreRequested() {
        let recording = PointToolbarControl.permissionMessage(accessibility: true, recording: false)
        XCTAssertEqual(recording, "To point at the screen, allow Noodle in System Settings → Privacy & Security → Screen Recording.")
        XCTAssertTrue(PointToolbarControl.permissionMessage(accessibility: false, recording: true)?.hasSuffix("Accessibility.") == true)
        XCTAssertNil(PointToolbarControl.permissionMessage(accessibility: true, recording: true))
    }

    func testEscapeDuringToolbarDragReturnsReleaseToWindowWithoutOpeningComment() throws {
        // Stand in for the toolbar's tracking loop. If the window gets the initial
        // press, the toolbar can hold Escape until after the drop.
        final class TrackingWindow: NSWindow {
            var received: [NSEvent.EventType] = []
            override func sendEvent(_ event: NSEvent) { received.append(event.type) }
        }
        let app = NSApplication.shared
        let window = TrackingWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let pointer = ScreenPointer()
        defer { pointer.cancel(); window.close() }
        let button = PointButton(frame: NSRect(x: 0, y: 0, width: 36, height: 28))
        window.contentView?.addSubview(button)
        var starts = 0
        button.start = { [weak button] pressed in
            guard let button else { return }
            starts += 1
            pointer.begin(from: button, mouseDown: pressed) { _, _ in XCTFail("Opened a comment after Escape") }
        }
        func send(_ type: NSEvent.EventType, at point: NSPoint) throws {
            app.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        try send(.leftMouseDown, at: NSPoint(x: 16, y: 12))
        XCTAssertEqual(starts, 1)
        XCTAssertFalse(window.received.contains(.leftMouseDown))
        let destination = NSPoint(x: 165, y: 120)
        try send(.leftMouseDragged, at: destination)
        app.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: destination, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        try send(.leftMouseUp, at: destination)
        XCTAssertFalse(window.received.contains(.keyDown))
        XCTAssertTrue(window.received.contains(.leftMouseUp), "Cancelled pointing must no longer consume the drop")
        XCTAssertEqual(starts, 1)
    }

    func testCancellingWhileAimingNeverStartsACapture() async {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let button = PointButton(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        window.contentView?.addSubview(button)
        let pointer = ScreenPointer()
        var captures = 0
        pointer.begin(from: button, mouseDown: true) { _, _ in captures += 1 }
        await Task.yield()
        pointer.cancel()
        XCTAssertEqual(captures, 0)
    }

    func testPasswordAndButtonNeverQualifyForFieldReadingOrPermission() {
        XCTAssertNil(ContextFieldReader.kind(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole, enabled: true))
        XCTAssertNil(ContextFieldReader.kind(role: kAXButtonRole, subrole: nil, enabled: true))
        XCTAssertNotNil(ContextFieldReader.kind(role: kAXTextFieldRole, subrole: nil, enabled: true))
    }

    func testDesktopHasNoFieldAndNeedsNoComment() throws {
        let fixture = try StoreFixture()
        let editor = AttachmentPreviewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { editor.close(); window.close(); fixture.cleanUp() }
        let desktop = ScreenPoint(point: CGPoint(x: 10, y: 50), display: window.frame, window: nil, element: nil)
        var source = FocusedContext(appName: "Desktop", bundleIdentifier: nil)
        source.fieldFrame = desktop.mark; source.windowFrame = desktop.source
        let (context, fields) = FocusedContextReader.read(desktop, context: source)
        XCTAssertNil(fields)
        XCTAssertNil(context.quote)
        let image = try XCTUnwrap(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 1600,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        try fixture.store.editPoint(context, image: image, fields: fields, at: .init(x: 150, y: 100), in: window,
                                    editor: editor, into: fixture.directA.id)
        XCTAssertNil(editor.pointPreview?.detail)
        editor.saveComment()
        let note = try XCTUnwrap(fixture.store.pendingAttachments(for: fixture.directA.id).first?.annotation)
        XCTAssertEqual(note.comment, "Desktop")
        XCTAssertEqual(note.pointContext, "Context from Desktop")
        XCTAssertTrue(fixture.store.contextFields.grants(for: fixture.a.id).isEmpty)
    }

    func testPreviewMatchesSavedAttachmentAndCancelLeavesDraftAlone() throws {
        let fixture = try StoreFixture()
        let id = fixture.directA.id
        let editor = AttachmentPreviewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { editor.close(); window.close(); fixture.cleanUp() }
        let image = try XCTUnwrap(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 1600,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        var context = FocusedContext(appName: "Preview", bundleIdentifier: nil)
        context.windowTitle = "Test image"
        context.windowFrame = CGRect(x: 0, y: 0, width: 400, height: 200)
        context.fieldFrame = CGRect(x: 30, y: 10, width: 80, height: 80)
        try fixture.store.editPoint(context, image: image, fields: nil, at: .init(x: 100, y: 100), in: window, editor: editor, into: id)
        editor.cancelAnnotation()
        XCTAssertTrue(fixture.store.pendingAttachments(for: id).isEmpty)
        try fixture.store.editPoint(context, image: image, fields: nil, at: .init(x: 100, y: 100), in: window, editor: editor, into: id)
        let png = try XCTUnwrap(editor.pointPreview?.png)
        editor.commentInput?.string = "Here!"
        editor.saveComment()
        let staged = try XCTUnwrap(fixture.store.pendingAttachments(for: id).first)
        XCTAssertEqual(staged.annotation?.comment, "Here!")
        XCTAssertEqual(MessengerAttachment(attachment: staged, absolutePath: "").annotation?.comment,
                       "Here!\n\nContext from Preview: Test image")
        XCTAssertEqual(staged.annotation?.region, context.region)
        XCTAssertEqual(try Data(contentsOf: fixture.store.attachmentFileURL(staged)), png)
        let edited = try fixture.store.reviseAnnotationComment(staged, comment: "Over there")
        XCTAssertEqual(edited.annotation?.comment, "Over there")
        XCTAssertEqual(MessengerAttachment(attachment: edited, absolutePath: "").annotation?.comment,
                       "Over there\n\nContext from Preview: Test image")
        XCTAssertEqual(try Data(contentsOf: fixture.store.attachmentFileURL(edited)), png)
        fixture.store.removePendingAttachment(edited)
        XCTAssertTrue(fixture.store.pendingAttachments(for: id).isEmpty)
        XCTAssertTrue(try fixture.repository.loadMessages(conversationID: id).isEmpty)
    }
}
