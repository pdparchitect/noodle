import Foundation
import WinSDK

/// The Windows clipboard, through its own calls: text a message copies, and files Explorer copied for pasting.
enum Clipboard {
    /// Puts text on the clipboard, replacing what was there.
    static func copy(_ text: String) {
        guard OpenClipboard(nil) else { return }
        defer { CloseClipboard() }
        EmptyClipboard()
        let wide = text.wide
        guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(wide.count * MemoryLayout<UInt16>.size)) else { return }
        guard let pointer = GlobalLock(memory) else {
            GlobalFree(memory)
            return
        }
        wide.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        GlobalUnlock(memory)
        // The clipboard owns the memory once it takes it.
        if SetClipboardData(UINT(CF_UNICODETEXT), memory) == nil { GlobalFree(memory) }
    }

    /// The files on the clipboard, as Explorer's Copy puts them there; nil when it holds none.
    static func files() -> [URL]? {
        guard IsClipboardFormatAvailable(UINT(CF_HDROP)), OpenClipboard(nil) else { return nil }
        defer { CloseClipboard() }
        guard let data = GetClipboardData(UINT(CF_HDROP)) else { return nil }
        let drop = HDROP(OpaquePointer(data))
        let count = DragQueryFileW(drop, 0xFFFF_FFFF, nil, 0)
        return (0..<count).compactMap { index in
            let length = DragQueryFileW(drop, index, nil, 0)
            var buffer = [UInt16](repeating: 0, count: Int(length) + 1)
            guard DragQueryFileW(drop, index, &buffer, UINT(buffer.count)) > 0 else { return nil }
            return URL(fileURLWithPath: String(decoding: buffer.prefix(Int(length)), as: UTF16.self))
        }
    }
}

/// The keyboard's state, as Windows reports it while a key is handled.
enum Keyboard {
    static var isControlDown: Bool { GetKeyState(Int32(VK_CONTROL)) < 0 }

    /// Whether the window the person is using is one of this app's, so what it shows is in front of them.
    static var isAppInFront: Bool {
        guard let window = GetForegroundWindow(), IsIconic(window) == false else { return false }
        var process: DWORD = 0
        GetWindowThreadProcessId(window, &process)
        return process == GetCurrentProcessId()
    }
}
