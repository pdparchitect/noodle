// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CXInput
import HubLink

/// XInput reports a complete controller at once. Combine its sources before sending changes:
/// a button, the d-pad and a stick may all be holding the same key.
@MainActor final class LiveGamepad {
    var active = false {
        didSet { if active != oldValue { follow() } }
    }
    var controls: Gamepad? {
        didSet { if controls != oldValue { follow() } }
    }
    private let send: (SurfaceInput) -> Void
    private var polling: Task<Void, Never>?
    private var held = Set<String>()
    private var slot: UInt32?
    var read: (UInt32) -> XINPUT_GAMEPAD? = { index in
        var state = XINPUT_STATE()
        guard XInputGetState(index, &state) == 0 else { return nil }
        return state.Gamepad
    }

    init(send: @escaping (SurfaceInput) -> Void) { self.send = send }

    private func follow() {
        polling?.cancel()
        polling = nil
        slot = nil
        apply([])
        guard active, let controls, (try? controls.validate()) != nil else { return }
        poll()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                // Checking disconnected slots can be slow. Look again only occasionally.
                let delay: Duration = self?.slot == nil ? .seconds(1) : .milliseconds(16)
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.poll()
            }
        }
    }

    func poll() {
        guard active, let controls else { return }
        if let slot {
            guard let state = read(slot) else {
                self.slot = nil
                apply([])
                return
            }
            apply(Self.keys(state, for: controls))
        } else {
            for index in 0..<UInt32(XUSER_MAX_COUNT) {
                guard let state = read(index) else { continue }
                slot = index
                apply(Self.keys(state, for: controls))
                break
            }
        }
    }

    private func apply(_ next: Set<String>) {
        guard held != next else { return }
        let changes = GamepadKeyChange.changes(from: held, to: next)
        held = next
        for change in changes { send(.hold(key: change.key, pressed: change.pressed)) }
    }

    static func keys(_ state: XINPUT_GAMEPAD, for controls: Gamepad) -> Set<String> {
        func pressed(_ mask: Int32) -> Bool { state.wButtons & UInt16(mask) != 0 }
        func stick(_ value: Int16) -> Float { Float(value) / 32768 }
        var keys = Set<String>()
        if let pad = controls.pads.first {
            let x: Float = pressed(XINPUT_GAMEPAD_DPAD_LEFT) ? -1 : pressed(XINPUT_GAMEPAD_DPAD_RIGHT) ? 1 : 0
            let y: Float = pressed(XINPUT_GAMEPAD_DPAD_UP) ? 1 : pressed(XINPUT_GAMEPAD_DPAD_DOWN) ? -1 : 0
            keys.formUnion(pad.held(x: x, y: y))
            keys.formUnion(pad.held(x: stick(state.sThumbLX), y: stick(state.sThumbLY)))
        }
        if controls.pads.count > 1 {
            keys.formUnion(controls.pads[1].held(x: stick(state.sThumbRX), y: stick(state.sThumbRY)))
        }
        let buttons = [pressed(XINPUT_GAMEPAD_A), pressed(XINPUT_GAMEPAD_B), pressed(XINPUT_GAMEPAD_X),
                       pressed(XINPUT_GAMEPAD_Y), pressed(XINPUT_GAMEPAD_LEFT_SHOULDER), pressed(XINPUT_GAMEPAD_RIGHT_SHOULDER),
                       state.bLeftTrigger > XINPUT_GAMEPAD_TRIGGER_THRESHOLD, state.bRightTrigger > XINPUT_GAMEPAD_TRIGGER_THRESHOLD]
        for (button, down) in zip(controls.buttons, buttons) where down { keys.insert(button.key) }
        if pressed(XINPUT_GAMEPAD_START), let menu = controls.menu { keys.insert(menu) }
        return keys
    }
}
