// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import HubWire
import SurfaceWire
import XCTest

final class SurfacePasteTests: XCTestCase {
    func testLargestPasteFitsOneRequestEvenWhenEscaped() {
        let limit = 160 * 1024
        XCTAssertEqual(SurfacePaste.maximumBytes, limit)
        for unit in ["a", "\"\n", "\u{1}"] {
            let text = String(repeating: unit, count: limit / unit.utf8.count)
            XCTAssertNil(SurfacePaste.rejection(for: text))
            XCTAssertNotNil(SurfacePaste.rejection(for: text + "x"))
            let control = SurfaceControl.input(.paste(text))
            let frame = LinkSurface.control(control)
            XCTAssertLessThanOrEqual(frame.count, LinkLimits.request)
            XCTAssertEqual(SurfaceControl(frame), control)
        }
    }

    func testOlderViewSkipsPasteStatusAndContinues() {
        // The old LinkSurface reader knows only video, a notice or a link event.
        let messages: [SurfacePaste] = [.available(true), .accepted, .failed("Unavailable"), .available(false)]
        for message in messages {
            let data = message.encoded
            XCTAssertEqual(LinkSurface.message(data), .paste(message))
            XCTAssertNotEqual(data.first, SurfacePacket.formatByte)
            XCTAssertNil(SurfaceStatus(data))
            XCTAssertNil(LinkProtocol.decodeEvent(data))
            // Windows also checks an unrecognized frame for a terminal failure.
            XCTAssertNil(try? LinkProtocol.decodeResponse(data))
        }
        let next = SurfaceStatus(notice: .starting).encoded
        XCTAssertEqual(LinkSurface.message(next), .notice(.starting))
    }
}
