import Foundation
import NoodleCore
import WinSDK

/// Noodle's shortcuts on Windows: the actions and keys NoodleCore lists for every app, with Ctrl for Command and Alt
/// for Option, plus Settings on Ctrl+, as Windows apps have it.
enum Shortcuts {
    /// The shortcuts this app acts on, in the order its menu and Settings list them.
    static let offered: [NoodleShortcut] = [.newBot, .newGroup, .searchConversations, .commandPalette, .showTasks, .showUsage, .stopBot]

    struct Key: Equatable {
        let code: Int32
        let control: Bool, shift: Bool, alt: Bool
    }

    static let settings = Key(code: 188, control: true, shift: false, alt: false)

    /// A binding as Windows keys; nil for one Windows cannot press the same way, such as a double tap.
    static func key(for binding: KeyBinding) -> Key? {
        guard !binding.isDoubleTap, let code = virtualKey(binding.key) else { return nil }
        return Key(code: code, control: binding.modifiers.contains(.command), shift: binding.modifiers.contains(.shift),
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

    static func text(_ shortcut: NoodleShortcut) -> String? { key(for: shortcut.defaultBinding).map(text) }

    /// The key just pressed, with the modifiers held, as Windows reports them while it is handled.
    static func pressed(_ code: Int32) -> Key {
        Key(code: code, control: GetKeyState(Int32(VK_CONTROL)) < 0, shift: GetKeyState(Int32(VK_SHIFT)) < 0,
            alt: GetKeyState(Int32(VK_MENU)) < 0)
    }

    /// Which offered shortcut, if any, a key is.
    static func shortcut(for key: Key) -> NoodleShortcut? {
        offered.first { self.key(for: $0.defaultBinding) == key }
    }
}
