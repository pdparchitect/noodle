// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import WinSDK
import WinUI

/// Choose Conversation, as on the Mac: a small window over any app that finds a bot or group and floats its
/// conversation there, or sends it a message and goes. Escape gives the keyboard back to the app it came from.
@MainActor final class QuickLauncher {
    private let panel = PalettePanel(opensAfterSending: false)
    private var window: Window?
    private var isOpen = false
    /// The window that had the keyboard, which takes it up again in the same field.
    private var previous: HWND?

    init() {
        panel.cancelled = { [weak self] in self?.close(returning: true) }
        panel.chose = { [weak self] item in
            // A message leaves the person where they were; a conversation takes the keyboard itself.
            self?.close(returning: item.sendsOnly)
            item.run()
        }
    }

    /// The shortcut opens it, and closes it again.
    func toggle(_ items: () -> [PaletteItem]) {
        if isOpen { return close(returning: true) }
        previous = GetForegroundWindow()
        let window = self.window ?? makeWindow()
        self.window = window
        guard let handle = MainWindow.handle(of: window) else { return }
        panel.show(items())
        isOpen = true
        place(handle)
        try? window.activate()
        // Windows lets a program take the keyboard right after its shortcut was pressed.
        SetForegroundWindow(handle)
        panel.focus()
    }

    /// Before Noodle quits, which it does once its last window is closed.
    func discard() {
        isOpen = false
        try? window?.close()
        window = nil
    }

    private func close(returning: Bool) {
        guard isOpen else { return }
        isOpen = false
        // First, or Windows would choose the next window itself once this one is gone.
        if returning, let previous, IsWindow(previous) { SetForegroundWindow(previous) }
        previous = nil
        if let handle = window.flatMap(MainWindow.handle(of:)) { ShowWindow(handle, SW_HIDE) }
    }

    private func makeWindow() -> Window {
        let window = Window()
        window.title = "Choose Conversation"
        window.systemBackdrop = MicaBackdrop()
        let frame = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Padding="16"
              BorderThickness="1" BorderBrush="{ThemeResource SurfaceStrokeColorDefaultBrush}"/>
        """) as! Grid
        frame.children.append(panel.root)
        window.content = frame
        // The first time, the field can only take the keyboard once it has loaded.
        panel.root.loaded.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.panel.focus() } }
        MainWindow.setIcon(of: window)
        // Gone as soon as the person clicks elsewhere.
        window.activated.addHandler { [weak self] _, args in
            MainActor.assumeIsolated { if args?.windowActivationState == .deactivated { self?.close(returning: false) } }
        }
        window.closed.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.isOpen = false
                self?.window = nil
            }
        }
        return window
    }

    /// On the display with the pointer, its top always at the same height, over every other window.
    private func place(_ handle: HWND) {
        // No title bar or border, and not in the taskbar or Alt+Tab.
        let bars = LONG_PTR(WS_CAPTION | WS_THICKFRAME | WS_SYSMENU | WS_MINIMIZEBOX | WS_MAXIMIZEBOX)
        SetWindowLongPtrW(handle, GWL_STYLE, GetWindowLongPtrW(handle, GWL_STYLE) & ~bars | LONG_PTR(bitPattern: UInt64(UInt32(bitPattern: Int32(truncatingIfNeeded: WS_POPUP)))))
        SetWindowLongPtrW(handle, GWL_EXSTYLE, GetWindowLongPtrW(handle, GWL_EXSTYLE) & ~LONG_PTR(WS_EX_APPWINDOW) | LONG_PTR(WS_EX_TOOLWINDOW))
        // Windows 11 rounds its corners and gives it a shadow, as it does for windows with a border.
        var corners = UINT(2) // DWMWCP_ROUND
        DwmSetWindowAttribute(handle, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */, &corners, DWORD(MemoryLayout<UINT>.size))
        var point = POINT(), monitor = MONITORINFO()
        GetCursorPos(&point)
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        guard let display = MonitorFromPoint(point, DWORD(MONITOR_DEFAULTTONEAREST)), GetMonitorInfoW(display, &monitor) else { return }
        // Moved there first: each display has a scale of its own.
        SetWindowPos(handle, nil, monitor.rcWork.left, monitor.rcWork.top, 0, 0, UINT(SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE))
        let frame = Self.frame(in: monitor.rcWork, scale: Double(GetDpiForWindow(handle)) / 96)
        // HWND_TOPMOST is a pointer macro in the Windows SDK.
        SetWindowPos(handle, HWND(bitPattern: -1), frame.left, frame.top, frame.right - frame.left, frame.bottom - frame.top,
                     UINT(SWP_FRAMECHANGED | SWP_NOACTIVATE))
    }

    /// 540 by 440 at the display's scale, in the middle and above its centre; smaller where the display is.
    static func frame(in work: RECT, scale: Double) -> RECT {
        let width = min(Int32(540 * scale), work.right - work.left), height = min(Int32(440 * scale), work.bottom - work.top)
        let left = work.left + (work.right - work.left - width) / 2
        let top = work.top + min((work.bottom - work.top) / 5, work.bottom - work.top - height)
        return RECT(left: left, top: top, right: left + width, bottom: top + height)
    }
}
