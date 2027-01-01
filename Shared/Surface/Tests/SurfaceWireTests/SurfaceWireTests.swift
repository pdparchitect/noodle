// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import SurfaceWire
import XCTest

final class SurfaceWireTests: XCTestCase {
    func testViewportIsBoundedAndAcknowledgedByFrame() {
        func resize(_ width: Double?, _ height: Double?) -> SurfaceControl? {
            SurfaceControl(SurfaceControl.viewport(width: width, height: height, id: 9).encoded)
        }
        XCTAssertNil(resize(0, 812))
        XCTAssertNil(resize(nil, 812))
        XCTAssertNil(resize(390, -1))
        XCTAssertEqual(resize(1, 100000), .viewport(width: 200, height: 2048, id: 9))
        XCTAssertEqual(resize(nil, nil), .viewport(width: nil, height: nil, id: 9))
        let applied = SurfaceViewportApplied(id: 9, sequence: 24, width: 900, height: 620, wide: true)
        XCTAssertEqual(SurfaceViewportApplied(applied.encoded), applied)
        XCTAssertNil(SurfaceStatus(applied.encoded))
    }

    func testExplicitPasteIsWholeAndPrivate() {
        let marker = "private-clipboard-🪴"
        let text = marker + "\n" + String(repeating: "é", count: 6000)
        let input = SurfaceInput.paste(text)
        let control = SurfaceControl.input(input)
        XCTAssertEqual(SurfaceControl(control.encoded), control)
        XCTAssertFalse(String(describing: control).contains(marker))
        XCTAssertFalse(String(reflecting: input).contains(marker))
        XCTAssertNil(SurfaceControl(control.encoded.dropLast()))
        XCTAssertNil(SurfacePaste.rejection(for: text))
        let limit = String(repeating: "é", count: SurfacePaste.maximumBytes / 2)
        XCTAssertNil(SurfacePaste.rejection(for: limit))
        for invalid in ["", "\0", limit + marker] {
            let rejection = SurfacePaste.rejection(for: invalid)
            XCTAssertNotNil(rejection)
            XCTAssertFalse(rejection?.contains(marker) == true)
        }
    }

    func testPlayShowsOnlyCategoriesWithControllerSupport() {
        let game = Gamepad.playCategory(category: "games", hasControls: true)
        let player = Gamepad.playCategory(category: "media", hasControls: true)
        let drawing = Gamepad.playCategory(category: "creativity", hasControls: true)
        let touch = Gamepad.playCategory(category: "games", hasControls: false)
        XCTAssertNil(touch)
        XCTAssertNil(Gamepad.playCategory(category: nil, hasControls: false))
        XCTAssertEqual(Gamepad.playCategory(category: nil, hasControls: true), "games")

        let games = PlayCategories([game, game, touch])
        XCTAssertEqual(games.ordered, ["games"])
        XCTAssertEqual(games.tabs, [])
        XCTAssertEqual(PlayCategories([player, game]).tabs, ["games", "media"])
        XCTAssertEqual(PlayCategories([drawing, player, game]).tabs.map(PlayCategories.title), ["Games", "Media", "Creativity"])
        XCTAssertEqual(PlayCategories([touch]).ordered, [])
        XCTAssertEqual(PlayCategories([]).tabs, [])
    }

    func testPlayTabsFollowTheAvailableCategories() {
        let notes = Gamepad.playCategory(category: "writing", hasControls: true)
        let available = [notes, "utilities", "data", "writing"]
        XCTAssertEqual(PlayCategories(available).tabs, ["data", "utilities", "writing"])
        XCTAssertEqual(PlayCategories(available.reversed()).tabs, ["data", "utilities", "writing"])
        XCTAssertEqual(PlayCategories([notes]).ordered, ["writing"])
        XCTAssertEqual(PlayCategories([notes]).tabs, [])
    }

    #if os(Linux)
    func testKernelTransferChecksTheLimitAndCopiesWholeFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source"), destination = root.appendingPathComponent("destination")
        let bytes = Data(repeating: 9, count: (8 << 20) + 17)
        try bytes.write(to: source)
        let input = try XCTUnwrap(TransferHandover.open(source, toProvider: true))
        defer { close(input) }
        let output = try XCTUnwrap(TransferHandover.open(destination, toProvider: false))
        defer { close(output) }
        XCTAssertThrowsError(try TransferHandover.clone(input, to: output, limit: 1) { _, _ in XCTFail(); return 0 })
        let count = try TransferHandover.clone(input, to: output, limit: Int64(bytes.count)) { _, _ in
            throw XCTSkip("Neither a clone nor a kernel copy is available here.")
        }
        XCTAssertEqual(count, Int64(bytes.count))
        XCTAssertEqual(try Data(contentsOf: destination), bytes)
    }
    #endif

    private func pair() throws -> (SurfaceSocket, SurfaceSocket) {
        var fds: [Int32] = [0, 0]
        #if canImport(Darwin)
        let stream = SOCK_STREAM
        #else
        let stream = Int32(SOCK_STREAM.rawValue)
        #endif
        XCTAssertEqual(socketpair(AF_UNIX, stream, 0, &fds), 0)
        let ends = (SurfaceSocket(fd: fds[0]), SurfaceSocket(fd: fds[1]))
        addTeardownBlock { ends.0.close(); ends.1.close() }
        return ends
    }

    func testControllerDirectionsAndKeyChanges() {
        let pad = Gamepad.Pad(left: "a", right: "d", up: "w", down: "s")
        XCTAssertEqual(pad.held(x: 0.25, y: 0), [])
        XCTAssertEqual(pad.held(x: -1, y: 1), ["a", "w"])
        XCTAssertEqual(pad.held(at: CGPoint(x: 0, y: 0), in: CGRect(x: 0, y: 0, width: 80, height: 80)), ["a", "w"])
        XCTAssertEqual(Gamepad.Pad(left: "a", right: "d").held(x: 0, y: 1), [])
        XCTAssertEqual(GamepadKeyChange.changes(from: ["a", "w"], to: ["d", "w"]),
                       [.init(key: "a", pressed: false), .init(key: "d", pressed: true)])
    }

    func testInputRoundTripsThroughJSON() throws {
        let inputs: [SurfaceInput] = [.pointer(.down, x: 10, y: 20, clickCount: 2), .scroll(x: 5, y: 6, dx: 0, dy: -40),
                                      .secondary(.up, x: 3, y: 4), .key(.enter), .text("héllo")]
        for input in inputs {
            XCTAssertEqual(try JSONDecoder().decode(SurfaceInput.self, from: JSONEncoder().encode(input)), input)
        }
        for control in inputs.map(SurfaceControl.input) + [.view(width: 1200, height: 800), .keyFrame, .rate(bitsPerSecond: 1_000_000)] {
            XCTAssertEqual(SurfaceControl(control.encoded), control)
        }
    }

    /// Only a status reads as one, whatever else crosses the same channel.
    func testAClickCountsAtMostThreeTimes() {
        func count(_ clicks: String) -> Int? {
            let json = #"{"input":{"_0":{"pointer":{"_0":"down","x":1,"y":2,"clickCount":"# + clicks + "}}}}"
            guard case .input(.pointer(_, _, _, let count)) = SurfaceControl(Data(json.utf8)) else { return nil }
            return count
        }
        XCTAssertEqual(count("2"), 2)
        XCTAssertEqual(count("9223372036854775807"), 3)
        XCTAssertEqual(count("-4"), 1)
    }

    func testOnlyAStatusReadsAsOne() {
        for notice in [SurfaceNotice.starting, .notResponding, nil] {
            XCTAssertEqual(SurfaceStatus(SurfaceStatus(notice: notice).encoded), SurfaceStatus(notice: notice))
        }
        XCTAssertNil(SurfaceStatus(Data("{}".utf8)))
        XCTAssertNil(SurfaceStatus(Data(#"{"surfaceOpened":{"sessionID":"00000000-0000-0000-0000-000000000000"}}"#.utf8)))
        XCTAssertNil(SurfaceStatus(SurfaceControl.keyFrame.encoded))
    }

    /// Frames cross in order both ways, and closing one end ends the other.
    func testASocketCarriesFramesBothWays() async throws {
        let (companion, hub) = try pair()
        companion.send(Data([1, 2, 3]))
        companion.send(Data(repeating: 7, count: 200_000))
        hub.send(Data("{}".utf8))
        var down: [Data] = []
        for await frame in hub.frames { down.append(frame); if down.count == 2 { break } }
        XCTAssertEqual(down, [Data([1, 2, 3]), Data(repeating: 7, count: 200_000)])
        for await frame in companion.frames { XCTAssertEqual(frame, Data("{}".utf8)); break }
        companion.close()
        var more = 0
        for await _ in hub.frames { more += 1 }
        XCTAssertEqual(more, 0)
    }

    /// Video sent to a viewer that has gone ends the view, not the process sending it.
    func testSendingToAViewerThatLeftEndsOnlyTheView() async throws {
        var fds: [Int32] = [0, 0]
        #if canImport(Darwin)
        let stream = SOCK_STREAM
        #else
        let stream = Int32(SOCK_STREAM.rawValue)
        #endif
        XCTAssertEqual(socketpair(AF_UNIX, stream, 0, &fds), 0)
        _ = close(fds[1])
        let companion = SurfaceSocket(fd: fds[0])
        defer { companion.close() }
        for _ in 0..<100 where !companion.isClosed {
            companion.send(Data(repeating: 1, count: 64_000))
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(companion.isClosed)
    }

    /// A viewer gone before its socket is taken on ends the view there and then: nothing is ever written to
    /// it, since on a Mac writing to such a socket would end the whole process with SIGPIPE.
    func testAViewerGoneBeforeItsSocketIsTakenOnEndsTheViewAtOnce() {
        var fds: [Int32] = [0, 0]
        #if canImport(Darwin)
        let stream = SOCK_STREAM
        #else
        let stream = Int32(SOCK_STREAM.rawValue)
        #endif
        XCTAssertEqual(socketpair(AF_UNIX, stream, 0, &fds), 0)
        _ = close(fds[1])
        let companion = SurfaceSocket(fd: fds[0])
        defer { companion.close() }
        XCTAssertTrue(companion.isClosed)
    }
}
