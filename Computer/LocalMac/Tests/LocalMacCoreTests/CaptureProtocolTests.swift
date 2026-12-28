// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import LocalMacCore

final class CaptureProtocolTests: XCTestCase {
    func testCaptureRequiresASeparateDisplayRegardlessOfResolution() throws {
        try LocalMacCapturePolicy.validate(displayID: 99, isBuiltin: false, protectedIDs: [2, 3])
        for id in [0, 2, 3] as [UInt32] {
            XCTAssertThrowsError(try LocalMacCapturePolicy.validate(displayID: id, isBuiltin: false, protectedIDs: [2, 3]))
        }
        XCTAssertThrowsError(try LocalMacCapturePolicy.validate(displayID: 99, isBuiltin: true, protectedIDs: [2]))
        for ids in [[], [0], [2, 2], Array(1...33)] as [[UInt32]] {
            XCTAssertThrowsError(try LocalMacCapturePolicy.validateProtectedDisplays(ids))
        }
    }
    func testNoSingleDisplayListsWhatTheAccountSees() {
        typealias Seen = LocalMacCapturePolicy.SeenDisplay
        let none = LocalMacCapturePolicy.noSingleDisplay([], protectedIDs: [1])
        XCTAssertEqual(none.message, "This account has no display of its own to show.\nIt sees no displays.")
        XCTAssertEqual(none.log, "This account has no display of its own to show. It sees no displays. Main desktop displays: 1.")
        let shared = LocalMacCapturePolicy.noSingleDisplay([Seen(id: 1, isBuiltin: true, width: 1512, height: 982),
            Seen(id: 4, isBuiltin: false, width: 2560, height: 1440)], protectedIDs: [1, 4])
        XCTAssertEqual(shared.message, "This account has no display of its own to show.\n"
            + "Displays it sees: 1 (built-in, 1512 × 982, main desktop); 4 (2560 × 1440, main desktop).")
        XCTAssertEqual(shared.log, "This account has no display of its own to show. "
            + "Displays it sees: 1 (built-in, 1512 × 982, main desktop); 4 (2560 × 1440, main desktop). Main desktop displays: 1, 4.")
        let builtin = LocalMacCapturePolicy.noSingleDisplay([Seen(id: 7, isBuiltin: true, width: 1280, height: 800)], protectedIDs: [4])
        XCTAssertEqual(builtin.message, "This account has no display of its own to show.\nDisplays it sees: 7 (built-in, 1280 × 800).")
        let several = LocalMacCapturePolicy.noSingleDisplay([Seen(id: 5, isBuiltin: false, width: 1280, height: 800),
            Seen(id: 6, isBuiltin: false, width: 1280, height: 800), Seen(id: 4, isBuiltin: false, width: 2560, height: 1440)],
            protectedIDs: [4])
        XCTAssertEqual(several.message, "This account has more than one display of its own, so none is shown.\n"
            + "Displays it sees: 5 (1280 × 800); 6 (1280 × 800); 4 (2560 × 1440, main desktop).")
    }
    /// Issue #190: an account saw displays 14 and 15, neither the main desktop's, and refused both.
    func testAccountsOwnMainDisplayIsChosenWhenItSeesAnotherSessionsDisplay() {
        typealias Seen = LocalMacCapturePolicy.SeenDisplay
        let seen = [Seen(id: 14, isBuiltin: false, width: 1920, height: 1080),
            Seen(id: 15, isBuiltin: false, width: 1920, height: 1080), Seen(id: 2, isBuiltin: false, width: 3440, height: 1440)]
        XCTAssertEqual(LocalMacCapturePolicy.select(seen, sessionMain: 15, protectedIDs: [2]), 15)
        XCTAssertEqual(LocalMacCapturePolicy.select(Array(seen.prefix(1)), sessionMain: 0, protectedIDs: [2]), 14)
        // The session's main display never overrides the main desktop, the built-in panel or an unseen display.
        XCTAssertNil(LocalMacCapturePolicy.select(seen, sessionMain: 2, protectedIDs: [2]))
        XCTAssertNil(LocalMacCapturePolicy.select(seen, sessionMain: 99, protectedIDs: [2]))
        XCTAssertNil(LocalMacCapturePolicy.select(seen + [Seen(id: 1, isBuiltin: true, width: 1512, height: 982)],
            sessionMain: 1, protectedIDs: [2]))
    }
    /// tccd refuses Screen Recording while it is out of file descriptors, which happened as a
    /// fourth account logged in, although the grant was in place.
    func testDeclinedCaptureIsRetriedOnlyWhileAccessIsGranted() {
        let declined = LocalMacCapturePolicy.declinedCaptureCode
        XCTAssertEqual((0..<4).map { LocalMacCapturePolicy.retryDelay(code: declined, attempt: $0, accessGranted: true) },
            [.seconds(1), .seconds(2), .seconds(4), nil])
        XCTAssertNil(LocalMacCapturePolicy.retryDelay(code: declined, attempt: 0, accessGranted: false))
        XCTAssertNil(LocalMacCapturePolicy.retryDelay(code: -3802, attempt: 0, accessGranted: true))
    }
    /// A 3440 × 1440 desktop was squeezed into 1280 × 800, a 1280 × 536 strip between black bars, and
    /// then enlarged to fill a full-screen viewer, too blurred to read.
    func testDesktopFramesTakeTheDisplaysShapeAndTheLargestViewersSize() {
        func size(_ points: CGSize, _ scale: CGFloat, _ wanted: CGSize?) -> [Int] {
            let frame = LocalMacCapturePolicy.desktopSize(points: points, nativeScale: scale, wanted: wanted)
            return [frame.width, frame.height]
        }
        let ultrawide = CGSize(width: 3440, height: 1440)
        XCTAssertEqual(size(ultrawide, 1, nil), [1280, 536], "no viewer: today's width, without the bars")
        XCTAssertEqual(size(ultrawide, 1, CGSize(width: 3248, height: 1360)), [3248, 1360], "full-screen viewer")
        XCTAssertEqual(size(ultrawide, 1, CGSize(width: 600, height: 400)), [1280, 536], "a small viewer never shrinks it")
        XCTAssertEqual(size(ultrawide, 1, CGSize(width: 9000, height: 9000)), [3440, 1440], "never above the display's pixels")
        let retina = CGSize(width: 1512, height: 982)
        XCTAssertEqual(size(retina, 2, CGSize(width: 3024, height: 1964)), [3024, 1964], "Retina's own pixels")
        XCTAssertEqual(size(retina, 2, CGSize(width: 9000, height: 9000)), [3024, 1964])
        // A 6K display at 2× is more than a frame slot holds.
        let large = LocalMacCapturePolicy.desktopSize(points: CGSize(width: 3008, height: 1692), nativeScale: 2,
            wanted: CGSize(width: 9000, height: 9000))
        XCTAssertLessThanOrEqual(large.width * large.height * 4, LocalMacFrameRegion.maximumSlotSize)
        XCTAssertEqual(Double(large.width) / Double(large.height), 3008.0 / 1692, accuracy: 0.01)
        XCTAssertEqual([large.width % 2, large.height % 2], [0, 0])
    }
    func testAViewersSizeTravelsWithTheCaptureRequest() throws {
        var request = LocalMacRequest(.stream); request.enabled = true; request.protectedDisplayIDs = [2]
        request.width = 3248; request.height = 1360
        try LocalMacWire.decode(LocalMacRequest.self, from: JSONEncoder().encode(request)).validate()
        for (width, height) in [(0, 1360), (3248, 0), (20_000, 1360)] {
            request.width = width; request.height = height
            XCTAssertThrowsError(try request.validate())
        }
    }
    func testCaptureAuthorizationSurvivesWireRoundTrip() throws {
        var request = LocalMacRequest(.stream); request.enabled = true
        XCTAssertThrowsError(try request.validate())
        request.protectedDisplayIDs = [2, 3]
        let decoded = try LocalMacWire.decode(LocalMacRequest.self, from: JSONEncoder().encode(request))
        try decoded.validate()
        XCTAssertEqual(decoded.protectedDisplayIDs, [2, 3])
        request.enabled = false; request.protectedDisplayIDs = nil
        XCTAssertNoThrow(try request.validate())
    }
    func testLegacyAndFuturePeersFailBeforeDecodingOrExecutingOperations() throws {
        for version in [nil, 0, LocalMacWire.version + 1] as [Int?] {
            var payload: [String: Any] = ["operation": "futureUnsupportedOperation"]
            payload["protocolVersion"] = version
            let data = try JSONSerialization.data(withJSONObject: payload)
            XCTAssertThrowsError(try LocalMacWire.decode(LocalMacRequest.self, from: data)) {
                XCTAssertTrue($0.localizedDescription.contains("incompatible"))
            }
            XCTAssertThrowsError(try LocalMacWire.decode(LocalMacReply.self, from: data)) {
                XCTAssertTrue($0.localizedDescription.contains("incompatible"))
            }
        }
        let reply = LocalMacReply(id: UUID())
        XCTAssertEqual(try LocalMacWire.decode(LocalMacReply.self, from: JSONEncoder().encode(reply)).id, reply.id)
    }
}
