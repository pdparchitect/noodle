// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import AppletCore
import CoreBluetooth
import NoodletRuntime
import NoodleSettingsUI
import WebKit
import XCTest
@testable import NoodleApplet

@MainActor final class PermissionTests: XCTestCase {
    func testManifestAcceptsKnownPermissionsOnly() throws {
        func manifest(_ permissions: String) throws -> NoodletManifest {
            let manifest = try JSONDecoder().decode(NoodletManifest.self, from: Data(
                #"{"title":"Fixture","runtime":"html","entry":"index.html","permissions":\#(permissions)}"#.utf8))
            try manifest.validate()
            return manifest
        }
        XCTAssertEqual(try manifest(#"["microphone","speech-recognition"]"#).permissions, ["microphone", "speech-recognition"])
        XCTAssertNoThrow(try manifest(#"["camera","screen-capture"]"#))
        XCTAssertThrowsError(try manifest(#"["contacts"]"#))
    }

    /// The network a Mac is on is asked for once per noodlet like the camera, kept, and listed in
    /// Settings to take back; macOS has nothing of its own to say about it.
    func testLocalNetworkIsGrantedOnceAllowedAndListedByName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletPermissions." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let package = try NoodletPackage.install([
            "noodlet.json": Data(#"{"title":"Remote","runtime":"html","entry":"index.html","permissions":["local-network"]}"#.utf8),
            "index.html": Data("fixture".utf8),
        ], to: root.appendingPathComponent("Remote.noodlet"))
        XCTAssertEqual(AppletPermissions.status(package, defaults: defaults), ["local-network": "not-requested"])
        defaults.set(["local-network"], forKey: "permissions.\(package.key)")
        XCTAssertEqual(AppletPermissions.status(package, defaults: defaults), ["local-network": "granted"])
        XCTAssertEqual(AppletPermissions.titles["local-network"], "Local Network")
    }

    /// Asking for the same permission twice is asking for it once; it used to quit Applet as the noodlet opened.
    func testAPermissionNamedTwiceIsAskedForOnce() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletPermissions." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let package = try NoodletPackage.install([
            "noodlet.json": Data(#"{"title":"Twice","runtime":"html","entry":"index.html","permissions":["local-network","bluetooth","local-network"]}"#.utf8),
            "index.html": Data("fixture".utf8),
        ], to: root.appendingPathComponent("Twice.noodlet"))
        XCTAssertEqual(package.manifest.permissions, ["local-network", "bluetooth"])
        let status = AppletPermissions.status(package, defaults: defaults, read: { _ in .notRequested })
        XCTAssertEqual(status?.keys.sorted(), ["bluetooth", "local-network"])
    }

    /// A sandboxed app without the entitlement never finds a device, and one without the usage
    /// text is ended by macOS the moment a noodlet turns to Bluetooth.
    @MainActor func testANoodletMayAskForBluetooth() throws {
        XCTAssertTrue(NoodletManifest.knownPermissions.contains("bluetooth"))
        let support = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Support")
        let text = { (name: String) in try String(contentsOf: support.appendingPathComponent(name), encoding: .utf8) }
        XCTAssertTrue(try text("Applet.entitlements").contains("<key>com.apple.security.device.bluetooth</key>\n\t<true/>"))
        XCTAssertTrue(try text("Info.plist").contains("<key>NSBluetoothAlwaysUsageDescription</key>"))
        XCTAssertTrue(try text("Info.plist").contains("<key>NSLocalNetworkUsageDescription</key>"))
        XCTAssertEqual(AppPermissionStatus.bluetooth(.notDetermined), .notRequested)
        XCTAssertEqual(AppPermissionStatus.bluetooth(.allowedAlways), .allowed)
        XCTAssertEqual(AppPermissionStatus.bluetooth(.denied), .denied)
        XCTAssertEqual(AppPermissionStatus.bluetooth(.restricted), .denied)
    }

    func testAppAccessAndNoodletConsentAreIndependent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletPermissions." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let package = try NoodletPackage.install([
            "noodlet.json": Data(#"{"title":"Photo","runtime":"html","entry":"index.html","permissions":["camera"]}"#.utf8),
            "index.html": Data("fixture".utf8),
        ], to: root.appendingPathComponent("Photo.noodlet"))
        let permissions = AppletPermissions.checker.permissions
        XCTAssertEqual(Set(permissions.map(\.rawValue)), Set(NoodletManifest.knownPermissions))
        var camera = AppPermissionStatus.notRequested
        let checker = AppPermissionChecker(permissions: permissions, status: { $0 == .camera ? camera : .unknown },
                                           ask: { XCTAssertEqual($0, .camera); camera = .allowed })
        func status() -> String? {
            AppletPermissions.status(package, defaults: defaults, read: { _ in camera })?["camera"]
        }
        await checker.request()
        XCTAssertEqual(camera, .allowed)
        XCTAssertEqual(status(), "not-requested")
        XCTAssertTrue(AppletPermissions.grants(defaults: defaults).isEmpty)
        defaults.set(["camera"], forKey: "permissions.\(package.key)")
        XCTAssertEqual(status(), "granted")
        camera = .denied
        XCTAssertEqual(status(), "denied")
        let failure = await AppletPermissions.systemRefusal(for: ["camera"], checker: checker)
        XCTAssertNotNil(failure)
        XCTAssertEqual(AppletPermissions.settingsURL(for: failure), AppPermission.camera.settingsURL)
        XCTAssertNil(AppletPermissions.settingsURL(for: NoodletGrants.refusal(package.manifest)))
        camera = .allowed
        await checker.refresh().value
        XCTAssertEqual(checker.needingAttention, 0)
        let retry = await AppletPermissions.systemRefusal(for: ["camera"], checker: checker)
        XCTAssertNil(retry)
        AppletPermissions.revoke(packageKey: package.key, defaults: defaults)
        XCTAssertEqual(status(), "not-requested")
        XCTAssertEqual(camera, .allowed)
    }

    func testScreenRecordingRefusalAndLocalNetworkDoNotAskAgain() async {
        var recording = AppPermissionStatus.notRequested
        var asked: [AppPermission] = []
        let checker = AppPermissionChecker(permissions: [.localNetwork, .screenRecording],
            status: { $0 == .screenRecording ? recording : .unknown },
            ask: { asked.append($0); recording = .denied })
        for _ in 0..<2 {
            let failure = await AppletPermissions.systemRefusal(for: ["screen-capture", "local-network"], checker: checker)
            XCTAssertEqual(AppletPermissions.settingsURL(for: failure), AppPermission.screenRecording.settingsURL)
            XCTAssertTrue(failure?.contains("quit and reopen") == true)
        }
        XCTAssertEqual(asked, [.screenRecording])
        XCTAssertEqual(checker.needingAttention, 1)
    }

    func testManifestAcceptsKnownCategoriesOnly() throws {
        func manifest(_ category: String) throws -> NoodletManifest {
            let manifest = try JSONDecoder().decode(NoodletManifest.self, from: Data(
                #"{"title":"Fixture","runtime":"html","entry":"index.html","category":"\#(category)"}"#.utf8))
            try manifest.validate()
            return manifest
        }
        XCTAssertEqual(try manifest("games").category, "games")
        XCTAssertNoThrow(try manifest("media"))
        XCTAssertThrowsError(try manifest("other"))
        XCTAssertThrowsError(try manifest("Games"))
    }

    func testRefusedPermissionFailsOpenWithReason() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletPermissions." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults)
        let runtime = AppletRuntime(library: library, defaults: defaults)
        var asked: [String] = []
        runtime.dispatcher.authorize = { package in
            asked = package.manifest.permissions ?? []
            return "Permission was not given."
        }
        var request = AppletRequest(.open)
        request.mode = "headless"
        request.path = try botNoodlet([
            "noodlet.json": Data(#"{"title":"Listener","runtime":"html","entry":"index.html","permissions":["microphone"]}"#.utf8),
            "index.html": Data("fixture".utf8),
        ], named: "Listener", owner: "source", root: root)
        let response = await runtime.handle(request, identity: AppletBuildIdentity.current.noodleID)
        XCTAssertEqual(asked, ["microphone"])
        XCTAssertNotEqual(response.permissions?["microphone"], "granted", "The user refused this noodlet")
        XCTAssertEqual(response.permissions?.keys.sorted(), ["microphone"])
        XCTAssertEqual(response.state, "failed")
        XCTAssertEqual(response.failure, "Permission was not given.")
        XCTAssertTrue(response.error?.hasPrefix("Permission was not given.") == true)

        var status = AppletRequest(.status, sessionID: response.sessionID)
        status.owner = "local"
        let later = await runtime.handle(status, identity: AppletBuildIdentity.current.noodleID)
        XCTAssertNil(later.error, "Reporting a failure must not fail the status command")
        XCTAssertEqual(later.failure, "Permission was not given.")
    }

    /// Permissions settings list what each noodlet was allowed and the sites it embeds, which need no answer.
    func testPermissionsListTheSitesANoodletEmbeds() {
        let rows = AppletPermissions.rows(
            grants: ["a": ["camera", "microphone"], "b": ["camera"]],
            embeds: ["b": ["player.vimeo.com"], "c": ["www.youtube-nocookie.com", "player.vimeo.com"], "d": []])
        XCTAssertEqual(rows, [
            "a": "Camera, Microphone",
            "b": "Camera\nEmbeds player.vimeo.com",
            "c": "Embeds www.youtube-nocookie.com, player.vimeo.com",
        ])
    }

    func testGrantsAreListedAndRevoked() {
        let suite = "AppletPermissions." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["camera", "microphone"], forKey: "permissions.fixture")
        XCTAssertEqual(AppletPermissions.grants(defaults: defaults)["fixture"], ["camera", "microphone"])
        AppletPermissions.revoke(packageKey: "fixture", defaults: defaults)
        XCTAssertNil(AppletPermissions.grants(defaults: defaults)["fixture"])
    }

    func testMediaCaptureDelegateIsVisibleToWebKit() {
        XCTAssertTrue(NoodletPage.instancesRespond(to: Selector(
            ("webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:"))))
        XCTAssertTrue(NoodletPage.instancesRespond(to: NoodletPage.displayCaptureSelector))
    }
}
