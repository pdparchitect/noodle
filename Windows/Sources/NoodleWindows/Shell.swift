// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import ProductIdentity
import WinSDK
import WinUI

/// The person's own browser.
enum Browser {
    static func openNotificationSettings() {
        _ = ShellExecuteW(nil, "open".wide, "ms-settings:notifications".wide, nil, nil, SW_SHOWNORMAL)
    }

    /// Opens a web page; any other kind of link is left alone.
    static func open(_ url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let result = Int(bitPattern: UnsafeRawPointer(ShellExecuteW(nil, "open".wide, url.absoluteString.wide, nil, nil, SW_SHOWNORMAL)))
        // ShellExecute's own way of failing: a value of 32 or less.
        if result <= 32 { NoodleApp.log.warning("Windows did not open a web page (\(result))") }
    }
}

/// Where a tool connection's sign-in comes back to this PC: a one-time web address on loopback, which the browser
/// opens at the end of signing in, as RFC 8252 has native apps do. It answers that one request with a page saying
/// to go back to Noodle, and hands over the address with the sign-in's answer.
final class LoopbackRedirect: @unchecked Sendable {
    private let listener: SOCKET
    /// Whether the listener is closed: Windows reuses a closed handle's number, so it is closed exactly once.
    private let closed = NSLock()
    private var isClosed = false
    let url: URL
    private static let path = "/mcp/oauth/callback"

    init() throws {
        var data = WSADATA()
        guard WSAStartup(0x0202, &data) == 0 else { throw LoopbackError("Windows sockets did not start.") }
        let socket = WinSDK.socket(AF_INET, SOCK_STREAM, Int32(IPPROTO_TCP.rawValue))
        guard socket != INVALID_SOCKET else { throw LoopbackError("Noodle could not listen for the sign-in.") }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = 0
        // 127.0.0.1, in network order.
        address.sin_addr.S_un.S_addr = UInt32(0x0100_007F)
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, length) == 0 && listen(socket, 4) == 0
                && getsockname(socket, $0, &length) == 0 }
        }
        guard bound else {
            closesocket(socket)
            throw LoopbackError("Noodle could not listen for the sign-in.")
        }
        listener = socket
        url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))\(Self.path)")!
    }

    /// Stops waiting; `wait` fails. Safe to call however the wait ended.
    func cancel() { close() }

    private func close() {
        closed.lock()
        defer { closed.unlock() }
        guard !isClosed else { return }
        isClosed = true
        closesocket(listener)
    }

    /// The address the browser came back to, once it does, or a failure after five minutes.
    func wait(timeout: Duration = .seconds(300)) async throws -> URL {
        let closing = Task.detached { [self] in
            try? await Task.sleep(for: timeout)
            // Closing it ends the wait below.
            close()
        }
        defer { closing.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread { [self] in continuation.resume(with: Result { try accept() }) }
        }
    }

    /// Takes connections until one asks for the callback, as a browser may connect ahead without asking.
    private func accept() throws -> URL {
        defer { close() }
        while true {
            let connection = WinSDK.accept(listener, nil, nil)
            guard connection != INVALID_SOCKET else { throw LoopbackError("The sign-in did not come back in time.") }
            defer { closesocket(connection) }
            var buffer = [CChar](repeating: 0, count: 8192)
            let count = recv(connection, &buffer, Int32(buffer.count - 1), 0)
            guard count > 0 else { continue }
            let request = String(decoding: buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let words = request.split(separator: " ", maxSplits: 2)
            guard words.count >= 2, words[0] == "GET", words[1].hasPrefix(Self.path),
                  let callback = URL(string: "http://127.0.0.1:\(url.port ?? 0)\(words[1])") else {
                reply(connection, status: "404 Not Found", body: "")
                continue
            }
            reply(connection, status: "200 OK", body: Self.page)
            return callback
        }
    }

    private func reply(_ connection: SOCKET, status: String, body: String) {
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n\r\n\(body)"
        var bytes = Array(response.utf8).map { CChar(bitPattern: $0) }
        _ = send(connection, &bytes, Int32(bytes.count), 0)
    }

    private static let page = """
    <!doctype html><html><head><meta charset="utf-8"><title>Noodle</title></head>
    <body style="font-family: 'Segoe UI', sans-serif; margin: 4em; text-align: center">
    <h2>Back to Noodle</h2><p>You can close this tab. Noodle finishes signing in.</p></body></html>
    """
}

struct LoopbackError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// This build of Noodle against the PC's processor: an x64 build on an Arm PC runs under emulation, much slower than the
/// Arm build, which is offered once.
enum ArmBuild {
    /// The Arm build's download, as the README links it.
    static let download = URL(string: "https://github.com/pdparchitect/noodle/releases/latest/download/Noodle-windows-arm64.zip")!
    static let offeredKey = "OfferedArmBuild"

    /// The processor this build is made for, as Windows numbers machines.
    static var builtFor: UInt16 {
        #if arch(x86_64)
        UInt16(IMAGE_FILE_MACHINE_AMD64)
        #else
        UInt16(IMAGE_FILE_MACHINE_ARM64)
        #endif
    }

    /// The PC's own processor. An x64 process on Arm is not WOW64, so the process's own machine comes back unknown; the
    /// native machine is the PC's.
    static var nativeMachine: UInt16? {
        var process: USHORT = 0, native: USHORT = 0
        guard IsWow64Process2(GetCurrentProcess(), &process, &native) else { return nil }
        return native
    }

    /// Whether a build for `builtFor` runs emulated on a PC whose processor is `nativeMachine`, so the Arm build is
    /// worth offering.
    static func isEmulated(nativeMachine: UInt16, builtFor: UInt16) -> Bool {
        nativeMachine == UInt16(IMAGE_FILE_MACHINE_ARM64) && builtFor != UInt16(IMAGE_FILE_MACHINE_ARM64)
    }

    /// Once, while this build runs emulated: the Arm build's download.
    @MainActor static func offer(over root: UIElement) async {
        guard !UserDefaults.standard.bool(forKey: offeredKey), let native = nativeMachine,
              isEmulated(nativeMachine: native, builtFor: builtFor) else { return }
        UserDefaults.standard.set(true, forKey: offeredKey)
        UserDefaults.standard.synchronize()
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="Get Noodle for Arm"
                       PrimaryButtonText="Download" CloseButtonText="Not Now" DefaultButton="Primary">
          <TextBlock TextWrapping="Wrap" MaxWidth="420"
                     Text="This PC has an Arm processor, but this copy of Noodle is made for x64 PCs, so Windows emulates it and it runs slowly. Download the Arm version and use it instead."/>
        </ContentDialog>
        """, over: root)
        guard await Dialog.show(dialog) == .primary else { return }
        Browser.open(download)
    }
}

/// Windows' own sounds.
enum Sound {
    private static let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#)
        .appendingPathComponent("Media", isDirectory: true)
    /// Windows' own files by the names Settings offers them under.
    private static let files = [("Balloon", "Windows Balloon"), ("Calendar", "Windows Notify Calendar"), ("Chimes", "chimes"), ("Chord", "chord"),
                                ("Ding", "Windows Ding"), ("Email", "Windows Notify Email"), ("Message Nudge", "Windows Message Nudge"),
                                ("Notify", "Windows Notify"), ("Ring In", "Windows Ringin"), ("Tada", "tada")]
    static let none = "None"
    /// The sound Windows plays for a new instant message, as the person set it in Sound settings.
    static let standard = "Windows Default"
    /// None, Windows' own choice, then those of the sounds this PC has.
    static let choices = [none, standard] + files.filter { FileManager.default.fileExists(atPath: url($0.1).path) }.map(\.0)

    private static func url(_ file: String) -> URL { folder.appendingPathComponent(file + ".wav") }

    /// The sound for a bot's reply. Kept beside whether replies play one at all, which earlier versions had alone.
    static var chosen: String {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: "PlaysReplySound") as? Bool ?? true else { return none }
            return defaults.string(forKey: "ReplySound").flatMap { choices.contains($0) ? $0 : nil } ?? standard
        }
        set {
            let defaults = UserDefaults.standard
            defaults.set(newValue != none, forKey: "PlaysReplySound")
            if newValue != none { defaults.set(newValue, forKey: "ReplySound") }
            defaults.synchronize()
        }
    }

    static func reply() {
        guard chosen != none else { return }
        if let file = files.first(where: { $0.0 == chosen })?.1 {
            let path = url(file).withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url(file).path
            _ = PlaySoundW(path.wide, nil, DWORD(SND_FILENAME | SND_ASYNC | SND_NODEFAULT))
        } else {
            _ = PlaySoundW("Notification.IM".wide, nil, DWORD(SND_ALIAS | SND_ASYNC | SND_NODEFAULT))
        }
    }
}

/// The Help menu, as the Mac's offers it: Noodle Help, License, Report a Bug and Request a Feature, then the log and
/// About Noodle, which a Windows app keeps in its Help menu.
@MainActor enum Help {
    static let help = URL(string: "https://github.com/pdparchitect/noodle")!
    static let license = URL(string: "https://github.com/pdparchitect/noodle/blob/main/LICENSE")!
    /// The issue forms' Affected area for this app.
    nonisolated static let area = "Noodle"

    /// The items, in the Mac's order, for a menu.
    static func items(over root: UIElement) -> [(title: String, action: @MainActor () -> Void)?] {
        [("Noodle Help", { Browser.open(help) }),
         nil,
         ("License", { Browser.open(license) }),
         nil,
         ("Report a Bug", { Browser.open(IssueReport.url(.bug, area: area)) }),
         ("Request a Feature", { Browser.open(IssueReport.url(.feature, area: area)) }),
         nil,
         ("Open Logs Folder", { openLogsFolder() }),
         nil,
         ("About Noodle", { Task { @MainActor in await showAbout(over: root) } })]
    }

    static func openLogsFolder() {
        let folder = LogFile.appFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? folder.path
        _ = ShellExecuteW(nil, "open".wide, path.wide, nil, nil, SW_SHOWNORMAL)
    }

    /// The app's name, version and copyright, as the Mac's About panel shows them, from its Windows resources.
    static func showAbout(over root: UIElement) async {
        let lines = [versionValue("ProductVersion").map { "Version \($0)" }, versionValue("LegalCopyright")].compactMap { $0 }
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="Noodle" CloseButtonText="OK" DefaultButton="Close">
          <TextBlock x:Name="Lines" TextWrapping="Wrap" IsTextSelectionEnabled="True"/>
        </ContentDialog>
        """, over: root)
        // Set here, as XAML reads a line break in an attribute as a space.
        (Xaml.find(dialog, "Lines") as TextBlock).text = lines.joined(separator: "\n")
        _ = await Dialog.show(dialog)
    }

    /// A value of a program's version resource, such as ProductVersion, in the first language it has; nil for a program
    /// without one, as a build made without generate-resources.ps1.
    nonisolated static func versionValue(_ name: String, of file: String = CommandLine.arguments[0]) -> String? {
        var ignored: DWORD = 0
        let size = GetFileVersionInfoSizeW(file.wide, &ignored)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(size))
        return buffer.withUnsafeMutableBytes { raw -> String? in
            guard GetFileVersionInfoW(file.wide, 0, size, raw.baseAddress) else { return nil }
            var found: UnsafeMutableRawPointer?
            var length: UINT = 0
            guard VerQueryValueW(raw.baseAddress, #"\VarFileInfo\Translation"#.wide, &found, &length), length >= 4,
                  let translation = found?.loadUnaligned(as: UInt32.self) else { return nil }
            func hex(_ value: UInt32) -> String {
                let digits = String(value, radix: 16, uppercase: true)
                return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
            }
            // A language then its code page, each four hex digits.
            let key = #"\StringFileInfo\"# + hex(translation & 0xFFFF) + hex(translation >> 16) + #"\"# + name
            guard VerQueryValueW(raw.baseAddress, key.wide, &found, &length), length > 0, let found else { return nil }
            let value = String(decodingCString: found.assumingMemoryBound(to: UInt16.self), as: UTF16.self)
            return value.isEmpty ? nil : value
        }
    }
}

/// Windows' emoji panel, which Win+. opens over the focused text box: there is no call to open it, so the keys are sent.
enum EmojiPanel {
    static func open() {
        func key(_ code: Int32, up: Bool) -> INPUT {
            var input = INPUT()
            input.type = DWORD(INPUT_KEYBOARD)
            input.ki.wVk = WORD(code)
            input.ki.dwFlags = up ? DWORD(KEYEVENTF_KEYUP) : 0
            return input
        }
        var keys = [key(VK_LWIN, up: false), key(VK_OEM_PERIOD, up: false), key(VK_OEM_PERIOD, up: true), key(VK_LWIN, up: true)]
        _ = SendInput(UINT(keys.count), &keys, Int32(MemoryLayout<INPUT>.size))
    }
}
