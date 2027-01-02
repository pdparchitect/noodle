// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import WinSDK

/// Noodle's shortcuts on Windows: the actions and keys NoodleCore lists for every app, with Ctrl for Command and Alt
/// for Option, plus Settings on Ctrl+, as Windows apps have it. Settings › Keybindings changes them, as on the Mac,
/// kept with NoodleCore's KeyboardShortcutPreferences under the Mac's name.
@MainActor enum Shortcuts {
    /// The shortcuts this app acts on, in the order its menu and Settings list them.
    static let offered: [NoodleShortcut] = [.newBot, .newGroup, .searchConversations, .commandPalette, .chooseConversation, .showTasks, .showLibrary, .showUsage, .stopBot]

    static let defaultsKey = "Noodle.keyboardShortcuts.v1"
    static var preferences = KeyboardShortcutPreferences(data: UserDefaults.standard.data(forKey: defaultsKey),
                                                         catalog: offered.map(\.definition))
    /// While Settings waits for a new shortcut, the windows leave the keys to it.
    static var isRecording = false {
        didSet { if isRecording != oldValue { global?.update() } }
    }
    /// Choose Conversation's, which Windows hears in any app; set once there is a window to tell.
    static var global: GlobalShortcut?

    /// The shortcut's key now, nil once cleared.
    static func binding(for shortcut: NoodleShortcut) -> KeyBinding? { preferences.binding(for: shortcut.definition) }

    /// Changes the shortcuts and keeps them, or throws why not, such as a key another shortcut has.
    static func change(_ apply: (inout KeyboardShortcutPreferences) throws -> Void) throws {
        var changed = preferences
        try apply(&changed)
        preferences = changed
        if changed.isDefault { UserDefaults.standard.removeObject(forKey: defaultsKey) }
        else { UserDefaults.standard.set(try? JSONEncoder().encode(changed), forKey: defaultsKey) }
        UserDefaults.standard.synchronize()
        global?.update()
    }

    /// What already has a key on Windows that NoodleCore's list, made for the Mac, does not know: the message box's
    /// Send Immediately and Paste as Attachment, and Redo.
    static func takenOnWindows(_ binding: KeyBinding) -> String? {
        switch (binding.key, binding.modifiers) {
        case ("\r", .command): "Send Immediately"
        case ("y", .command): "Redo"
        case ("v", [.command, .option]): "Paste as Attachment"
        default: nil
        }
    }

    /// Why a key can't be a shortcut, in Windows' words.
    static func problem(_ error: Error) -> String {
        if case ShortcutError.invalid = error { return "Use Ctrl or Alt with a key." }
        return error.localizedDescription
    }

    /// The binding a pressed key makes, for Settings to keep; nil for a key a shortcut can't have.
    static func binding(for key: Key) -> KeyBinding? {
        let name: String
        switch key.code {
        case 190: name = "."
        case 188: name = ","
        case 32: name = " "
        case 13: name = "\r"
        case 0x30...0x39, 0x41...0x5A: name = String(UnicodeScalar(UInt8(key.code))).lowercased()
        default: return nil
        }
        var modifiers: KeyBinding.Modifiers = []
        if key.control { modifiers.insert(.command) }
        if key.shift { modifiers.insert(.shift) }
        if key.alt { modifiers.insert(.option) }
        return KeyBinding(name, modifiers: modifiers)
    }

    /// F11, which shows a window full screen and back, as Windows apps do.
    static let fullScreen = Key(code: 0x7A, control: false, shift: false, alt: false)

    struct Key: Equatable {
        let code: Int32
        let control: Bool, shift: Bool, alt: Bool
    }

    static let settings = Key(code: 188, control: true, shift: false, alt: false)

    /// A binding as Windows keys, with the Mac's Control as Ctrl too; nil for one Windows cannot press the same way, such as a double tap.
    static func key(for binding: KeyBinding) -> Key? {
        guard !binding.isDoubleTap, let code = virtualKey(binding.key) else { return nil }
        return Key(code: code, control: !binding.modifiers.isDisjoint(with: [.command, .control]), shift: binding.modifiers.contains(.shift),
                   alt: binding.modifiers.contains(.option))
    }

    /// A key as Windows names it, from the character a binding gives.
    private static func virtualKey(_ key: String) -> Int32? {
        switch key {
        case ".": return 190
        case ",": return 188
        case " ": return 32
        case "\r": return 13
        default:
            guard key.count == 1, let scalar = key.uppercased().unicodeScalars.first, scalar.isASCII,
                  CharacterSet.alphanumerics.contains(scalar) else { return nil }
            return Int32(scalar.value)
        }
    }

    static func text(_ key: Key) -> String {
        let name: String = switch key.code {
        case 190: "."
        case 188: ","
        case 32: "Space"
        case 13: "Enter"
        default: String(UnicodeScalar(UInt8(key.code)))
        }
        let parts = (key.control ? ["Ctrl"] : []) + (key.shift ? ["Shift"] : []) + (key.alt ? ["Alt"] : []) + [name]
        return parts.joined(separator: "+")
    }

    static func text(_ shortcut: NoodleShortcut) -> String? { binding(for: shortcut).flatMap(key(for:)).map(text) }

    /// The key just pressed, with the modifiers held, as Windows reports them while it is handled.
    static func pressed(_ code: Int32) -> Key {
        Key(code: code, control: GetKeyState(Int32(VK_CONTROL)) < 0, shift: GetKeyState(Int32(VK_SHIFT)) < 0,
            alt: GetKeyState(Int32(VK_MENU)) < 0)
    }

    /// Which offered shortcut, if any, a key pressed in a window is. Choose Conversation comes from Windows, whatever
    /// window is in front; where it does not, the key is another program's or types something.
    static func shortcut(for key: Key) -> NoodleShortcut? {
        offered.first { $0 != .chooseConversation && binding(for: $0).flatMap(self.key(for:)) == key }
    }
}
