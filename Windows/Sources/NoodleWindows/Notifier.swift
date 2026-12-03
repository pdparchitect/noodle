import Foundation
import ProductIdentity
import WinSDK

/// Replies while Noodle runs, through the notification area: an icon there whose notifications Windows shows as
/// toasts, and the unread count as a badge over the taskbar button. Both are Win32's own, as an app shipped without
/// a package has no identity for the Windows App SDK's notifications. Clicking a notification, or the icon, brings
/// the window forward on the conversation it was about.
@MainActor final class Notifier {
    /// Called with the conversation a clicked notification was about, or nil for the icon alone.
    var opened: ((String?) -> Void)?
    private var data = NOTIFYICONDATAW()
    private var isShown = false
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
        // A message-only window, which only receives what the notification area sends.
        let window = Self.className.withUnsafeBufferPointer { name in
            CreateWindowExW(0, name.baseAddress, nil, 0, 0, 0, 0, 0, HWND(bitPattern: -3), nil, instance, nil)
        }
        guard let window else {
            Self.log.warning("The notification area icon has no window, so replies do not notify")
            return
        }
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = window
        data.uID = 1
        data.uFlags = UINT(NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP)
        data.uCallbackMessage = Self.callbackMessage
        data.hIcon = Self.appIcon(small: true)
        Self.copy("Noodle", into: &data.szTip)
        guard Shell_NotifyIconW(DWORD(NIM_ADD), &data) else {
            Self.log.warning("Windows did not show the notification area icon")
            return
        }
        data.uVersion = UINT(NOTIFYICON_VERSION_4)
        _ = Shell_NotifyIconW(DWORD(NIM_SETVERSION), &data)
        isShown = true
    }

    /// The app's own icon, from its resources (generate-resources.ps1), or Windows' generic one in a build without.
    static func appIcon(small: Bool) -> HICON? {
        let side = GetSystemMetrics(small ? SM_CXSMICON : SM_CXICON)
        let icon = LoadImageW(GetModuleHandleW(nil), UnsafePointer<WCHAR>(bitPattern: 1), UINT(IMAGE_ICON), side, side, 0)
        return icon.map { HICON(OpaquePointer($0)) } ?? LoadIconW(nil, UnsafePointer<WCHAR>(bitPattern: 32512))
    }

    func post(_ reply: Reply) {
        guard isShown else { return }
        latest = reply.chat
        data.uFlags = UINT(NIF_INFO)
        Self.copy(reply.author == reply.title ? reply.title : "\(reply.author) in \(reply.title)", into: &data.szInfoTitle)
        Self.copy(String(reply.body.prefix(250)), into: &data.szInfo)
        // The app's own icon beside the words.
        data.hBalloonIcon = Self.appIcon(small: false)
        data.dwInfoFlags = DWORD(NIIF_USER | NIIF_LARGE_ICON | NIIF_RESPECT_QUIET_TIME)
        if Shell_NotifyIconW(DWORD(NIM_MODIFY), &data) {
            Self.log.notice("Notified a reply in \(reply.chat, privacy: .public)")
        } else {
            Self.log.warning("Windows did not show a reply's notification")
        }
    }

    /// Takes the icon out of the notification area, as the app quits.
    func remove() {
        guard isShown else { return }
        _ = Shell_NotifyIconW(DWORD(NIM_DELETE), &data)
        isShown = false
    }

    /// A click on a notification opens its conversation; on the icon, the latest notified, if any.
    fileprivate func clicked(_ event: UINT) {
        guard [Self.balloonClicked, Self.selected, Self.keySelected, UINT(WM_LBUTTONUP)].contains(event) else { return }
        opened?(latest)
        latest = nil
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
    if message == Notifier.callbackMessage {
        // With version 4 the event is the low word of lParam.
        let event = UINT(truncatingIfNeeded: lParam & 0xFFFF)
        MainActor.assumeIsolated { Notifier.current?.clicked(event) }
        return 0
    }
    return DefWindowProcW(window, message, wParam, lParam)
}
