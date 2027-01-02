// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import ProductIdentity
import WinSDK

/// Noodle in the notification area while it runs, with or without its window: an icon there whose notifications
/// Windows shows as toasts, whose right-click menu opens Noodle, sets the person away and quits, and the unread count
/// as a badge over the taskbar button. All are Win32's own, as an app shipped without a package has no identity for
/// the Windows App SDK's notifications. Clicking a notification, or the icon, brings the window forward on the
/// conversation it was about.
@MainActor final class Notifier {
    /// Called with the conversation a clicked notification was about, or nil for the icon alone.
    var opened: ((String?) -> Void)?
    /// An item of the icon's menu: its words, whether it can be chosen, and what it does; nil is a separator.
    typealias MenuItem = (title: String, isEnabled: Bool, action: @MainActor () -> Void)?
    /// The icon's right-click menu, made as it opens. Its first item is the default, which a click on the icon does.
    var menu: (() -> [MenuItem])?
    /// The menu last shown, whose item Windows names by its place once one is chosen.
    private var shownMenu: [MenuItem] = []
    private var data = NOTIFYICONDATAW()
    private(set) var network: HubNetworkMonitor?
    fileprivate var foreground: (@MainActor (Bool) -> Void)?
    /// The shortcut that works in any app was pressed.
    var shortcutPressed: (() -> Void)?
    /// The window Windows tells of it.
    var window: HWND? { data.hWnd }

    /// Whether the icon is in the notification area: without it, nothing could bring the window back or quit.
    private(set) var isShown = false
    /// The conversation of the latest notification, which a click on it opens.
    private var latest: String?
    private var taskbar: UnsafeMutablePointer<ITaskbarList3>?
    private var badge: HICON?
    private static let log = ProductLog(.app, .notifications)
    /// The message the notification area sends the icon's window.
    nonisolated fileprivate static let callbackMessage = UINT(WM_APP + 1)
    nonisolated(unsafe) fileprivate static weak var current: Notifier?
    private static let className = "NoodleNotificationArea".wide

    init() {
        Self.current = self
        let instance = GetModuleHandleW(nil)
        var windowClass = WNDCLASSW()
        windowClass.lpfnWndProc = notifierProcedure
        windowClass.hInstance = instance
        Self.className.withUnsafeBufferPointer { name in
            windowClass.lpszClassName = name.baseAddress
            _ = RegisterClassW(&windowClass)
        }
        // A window that is never shown, which receives what the notification area sends. Not a message-only one: the icon's
        // menu needs a window that can come to the foreground, or a click elsewhere would not close it.
        let window = Self.className.withUnsafeBufferPointer { name in
            CreateWindowExW(DWORD(WS_EX_TOOLWINDOW), name.baseAddress, nil, DWORD(WS_POPUP), 0, 0, 0, 0, nil, nil, instance, nil)
        }
        guard let window else {
            Self.log.warning("The notification area icon has no window, so replies do not notify")
            return
        }
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = window
        data.uID = 1
        data.uCallbackMessage = Self.callbackMessage
        data.hIcon = Self.appIcon(small: true)
        Self.copy("Noodle", into: &data.szTip)
        addIcon()
    }

    func watchNetwork(foreground: @escaping @MainActor (Bool) -> Void,
                      changed: @escaping @MainActor (HubRouteHistory.Network, Bool) -> Void) {
        guard let window = data.hWnd, network == nil else { return }
        self.foreground = foreground
        var process: DWORD = 0
        if let active = GetForegroundWindow() { _ = GetWindowThreadProcessId(active, &process) }
        foreground(process == GetCurrentProcessId())
        network = HubNetworkMonitor(window: window, changed: changed)
    }

    /// Windows' Shell_NotifyIconW, which tests replace.
    static var shell: (DWORD, inout NOTIFYICONDATAW) -> Bool = { Shell_NotifyIconW($0, &$1) == true }

    /// Puts the icon in the notification area: at launch, and again whenever Explorer starts again, which drops every icon.
    private func addIcon() {
        guard data.hWnd != nil else { return }
        data.uFlags = UINT(NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP)
        guard Self.shell(DWORD(NIM_ADD), &data) else {
            isShown = false
            Self.log.warning("Windows did not show the notification area icon")
            return
        }
        data.uVersion = UINT(NOTIFYICON_VERSION_4)
        _ = Self.shell(DWORD(NIM_SETVERSION), &data)
        isShown = true
    }

    /// The taskbar is back: after Explorer started again, which dropped the icon, but also, since Windows 10, after the
    /// main display's scaling changed, when the icon is still there and adding it again would fail. So it is taken out
    /// first, whatever that says, then added.
    func taskbarCreated() {
        guard data.hWnd != nil else { return }
        _ = Self.shell(DWORD(NIM_DELETE), &data)
        addIcon()
    }

    /// The message Explorer broadcasts once the taskbar is back, after Explorer started again.
    nonisolated fileprivate static let taskbarCreated = RegisterWindowMessageW("TaskbarCreated".wide)

    /// The app's own icon, from its resources (generate-resources.ps1), or Windows' generic one in a build without.
    static func appIcon(small: Bool) -> HICON? {
        let side = GetSystemMetrics(small ? SM_CXSMICON : SM_CXICON)
        let icon = LoadImageW(GetModuleHandleW(nil), UnsafePointer<WCHAR>(bitPattern: 1), UINT(IMAGE_ICON), side, side, 0)
        return icon.map { HICON(OpaquePointer($0)) } ?? LoadIconW(nil, UnsafePointer<WCHAR>(bitPattern: 32512))
    }

    func post(_ reply: Reply) {
        notify(reply.author == reply.title ? reply.title : "\(reply.author) in \(reply.title)", reply.body, about: reply.chat)
    }

    /// A notification with a title and words, which opens `chat` when clicked, or only the window without one.
    func notify(_ title: String, _ body: String, about chat: String?) {
        guard isShown else { return }
        latest = chat
        data.uFlags = UINT(NIF_INFO)
        Self.copy(title, into: &data.szInfoTitle)
        Self.copy(String(body.prefix(250)), into: &data.szInfo)
        // The app's own icon beside the words.
        data.hBalloonIcon = Self.appIcon(small: false)
        data.dwInfoFlags = DWORD(NIIF_USER | NIIF_LARGE_ICON | NIIF_RESPECT_QUIET_TIME)
        if Self.shell(DWORD(NIM_MODIFY), &data) {
            Self.log.notice("Notified about \(chat ?? "Noodle", privacy: .public)")
        } else {
            Self.log.warning("Windows did not show a notification")
        }
    }

    /// Takes back the notification about `chat` while it is the latest, as for a held call decided meanwhile.
    func withdraw(_ chat: String) {
        guard isShown, latest == chat else { return }
        latest = nil
        data.uFlags = UINT(NIF_INFO)
        // A notification with no words is taken away.
        Self.copy("", into: &data.szInfoTitle)
        Self.copy("", into: &data.szInfo)
        _ = Self.shell(DWORD(NIM_MODIFY), &data)
    }

    /// Takes the icon out of the notification area, as the app quits.
    func remove() {
        foreground?(false)
        foreground = nil
        network?.stop()
        network = nil
        if isShown {
            _ = Self.shell(DWORD(NIM_DELETE), &data)
            isShown = false
        }
        // Its window too. One left behind as the app ends keeps whatever sends a message to every window waiting on it, as
        // msiexec does while it looks for programs using the files it replaces.
        if let window = data.hWnd {
            DestroyWindow(window)
            data.hWnd = nil
        }
    }

    /// A click on a notification opens its conversation; on the icon, the latest notified, if any. A right-click, or the
    /// menu key, opens the icon's menu.
    fileprivate func clicked(_ event: UINT) {
        if event == UINT(WM_CONTEXTMENU) { return showMenu() }
        guard [Self.balloonClicked, Self.selected, Self.keySelected, UINT(WM_LBUTTONUP)].contains(event) else { return }
        opened?(latest)
        latest = nil
    }

    /// The icon's menu at the pointer, as Windows' own icons show theirs. What is chosen comes back as WM_COMMAND.
    private func showMenu() {
        guard let items = menu?(), !items.isEmpty, let popup = CreatePopupMenu() else { return }
        defer { DestroyMenu(popup) }
        shownMenu = items
        for (index, item) in items.enumerated() {
            if let item {
                _ = AppendMenuW(popup, UINT(MF_STRING) | (item.isEnabled ? 0 : UINT(MF_GRAYED)), UINT_PTR(index + 1), item.title.wide)
            } else {
                _ = AppendMenuW(popup, UINT(MF_SEPARATOR), 0, nil)
            }
        }
        _ = SetMenuDefaultItem(popup, 1, 0)
        var point = POINT()
        _ = GetCursorPos(&point)
        // In front, so a click anywhere else closes the menu; then a message, so it closes right away when it should.
        _ = SetForegroundWindow(data.hWnd)
        _ = TrackPopupMenuEx(popup, UINT(TPM_RIGHTBUTTON), point.x, point.y, data.hWnd, nil)
        _ = PostMessageW(data.hWnd, UINT(WM_NULL), 0, 0)
    }

    /// The menu's item that was chosen, by its place from 1.
    fileprivate func chose(_ command: Int) {
        guard shownMenu.indices.contains(command - 1), let item = shownMenu[command - 1], item.isEnabled else { return }
        shownMenu = []
        item.action()
    }

    // The notification area's own events, from shellapi.h.
    private static let selected = UINT(WM_USER), keySelected = UINT(WM_USER + 1), balloonClicked = UINT(WM_USER + 5)

    // MARK: The taskbar badge

    /// The unread count over the taskbar button: the number up to 9, a dot beyond, nothing at zero.
    func setBadge(_ count: Int, on window: HWND) {
        guard let taskbar = taskbarList() else { return }
        let icon = count > 0 ? Self.badgeIcon(count > 9 ? nil : "\(count)") : nil
        let description = count > 0 ? "\(count) unread" : ""
        description.wide.withUnsafeBufferPointer { text in
            _ = taskbar.pointee.lpVtbl.pointee.SetOverlayIcon(taskbar, window, icon, text.baseAddress)
        }
        if let badge { DestroyIcon(badge) }
        badge = icon
    }

    private func taskbarList() -> UnsafeMutablePointer<ITaskbarList3>? {
        if let taskbar { return taskbar }
        var clsid = CLSID_TaskbarList, iid = IID_ITaskbarList3
        var object: UnsafeMutableRawPointer?
        guard CoCreateInstance(&clsid, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &iid, &object) >= 0,
              let list = object?.assumingMemoryBound(to: ITaskbarList3.self),
              list.pointee.lpVtbl.pointee.HrInit(list) >= 0 else {
            Self.log.warning("The taskbar does not take a badge")
            return nil
        }
        taskbar = list
        return list
    }

    /// A small red disc with the count in white, or without words for a dot.
    private static func badgeIcon(_ text: String?) -> HICON? {
        let size: Int32 = 16
        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = size
        info.bmiHeader.biHeight = -size
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        info.bmiHeader.biCompression = DWORD(BI_RGB)
        let screen = GetDC(nil)
        defer { ReleaseDC(nil, screen) }
        guard let context = CreateCompatibleDC(screen) else { return nil }
        defer { DeleteDC(context) }
        var bits: UnsafeMutableRawPointer?
        guard let colour = CreateDIBSection(context, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits else { return nil }
        defer { DeleteObject(colour) }
        let previous = SelectObject(context, colour)
        let red = CreateSolidBrush(rgb(220, 38, 38))
        let oldBrush = SelectObject(context, red)
        let oldPen = SelectObject(context, GetStockObject(NULL_PEN))
        Ellipse(context, 0, 0, size + 1, size + 1)
        SelectObject(context, oldPen)
        SelectObject(context, oldBrush)
        DeleteObject(red)
        if let text {
            let font = CreateFontW(-11, 0, 0, 0, FW_BOLD, 0, 0, 0, DWORD(DEFAULT_CHARSET), DWORD(OUT_DEFAULT_PRECIS),
                                   DWORD(CLIP_DEFAULT_PRECIS), DWORD(NONANTIALIASED_QUALITY), DWORD(DEFAULT_PITCH), "Segoe UI".wide)
            let oldFont = SelectObject(context, font)
            SetBkMode(context, TRANSPARENT)
            SetTextColor(context, rgb(255, 255, 255))
            var rect = RECT(left: 0, top: 0, right: size, bottom: size)
            var words = text.wide
            _ = DrawTextW(context, &words, -1, &rect, UINT(DT_CENTER | DT_VCENTER | DT_SINGLELINE))
            SelectObject(context, oldFont)
            DeleteObject(font)
        }
        SelectObject(context, previous)
        GdiFlush()
        // GDI leaves alpha at zero: whatever it drew is opaque, the rest transparent.
        let pixels = bits.assumingMemoryBound(to: UInt32.self)
        for index in 0..<Int(size * size) where pixels[index] & 0x00FF_FFFF != 0 { pixels[index] |= 0xFF00_0000 }
        var maskBits = [UInt8](repeating: 0, count: Int(size) * 2)
        guard let mask = CreateBitmap(size, size, 1, 1, &maskBits) else { return nil }
        defer { DeleteObject(mask) }
        var icon = ICONINFO(fIcon: true, xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: colour)
        return CreateIconIndirect(&icon)
    }

    private static func rgb(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> COLORREF {
        COLORREF(red) | COLORREF(green) << 8 | COLORREF(blue) << 16
    }

    /// Copies text into one of NOTIFYICONDATAW's fixed arrays, cut to fit with its ending zero.
    private static func copy<Field>(_ text: String, into field: inout Field) {
        withUnsafeMutableBytes(of: &field) { bytes in
            let units = bytes.bindMemory(to: UInt16.self)
            let wide = Array(text.utf16.prefix(units.count - 1))
            for (index, unit) in wide.enumerated() { units[index] = unit }
            units[wide.count] = 0
        }
    }
}

/// The icon window's procedure: the notification area's messages go to the notifier, the rest to Windows.
private let notifierProcedure: WNDPROC = { window, message, wParam, lParam in
    // Switching between Noodle windows keeps the app active. Returning to the app alone
    // never resets a working connection.
    if message == UINT(WM_ACTIVATEAPP) {
        MainActor.assumeIsolated { Notifier.current?.foreground?(wParam != 0) }
    }
    if message == UINT(WM_HOTKEY) {
        MainActor.assumeIsolated { Notifier.current?.shortcutPressed?() }
        return 0
    }
    if message == HubNetworkMonitor.message {
        MainActor.assumeIsolated { Notifier.current?.network?.signal() }
        return 0
    }
    // Windows delivers this on every resume, even unattended. Ignore the second, user-present message.
    if message == UINT(WM_POWERBROADCAST), wParam == WPARAM(PBT_APMRESUMEAUTOMATIC) {
        MainActor.assumeIsolated { Notifier.current?.network?.signal(resumed: true) }
        return 1
    }
    if message == Notifier.callbackMessage {
        // With version 4 the event is the low word of lParam.
        let event = UINT(truncatingIfNeeded: lParam & 0xFFFF)
        MainActor.assumeIsolated { Notifier.current?.clicked(event) }
        return 0
    }
    if message == Notifier.taskbarCreated, message != 0 {
        MainActor.assumeIsolated { Notifier.current?.taskbarCreated() }
        return 0
    }
    if message == UINT(WM_COMMAND) {
        let command = Int(wParam & 0xFFFF)
        MainActor.assumeIsolated { Notifier.current?.chose(command) }
        return 0
    }
    return DefWindowProcW(window, message, wParam, lParam)
}
