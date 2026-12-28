// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import ProductIdentity
import UWP
import WinSDK
import WinAppSDK
@_spi(WinRTInternal) import WindowsFoundation
@_spi(WinRTImplements) @_spi(WinRTInternal) import WinUI

/// The WinUI application. It hands XAML the metadata of WinUI's own controls, which an app built without the
/// XAML compiler has to do itself: without it WinUI's styles fail to load, as do the names in our markup.
public final class NoodleApp: Application, IXamlMetadataProvider {
    private var window: MainWindow?
    private lazy var controlsMetadata = XamlControlsXamlMetaDataProvider()
    private var metadataProvider: AnyObject?
    /// The app running in this process, for a later launch to hand over to.
    nonisolated(unsafe) private static weak var running: NoodleApp?

    /// Starts XAML on this thread the way The Browser Company's SwiftApplication does, rather than through
    /// Application.Start, and then runs a message loop that also serves Foundation's RunLoop and the main queue.
    package static func main() {
        // First, so all the app logs is kept.
        MainActor.assumeIsolated { LogFile.start() }
        // Before anything starts a harness, as a check of its sign-in.
        HiddenConsole.attach()
        // The Start menu shortcut's, so the taskbar takes the window and the shortcut for one app.
        _ = SetCurrentProcessExplicitAppUserModelID(appUserModelID.wide)
        do { try prepareProfile() } catch {
            let message = "Noodle could not set up its folders in your user profile. \(error.localizedDescription)"
            _ = MessageBoxW(nil, message.wide, "Noodle".wide, UINT(MB_OK | MB_ICONERROR))
            Foundation.exit(1)
        }
        // Held until the process ends, so this process alone writes the local workspace and runs its bots.
        let owner = MainActor.assumeIsolated { StoreSource.folder } == nil ? ownLocalWorkspace() : nil
        do {
            // XAML runs on a single-threaded apartment.
            guard RoInitialize(RO_INIT_SINGLETHREADED) >= 0 else { fatalError("Windows Runtime did not start") }
            do {
                try WindowsAppRuntime.start()
            } catch {
                WindowsAppRuntime.offerInstall()
                Foundation.exit(1)
            }
            let dispatcher = try DispatcherQueueController.createOnCurrentThread()
            let application = NoodleApp()
            let xaml = try WindowsXamlManager.initializeForCurrentThread()
            application.dispatcherShutdownMode = .onLastWindowClose
            running = application
            withExtendedLifetime([dispatcher, application, xaml] as [AnyObject]) {
                runMessageLoop(show: owner?.show) { MainActor.assumeIsolated { running?.showLocal() } }
            }
            MainActor.assumeIsolated { Updater.shared.stop() }
            withExtendedLifetime(owner?.lock) {}
        } catch {
            fatalError("Noodle could not start: \(error)")
        }
    }

    @_spi(WinRTImplements)
    override public func onLaunched(_ args: WinUI.LaunchActivatedEventArgs?) {
        provideMetadata()
        resources.mergedDictionaries.append(XamlControlsResources())
        // What XAML could not do, such as markup it could not read, is logged rather than ending the app unexplained.
        unhandledException.addHandler { _, args in
            guard let args else { return }
            Self.log.error("XAML failed: \(args.message, privacy: .public)")
        }
        MainActor.assumeIsolated {
            if let folder = StoreSource.folder {
                window = MainWindow(source: StoreSource(folder: folder))
                window?.activate()
                return
            }
            showLocal()
        }
    }

    /// Brings this PC's window forward, opening it and starting its bots again if it was closed.
    @MainActor private func showLocal() {
        if let window {
            window.activate()
            return
        }
        do {
            let root = LocalRuntime.defaultRoot
            let messenger = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("NoodleWindowsMessenger.exe")
            guard FileManager.default.isExecutableFile(atPath: messenger.path) else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: messenger.path])
            }
            let runtime = try LocalRuntime(root: root, messenger: messenger)
            try runtime.start()
            let hubs = HubSource()
            hubs.start()
            FileThumbnail.clearEarlier()
            let local = MainWindow(source: StoreSource(folder: root, runtime: runtime), hubs: hubs)
            local.onClosed = { [weak self] in self?.window = nil }
            window = local
            local.activate()
            Updater.shared.start { [weak self] in self?.quitForUpdate() }
        } catch {
            Self.log.error("Local runtime failed: \(error.localizedDescription, privacy: .public)")
            let message = "Noodle could not open its local workspace. \(error.localizedDescription)"
            _ = MessageBoxW(nil, message.wide, "Noodle".wide, UINT(MB_OK | MB_ICONERROR))
            Foundation.exit(1)
        }
    }

    /// Windows/Installer/Noodle.wxs gives the Start menu shortcut the same one.
    static let appUserModelID = "com.pdparchitect.noodle"

    /// Quits for an update WinSparkle started, as Quit Noodle does: every window closes, which stops this PC's bots and
    /// leaves the Hubs, so msiexec finds nothing of the app running; then the message loop ends.
    @MainActor private func quitForUpdate() {
        window?.quit()
        #if NOODLE_DEV_HOOKS
        // A quit that is slow on purpose, to test the copy the update starts again while this one still holds the workspace.
        if let seconds = ProcessInfo.processInfo.environment["NOODLE_TEST_SLOW_QUIT"].flatMap(Double.init) {
            Thread.sleep(forTimeInterval: seconds)
        }
        #endif
        PostQuitMessage(0)
    }

    /// Makes the profile's AppData folders if it lacks them, as a bare profile can. Windows makes them with every profile,
    /// and Foundation's networking keeps a folder of its own in AppData\Local and ends the app when it cannot make it.
    /// The profile is the one USERPROFILE names, as Foundation's networking finds it. Only AppData\Local is needed to run:
    /// AppData\Roaming is made if it can be, as a company PC may redirect it elsewhere.
    static func prepareProfile(home: URL = ProcessInfo.processInfo.environment["USERPROFILE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
                                   ?? FileManager.default.homeDirectoryForCurrentUser) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: home.appendingPathComponent("AppData/Local", isDirectory: true), withIntermediateDirectories: true)
        try? manager.createDirectory(at: home.appendingPathComponent("AppData/Roaming", isDirectory: true), withIntermediateDirectories: true)
    }

    /// Owns this PC's workspace, or hands this launch over to the Noodle that does and ends it.
    ///
    /// The named event lets a later launch ask the owner to show its window, as Windows apps that run once do.
    /// Windows lets the launch that has the foreground pass it on, so the owner's window can come forward.
    private static func ownLocalWorkspace() -> (lock: WorkspaceOwnerLock, show: HANDLE)? {
        let root = MainActor.assumeIsolated { LocalRuntime.defaultRoot }
        // Made before the lock is tried, so a launch that loses the race still finds the owner's event.
        let name = "Local\\Noodle-show-" + Self.fingerprint(root.standardizedFileURL.path.lowercased())
        guard let show = CreateEventW(nil, true, false, name.wide) else { return nil }
        do {
            return (try lockWorkspace(root, waitingUpTo: lockWait(arguments: CommandLine.arguments)), show)
        } catch let held as WorkspaceOwnerLock.Held {
            if let owner = held.owner { AllowSetForegroundWindow(DWORD(owner)) }
            SetEvent(show)
            CloseHandle(show)
            Foundation.exit(0)
        } catch {
            let message = "Noodle could not open its local workspace. \(error.localizedDescription)"
            _ = MessageBoxW(nil, message.wide, "Noodle".wide, UINT(MB_OK | MB_ICONERROR))
            Foundation.exit(1)
        }
    }

    /// How the update's command starts Noodle again, once msiexec ended; see `Updater.updateCommand`.
    static let afterUpdate = "--after-update"

    /// How long this launch waits for the workspace. The copy an update starts again may come up while the copy that quit
    /// for the update still holds the workspace, as msiexec can refuse within a second; handing over to that one would
    /// leave nothing running once it has quit. So that launch waits for it, for up to 30 s; any other launch hands over
    /// at once, to the copy that is running.
    nonisolated static func lockWait(arguments: [String]) -> TimeInterval {
        arguments.dropFirst().contains(afterUpdate) ? 30 : 0
    }

    /// The workspace's lock, retried until `wait` has passed. After that it is held by another copy still, and this launch
    /// hands over to it as any second launch does: a copy that takes more than 30 s to quit is taken to be running.
    nonisolated static func lockWorkspace(_ root: URL, waitingUpTo wait: TimeInterval) throws -> WorkspaceOwnerLock {
        let deadline = Date().addingTimeInterval(wait)
        while true {
            do { return try WorkspaceOwnerLock(root: root) } catch is WorkspaceOwnerLock.Held where Date() < deadline {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
    }

    /// A path as a kernel object name may hold it: FNV-1a, since a name may not contain the path's separators.
    private static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16)
    }

    /// XAML should ask the application for this metadata through IXamlMetadataProvider, but on Windows App SDK 1.8
    /// it never asked ours, why is not pinned down yet (it keeps the first provider it finds). So it is handed over
    /// through OverrideXamlMetadataProvider, which Microsoft.UI.Xaml.dll exports for its own tests.
    private func provideMetadata() {
        typealias Override = @convention(c) (UnsafeMutableRawPointer?) -> Void
        guard let function = GetProcAddress(GetModuleHandleW("Microsoft.UI.Xaml.dll".wide), "OverrideXamlMetadataProvider"),
              let wrapper = __ABI_Microsoft_UI_Xaml_Markup.IXamlMetadataProviderWrapper(self) else { return }
        metadataProvider = wrapper
        try? wrapper.toABI { unsafeBitCast(function, to: Override.self)(UnsafeMutableRawPointer($0)) }
    }

    public func getXamlType(_ type: TypeName) throws -> AnyIXamlType! { try controlsMetadata.getXamlType(type) }
    public func getXamlType(_ fullName: String) throws -> AnyIXamlType! { try controlsMetadata.getXamlType(fullName) }
    public func getXmlnsDefinitions() throws -> [XmlnsDefinition] { try controlsMetadata.getXmlnsDefinitions() }

    static let log = ProductLog(.app, .lifecycle)

    /// Windows messages first, then the main queue and Foundation's timers, then sleep until any has work.
    ///
    /// Swift runs main-actor work, such as a task resuming after the network answered, on libdispatch's main queue.
    /// Only a run loop drains that queue: on Apple platforms CFRunLoop waits on the queue's port and calls
    /// `_dispatch_main_queue_callback_4CF`. On Windows the queue signals an event instead, and this loop, not
    /// CFRunLoop, does the waiting: `RunLoop.limitDate` never waits, so it never sees the event, and without it work
    /// queued from another thread would sit until a window message happened along. So the loop does what CFRunLoop
    /// does: it waits on the event from `_dispatch_get_main_queue_handle_4CF` beside the window messages, and drains
    /// the queue after every wake. Both functions are libdispatch's exports for CoreFoundation, private but stable.
    private static func runMessageLoop(show: HANDLE?, onShow: () -> Void) {
        var handles: [HANDLE?] = (MainQueue.event.map { [$0] } ?? []) + (show.map { [$0] } ?? [])
        typealias PreTranslate = @convention(c) (UnsafePointer<MSG>?) -> Bool
        // WinUI's own keyboard handling, such as accelerators and focus keys, sees each message first.
        let preTranslate = GetProcAddress(LoadLibraryW("Microsoft.UI.Windowing.Core.dll".wide), "ContentPreTranslateMessage")
            .map { unsafeBitCast($0, to: PreTranslate.self) }
        var message = MSG()
        while true {
            while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
                if message.message == UINT(WM_QUIT) { return }
                if message.message == UINT(WM_CHAR),
                   MainActor.assumeIsolated({ ComputerWindow.type(UInt16(truncatingIfNeeded: message.wParam), in: message.hwnd) }) {
                    continue
                }
                if preTranslate?(&message) != true {
                    TranslateMessage(&message)
                    DispatchMessageW(&message)
                }
            }
            // Drained after every wake, whatever woke it: the event resets itself when a wait sees it, so the wait
            // may already have taken its signal. Reset first, so work that comes during the drain sets it again.
            if let event = MainQueue.event {
                ResetEvent(event)
                MainQueue.drain?(nil)
            }
            if let show, WaitForSingleObject(show, 0) == WAIT_OBJECT_0 {
                ResetEvent(show)
                onShow()
            }
            var next = RunLoop.main.limitDate(forMode: .default)
            while let date = next, date.timeIntervalSinceNow <= 0 { next = RunLoop.main.limitDate(forMode: .default) }
            let wait = next.map { DWORD(min(max($0.timeIntervalSinceNow * 1000, 0), Double(UInt32.max - 1))) } ?? INFINITE
            _ = MsgWaitForMultipleObjects(DWORD(handles.count), &handles, false, wait, QS_ALLINPUT)
        }
    }
}

/// The main queue's event and its drain, which libdispatch exports for CoreFoundation's run loop; see
/// `runMessageLoop`. Without them the app still runs, but main-actor work waits for the next window message.
private enum MainQueue {
    private static let dispatch = LoadLibraryW("dispatch.dll".wide)

    static let event: HANDLE? = {
        let event = GetProcAddress(dispatch, "_dispatch_get_main_queue_handle_4CF")
            .flatMap { unsafeBitCast($0, to: (@convention(c) () -> HANDLE?).self)() }
        if event == nil { NoodleApp.log.error("libdispatch has no main queue event, so main-actor work waits for window messages") }
        return event
    }()

    static let drain: (@convention(c) (UnsafeMutableRawPointer?) -> Void)? = {
        let drain = GetProcAddress(dispatch, "_dispatch_main_queue_callback_4CF")
            .map { unsafeBitCast($0, to: (@convention(c) (UnsafeMutableRawPointer?) -> Void).self) }
        if drain == nil { NoodleApp.log.error("libdispatch has no main queue drain, so main-actor work waits for window messages") }
        return drain
    }()
}

/// A string as Windows APIs take it: UTF-16, ending in a zero.
extension String {
    var wide: [UInt16] { Array(utf16) + [0] }
}
