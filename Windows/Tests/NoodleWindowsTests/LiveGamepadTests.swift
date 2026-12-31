// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CXInput
import Foundation
import HubLink
import Testing
@testable import NoodleWindowsApp

@MainActor struct LiveGamepadTests {
    @Test func bothSticksButtonsTriggersAndMenuFollowTheLayout() {
        let controls = Gamepad(pads: [.init(left: "left", right: "right", up: "up"), .init(down: "d")],
                               buttons: ["a", "b", "x", "y", "l", "r", "1", "2"].map { .init(key: $0) },
                               menu: "escape")
        var state = XINPUT_GAMEPAD()
        state.sThumbLX = 4000
        state.bLeftTrigger = UInt8(XINPUT_GAMEPAD_TRIGGER_THRESHOLD)
        #expect(LiveGamepad.keys(state, for: controls).isEmpty)
        state.sThumbLX = .min
        state.sThumbLY = .max
        state.sThumbRY = .min
        state.wButtons = UInt16(XINPUT_GAMEPAD_A | XINPUT_GAMEPAD_Y | XINPUT_GAMEPAD_RIGHT_SHOULDER | XINPUT_GAMEPAD_START)
        state.bLeftTrigger = 255
        #expect(LiveGamepad.keys(state, for: controls) == ["left", "up", "d", "a", "y", "r", "1", "escape"])
        state.wButtons = UInt16(XINPUT_GAMEPAD_B | XINPUT_GAMEPAD_X | XINPUT_GAMEPAD_LEFT_SHOULDER)
        state.bLeftTrigger = 0
        state.bRightTrigger = 255
        #expect(LiveGamepad.keys(state, for: controls) == ["left", "up", "d", "b", "x", "l", "2"])
    }

    @Test func focusDisconnectAndOverlappingSourcesReleaseExactlyOnce() {
        var events = [SurfaceInput]()
        let pad = LiveGamepad { events.append($0) }
        var state = XINPUT_GAMEPAD()
        state.wButtons = UInt16(XINPUT_GAMEPAD_DPAD_LEFT | XINPUT_GAMEPAD_A)
        var connected = true
        pad.read = { $0 == 2 && connected ? state : nil }
        pad.controls = Gamepad(pads: [.init(left: "a", right: "d")], buttons: [.init(key: "a")])
        pad.poll()
        #expect(events.isEmpty)
        pad.active = true
        state.wButtons = 0
        state.sThumbLX = .min
        pad.poll()
        pad.poll()
        #expect(events == [.hold(key: "a", pressed: true)])
        state.sThumbLX = .max
        pad.poll()
        connected = false
        pad.poll()
        #expect(events == [.hold(key: "a", pressed: true), .hold(key: "a", pressed: false),
                           .hold(key: "d", pressed: true), .hold(key: "d", pressed: false)])
        events.removeAll()
        connected = true
        pad.poll()
        pad.active = false
        pad.poll()
        pad.controls = nil
        #expect(events == [.hold(key: "d", pressed: true), .hold(key: "d", pressed: false)])
    }

    @Test(arguments: [false, true])
    func layoutsOnTheWireReplaceHeldKeysAndReleaseBeforeCancellation(closeWhilePlaying: Bool) async {
        let (frames, sender) = AsyncThrowingStream<Data, Error>.makeStream()
        let session = LiveSession()
        var state = XINPUT_GAMEPAD()
        state.wButtons = UInt16(XINPUT_GAMEPAD_A)
        session.gamepad.read = { _ in state }
        session.gamepad.active = true
        var sent = [SurfaceControl]()
        var cancelled = false
        for key in ["space", "space", "x", "unknown", "y"] {
            let layout = Gamepad(buttons: [.init(key: key)])
            sender.yield(LinkProtocol.encode(LinkEvent.surfaceControls(controls: layout)))
        }
        if closeWhilePlaying {
            session.changed = { if session.notice == .starting { session.close() } }
            sender.yield(SurfaceStatus(notice: .starting).encoded)
        }
        sender.finish()
        await session.follow(LiveStream(frames: frames, send: { data in
            #expect(!cancelled)
            if let control = SurfaceControl(data) { sent.append(control) }
        }, cancel: {
            #expect(!cancelled)
            cancelled = true
        }))
        session.close()
        #expect(cancelled)
        #expect(session.gamepad.controls == nil)
        let expected: [SurfaceControl] = ["space", "x", "y"].flatMap { key in
            [.input(.hold(key: key, pressed: true)), .input(.hold(key: key, pressed: false))]
        }
        #expect(sent == expected)
    }
}
