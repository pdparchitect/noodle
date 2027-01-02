// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFAudio
import CoreHaptics
import NoodletRuntime
import Surface
import SwiftUI
import UIKit
import WebKit
import XCTest

@testable import NoodleMobile

@MainActor final class NoodletScreenTests: XCTestCase {
    func testTouchControlsFollowTheNoodletAcrossOpenings() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func open(_ id: UUID, _ category: String?, expected: Bool, toggle: Bool = false) {
            var selection: Binding<Bool>?
            let view = NoodletControlChoice(id: id, category: category) { controls in
                let _ = selection = controls
                Text("Page")
            }.defaultAppStorage(defaults)
            let host = UIHostingController(rootView: view)
            _ = host.sizeThatFits(in: CGSize(width: 300, height: 300))
            XCTAssertEqual(selection?.wrappedValue, expected)
            if toggle { selection?.wrappedValue.toggle() }
        }
        let game = UUID(), player = UUID()
        open(game, "games", expected: true, toggle: true)
        open(player, "media", expected: false, toggle: true)
        open(UUID(), "media", expected: false)
        open(UUID(), nil, expected: true)
        open(game, "games", expected: false)
        open(player, "media", expected: true)
    }

    func testControllerAndTVOverrideThePhoneChoice() {
        let controls = Gamepad(buttons: [Gamepad.Button(key: "space")])
        let limited = GamepadController(pads: 1, buttons: [], menu: false)
        let full = GamepadController(pads: 1, buttons: ["A"], menu: true)
        for visible in [false, true] {
            XCTAssertEqual(controls.touchControls(visible: visible, isGame: false, onTV: false, controller: nil), visible ? controls : nil)
            XCTAssertNil(controls.touchControls(visible: visible, isGame: false, onTV: false, controller: limited))
            XCTAssertEqual(controls.touchControls(visible: visible, isGame: true, onTV: false, controller: limited), visible ? controls : nil)
            XCTAssertNil(controls.touchControls(visible: visible, isGame: true, onTV: false, controller: full))
            XCTAssertEqual(controls.touchControls(visible: visible, isGame: false, onTV: true, controller: nil), controls)
            XCTAssertEqual(controls.touchControls(visible: visible, isGame: false, onTV: true, controller: limited), controls)
            XCTAssertNil(controls.touchControls(visible: visible, isGame: false, onTV: true, controller: full))
        }
    }

    func testFloatingButtonsInsetWebContentAndReleaseItOnAnotherScreen() {
        for scrolling in [true, false] {
            let web = WKWebView()
            web.scrollView.isScrollEnabled = scrolling
            let holder = MovableView.Holder(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
            holder.hold(web)
            for top: CGFloat in [44, 48, 0] {
                holder.coveredTop = top
                holder.layoutIfNeeded()
                XCTAssertEqual(web.frame, holder.bounds)
                XCTAssertEqual(web.obscuredContentInsets.top, top)
                XCTAssertEqual(web.scrollView.contentInset.top, top)
                XCTAssertEqual(web.scrollView.verticalScrollIndicatorInsets.top, top)
                XCTAssertEqual(web.scrollView.contentOffset.y, -web.scrollView.adjustedContentInset.top, accuracy: 0.5)
            }
        }
    }

    func testNoodletFeedbackRequiresAVisiblePlayer() {
        let visible = PlayerFeedback.Visibility(active: true, ready: true, small: false, separate: false, call: false, menu: false)
        XCTAssertTrue(visible.inFront)
        for key in [\PlayerFeedback.Visibility.active, \.ready, \.small, \.separate, \.call, \.menu] {
            var changed = visible
            changed[keyPath: key].toggle()
            XCTAssertFalse(changed.inFront)
        }
    }

    func testFeedbackUsesOneDeviceAndReturnsToPhoneForScreenControls() {
        XCTAssertNil(PlayerFeedback.destination(phone: false, controller: nil, touch: 10))
        XCTAssertNil(PlayerFeedback.destination(phone: false, controller: 9, touch: 10))
        XCTAssertEqual(PlayerFeedback.destination(phone: true, controller: nil, touch: 10), .phone)
        XCTAssertEqual(PlayerFeedback.destination(phone: true, controller: 11, touch: 10), .controller)
        XCTAssertEqual(PlayerFeedback.destination(phone: false, controller: 11, touch: 10), .controller)
        XCTAssertEqual(PlayerFeedback.destination(phone: true, controller: 11, touch: 11), .phone)
    }

    func testEveryControllerTapMakesAShortPattern() throws {
        for tap in NoodletHaptics.Tap.allCases {
            let events = PlayerFeedback.events(.tap(tap))
            XCTAssertFalse(events.isEmpty)
            XCTAssertTrue(events.allSatisfy { $0.type == .hapticTransient })
            let pattern = try CHHapticPattern(events: events, parameters: [])
            XCTAssertLessThanOrEqual(pattern.duration, 0.3)
        }
        XCTAssertTrue(PlayerFeedback.events(.stop).isEmpty)
    }

    /// A noodlet that asks for one way holds the phone to it while open; any other lets it turn.
    func testANoodletHoldsTheOrientationItAsksFor() {
        XCTAssertEqual(ScreenOrientation.mask(for: .landscape), .landscape)
        XCTAssertEqual(ScreenOrientation.mask(for: .portrait), .portrait)
        XCTAssertEqual(ScreenOrientation.mask(for: .any), .all)
        XCTAssertEqual(ScreenOrientation.mask(for: nil), .all)
    }

    /// A page laid out for a desktop window gets the desktop site, unless it presents itself as an
    /// app, which fits the phone's view.
    func testOnlyADesktopPageGetsTheDesktopSite() {
        var manifest = NoodletManifest(title: "Game")
        XCTAssertEqual(NoodletDeviceScreen.contentMode(for: manifest), .desktop)
        manifest.display = .standalone
        XCTAssertEqual(NoodletDeviceScreen.contentMode(for: manifest), .mobile)
        manifest.display = .browser
        manifest.layout = .adaptive
        XCTAssertEqual(NoodletDeviceScreen.contentMode(for: manifest), .mobile)
    }

    /// A game played from the on-screen controls never gets a tap on its page, so its sound must
    /// start without one.
    func testANoodletPlaysSoundWithoutATapOnItsPage() {
        let configuration = WKWebViewConfiguration()
        NoodletDeviceScreen.configure(configuration, for: NoodletManifest(title: "Game"))
        XCTAssertEqual(configuration.mediaTypesRequiringUserActionForPlayback, [])
    }

    /// WebKit gives a page's Web Audio a category that Silent Mode mutes; a noodlet asks for
    /// playback, as a video app does, so a game is heard either way.
    func testANoodletIsHeardInSilentMode() {
        let configuration = WKWebViewConfiguration()
        NoodletDeviceScreen.configure(configuration, for: NoodletManifest(title: "Game"))
        XCTAssertTrue(configuration.userContentController.userScripts.contains {
            $0.source.contains("navigator.audioSession.type = 'playback'") && $0.injectionTime == .atDocumentStart
        })
    }

    func testMinimizingNotifiesTheRunningGameAndHoldsItsClock() async throws {
        var game = NoodletManifest(title: "Game")
        game.category = "games"
        let web = try await page(for: game, size: CGSize(width: 375, height: 647))
        _ = try await web.evaluateJavaScript("""
            window.score = 42;
            window.changes = [];
            addEventListener('noodleminimizechange', e => changes.push([e.detail.minimized, e.detail.paused]));
            """)
        Playback(small: true, call: false, ready: true).apply(to: web, manifest: game)
        let first = try await web.evaluateJavaScript("performance.now()") as? Double
        let second = try await web.evaluateJavaScript("performance.now()") as? Double
        XCTAssertNotNil(first)
        XCTAssertEqual(first, second)
        Playback(small: false, call: false, ready: true).apply(to: web, manifest: game)
        let result = try await web.evaluateJavaScript("JSON.stringify([score, changes])") as? String
        XCTAssertEqual(result, "[42,[[true,true],[false,false]]]")
    }

    /// A game draws no more pixels than a handheld console on the phone, or a docked one on a TV,
    /// and is scaled up to fill; a page that is not a game keeps the screen's sharpness.
    func testAGameDrawsAtConsoleResolution() async throws {
        var game = NoodletManifest(title: "Game")
        game.controls = Gamepad(buttons: [Gamepad.Button(key: "space")])
        let web = try await page(for: game, size: CGSize(width: 852, height: 393))
        let phone = try await drawn(web)
        XCTAssertLessThanOrEqual(phone.long, 1280)
        XCTAssertLessThanOrEqual(phone.short, 720)
        XCTAssertGreaterThan(phone.long, 1200)

        _ = try await web.evaluateJavaScript(NoodletDeviceScreen.renderSize(onTV: true))
        web.frame.size = CGSize(width: 3840, height: 2160)
        web.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let tv = try await drawn(web)
        XCTAssertLessThanOrEqual(tv.long, 1920)
        XCTAssertGreaterThan(tv.long, 1800)

        let app = try await page(for: NoodletManifest(title: "App"), size: CGSize(width: 852, height: 393))
        let ratio = try await app.evaluateJavaScript("devicePixelRatio") as? Double
        XCTAssertEqual(ratio, Double(UIScreen.main.scale))
    }

    /// A game that asks for controllers through the Gamepad API reads them itself, from the first
    /// press, so the controller's buttons stop also pressing its keys; one that never asks is not told apart.
    func testAGameAskingForControllersIsNoticed() async throws {
        var reads = 0, markers = 0
        let configuration = WKWebViewConfiguration()
        // A message from the same page follows all of the reads made before it.
        configuration.userContentController.add(ControllerReader { markers += 1 }, name: "readsChecked")
        NoodletDeviceScreen.configure(configuration, for: NoodletManifest(title: "Game")) { reads += 1 }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        web.loadHTMLString("<body></body>", baseURL: nil)
        for _ in 0..<100 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(50)) }
        func check(_ script: String) async throws {
            let before = markers
            _ = try await web.evaluateJavaScript(script + "window.webkit.messageHandlers.readsChecked.postMessage(true); 1")
            let deadline = ContinuousClock.now + .seconds(20)
            while markers == before, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(markers, before + 1)
        }
        try await check("")
        XCTAssertEqual(reads, 0)
        try await check("navigator.getGamepads(); navigator.getGamepads(); ")
        XCTAssertEqual(reads, 1)
    }

    private var windows: [UIWindow] = []

    private func page(for manifest: NoodletManifest, size: CGSize) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        NoodletDeviceScreen.configure(configuration, for: manifest)
        let web = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        let window = UIWindow(frame: web.frame)
        window.addSubview(web)
        window.isHidden = false
        windows.append(window)
        web.loadHTMLString("<meta name=viewport content='width=device-width, initial-scale=1'><body></body>", baseURL: nil)
        for _ in 0..<100 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(200))
        return web
    }

    /// The pixels a canvas sized as games size theirs would hold: its page's size times devicePixelRatio.
    private func drawn(_ web: WKWebView) async throws -> (long: Double, short: Double) {
        let size = try await web.evaluateJavaScript("[innerWidth * devicePixelRatio, innerHeight * devicePixelRatio]") as? [Double]
        let pixels = try XCTUnwrap(size)
        return (pixels.max()!, pixels.min()!)
    }

    /// While a noodlet is open its sound plays with the ring switch set to silent, alongside what
    /// else is playing; afterwards the app goes back to the switch, still alongside it.
    func testANoodletIsHeardWithTheRingSwitchSilent() async {
        let session = AVAudioSession.sharedInstance()
        let sound = NoodletSound()
        sound.start()
        await AppAudio.drain()
        XCTAssertEqual(session.category, .playback)
        XCTAssertTrue(session.categoryOptions.contains(.mixWithOthers))
        sound.stop()
        await AppAudio.drain()
        XCTAssertEqual(session.category, .ambient)
    }
}

@MainActor final class PhoneInternetPromptTests: XCTestCase {
    func testOnlyReceivedCopiesUseTheSavedDecisionForThisPerson() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prompt = PhoneInternetPrompt(defaults: defaults)
        let hub = Data([1]), person = UUID(), id = UUID()
        let scope = NoodletInternetConsent.Scope(hub: hub, person: person, id: id)
        let store = NoodletInternetConsent(defaults: defaults)
        store.set(.allow, for: scope, title: "Map")
        XCTAssertNil(prompt.access(.unrestricted, id: id, title: "Map", sender: nil) {})
        XCTAssertEqual(prompt.access(.unresolved, id: id, title: "Map", sender: nil) {}?.allowed, false)
        XCTAssertEqual(prompt.access(.received(hub: hub, person: person), id: id, title: "Map", sender: "Ada") {}?.allowed, true)
        XCTAssertEqual(prompt.access(.received(hub: hub, person: UUID()), id: id, title: "Map", sender: "Ada") {}?.allowed, false)
        XCTAssertFalse(prompt.presented)
        store.set(.offline, for: scope, title: "Map")
        XCTAssertEqual(prompt.access(.received(hub: hub, person: person), id: id, title: "Map", sender: "Ada") {}?.allowed, false)
        prompt.cancel()
        XCTAssertNil(prompt.scope)
        XCTAssertFalse(prompt.active)
    }
}

extension PhoneInternetPromptTests {
    func testSameTitleUsesSenderAndDistinctCopyChoices() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NoodletInternetConsent(defaults: defaults)
        let key = Data([1]), person = UUID()
        let one = NoodletInternetConsent.Scope(hub: key, person: person, id: UUID())
        let two = NoodletInternetConsent.Scope(hub: key, person: person, id: UUID())
        for id in [one, two] { store.set(.offline, for: id, title: "Map") }
        let rows = store.all.map { PhoneInternetRow(entry: $0, sender: "Ada", hubName: "Home") }
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(Set(rows.map { $0.detail(in: rows) }).count, 2)
        for row in rows {
            XCTAssertTrue(row.detail(in: rows).contains("Ada"))
            XCTAssertEqual(row.detail(in: rows), row.detail(in: Array(rows.reversed())))
        }
        let other = PhoneInternetRow(entry: try XCTUnwrap(store.all.first), sender: "Lee", hubName: "Home")
        XCTAssertEqual(other.detail(in: rows + [other]), "Shared by Lee · Home")
        store.set(.allow, for: one, title: "Map")
        XCTAssertEqual(store.decision(for: one), .allow)
        XCTAssertEqual(store.decision(for: two), .offline)
    }

    func testOpeningAccountAndDeviceGrantBeforeListingArrives() throws {
        let scope = NoodletInternetConsent.Scope(hub: Data([1]), person: UUID(), id: UUID())
        let account = PhoneInternetAccount(hub: scope.hub, person: scope.person)
        XCTAssertTrue(account.matches(scope))
        XCTAssertFalse(PhoneInternetAccount(hub: Data([2]), person: scope.person).matches(scope))
        XCTAssertFalse(PhoneInternetAccount(hub: scope.hub, person: UUID()).matches(scope))
        XCTAssertEqual(try account.grantPerson(listedShare: false, owner: UUID()), scope.person)
        XCTAssertEqual(try account.grantPerson(listedShare: true, owner: nil), scope.person)
        XCTAssertNil(try account.grantPerson(listedShare: false, owner: nil))
        XCTAssertThrowsError(try PhoneInternetAccount(hub: scope.hub, person: nil).grantPerson(listedShare: false, owner: UUID()))
    }
}
