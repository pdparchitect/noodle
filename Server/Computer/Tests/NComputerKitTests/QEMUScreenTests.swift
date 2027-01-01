// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerContainers
import Foundation
import SurfaceWire
import XCTest
@testable import NComputerKit

/// Windows' screen as QEMU shows it, without VNC: its monitor writes the screen out, and types and points through
/// the machine's USB keyboard and tablet.
final class QEMUScreenTests: XCTestCase {
    func testTheScreenQEMUWritesBecomesTheEncodersPixels() throws {
        let ppm = Data("P6\n2 1\n255\n".utf8) + Data([255, 0, 0, 1, 2, 3])
        let frame = try QEMUScreen.frame(ppm: ppm)
        XCTAssertEqual(frame.width, 2)
        XCTAssertEqual(frame.height, 1)
        XCTAssertEqual(Array(frame.pixels), [0, 0, 255, 255, 3, 2, 1, 255], "BGRX")
    }

    func testAScreenThatIsNotOneIsRefused() {
        XCTAssertThrowsError(try QEMUScreen.frame(ppm: Data("P6\n2 1\n255\n".utf8) + Data([1, 2])))
        XCTAssertThrowsError(try QEMUScreen.frame(ppm: Data("P5\n1 1\n255\n\u{0}".utf8)))
    }

    func testPointingMovesTheTabletAndClicksItsButton() {
        XCTAssertEqual(QEMUScreen.events(for: .pointer(.down, x: 400, y: 300), width: 800, height: 600),
                       [[.abs("x", 16383), .abs("y", 16383), .button("left", down: true)]])
        XCTAssertEqual(QEMUScreen.events(for: .pointer(.drag, x: 0, y: 600), width: 800, height: 600),
                       [[.abs("x", 0), .abs("y", 32767)]])
        XCTAssertEqual(QEMUScreen.events(for: .pointer(.up, x: 800, y: 0), width: 800, height: 600),
                       [[.abs("x", 32767), .abs("y", 0), .button("left", down: false)]])
    }

    /// The secondary button, a right click on a mouse or a two-finger click on a trackpad, is the tablet's right one,
    /// which opens a context menu in Windows and macOS.
    func testTheSecondaryButtonIsTheTabletsRightOne() {
        XCTAssertEqual(QEMUScreen.events(for: .secondary(.down, x: 400, y: 300), width: 800, height: 600),
                       [[.abs("x", 16383), .abs("y", 16383), .button("right", down: true)]])
        XCTAssertEqual(QEMUScreen.events(for: .secondary(.drag, x: 0, y: 600), width: 800, height: 600),
                       [[.abs("x", 0), .abs("y", 32767)]])
        XCTAssertEqual(QEMUScreen.events(for: .secondary(.up, x: 800, y: 0), width: 800, height: 600),
                       [[.abs("x", 32767), .abs("y", 0), .button("right", down: false)]])
    }

    func testScrollingTurnsTheWheelAStepPerFortyPoints() {
        let press = { (button: String) -> [QEMUScreen.Event] in [.button(button, down: true), .button(button, down: false)] }
        XCTAssertEqual(QEMUScreen.events(for: .scroll(x: 0, y: 0, dx: 0, dy: 80), width: 800, height: 600),
                       [[.abs("x", 0), .abs("y", 0)] + press("wheel-down") + press("wheel-down") + press("wheel-down")])
        XCTAssertEqual(QEMUScreen.events(for: .scroll(x: 0, y: 0, dx: 0, dy: -10), width: 800, height: 600),
                       [[.abs("x", 0), .abs("y", 0)] + press("wheel-up")])
    }

    func testTypingPressesEachKeyWithShiftWhereTheLayoutNeedsIt() {
        XCTAssertEqual(QEMUScreen.events(for: .text("Hi!é\n"), width: 800, height: 600), [
            [.key("shift", down: true), .key("h", down: true), .key("h", down: false), .key("shift", down: false)],
            [.key("i", down: true), .key("i", down: false)],
            [.key("shift", down: true), .key("1", down: true), .key("1", down: false), .key("shift", down: false)],
            [.key("ret", down: true), .key("ret", down: false)],
        ], "A character the keyboard has no key for is left out")
        XCTAssertEqual(QEMUScreen.events(for: .key(.escape), width: 800, height: 600),
                       [[.key("esc", down: true), .key("esc", down: false)]])
        XCTAssertEqual(QEMUScreen.events(for: .hold(key: "left", pressed: true), width: 800, height: 600), [[.key("left", down: true)]])
        XCTAssertEqual(QEMUScreen.events(for: .hold(key: "w", pressed: false), width: 800, height: 600), [[.key("w", down: false)]])
    }

    func testGuestClipboardShortcutUsesOneMachineKeyChord() {
        for modifier in ["ctrl", "meta_l"] {
            XCTAssertEqual(QEMUScreen.pasteEvents(command: modifier == "meta_l"),
                           [.key(modifier, down: true), .key("v", down: true), .key("v", down: false), .key(modifier, down: false)])
        }
    }

    func testEventsAreWhatQEMUsMonitorTakes() throws {
        let events: [QEMUScreen.Event] = [.key("a", down: true), .abs("x", 5), .button("left", down: false)]
        let json = String(decoding: try JSONEncoder.sorted.encode(events), as: UTF8.self)
        XCTAssertEqual(json, #"[{"data":{"down":true,"key":{"data":"a","type":"qcode"}},"type":"key"},"#
                       + #"{"data":{"axis":"x","value":5},"type":"abs"},{"data":{"button":"left","down":false},"type":"btn"}]"#)
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder { let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys; return encoder }
}
