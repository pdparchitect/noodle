// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerService
import ComputerServiceTesting
import Foundation
import SurfaceEncoding
import SurfaceWire
import Glibc
import Synchronization
import XCTest
@testable import NComputerKit

final class GuestClipboardTests: XCTestCase {
    @MainActor func testStreamRefusesUnsafeInputAndNeverEchoesTheGuestError() async throws {
        var applied = 0
        let streamer = SurfaceStreamer(capture: { nil }, canPaste: { true }, apply: { input in
            guard case .paste(let text) = input else { return }
            applied += 1
            if applied == 1 { throw SurfacePasteFailure.clipboardTool }
            if applied == 2 { throw NSError(domain: text, code: 1) }
        })
        var fds = [Int32](repeating: 0, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        let ours = SurfaceSocket(fd: fds[0]), viewer = SurfaceSocket(fd: fds[1])
        streamer.attach(ours)
        defer { streamer.stop(); viewer.close() }
        var replies = viewer.frames.makeAsyncIterator()
        let capability = await replies.next()
        XCTAssertEqual(capability.flatMap(SurfacePaste.init), .available(true))
        let marker = "private-paste-é🙂"
        for (i, text) in ["\0", marker, marker, marker].enumerated() {
            viewer.send(SurfaceControl.input(.paste(text)).encoded)
            let reply = await replies.next()
            let status = try XCTUnwrap(reply.flatMap(SurfacePaste.init))
            if i == 3 { XCTAssertEqual(status, .accepted); continue }
            guard case .failed(let detail) = status else { return XCTFail("Expected refusal") }
            XCTAssertFalse(detail.contains(marker))
            if i == 1 { XCTAssertTrue(detail.contains("wl-copy") && detail.contains("xclip")) }
        }
        XCTAssertEqual(applied, 3)
    }

    func testAbsentToolAndShellOutputBeforeReadinessNeverReceiveInput() async throws {
        for missing in [false, true] {
            let agent = WindowsAgent()
            let sent = Mutex<[UInt8]>([])
            let guest = StandInGuest(agent.guest!) { frame, guest in
                sent.withLock { $0.append(frame.type) }
                if frame.type == 1 {
                    if missing { guest.send(102, channel: frame.channel, payload: Data([127, 0, 0, 0])) }
                    else { guest.send(101, channel: frame.channel, payload: Data("shell startup".utf8)) }
                }
            }
            defer { withExtendedLifetime(guest) {} }
            guest.hello()
            _ = try await agent.waitForHello()
            do {
                try await GuestClipboard.write("clipboard", to: agent, macOS: false)
                XCTFail("The tool was not ready")
            } catch SurfacePasteFailure.clipboardTool { XCTAssertTrue(missing) }
            catch { XCTAssertFalse(missing) }
            XCTAssertFalse(sent.withLock { $0.contains(2) })
        }
    }

    func testRestartDoesNotReplayOrExposeText() async throws {
        let agent = WindowsAgent()
        let sent = Mutex<[Data]>([])
        let clipboard = "private-paste-é🙂\n" + String(repeating: "x", count: 150000)
        agent.log = { XCTAssertFalse($0.contains("private-paste")) }
        let guest = StandInGuest(agent.guest!) { frame, guest in
            switch frame.type {
            case 1:
                XCTAssertFalse(String(decoding: frame.payload, as: UTF8.self).contains("private-paste"))
                guest.send(101, channel: frame.channel, payload: Data("+".utf8))
            case 2:
                sent.withLock { $0.append(frame.payload) }
                guest.send(103, channel: frame.channel, payload: frame.payload)
                guest.hello()
            default: break
            }
        }
        defer { withExtendedLifetime(guest) {} }
        guest.hello()
        _ = try await agent.waitForHello()
        do {
            try await GuestClipboard.write(clipboard, to: agent, macOS: true)
            XCTFail("The guest restarted before confirming the paste")
        } catch { XCTAssertFalse(error.localizedDescription.contains("private-paste")) }
        _ = try await agent.waitForHello()
        XCTAssertEqual(sent.withLock { $0 }, [Data(clipboard.utf8)])
    }
}
