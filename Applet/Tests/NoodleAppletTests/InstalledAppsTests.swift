// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletCore
import ImageIO
import NoodletRuntime
import XCTest

@testable import NoodleApplet

/// Noodlets with an app of their own, with a stand-in for the helper that makes the apps.
@MainActor final class InstalledAppsTests: XCTestCase {
    private final class Maker: NoodletAppMaker {
        var runner = "1"
        var apps: [UUID: NoodletAppRequest] = [:]
        var running: Set<UUID> = []
        var made = 0
        var failure: AppletError?
        func make(_ request: NoodletAppRequest) async throws -> (app: URL, fingerprint: String) {
            if let failure { throw failure }
            made += 1
            apps[request.noodlet] = request
            return (URL(fileURLWithPath: "/Applications/\(request.title).app"), "aa\(made)")
        }
        func has(_ noodlet: UUID) async throws -> Bool { apps[noodlet] != nil }
        func remove(_ noodlet: UUID) async throws { apps[noodlet] = nil }
        func isRunning(_ noodlet: UUID) -> Bool { running.contains(noodlet) }
    }

    private var root: URL!
    private var suite = ""
    private var defaults: UserDefaults!
    private var library: AppletLibrary!
    private let maker = Maker()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "InstalledAppsTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        library = botLibrary(root: root, defaults: defaults)
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    private func write(_ manifest: NoodletManifest, named name: String = "Chess") throws -> LibraryEntry {
        let path = try botNoodlet(["noodlet.json": JSONEncoder().encode(manifest), "index.html": Data("<h1>x</h1>".utf8)], named: name, owner: "bot", root: root)
        let package = try NoodletPackage(url: URL(fileURLWithPath: path))
        library.remember(package)
        return try XCTUnwrap(library.entries.first { $0.id == package.key })
    }

    func testAnAddedNoodletHasAnAppAppletKnowsUntilItIsRemoved() async throws {
        let entry = try write(NoodletManifest(title: "Chess")), id = try library.linkID(for: entry.package)
        let apps = InstalledApps(library: library, maker: maker)
        _ = try await apps.add(entry)
        XCTAssertEqual(NoodletApps.made(in: library.root), ["aa1": id])
        XCTAssertEqual(library.installed, [entry.id])
        library.installed = []
        _ = InstalledApps(library: library, maker: maker)
        XCTAssertEqual(library.installed, [entry.id], "forgotten when Applet starts again")
        try await apps.remove(entry)
        XCTAssertEqual(NoodletApps.made(in: library.root), [:])
        XCTAssertEqual(library.installed, [])
        XCTAssertTrue(maker.apps.isEmpty)
        XCTAssertNoThrow(try library.package(for: id))
    }

    func testAnAppIsMadeAgainOnlyForWhatItShows() async throws {
        var manifest = NoodletManifest(title: "Chess")
        let entry = try write(manifest), id = try library.linkID(for: entry.package), apps = InstalledApps(library: library, maker: maker)
        _ = try await apps.add(entry)
        manifest.summary = "A game for two."
        _ = try write(manifest)
        await apps.sync()
        XCTAssertEqual(maker.made, 1, "made again for something the app does not show")
        manifest.title = "Chess Club"
        _ = try write(manifest)
        await apps.sync()
        XCTAssertEqual(maker.apps[id]?.title, "Chess Club")
        maker.runner = "2"
        await apps.sync()
        XCTAssertEqual(maker.made, 3, "not made again by a new Applet")
        XCTAssertEqual(NoodletApps.made(in: library.root), ["aa3": id])
    }

    /// Applet knows an open app by the code it was started with, so replacing it would cut it off.
    func testAnOpenAppIsLeftAloneUntilItQuits() async throws {
        let entry = try write(NoodletManifest(title: "Chess")), id = try library.linkID(for: entry.package), apps = InstalledApps(library: library, maker: maker)
        _ = try await apps.add(entry)
        maker.running = [id]
        maker.runner = "2"
        await apps.sync()
        XCTAssertEqual(maker.made, 1)
        do { try await apps.remove(entry); XCTFail("removed an open app") } catch {}
        XCTAssertNotNil(maker.apps[id])
        maker.running = []
        await apps.sync()
        XCTAssertEqual(maker.made, 2)
    }

    /// The one command in a card's menu and in the File menu of the noodlet's own window.
    func testTheMenusCommandAddsTheAppAndThenRemovesIt() async throws {
        let entry = try write(NoodletManifest(title: "Chess")), id = try library.linkID(for: entry.package)
        let apps = InstalledApps(library: library, maker: maker)
        var shown: [String] = []
        apps.reveal = { shown.append($0.lastPathComponent) }
        XCTAssertEqual(library.appCommand(for: entry), "Add to Applications")
        try await apps.toggle(entry)
        XCTAssertEqual(library.appCommand(for: entry), "Remove from Applications")
        XCTAssertEqual(shown, ["Chess.app"])

        maker.running = [id]
        do { try await apps.toggle(entry); XCTFail("Removed an open app") } catch {}
        XCTAssertEqual(library.installed, [entry.id])
        maker.running = []
        try await apps.toggle(entry)
        XCTAssertEqual(library.appCommand(for: entry), "Add to Applications")
        XCTAssertEqual(shown, ["Chess.app"])
    }

    /// Asked for in the install window, off again for each noodlet.
    func testANoodletIsInstalledWithItsAppOnlyWhenAsked() async throws {
        let apps = InstalledApps(library: library, maker: maker)
        var launched: [String] = []
        apps.launch = { launched.append($0.lastPathComponent); return true }
        let installer = NoodletInstaller(library: library, apps: apps, fetch: StandInGitHub(try htmlNoodlet("Chess")).fetch)
        func ask() async {
            installer.ask(GitHubNoodlet(owner: "a", repository: "b\(library.entries.count)", folder: nil))
            await installer.loading?.value
        }
        await ask()
        XCTAssertFalse(installer.addsApp)
        let plain = try await installer.install()
        XCTAssertNotNil(plain, "Applet opens it")
        XCTAssertEqual(maker.made, 0)

        await ask()
        installer.addsApp = true
        let own = try await installer.install()
        XCTAssertNil(own, "It opened in its own app")
        XCTAssertEqual(launched, ["Chess.app"])
        XCTAssertEqual(library.installed.count, 1)
        XCTAssertNil(installer.source)

        await ask()
        XCTAssertFalse(installer.addsApp)
        installer.addsApp = true
        maker.failure = AppletError("No room.")
        let kept = try await installer.install()
        XCTAssertNotNil(kept, "Without its app, Applet opens it")
        XCTAssertEqual(library.entries.count, 3, "It is installed even so")
        XCTAssertEqual(library.error, "“Chess” is installed, but couldn’t be added to Applications. No room.")
    }

    func testAnAppThePersonDeletedIsNotMadeAgain() async throws {
        let entry = try write(NoodletManifest(title: "Chess")), apps = InstalledApps(library: library, maker: maker)
        _ = try await apps.add(entry)
        maker.apps = [:]
        await apps.sync()
        XCTAssertEqual(maker.made, 1)
        XCTAssertEqual(library.installed, [])
    }

    func testTheAppGoesWithItsNoodlet() async throws {
        let entry = try write(NoodletManifest(title: "Chess")), apps = InstalledApps(library: library, maker: maker)
        _ = try await apps.add(entry)
        try FileManager.default.removeItem(at: entry.package.url)
        await apps.sync()
        XCTAssertTrue(maker.apps.isEmpty)
        XCTAssertEqual(NoodletApps.made(in: library.root), [:])
    }

    func testAnAppsIconComesInEverySize() throws {
        let data = try XCTUnwrap(NoodletIcon.file(NoodletManifest(title: "Chess"), package: nil))
        let file = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let widths = (0..<CGImageSourceGetCount(file)).compactMap { CGImageSourceCreateImageAtIndex(file, $0, nil)?.width }
        XCTAssertEqual(Set(widths), [16, 32, 128, 256, 512, 1024])
    }
}
