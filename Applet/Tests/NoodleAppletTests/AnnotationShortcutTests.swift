// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import NoodletRuntime
import XCTest

@testable import AppletService
@testable import NoodleApplet

/// A noodlet Noodle opened from a conversation passes the person's annotation shortcut back to
/// Noodle, which annotates it in place; one opened in Applet itself has no conversation to go to.
@MainActor final class AnnotationShortcutTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite = ""
    private var runtime: AppletRuntime!
    private var library: AppletLibrary!
    private let notification = "AnnotationShortcutTests.\(UUID().uuidString)"

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "AnnotationShortcut." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
        library = botLibrary(root: root, defaults: defaults)
        runtime = AppletRuntime(library: library, defaults: defaults)
    }

    override func tearDown() async throws {
        for session in runtime.sessions.values { session.stop() }
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    private func install(_ manifest: NoodletManifest = NoodletManifest(title: "Board")) async throws -> (NoodletPackage, UUID) {
        var validate = AppletRequest(.validate)
        validate.path = try botNoodlet([
            "noodlet.json": try JSONEncoder().encode(manifest),
            "index.html": Data("<title>Board</title>".utf8),
        ], named: "Board", owner: "author", root: library.root)
        validate.owner = "author"
        let response = try await runtime.handle(validate, identity: AppletBuildIdentity.current.noodleID).checked()
        let id = try XCTUnwrap(response.noodletID)
        return (try library.package(for: id), id)
    }

    func testPlaySendsOnlyItsLaunchIDBackWhenItsGameFails() async throws {
        let (_, id) = try await install()
        var open = AppletRequest(.open)
        open.noodletID = id
        open.mode = "foreground"
        open.playDisplay = 0
        var received: [String] = []
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(forName: PlayWindow.gameEnded, object: open.id.uuidString, queue: .main) { note in
            MainActor.assumeIsolated { received.append(note.object as? String ?? "") }
        }
        defer { center.removeObserver(observer) }
        let result = try await runtime.handle(open, identity: AppletBuildIdentity.current.noodleID).checked()
        XCTAssertEqual(result.playProcessID, ProcessInfo.processInfo.processIdentifier)
        let session = try XCTUnwrap(runtime.sessions[try XCTUnwrap(result.sessionID)])
        let web = try XCTUnwrap(session.web)
        XCTAssertTrue(web.isCasting)
        web.failed?("Web process ended")
        XCTAssertEqual(session.state, "failed")
        web.stop()
        let end = ContinuousClock.now.advanced(by: .seconds(3))
        while received.isEmpty, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(received, [open.id.uuidString])
    }

    func testPlayFillsTheMainScreenWhenAPreviewLosesItsDisplay() async throws {
        var manifest = NoodletManifest(title: "Board")
        var options = NoodletWindowOptions()
        options.type = .preview
        manifest.window = options
        let (_, id) = try await install(manifest)
        var open = AppletRequest(.open)
        open.noodletID = id
        open.mode = "foreground"
        open.playDisplay = .max
        let result = try await runtime.handle(open, identity: AppletBuildIdentity.current.noodleID).checked()
        let session = try XCTUnwrap(runtime.sessions[try XCTUnwrap(result.sessionID)])
        let web = try XCTUnwrap(session.web)
        XCTAssertFalse(web.canCast)
        XCTAssertEqual(web.window.frame, NSScreen.main?.frame)
        XCTAssertTrue(web.window.frameAutosaveName.isEmpty)
        XCTAssertTrue(web.window.canBecomeKey)
        try escape(.keyDown, in: web.window)
        XCTAssertFalse(web.window.isVisible)
    }

    private func escape(_ type: NSEvent.EventType, in window: NSWindow, at time: TimeInterval = 0) throws {
        NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
            timestamp: time, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
    }

    func testAppletPassesShortEscapeToTheMenuAndReturnsOnHold() async throws {
        var manifest = NoodletManifest(title: "Board")
        manifest.controls = .init(menu: "escape")
        let (_, id) = try await install(manifest)
        var open = AppletRequest(.open)
        open.noodletID = id
        open.mode = "foreground"
        open.playDisplay = 0
        let result = try await runtime.handle(open, identity: AppletBuildIdentity.current.noodleID).checked()
        let session = try XCTUnwrap(runtime.sessions[try XCTUnwrap(result.sessionID)])
        let web = try XCTUnwrap(session.web)
        _ = try await web.evaluate("""
            window.menuCount = 0
            window.menuReceived = new Promise(resolve => {
                addEventListener('keydown', e => { if (e.key === 'Escape') { menuCount++; resolve() } })
            })
            """)
        try escape(.keyDown, in: web.window, at: 3)
        try escape(.keyUp, in: web.window, at: 3.1)
        let count = try await web.evaluate("await window.menuReceived; return window.menuCount")
        XCTAssertEqual(count, "1")
        XCTAssertTrue(web.window.isVisible)
        try escape(.keyDown, in: web.window, at: 4)
        try escape(.keyUp, in: web.window, at: 5.3)
        XCTAssertFalse(web.window.isVisible)
    }

    func testAppletAdvertisesPlayAndIgnoresACancelForAnOlderLaunch() async throws {
        let identity = AppletBuildIdentity.current.noodleID
        let listed = try await runtime.handle(AppletRequest(.list), identity: identity).checked()
        XCTAssertTrue(listed.features?.contains(AppletResponse.playFeature) == true)
        let (_, id) = try await install()
        var open = AppletRequest(.open)
        open.noodletID = id
        open.mode = "foreground"
        open.playDisplay = 0
        let result = try await runtime.handle(open, identity: identity).checked()
        let session = try XCTUnwrap(runtime.sessions[try XCTUnwrap(result.sessionID)])
        let web = try XCTUnwrap(session.web)
        var cancel = AppletRequest(.close)
        cancel.cancelPlay = UUID()
        _ = try await runtime.handle(cancel, identity: identity).checked()
        XCTAssertTrue(web.window.isVisible)
        cancel.cancelPlay = open.id
        let denied = await runtime.handle(cancel, identity: AppletBuildIdentity.current.hubID)
        XCTAssertNotNil(denied.error)
        XCTAssertTrue(web.window.isVisible)
        _ = try await runtime.handle(cancel, identity: identity).checked()
        XCTAssertFalse(web.window.isVisible)
    }

    func testCancellingWhileTheGameLoadsDiscardsTheLateWindow() async throws {
        let identity = AppletBuildIdentity.current.noodleID
        let (_, id) = try await install()
        var open = AppletRequest(.open)
        open.noodletID = id
        open.mode = "foreground"
        open.playDisplay = 0
        var cancel = AppletRequest(.close)
        cancel.cancelPlay = open.id
        var game: NSWindow?
        let prepare = runtime.dispatcher.prepared
        runtime.dispatcher.prepared = { [runtime] session in
            prepare?(session)
            game = session.web?.window
            Task { @MainActor in _ = await runtime?.handle(cancel, identity: identity) }
        }
        let result = await runtime.handle(open, identity: identity)
        XCTAssertNotNil(result.error)
        XCTAssertNil(result.playProcessID)
        XCTAssertFalse(try XCTUnwrap(game).isVisible)
    }

    func testOnlyTheLocalPersonCanAskToPlay() async throws {
        let (_, id) = try await install()
        var open = AppletRequest(.open)
        open.noodletID = id
        open.playDisplay = 42
        XCTAssertThrowsError(try open.validate())
        open.mode = "foreground"
        open.owner = "author"
        let bot = await runtime.handle(open, identity: AppletBuildIdentity.current.noodleID)
        XCTAssertNotNil(bot.error)
        open.owner = nil
        let hub = await runtime.handle(open, identity: AppletBuildIdentity.current.hubID)
        XCTAssertNotNil(hub.error)
        XCTAssertTrue(runtime.sessions.isEmpty)
    }

    func testStandalonePlayExcludesGamesWithoutControls() async throws {
        var manifest = NoodletManifest(title: "Board")
        manifest.category = "games"
        let (package, _) = try await install(manifest)
        library.entries = [LibraryEntry(package: package, thumbnails: root)]
        XCTAssertTrue(library.playEntries.isEmpty)
    }

    func testStandalonePlayExcludesHiddenAndHubEntries() async throws {
        var manifest = NoodletManifest(title: "Board")
        manifest.category = "media"
        manifest.controls = .init(buttons: [.init(key: "space")])
        let (package, _) = try await install(manifest)
        let entry = LibraryEntry(package: package, thumbnails: root)
        library.entries = [entry]
        XCTAssertEqual(library.playEntries.map(\.entry), [entry])
        XCTAssertEqual(library.playEntries.map(\.category), ["media"])
        library.hidden = [entry.id]
        XCTAssertTrue(library.playEntries.isEmpty)
        library.hidden = []
        library.hub = [entry.id]
        XCTAssertTrue(library.playEntries.isEmpty)
    }

    /// ⇧⌘R and ⇧⌘A, as Noodle sends them.
    private var annotation: AppletAnnotation {
        AppletAnnotation(application: "com.example.noodle", notification: notification,
                         region: .init(key: "r", modifiers: 3), selection: .init(key: "a", modifiers: 3))
    }

    private func press(_ key: String, keyCode: UInt16, in window: NSWindow) throws {
        NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key.uppercased(),
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCode)))
    }

    /// What Noodle was asked to annotate within a second of `action`, as `kind session`.
    private func posted(during action: () throws -> Void) async throws -> [String] {
        var received: [String] = []
        let observers = ["region", "selection"].map { kind in
            DistributedNotificationCenter.default().addObserver(
                forName: .init("\(notification).\(kind)"), object: nil, queue: .main) { note in
                    MainActor.assumeIsolated { received.append("\(kind) \(note.object as? String ?? "")") }
                }
        }
        defer { observers.forEach(DistributedNotificationCenter.default().removeObserver) }
        try action()
        let end = ContinuousClock.now.advanced(by: .seconds(1))
        while received.isEmpty, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        return received
    }

    func testTheShortcutsInANoodletOpenedFromNoodleAskNoodleToAnnotateIt() async throws {
        let (_, id) = try await install()
        var open = AppletRequest(.open)
        open.noodletID = id
        open.mode = "foreground"
        open.annotation = annotation
        let opened = try await runtime.handle(open, identity: AppletBuildIdentity.current.noodleID).checked()
        let session = try XCTUnwrap(runtime.sessions[try XCTUnwrap(opened.sessionID)])
        let web = try XCTUnwrap(session.web)

        let region = try await posted { try press("r", keyCode: 15, in: web.window) }
        XCTAssertEqual(region, ["region \(session.id.uuidString)"])
        let selection = try await posted { try press("a", keyCode: 0, in: web.window) }
        XCTAssertEqual(selection, ["selection \(session.id.uuidString)"])

        // Any answer about the session says where it is, so Noodle can cover all of it.
        let status = try await runtime.handle(AppletRequest(.status, sessionID: session.id),
                                              identity: AppletBuildIdentity.current.noodleID).checked()
        XCTAssertEqual(status.screenFrame, web.window.convertToScreen(web.web.convert(web.web.bounds, to: nil)),
                       "Noodle lays the annotation exactly over the page")
        XCTAssertEqual(status.windowFrame, web.window.frame, "and shields the rest of the window")
    }

    func testANoodletOpenedInAppletHasNoConversationToAnnotateInto() async throws {
        let (package, _) = try await install()
        let opened = try await runtime.openInForeground(package).checked()
        let session = try XCTUnwrap(runtime.sessions[try XCTUnwrap(opened.sessionID)])
        let sessions = try await posted { try press("r", keyCode: 15, in: try XCTUnwrap(session.web).window) }
        XCTAssertEqual(sessions, [])
    }

    func testOnlyAForegroundOpenTakesAnAnnotationShortcut() throws {
        var background = AppletRequest(.open)
        background.mode = "background"
        background.annotation = annotation
        XCTAssertThrowsError(try background.validate())
        var unset = AppletRequest(.open)
        unset.mode = "foreground"
        unset.annotation = AppletAnnotation(application: "com.example.noodle", notification: notification,
                                            region: .init(key: "r", modifiers: 0), selection: nil)
        XCTAssertThrowsError(try unset.validate())
        unset.annotation = AppletAnnotation(application: "com.example.noodle", notification: notification,
                                            region: nil, selection: nil)
        XCTAssertThrowsError(try unset.validate())
    }
}
