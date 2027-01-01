// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import AppKit
import Surface
import SwiftUI

/// A single full-display window in either Mac app. The grid lets go of its controller
/// before the game window takes over, even when they belong to different apps.
@MainActor public final class PlayWindow: NSWindow {
    public typealias Load = @MainActor () -> [PlayTitle]
    public typealias Refresh = @MainActor @Sendable () async throws -> Void
    public typealias Launch = @MainActor (PlayWindow, PlayTitle, UUID) async throws -> Void
    private static var current: PlayWindow?
    let board = PlayBoard()
    private let local: Bool
    private let sources: @MainActor () -> [Refresh]
    private let load: Load
    private let launch: Launch
    public private(set) var playing: UUID?
    private var refresh: Task<Void, Never>?
    public weak var gamePad: HardwareGamepad?
    private var player: NSRunningApplication?
    private var termination: NSKeyValueObservation?
    private var ended: NSObjectProtocol?
    private var launchTask: Task<Void, Never>?
    public var display: UInt32 { (screen?.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }

    public static func show(local: Bool, openLibrary: @escaping @MainActor () -> Void, refresh: @escaping @MainActor () -> [Refresh],
                            load: @escaping Load, launch: @escaping Launch) {
        if let current {
            if current.playing == nil || current.isVisible { current.makeKeyAndOrderFront(nil) }
            return
        }
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        let window = PlayWindow(screen: screen, local: local, refresh: refresh, load: load, launch: launch)
        window.board.openLibrary = { [weak window] in
            window?.close()
            openLibrary()
        }
        current = window
        window.showLibrary()
    }

    init(screen: NSScreen, local: Bool, refresh: @escaping @MainActor () -> [Refresh] = { [] },
         load: @escaping Load, launch: @escaping Launch) {
        self.local = local
        self.sources = refresh
        self.load = load
        self.launch = launch
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = "Play"
        backgroundColor = .black
        hidesOnDeactivate = true
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        level = .init(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        setFrame(screen.frame, display: false)
        acceptsMouseMovedEvents = true
        board.pad.repeatsDirections = true
        board.activate = { [weak self] in self?.start($0) }
        board.exit = { [weak self] in self?.close() }
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    private func showLibrary(returningFrom app: NSRunningApplication? = nil) {
        hidesOnDeactivate = true
        gamePad = nil
        board.pointing = false
        refresh = board.refresh(from: sources(), load: load)
        host(PlayScreen(board: board, local: local).playIntro(board))
        makeKeyAndOrderFront(nil)
        // Applet yields activation before announcing the close. Claim it from the same
        // process, so Finder does not take focus as the game's full-screen Space disappears.
        if let app, !app.isTerminated {
            if !NSRunningApplication.current.activate(from: app, options: []) { NSApp.activate(ignoringOtherApps: true) }
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        board.pad.menu = { [weak board] move in
            board?.hints.dismiss()
            guard board?.intro.skip() == false else { return }
            board?.pointing = false
            board?.controller = true
            board?.move(move)
        }
        board.pad.attach(Gamepad(), in: self) { _ in }
    }

    private func host(_ view: some View) {
        let bounds = screen?.frame ?? frame
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        contentView = host
        if frame != bounds { setFrame(bounds, display: true) }
    }

    func start(_ title: PlayTitle) {
        guard playing == nil else { return }
        board.leaveShelves()
        let id = UUID()
        playing = id
        refresh?.cancel()
        // Until the player takes the keys, B and Menu both cancel the open.
        board.pad.menu = { [weak self] input in
            if input == .back { self?.finish(id) }
        }
        // Keep a full-screen loading view under the player, including across processes.
        hidesOnDeactivate = false
        host(Color.black.overlay {
            if let still = title.still {
                still.resizable().scaledToFill().scaleEffect(1.45).blur(radius: 70, opaque: true).opacity(0.45)
            }
        }.overlay {
            VStack(spacing: 20) {
                Text(title.name).font(.largeTitle.bold())
                ProgressView()
                Button("Cancel") { [weak self] in self?.finish(id) }
                    .buttonStyle(.bordered)
            }
        }.preferredColorScheme(.dark))
        launchTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do { try await launch(self, title, id) }
            catch { finish(id, problem: error.localizedDescription) }
        }
    }

    /// A Hub game replaces the shelves in the very same window.
    public func showGame(_ view: some View, for id: UUID) {
        guard playing == id else { return }
        releaseController()
        host(view.preferredColorScheme(.dark))
    }

    /// A local game opens its own window. The launch ID prevents a late close of an
    /// earlier game from taking over a newer one. Observe process death as well as close.
    public static let gameEnded = Notification.Name("NoodletPlayEnded")

    public func waitForApplet(_ id: UUID) {
        guard playing == id else { return }
        ended = DistributedNotificationCenter.default().addObserver(forName: Self.gameEnded,
            object: id.uuidString, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(id) }
            }
    }

    public func watch(_ app: NSRunningApplication?, for id: UUID) {
        guard playing == id else { return }
        guard let app else { return finish(id) }
        releaseController()
        player = app
        termination = app.observe(\.isTerminated, options: [.initial, .new]) { [weak self] app, _ in
            if app.isTerminated { Task { @MainActor in self?.finish(id) } }
        }
    }

    private func releaseController() {
        board.pad.menu = nil
        board.pad.detach()
    }

    private func stopWatching() {
        player = nil
        termination = nil
        if let ended { DistributedNotificationCenter.default().removeObserver(ended) }
        ended = nil
        launchTask?.cancel()
        launchTask = nil
        playing = nil
    }

    public func finish(_ id: UUID, problem: String? = nil) {
        guard playing == id else { return }
        let app = player
        stopWatching()
        board.problem = problem
        showLibrary(returningFrom: app)
    }

    public override func performClose(_ sender: Any?) {
        if let playing { finish(playing) } else { close() }
    }

    public override func close() {
        stopWatching()
        refresh?.cancel()
        releaseController()
        contentView = nil
        if Self.current === self { Self.current = nil }
        super.close()
    }

    static func input(_ key: UInt16) -> HardwareGamepad.MenuInput? {
        switch key {
        case 123: .left
        case 124: .right
        case 125: .down
        case 126: .up
        case 36, 76: .choose
        case 53: .back
        default: nil
        }
    }

    public override func sendEvent(_ event: NSEvent) {
        if playing == nil, !board.intro.finished {
            switch event.type {
            case .keyDown where event.keyCode == 53: close(); return
            case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
                board.intro.skip()
                return
            default: break
            }
        }
        if playing != nil, event.type == .keyDown || event.type == .keyUp, event.keyCode == 53 {
            guard !event.isARepeat else { return }
            if let pad = gamePad, pad.menu == nil {
                pad.playEscape(event.type == .keyDown, at: event.timestamp)
            } else if event.type == .keyDown, let playing {
                finish(playing)
            }
            return
        }
        if event.type == .keyDown, !event.modifierFlags.contains(.command), let input = Self.input(event.keyCode) {
            if playing == nil {
                board.pointing = false
                board.controller = false
                if !event.isARepeat || (input != .choose && input != .back) { board.move(input) }
                return
            }
        }
        if event.type == .mouseMoved || event.type == .leftMouseDown {
            board.controller = false
            board.pointing = true
            if playing == nil {
                let layout = PlayScreen.Layout(size: frame.size, display: .desktop)
                board.hints.hover(distanceFromBottom: event.locationInWindow.y, scale: layout.scale)
            }
        }
        super.sendEvent(event)
    }
}

extension PlayBoard {
    /// Each source updates its own cache. Read them together on the main actor so
    /// a later reply can never replace a newer shelf with an older snapshot.
    func refresh(from sources: [PlayWindow.Refresh], load: @escaping PlayWindow.Load) -> Task<Void, Never>? {
        let cached = load()
        update(cached)
        guard !sources.isEmpty else { return nil }
        loading = cached.isEmpty
        return Task { [weak self] in
            await withTaskGroup(of: Bool.self) { group in
                for source in sources {
                    group.addTask {
                        guard !Task.isCancelled else { return false }
                        do { try await source(); return true }
                        catch { return false } // Keep that Hub's cached games if it is offline.
                    }
                }
                for await changed in group {
                    guard !Task.isCancelled else { return }
                    if changed { self?.update(load()) }
                }
                if !Task.isCancelled { self?.loading = false }
            }
        }
    }
}

/// The same reminder in the Hub and Applet players, including controllers paired during play.
public struct PlayReturnHint: View {
    let pad: HardwareGamepad
    @State private var shown = true
    public init(_ pad: HardwareGamepad) { self.pad = pad }
    public var body: some View {
        let buttons = PlayButtons(category: pad.category, hasView: pad.hasView)
        Text(pad.hasController ? "\(buttons.leave) to return to Play" : (pad.usesEscape ? "Hold Esc to return to Play" : "Esc to return to Play"))
            .font(.title3.bold()).foregroundStyle(.white).padding().background(.black.opacity(0.8), in: Capsule())
            .opacity(shown ? 1 : 0).allowsHitTesting(false)
            .task(id: (pad.category ?? "") + String(pad.usesEscape)) {
                shown = true
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { withAnimation { shown = false } }
            }
    }
}
#endif
