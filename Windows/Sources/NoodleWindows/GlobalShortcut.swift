// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import WinSDK

/// Choose Conversation's key, which works from any app. Windows gives a key to one program at a time and takes it from
/// every other, so it is left alone where it is already used: by another program, or to type a character.
@MainActor final class GlobalShortcut {
    enum Problem: Equatable {
        /// Another program has it.
        case taken
        /// One of this PC's keyboards types something with it, as AltGr is Ctrl+Alt to Windows.
        case types(String)
    }

    /// Why the key does not work from other apps; nil while it does, or with none set.
    private(set) var problem: Problem?
    private var reserved: Shortcuts.Key?
    private let window: HWND?

    nonisolated private static let id: Int32 = 1
    /// Windows' RegisterHotKey and UnregisterHotKey, and what the installed keyboards type, which tests replace.
    static var reserve: (HWND, Shortcuts.Key) -> Bool = { window, key in
        var modifiers = MOD_NOREPEAT
        if key.control { modifiers |= MOD_CONTROL }
        if key.shift { modifiers |= MOD_SHIFT }
        if key.alt { modifiers |= MOD_ALT }
        return RegisterHotKey(window, id, UINT(modifiers), UINT(key.code))
    }
    static var release: (HWND) -> Void = { _ = UnregisterHotKey($0, id) }
    static var typed: (Shortcuts.Key) -> String? = { typed(by: $0, on: keyboards()) }

    /// `window` is told of the key with WM_HOTKEY.
    init(window: HWND?) { self.window = window }

    /// Takes the shortcut as Settings has it now, or lets it go while Settings waits for a new one.
    func update() {
        if let window, reserved != nil { Self.release(window) }
        reserved = nil
        problem = nil
        guard let window, !Shortcuts.isRecording,
              let key = Shortcuts.binding(for: .chooseConversation).flatMap(Shortcuts.key(for:)) else { return }
        if let text = Self.typed(key) { problem = .types(text) }
        else if Self.reserve(window, key) { reserved = key }
        else { problem = .taken }
    }

    /// The problem in words for Settings.
    static func words(_ problem: Problem, _ key: String) -> String {
        switch problem {
        case .taken: return "Another program uses \(key). Choose another shortcut."
        case .types(let text):
            let what = text.contains { $0.isWhitespace } ? "a space that keeps words together" : "“\(text)”"
            return "\(key) types \(what) on a keyboard of this PC. Choose another shortcut."
        }
    }

    /// The keyboards the person can switch between.
    static func keyboards() -> [HKL] {
        let count = GetKeyboardLayoutList(0, nil)
        guard count > 0 else { return [] }
        var list = [HKL?](repeating: nil, count: Int(count))
        return list.withUnsafeMutableBufferPointer { buffer in
            let found = GetKeyboardLayoutList(count, buffer.baseAddress)
            return buffer.prefix(Int(found)).compactMap { $0 }
        }
    }

    /// What the key types on the first of `keyboards` that types something with it. Only keys with Ctrl and Alt do.
    static func typed(by key: Shortcuts.Key, on keyboards: [HKL]) -> String? {
        guard key.control, key.alt else { return nil }
        var state = [BYTE](repeating: 0, count: 256)
        for code in [VK_CONTROL, VK_LCONTROL, VK_MENU, VK_RMENU] + (key.shift ? [VK_SHIFT, VK_LSHIFT] : []) { state[Int(code)] = 0x80 }
        for keyboard in keyboards {
            var text = [WCHAR](repeating: 0, count: 8)
            let scan = MapVirtualKeyExW(UINT(key.code), UINT(MAPVK_VK_TO_VSC), keyboard)
            // 4 leaves the keyboard's own state alone, so an accent typed just before still joins its letter.
            let count = ToUnicodeEx(UINT(key.code), scan, state, &text, 8, 4, keyboard)
            // Below zero is an accent waiting for its letter.
            let length = count < 0 ? 1 : Int(count)
            guard length > 0, text[0] >= 0x20 else { continue }
            return String(decoding: text.prefix(length), as: UTF16.self)
        }
        return nil
    }
}
