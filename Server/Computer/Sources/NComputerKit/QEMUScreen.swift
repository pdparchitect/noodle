// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SurfaceEncoding
import ComputerContainers
import ComputerCore
import Foundation
import SurfaceWire

/// The screen of a Windows that QEMU runs, as its machine shows it, without VNC: QEMU's monitor writes the screen to
/// a file in memory, and presses keys and moves the pointer through the machine's USB keyboard and tablet.
@MainActor final class QEMUScreen: MachineScreen {
    /// What QMP's `input-send-event` takes.
    enum Event: Encodable, Equatable {
        case key(String, down: Bool)
        case abs(String, Int)
        case button(String, down: Bool)

        private struct Key: Encodable { let type = "qcode"; let data: String }
        private enum Kind: String, Encodable { case key, abs, btn }
        private enum Keys: String, CodingKey { case type, data, down, key, axis, value, button }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: Keys.self)
            switch self {
            case .key(let qcode, let down):
                try container.encode(Kind.key, forKey: .type)
                var data = container.nestedContainer(keyedBy: Keys.self, forKey: .data)
                try data.encode(down, forKey: .down)
                try data.encode(Key(data: qcode), forKey: .key)
            case .abs(let axis, let value):
                try container.encode(Kind.abs, forKey: .type)
                var data = container.nestedContainer(keyedBy: Keys.self, forKey: .data)
                try data.encode(axis, forKey: .axis)
                try data.encode(value, forKey: .value)
            case .button(let button, let down):
                try container.encode(Kind.btn, forKey: .type)
                var data = container.nestedContainer(keyedBy: Keys.self, forKey: .data)
                try data.encode(button, forKey: .button)
                try data.encode(down, forKey: .down)
            }
        }
    }

    let monitor: URL
    private let dump: URL
    private var last = Data()
    private var size = (width: 0, height: 0)

    init(monitor: URL, dump: URL) {
        self.monitor = monitor
        self.dump = dump
    }

    func capture() async throws -> DesktopSurfaceConnection.Frame? {
        try FileManager.default.createDirectory(at: dump.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try await QEMUMonitor.execute(monitor, Self.command("screendump", ["filename": dump.path, "format": "ppm"]))
        let data = try Data(contentsOf: dump)
        try? FileManager.default.removeItem(at: dump)
        let changed = data != last
        last = data
        var frame = try await Task.detached { try Self.frame(ppm: data) }.value
        frame.changed = changed
        size = (frame.width, frame.height)
        return frame
    }

    func apply(_ input: SurfaceInput) async throws {
        guard size.width > 0 else { return }
        for events in Self.events(for: input, width: Double(size.width), height: Double(size.height)) {
            try await send(events)
            // The USB keyboard takes one key a poll, about every 10 ms, and keeps no more than 16 waiting.
            if events.contains(where: { if case .key = $0 { true } else { false } }) {
                try await Task.sleep(for: .milliseconds(10 * events.count))
            }
        }
    }

    func pasteShortcut(command: Bool) async throws {
        try await send(Self.pasteEvents(command: command))
    }

    nonisolated static func pasteEvents(command: Bool) -> [Event] {
        let modifier = command ? "meta_l" : "ctrl"
        return [.key(modifier, down: true), .key("v", down: true), .key("v", down: false), .key(modifier, down: false)]
    }

    private static func command(_ name: String, _ arguments: [String: String]) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["execute": name, "arguments": arguments])) ?? Data()
    }

    // MARK: The screen

    /// QEMU's screen as a binary PPM, as the encoder's BGRX pixels.
    nonisolated static func frame(ppm data: Data) throws -> DesktopSurfaceConnection.Frame {
        // "P6", width, height and the largest value, each after white space, then one more white space and the pixels.
        var fields: [Int] = [], index = data.startIndex, field = ""
        func refuse() -> ComputerError { ComputerError("Windows' screen came back in a form ncomputerd does not read.") }
        guard data.count > 2, data[index] == UInt8(ascii: "P"), data[index + 1] == UInt8(ascii: "6") else { throw refuse() }
        index += 2
        while fields.count < 3, index < data.endIndex {
            let byte = data[index]
            index += 1
            if byte == UInt8(ascii: "#") {
                while index < data.endIndex, data[index] != 10 { index += 1 }
            } else if (48...57).contains(byte) {
                field.append(Character(UnicodeScalar(byte)))
            } else if !field.isEmpty {
                fields.append(Int(field) ?? 0)
                field = ""
            }
        }
        guard fields.count == 3, fields[2] == 255, fields[0] > 0, fields[1] > 0 else { throw refuse() }
        let (width, height) = (fields[0], fields[1])
        let count = width * height
        guard data.endIndex - index >= count * 3 else { throw refuse() }
        var pixels = [UInt8](repeating: 0, count: count * 4)
        data.withUnsafeBytes { raw in
            pixels.withUnsafeMutableBufferPointer { out in
                nc_rgb_to_bgrx(raw.baseAddress!.advanced(by: index - data.startIndex).assumingMemoryBound(to: UInt8.self),
                               out.baseAddress!, count)
            }
        }
        return DesktopSurfaceConnection.Frame(width: width, height: height, pixels: pixels, changed: true)
    }

    // MARK: Keyboard and pointer

    /// The monitor commands for what a person did, each a list of events to send at once. Points are pixels here.
    nonisolated static func events(for input: SurfaceInput, width: Double, height: Double) -> [[Event]] {
        func at(_ x: Double, _ y: Double) -> [Event] {
            func scaled(_ value: Double, _ extent: Double) -> Int { Int(min(max(value / max(extent, 1), 0), 1) * 32767) }
            return [.abs("x", scaled(x, width)), .abs("y", scaled(y, height))]
        }
        func press(_ qcode: String, shifted: Bool = false) -> [Event] {
            let key: [Event] = [.key(qcode, down: true), .key(qcode, down: false)]
            return shifted ? [.key("shift", down: true)] + key + [.key("shift", down: false)] : key
        }
        switch input {
        case .paste: return []
        case .pointer(let phase, let x, let y, _):
            switch phase {
            case .move, .drag: return [at(x, y)]
            case .down: return [at(x, y) + [.button("left", down: true)]]
            case .up: return [at(x, y) + [.button("left", down: false)]]
            }
        case .secondary(let phase, let x, let y):
            switch phase {
            case .move, .drag: return [at(x, y)]
            case .down: return [at(x, y) + [.button("right", down: true)]]
            case .up: return [at(x, y) + [.button("right", down: false)]]
            }
        case .scroll(let x, let y, let dx, let dy):
            // A wheel step for about every 40 points, as a Desktop's surface takes them.
            func steps(_ delta: Double) -> Int { delta == 0 ? 0 : Int(abs(delta)) / 40 + 1 }
            var events = at(x, y)
            for _ in 0..<steps(dy) { events += [.button(dy > 0 ? "wheel-down" : "wheel-up", down: true), .button(dy > 0 ? "wheel-down" : "wheel-up", down: false)] }
            for _ in 0..<steps(dx) { events += [.button(dx > 0 ? "wheel-right" : "wheel-left", down: true), .button(dx > 0 ? "wheel-right" : "wheel-left", down: false)] }
            return [events]
        case .key(let key):
            return [press(named[key] ?? "spc")]
        case .hold(let key, let pressed):
            let qcode = SurfaceInput.Key(rawValue: key).flatMap { named[$0] } ?? keys[Character(key)]?.qcode
            return qcode.map { [[.key($0, down: pressed)]] } ?? []
        case .text(let text):
            return text.compactMap { keys[$0].map { press($0.qcode, shifted: $0.shifted) } }
        }
    }

    private nonisolated static let named: [SurfaceInput.Key: String] = [
        .enter: "ret", .tab: "tab", .escape: "esc", .backspace: "backspace", .space: "spc",
        .left: "left", .right: "right", .up: "up", .down: "down",
    ]

    /// The keys of a US keyboard, which Windows is set up with, and whether each character needs Shift.
    private nonisolated static let keys: [Character: (qcode: String, shifted: Bool)] = {
        var keys: [Character: (String, Bool)] = [" ": ("spc", false), "\n": ("ret", false), "\r": ("ret", false), "\t": ("tab", false)]
        for letter in "abcdefghijklmnopqrstuvwxyz" {
            keys[letter] = (String(letter), false)
            keys[Character(letter.uppercased())] = (String(letter), true)
        }
        for (digit, shifted) in zip("1234567890", "!@#$%^&*()") {
            keys[digit] = (String(digit), false)
            keys[shifted] = (String(digit), true)
        }
        for (plain, shifted, qcode) in [("-", "_", "minus"), ("=", "+", "equal"), ("[", "{", "bracket_left"),
                                        ("]", "}", "bracket_right"), ("\\", "|", "backslash"), (";", ":", "semicolon"),
                                        ("'", "\"", "apostrophe"), ("`", "~", "grave_accent"), (",", "<", "comma"),
                                        (".", ">", "dot"), ("/", "?", "slash")] {
            keys[Character(plain)] = (qcode, false)
            keys[Character(shifted)] = (qcode, true)
        }
        return keys.mapValues { (qcode: $0.0, shifted: $0.1) }
    }()
}
