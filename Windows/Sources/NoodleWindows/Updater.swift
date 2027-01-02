// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import WinSDK

/// Noodle's own updates, through WinSparkle, which the installer puts beside the app (scripts/build-winsparkle-windows.ps1).
/// WinSparkle reads the feed, shows its own dialogs and checks each download's Ed25519 signature; Noodle sets it up, asks it
/// to check, runs the MSI it downloaded, quits so the MSI can replace the app, and opens again once it has.
@MainActor final class Updater {
    static let shared = Updater()

    /// Noodle for Windows' own feed. Never the Mac's appcast.xml: its archives carry no sparkle:os, so WinSparkle would
    /// take the Mac's ZIP for a Windows update.
    static let feed = "https://github.com/pdparchitect/noodle/releases/latest/download/appcast-windows.xml"
    /// The public half of the WINSPARKLE_PRIVATE_KEY secret, in base64 as Sparkle's generate_keys prints it. Without it
    /// Noodle would never check for updates; prepare-windows-feed.py refuses to sign a feed with any other key.
    static let publicKey = "3d4BvgReNRjDHW2oyzZi3pqcpnrwzUGxnvsC/VEcy2M="

    /// Why WinSparkle was not started.
    enum Refusal: Error, Equatable {
        case managed, noLibrary, noPublicKey, publicKeyRejected
    }

    private var sparkle: WinSparkle?
    private(set) var refusal: Refusal?
    private var download: HWINEVENTHOOK?
    /// Quits as Quit Noodle does, its bots stopped, so the installer can replace the app's files.
    var quit: (() -> Void)?
    var isRunning: Bool { sparkle != nil }

    /// Once, after the window shows, as WinSparkle asks. A refusal is logged and leaves Settings with the download link.
    func start(quit: @escaping () -> Void) {
        guard sparkle == nil, refusal == nil else { return }
        self.quit = quit
        var feed = Self.feed, publicKey = Self.publicKey
        #if NOODLE_DEV_HOOKS
        // A local test feed, signed with a test key.
        let environment = ProcessInfo.processInfo.environment
        if let value = environment["NOODLE_UPDATE_FEED"], !value.isEmpty { feed = value }
        if let value = environment["NOODLE_UPDATE_PUBLIC_KEY"] { publicKey = value }
        #endif
        do {
            guard Organisation.allows(.updates) else { throw Refusal.managed }
            let path = Self.programPath
            guard let separator = path.lastIndex(of: "\\"),
                  let loaded = WinSparkle.load(from: String(path[..<separator]) + "\\WinSparkle.dll") else { throw Refusal.noLibrary }
            let name = String(path[path.index(after: separator)...])
            let program = name.lowercased().hasSuffix(".exe") ? String(name.dropLast(4)) : name
            try Self.start(loaded, feed: feed, publicKey: publicKey, version: Self.installedVersion ?? "0",
                           settings: "Software\\Noodle\\\(program)\\WinSparkle")
            sparkle = loaded
            watchForDownload()
        } catch {
            refusal = error as? Refusal
            NoodleApp.log.error("Updates are off: \(String(describing: error), privacy: .public)")
        }
    }

    /// Sets WinSparkle up and starts it, or refuses. Without a public key WinSparkle installs any update it downloads,
    /// unsigned, so it is never started without one it accepted.
    static func start(_ sparkle: WinSparkle, feed: String, publicKey: String, version: String, settings: String) throws {
        guard !publicKey.isEmpty else { throw Refusal.noPublicKey }
        guard sparkle.setPublicKey(publicKey) else { throw Refusal.publicKeyRejected }
        sparkle.setAppDetails("Noodle", "Noodle", version)
        sparkle.setAppcastURL(feed)
        // Noodle is in English, and WinSparkle is built without its translations.
        sparkle.setLanguage("en")
        sparkle.setRegistryPath(settings)
        // As on the Mac, Noodle checks once a day without asking first.
        if !sparkle.hasAutomaticChecksSetting(settings) { sparkle.setAutomaticChecks(true) }
        sparkle.setCallbacks()
        sparkle.initialize()
    }

    func checkForUpdates() { sparkle?.checkWithUI() }

    var automaticallyChecks: Bool {
        get { sparkle?.automaticChecks() ?? false }
        set { sparkle?.setAutomaticChecks(newValue) }
    }

    /// WinSparkle asks to install once it has the update, in a window that Noodle hides when the person clicks Noodle
    /// meanwhile. Windows tells of each window text that changes, as WinSparkle does not say that it is ready.
    private func watchForDownload() {
        download = SetWinEventHook(DWORD(EVENT_OBJECT_NAMECHANGE), DWORD(EVENT_OBJECT_NAMECHANGE), nil, { _, _, label, object, _, _, _ in
            // OBJID_WINDOW, the window's own text.
            guard let label, object == 0, Updater.saysReady(label), let window = GetAncestor(label, UINT(GA_ROOT)) else { return }
            Updater.bringUp(window)
        }, GetCurrentProcessId(), 0, DWORD(WINEVENT_OUTOFCONTEXT))
    }

    /// Whether a label has WinSparkle's words, in English as Noodle sets it. Read without asking its thread, which may be busy.
    nonisolated static func saysReady(_ label: HWND) -> Bool {
        var buffer = [UInt16](repeating: 0, count: 64)
        let length = Int(InternalGetWindowText(label, &buffer, Int32(buffer.count)))
        return String(decoding: buffer[..<length], as: UTF16.self) == "Ready to install."
    }

    /// Over Noodle's windows, but without the keyboard: a space typed in a message must not press Install update. Its
    /// taskbar button flashes too, for someone in another app.
    nonisolated static func bringUp(_ window: HWND) {
        guard GetForegroundWindow() != window else { return }
        // HWND_TOPMOST, then HWND_NOTOPMOST: Windows puts one without the keyboard above the one that has it no other way.
        for place in [-1, -2] { SetWindowPos(window, HWND(bitPattern: place), 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE)) }
        var flash = FLASHWINFO()
        flash.cbSize = UINT(MemoryLayout<FLASHWINFO>.size)
        flash.hwnd = window
        flash.dwFlags = DWORD(FLASHW_TRAY | FLASHW_TIMERNOFG)
        FlashWindowEx(&flash)
    }

    /// As the app ends, so WinSparkle's threads end first.
    func stop() {
        if let download { UnhookWinEvent(download) }
        download = nil
        sparkle?.cleanup()
        sparkle = nil
    }

    /// WinSparkle asks from its own thread once the installer started.
    nonisolated static func shutdownRequested() {
        DispatchQueue.main.async { MainActor.assumeIsolated { Updater.shared.quit?() } }
    }

    /// What runs the update WinSparkle downloaded and checked, then opens Noodle again, as cmd's arguments: cmd waits for
    /// Windows' own msiexec on the MSI, with Noodle's arguments, then starts this program again, in the environment Noodle
    /// ran in, whatever msiexec returned, saying it comes after an update, so it waits for this copy to have quit.
    /// /norestart, as /passive alone lets Windows restart the PC without asking when a file is in use; msiexec then returns
    /// 3010 instead. One that failed or was cancelled leaves the version before, which Windows Installer
    /// rolls back to, and Noodle's bots should not stay stopped with nothing on screen; a program no longer there is not
    /// started, so no error is left up. Opening again never installs anything: WinSparkle installs only when the person
    /// chooses Install update. Never the feed's installerArguments: the feed itself is not signed, and arguments such as
    /// TRANSFORMS could change what even a signed MSI installs. Only an MSI, and only paths in which cmd would read
    /// nothing more, as it would a quote or a %.
    nonisolated static func updateCommand(installer: String, msiexec: String, program: String) -> String? {
        guard installer.lowercased().hasSuffix(".msi") else { return nil }
        for path in [installer, msiexec, program] where path.contains(where: { "\"%\r\n".contains($0) }) { return nil }
        return "/d /c start \"\" /wait \"\(msiexec)\" /i \"\(installer)\" /passive /norestart & if exist \"\(program)\" start \"\" \"\(program)\" \(NoodleApp.afterUpdate)"
    }

    /// Runs the update from WinSparkle's thread, through cmd without a window: 1 when it started, else WinSparkle's
    /// error, and WinSparkle says the installer could not start.
    nonisolated fileprivate static func runInstaller(_ file: String) -> Int32 {
        var folder = [UInt16](repeating: 0, count: Int(MAX_PATH))
        let length = GetSystemDirectoryW(&folder, UINT(folder.count))
        guard length > 0, Int(length) < folder.count else { return -1 }
        let system = String(decoding: folder[..<Int(length)], as: UTF16.self)
        guard let arguments = updateCommand(installer: file, msiexec: system + "\\msiexec.exe", program: programPath) else { return -1 }
        let result = ShellExecuteW(nil, "open".wide, (system + "\\cmd.exe").wide, arguments.wide, nil, SW_HIDE)
        return Int(bitPattern: result) > 32 ? 1 : -1
    }

    /// This program's own path, from Windows and with backslashes, as LoadLibraryExW asks; never arguments[0], which is
    /// whatever the launcher passed and, as a bare name, would be found in the current folder.
    nonisolated static let programPath: String = {
        var buffer = [UInt16](repeating: 0, count: 32_768)
        let length = Int(GetModuleFileNameW(nil, &buffer, DWORD(buffer.count)))
        return String(decoding: buffer[..<length], as: UTF16.self)
    }()

    /// The version in the app's own resources, from VERSION, as About shows it; none in a build without them.
    static let installedVersion = Help.versionValue("ProductVersion", of: programPath)
}

/// WinSparkle's C functions, loaded from the DLL by its full path, never through the DLL search path.
struct WinSparkle {
    var setPublicKey: (String) -> Bool
    var setAppDetails: (String, String, String) -> Void
    var setAppcastURL: (String) -> Void
    var setLanguage: (String) -> Void
    var setRegistryPath: (String) -> Void
    var hasAutomaticChecksSetting: (String) -> Bool
    var setAutomaticChecks: (Bool) -> Void
    var automaticChecks: () -> Bool
    var setCallbacks: () -> Void
    var initialize: () -> Void
    var checkWithUI: () -> Void
    var cleanup: () -> Void

    private typealias Text = @convention(c) (UnsafePointer<CChar>?) -> Void
    private typealias Check = @convention(c) (UnsafePointer<CChar>?) -> Int32
    private typealias Wide3 = @convention(c) (UnsafePointer<UInt16>?, UnsafePointer<UInt16>?, UnsafePointer<UInt16>?) -> Void
    private typealias Action = @convention(c) () -> Void
    private typealias SetFlag = @convention(c) (Int32) -> Void
    private typealias GetFlag = @convention(c) () -> Int32
    private typealias CanShutdown = @convention(c) () -> Int32
    private typealias SetCanShutdown = @convention(c) (CanShutdown?) -> Void
    private typealias SetShutdownRequest = @convention(c) (Action?) -> Void
    private typealias RunInstaller = @convention(c) (UnsafePointer<UInt16>?) -> Int32
    private typealias SetRunInstaller = @convention(c) (RunInstaller?) -> Void

    /// `file` is a full Windows path, with backslashes.
    static func load(from file: String) -> WinSparkle? {
        guard let module = file.withCString(encodedAs: UTF16.self, { LoadLibraryExW($0, nil, DWORD(LOAD_WITH_ALTERED_SEARCH_PATH)) })
        else { return nil }
        func function<T>(_ name: String, _ type: T.Type) -> T? { GetProcAddress(module, name).map { unsafeBitCast($0, to: type) } }
        guard let setPublicKey = function("win_sparkle_set_eddsa_public_key", Check.self),
              let setAppDetails = function("win_sparkle_set_app_details", Wide3.self),
              let setAppcastURL = function("win_sparkle_set_appcast_url", Text.self),
              let setLanguage = function("win_sparkle_set_lang", Text.self),
              let setRegistryPath = function("win_sparkle_set_registry_path", Text.self),
              let setAutomaticChecks = function("win_sparkle_set_automatic_check_for_updates", SetFlag.self),
              let automaticChecks = function("win_sparkle_get_automatic_check_for_updates", GetFlag.self),
              let setCanShutdown = function("win_sparkle_set_can_shutdown_callback", SetCanShutdown.self),
              let setShutdownRequest = function("win_sparkle_set_shutdown_request_callback", SetShutdownRequest.self),
              let setRunInstaller = function("win_sparkle_set_user_run_installer_callback", SetRunInstaller.self),
              let initialize = function("win_sparkle_init", Action.self),
              let checkWithUI = function("win_sparkle_check_update_with_ui", Action.self),
              let cleanup = function("win_sparkle_cleanup", Action.self) else {
            FreeLibrary(module)
            return nil
        }
        return WinSparkle(
            setPublicKey: { setPublicKey($0) != 0 },
            setAppDetails: { company, name, version in
                company.withCString(encodedAs: UTF16.self) { company in
                    name.withCString(encodedAs: UTF16.self) { name in
                        version.withCString(encodedAs: UTF16.self) { setAppDetails(company, name, $0) }
                    }
                }
            },
            setAppcastURL: { setAppcastURL($0) },
            setLanguage: { setLanguage($0) },
            setRegistryPath: { setRegistryPath($0) },
            hasAutomaticChecksSetting: { path in
                // HKEY_CURRENT_USER, a cast macro Swift does not import.
                let user = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))
                return RegGetValueW(user, path.wide, "CheckForUpdates".wide, DWORD(RRF_RT_ANY), nil, nil, nil) == LSTATUS(ERROR_SUCCESS)
            },
            setAutomaticChecks: { setAutomaticChecks($0 ? 1 : 0) },
            automaticChecks: { automaticChecks() != 0 },
            setCallbacks: {
                // Nothing may stop an update the person chose to install, as on the Mac.
                setCanShutdown { 1 }
                setShutdownRequest { Updater.shutdownRequested() }
                setRunInstaller { file in file.map { Updater.runInstaller(String(decodingCString: $0, as: UTF16.self)) } ?? -1 }
            },
            initialize: { initialize() },
            checkWithUI: { checkWithUI() },
            cleanup: { cleanup() }
        )
    }
}
