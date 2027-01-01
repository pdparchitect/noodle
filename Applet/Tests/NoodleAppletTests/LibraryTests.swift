// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import AppletCore
import Combine
import NoodleSettingsUI
import NoodletRuntime
import SwiftUI
import XCTest

@testable import NoodleApplet

extension WebRunner {
  /// A noodlet's page without a session, whose data goes to `dataRoot`. `answer` stands in for its session.
  convenience init(
    package: NoodletPackage, dataRoot: URL, log: AppletLog, size: CGSize, storeID: UUID, foreground: Bool = false,
    rememberFrame: Bool = true, testClock: Bool = false, isViewer: Bool = false, secrets: AppletSecrets = AppletSecrets(storage: MemorySecrets()),
    answer: ((String, [String: Any]) async throws -> Any)? = nil
  ) {
    let bridge = NoodletBridge(
      store: AppletDataStore(dataRoot: dataRoot, account: AppletSecrets.account(package, dataRoot: dataRoot), secrets: secrets),
      log: { log.append($0, $1) })
    bridge.host = answer
    self.init(NoodletPageSetup(
      package: package, bridge: bridge, size: size, websiteData: dataRoot, foreground: foreground, testClock: testClock,
      scripts: bridge.recordingScripts(testClock: testClock), log: log, isViewer: isViewer, remembersPlace: rememberFrame), storeID: storeID)
    revealRoot = dataRoot
  }
}

/// A test library whose bots keep their work under `root/Bots`, and the Hub's under `root/Hub Bots`.
@MainActor func botLibrary(root: URL, defaults: UserDefaults, secrets: AppletSecrets = AppletSecrets(storage: MemorySecrets())) -> AppletLibrary {
    AppletLibrary(root: root, defaults: defaults, installExamples: false, watchChanges: false,
                  botFolders: [BotFolder(url: root.appendingPathComponent("Bots"), isHub: false),
                               BotFolder(url: root.appendingPathComponent("Hub Bots"), isHub: true)],
                  secrets: secrets)
}

/// Writes a noodlet into a bot's workspace in a `botLibrary`, as the bot would, and returns its path.
func botNoodlet(_ files: [String: Data], named name: String, owner: String, root: URL, hub: Bool = false) throws -> String {
    try NoodletPackage.install(files, to: root.appendingPathComponent(
        "\(hub ? "Hub Bots" : "Bots")/\(owner)/workspace/\(name).\(AppletBuildIdentity.current.fileExtension)")).url.path
}

/// The files of a small HTML noodlet.
func htmlNoodlet(_ title: String) throws -> [String: Data] {
    ["noodlet.json": try JSONEncoder().encode(NoodletManifest(title: title)), "index.html": Data("<h1>\(title)</h1>".utf8)]
}

final class LibraryTests: XCTestCase {
    /// The watch reads every listed package. On the main thread that took a tenth of a second each
    /// time, and recordings, which capture there, froze for three frames each time.
    @MainActor func testTheWatchReadsNoodletsOffTheMainThread() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults)
        let package = try NoodletPackage(url: URL(fileURLWithPath:
            try botNoodlet(try htmlNoodlet("Late"), named: "Late", owner: "bot", root: root)))
        try library.know(package)
        let found = await Task.detached {
            XCTAssertFalse(Thread.isMainThread)
            return AppletLibrary.discover(in: [], known: [package.url], thumbnails: root)
        }.value
        XCTAssertEqual(found.entries.values.map(\.title), ["Late"])
        library.remember(package)
        await library.refresh()
        XCTAssertTrue(library.entries.contains { $0.title == "Late" })
    }

    /// Walking every place and bot workspace every two seconds kept Applet at a quarter of a core
    /// while nothing changed, so the watch walks again only once something has.
    @MainActor func testTheWatchDoesNotWalkAgainWhileNothingChanged() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults)
        final class Count: @unchecked Sendable { var walks = 0 }
        let count = Count(), walk = library.walk
        library.walk = { count.walks += 1; return walk($0, $1, $2) }

        await library.refreshIfChanged()
        await library.refreshIfChanged()

        XCTAssertEqual(count.walks, 0)
    }

    /// A change in a folder the library reads brings what changed in at the next tick.
    @MainActor func testTheWatchReadsAgainOnceAFolderChanged() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults)
        _ = try NoodletPackage.install(try htmlNoodlet("Late"), to: library.documents.appendingPathComponent(
            "Late.\(AppletBuildIdentity.current.fileExtension)"))

        library.foldersChanged()
        await library.refreshIfChanged()

        XCTAssertTrue(library.entries.contains { $0.title == "Late" })
    }

    /// Walking every bot's workspace for noodlets kept Applet busy for as long as any bot worked.
    /// The library lists what was opened with a window instead, and never looks in bots' folders.
    @MainActor func testBotNoodletsAreListedOnceOpenedWithAWindowAndNotBefore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults)
        final class Known: @unchecked Sendable { var lists: [[URL]] = [] }
        let known = Known(), walk = library.walk
        library.walk = { known.lists.append($1); return walk($0, $1, $2) }
        let package = try NoodletPackage(url: URL(fileURLWithPath:
            try botNoodlet(htmlNoodlet("Counter"), named: "Counter", owner: "kai", root: root)))

        library.scan()
        XCTAssertTrue(library.entries.isEmpty, "Made but never opened")

        try library.know(package)
        library.scan()
        XCTAssertTrue(library.entries.isEmpty, "Built, validated or opened without a window")

        library.remember(package)
        XCTAssertEqual(library.entries.map(\.id), [package.key])
        library.scan()
        XCTAssertEqual(library.entries.map(\.id), [package.key])
        XCTAssertEqual(botLibrary(root: root, defaults: defaults).entries.map(\.id), [package.key], "Kept across launches")
        XCTAssertFalse(known.lists.flatMap { $0 }.contains { $0.path.hasSuffix("/workspace") }, "No bot folder is read")
    }

    /// A noodlet in a hidden folder, as bots keep throwaway ones in `.tmp`, is never listed.
    @MainActor func testNoodletsInHiddenFoldersAreNotListedThoughOpened() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults)
        let package = try NoodletPackage.install(try htmlNoodlet("Sheet"), to: root.appendingPathComponent(
            "Bots/kai/workspace/.tmp/Sheet.\(AppletBuildIdentity.current.fileExtension)"))

        library.remember(package)
        library.scan()

        XCTAssertTrue(library.entries.isEmpty)
    }

    /// Remove from Library leaves the package where it is and forgets what it saved; opening it
    /// with a window lists it again. Applet's own folder is the library, so nothing there can leave it.
    @MainActor func testRemovingFromTheLibraryKeepsThePackageAndForgetsItsData() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults)
        let package = try NoodletPackage(url: URL(fileURLWithPath:
            try botNoodlet(htmlNoodlet("Counter"), named: "Counter", owner: "kai", root: root)))
        library.remember(package)
        library.pin(package.key)
        let data = root.appendingPathComponent("Data/\(package.key)")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let secrets = AppletSecrets(storage: MemorySecrets())
        XCTAssertTrue(library.canRemove(package))

        try await library.remove(package, secrets: secrets)

        XCTAssertTrue(FileManager.default.fileExists(atPath: package.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: data.path))
        XCTAssertTrue(library.entries.isEmpty)
        XCTAssertTrue(library.pinned.isEmpty)
        library.scan()
        XCTAssertTrue(library.entries.isEmpty)
        library.remember(package)
        XCTAssertEqual(library.entries.map(\.id), [package.key])

        let own = try NoodletPackage.install(try htmlNoodlet("Mine"), to: library.documents.appendingPathComponent(
            "Mine.\(AppletBuildIdentity.current.fileExtension)"))
        XCTAssertFalse(library.canRemove(own))
    }

    @MainActor func testNoodletsBotsKeepInTheirFoldersAreFoundWhereTheyAre() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = botLibrary(root: root, defaults: defaults)
        let own = try botNoodlet(htmlNoodlet("Counter"), named: "Counter", owner: "kai", root: root)
        let hubs = try botNoodlet(htmlNoodlet("Board"), named: "Board", owner: "ada", root: root, hub: true)
        for path in [own, hubs] { library.remember(try NoodletPackage(url: URL(fileURLWithPath: path))) }
        library.scan()
        XCTAssertEqual(Set(library.entries.map(\.package.url.path)), [own, hubs])
        XCTAssertEqual(library.hub, [try NoodletPackage(url: URL(fileURLWithPath: hubs)).key])
        XCTAssertEqual(library.owner(of: URL(fileURLWithPath: own)), "kai")
        XCTAssertEqual(library.owner(of: URL(fileURLWithPath: hubs)), "ada")
        XCTAssertNil(library.owner(of: library.documents.appendingPathComponent("Mine.noodlet")))
    }

    /// Noodle Hub names each bot's owner in its agent.json; the bot's noodlets are listed under them.
    @MainActor func testHubNoodletsAreListedUnderTheirBotsOwner() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = botLibrary(root: root, defaults: defaults)
        let (ada, kai) = (UUID(), UUID())
        func own(_ bot: String, by id: UUID, named name: String) throws {
            try Data(#"{"displayName":"Bot","owner":{"id":"\#(id.uuidString)","name":"\#(name)"}}"#.utf8)
                .write(to: root.appendingPathComponent("Hub Bots/\(bot)/agent.json"))
        }
        let board = try NoodletPackage(url: URL(fileURLWithPath: try botNoodlet(htmlNoodlet("Board"), named: "Board", owner: "alfred", root: root, hub: true)))
        let chess = try NoodletPackage(url: URL(fileURLWithPath: try botNoodlet(htmlNoodlet("Chess"), named: "Chess", owner: "jeeves", root: root, hub: true)))
        let loose = try NoodletPackage(url: URL(fileURLWithPath: try botNoodlet(htmlNoodlet("Loose"), named: "Loose", owner: "nobody", root: root, hub: true)))
        _ = try botNoodlet(htmlNoodlet("Counter"), named: "Counter", owner: "local", root: root)
        try own("alfred", by: ada, named: "Ada")
        try own("jeeves", by: kai, named: "Kai")
        for package in [board, chess, loose] { library.remember(package) }
        library.scan()
        XCTAssertEqual(library.hubPeople, [HubPerson(id: ada, name: "Ada"), HubPerson(id: kai, name: "Kai")])
        XCTAssertEqual(library.hubOwners[board.key], HubPerson(id: ada, name: "Ada"))
        XCTAssertEqual(library.hubOwners[chess.key], HubPerson(id: kai, name: "Kai"))
        XCTAssertNil(library.hubOwners[loose.key], "A bot whose file names nobody has no owner.")

        try own("alfred", by: ada, named: "Ada Lovelace")
        library.scan()
        XCTAssertEqual(library.hubPeople.first, HubPerson(id: ada, name: "Ada Lovelace"))

        library.hide(chess.key)
        XCTAssertEqual(library.hubPeople.map(\.id), [ada], "Someone whose noodlets are all hidden is listed.")
    }

    @MainActor func testIdleScansDoNotRedrawButManifestAndPreviewChangesDo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = AppletLibrary(root: root, defaults: defaults, installExamples: false, watchChanges: false)
        let package = try NoodletPackage.install([
            "noodlet.json": Data(#"{"version":1,"title":"Original","runtime":"html","entry":"index.html"}"#.utf8),
            "index.html": Data("<title>Test</title>".utf8),
        ], to: library.documents.appendingPathComponent("Test.noodlet"))
        library.scan()
        var updates = 0
        let subscription = library.$entries.dropFirst().sink { _ in updates += 1 }
        defer { subscription.cancel() }
        for _ in 0..<3 { library.scan() }
        XCTAssertEqual(updates, 0)
        try Data(#"{"version":1,"title":"Updated","runtime":"html","entry":"index.html"}"#.utf8)
            .write(to: package.url.appendingPathComponent("noodlet.json"), options: .atomic)
        library.scan()
        XCTAssertEqual(library.entries.first?.title, "Updated")
        XCTAssertEqual(updates, 1)
        let preview = package.url.appendingPathComponent("preview.png")
        try Data([1, 2, 3]).write(to: preview)
        library.scan()
        XCTAssertEqual(updates, 2)
        let thumbnails = root.appendingPathComponent("Thumbnails")
        try FileManager.default.createDirectory(at: thumbnails, withIntermediateDirectories: true)
        try Data([4, 5]).write(to: thumbnails.appendingPathComponent("\(package.key).png"))
        library.scan()
        XCTAssertEqual(updates, 3)
        library.scan()
        XCTAssertEqual(updates, 3)
    }

    @MainActor func testOpenedPackagesPersistWithoutDuplicatesAndDisappearWhenDeleted() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AppletLibraryTest-" + UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let package = try NoodletPackage.install(
            [
                "noodlet.json": Data(
                    #"{"version":1,"title":"Opened creation","runtime":"html","entry":"index.html"}"#
                        .utf8),
                "index.html": Data("<title>Test</title>".utf8),
            ], to: root.appendingPathComponent("External/Test.noodlet"))
        var library: AppletLibrary? = AppletLibrary(
            root: root.appendingPathComponent("Library"), defaults: defaults,
            installExamples: false, watchChanges: false)
        XCTAssertTrue(library!.entries.isEmpty)
        try library!.grant(package.url)
        try library!.grant(package.url)
        let alias = root.appendingPathComponent("Alias.noodlet")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: package.url)
        try library!.grant(alias)
        XCTAssertEqual(library!.entries.map(\.id), [package.key])
        XCTAssertEqual((defaults.array(forKey: "libraryBookmarks") as? [Data])?.count, 1)
        library!.remember(package)
        let linkID = try library!.linkID(for: package)
        library!.pin(package.key)
        library = nil
        library = AppletLibrary(
            root: root.appendingPathComponent("Library"), defaults: defaults,
            installExamples: false, watchChanges: false)
        XCTAssertEqual(library!.entries.map(\.id), [package.key])
        let moved = root.appendingPathComponent("External/Moved.noodlet")
        try FileManager.default.moveItem(at: package.url, to: moved)
        XCTAssertEqual(try library!.package(for: linkID).url.path, moved.resolvingSymlinksInPath().path)
        XCTAssertEqual(try library!.linkID(for: NoodletPackage(url: moved)), linkID)
        try FileManager.default.removeItem(at: moved)
        library!.scan()
        XCTAssertTrue(library!.entries.isEmpty)
        XCTAssertTrue(library!.recent.isEmpty)
        XCTAssertTrue(library!.pinned.isEmpty)
        XCTAssertEqual((defaults.array(forKey: "libraryBookmarks") as? [Data])?.count, 0)
        library = nil
    }

    @MainActor func testDamagedBookmarkDoesNotHideOtherOpenedPackages() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AppletLibraryTest-" + UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let package = try NoodletPackage.install(
            [
                "noodlet.json": Data(
                    #"{"version":1,"title":"Valid creation","runtime":"html","entry":"index.html"}"#
                        .utf8),
                "index.html": Data("<title>Test</title>".utf8),
            ], to: root.appendingPathComponent("External/Test.noodlet"))
        let bookmark = try package.url.bookmarkData(
            options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set([Data("broken".utf8), bookmark], forKey: "libraryBookmarks")
        let library = AppletLibrary(
            root: root.appendingPathComponent("Library"), defaults: defaults,
            installExamples: false, watchChanges: false)
        XCTAssertEqual(library.entries.map(\.id), [package.key])
        XCTAssertEqual((defaults.array(forKey: "libraryBookmarks") as? [Data])?.count, 1)
    }

    /// A hidden noodlet stays in the library but leaves the menu bar, and stays hidden after a relaunch.
    @MainActor func testHiddenNoodletsLeaveTheMenuUntilShownAgain() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = AppletLibrary(root: root, defaults: defaults, installExamples: false, watchChanges: false)
        var packages: [NoodletPackage] = []
        for name in ["Kept", "Secret", "Pinned secret"] {
            packages.append(try NoodletPackage.install([
                "noodlet.json": Data(#"{"version":1,"title":"\#(name)","runtime":"html","entry":"index.html"}"#.utf8),
                "index.html": Data("<title>Test</title>".utf8),
            ], to: library.documents.appendingPathComponent("\(name).noodlet")))
        }
        for package in packages { library.remember(package) }
        library.pin(packages[2].key)
        library.hide(packages[1].key)
        library.hide(packages[2].key)

        for current in [library, AppletLibrary(root: root, defaults: defaults, installExamples: false, watchChanges: false)] {
            current.scan()
            XCTAssertEqual(current.entries.count, 3, "Hiding removed a noodlet from the library.")
            XCTAssertEqual(Set(current.hidden), [packages[1].key, packages[2].key])
            XCTAssertEqual(current.menuPinned.map(\.id), [])
            XCTAssertEqual(current.menuRecent.map(\.id), [packages[0].key])
        }
        library.hide(packages[2].key)
        XCTAssertEqual(library.menuPinned.map(\.id), [packages[2].key], "Showing it again lost its pin.")
        XCTAssertEqual(library.hidden, [packages[1].key])
    }

    /// Moving a noodlet to the Trash also deletes what it saved, its secrets, permissions and thumbnail.
    @MainActor private func threeNoodlets() throws -> (library: AppletLibrary, packages: [NoodletPackage], defaults: UserDefaults) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let library = AppletLibrary(root: root, defaults: defaults, installExamples: false, watchChanges: false)
        let packages = try ["A", "B", "C"].enumerated().map { index, name in
            let package = try NoodletPackage.install([
                "noodlet.json": Data(#"{"version":1,"title":"\#(name)","runtime":"html","entry":"index.html"}"#.utf8),
                "index.html": Data("<title>Test</title>".utf8), "art/one.svg": Data("<svg/>".utf8),
            ], to: library.documents.appendingPathComponent("\(name).noodlet"))
            for file in try package.names() { try date(package.url.appendingPathComponent(file), 1000 + Double(index)) }
            return package
        }
        library.scan()
        return (library, packages, defaults)
    }
    private func date(_ file: URL, _ seconds: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: file.path)
    }

    @MainActor func testTheNewestNoodletsComeFirst() throws {
        let (library, packages, _) = try threeNoodlets()
        XCTAssertEqual(library.newest.map(\.title), ["C", "B", "A"])
        try date(packages[0].url.appendingPathComponent("art/one.svg"), 2000)
        library.scan()
        XCTAssertEqual(library.newest.map(\.title), ["A", "C", "B"], "Any of its files counts")
        library.remember(packages[1])
        XCTAssertEqual(library.newest.map(\.title), ["A", "C", "B"], "Opening one is not a change to it")
    }

    @MainActor func testPinnedNoodletsKeepTheOrderTheyAreDraggedInto() throws {
        let (library, packages, defaults) = try threeNoodlets(), keys = packages.map(\.key)
        for key in keys { library.pin(key) }
        library.movePin(keys[0], to: keys[2])
        XCTAssertEqual(library.menuPinned.map(\.title), ["B", "C", "A"])
        library.movePin(keys[2], to: keys[1])
        XCTAssertEqual(library.menuPinned.map(\.title), ["C", "B", "A"])
        library.movePin("gone", to: keys[1])
        library.movePin(keys[1], to: "gone")
        XCTAssertEqual(defaults.stringArray(forKey: "pinned"), [keys[2], keys[1], keys[0]])
    }

    /// Noodle's Library is its person's: what Noodle Hub's bots made for its people, and what is hidden, stay out.
    @MainActor func testNoodleIsGivenOnlyItsPersonsOwnNoodlets() async throws {
        let (library, packages, defaults) = try threeNoodlets(), runtime = AppletRuntime(library: library, defaults: defaults)
        library.markHub(packages[1].key)
        library.hide(packages[2].key)
        let mine = await runtime.handle(AppletRequest(.list), identity: AppletBuildIdentity.current.noodleID)
        XCTAssertEqual(mine.items?.map(\.title), ["A"])
        let hubs = await runtime.handle(AppletRequest(.list), identity: AppletBuildIdentity.current.hubID)
        XCTAssertEqual(hubs.items?.map(\.title), ["A", "B", "C"])
    }

    /// A noodlet its bot presented is there to find before anyone opens it; one a bot only tried is not.
    @MainActor func testWhatABotPresentedIsListedBeforeItIsOpened() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = botLibrary(root: root, defaults: defaults)
        let packages = try ["Tried", "Shown"].map {
            try NoodletPackage(url: URL(fileURLWithPath: botNoodlet(htmlNoodlet($0), named: $0, owner: "kai", root: root)))
        }
        for package in packages { try library.know(package) }
        let thumbnails = library.root.appendingPathComponent("Thumbnails")
        try FileManager.default.createDirectory(at: thumbnails, withIntermediateDirectories: true)
        try Data("png".utf8).write(to: thumbnails.appendingPathComponent("\(packages[1].key).png"))
        library.scan()
        XCTAssertEqual(library.entries.map(\.title), ["Shown"])
        XCTAssertTrue(library.recent.isEmpty, "Nobody opened it")
    }

    @MainActor func testDraggingACardMovesItWithoutOpeningIt() throws {
        let (library, packages, _) = try threeNoodlets(), keys = packages.map(\.key)
        for key in keys { library.pin(key) }
        var opened: [String] = []
        struct Host: View {
            @ObservedObject var library: AppletLibrary
            let open: (String) -> Void
            var body: some View {
                NoodletGrid(entries: library.menuPinned, move: { library.movePin($0, to: $1) }) { entry in
                    Button { open(entry.title) } label: { Color.gray.frame(height: 200) }.buttonStyle(.plain)
                }.frame(width: 696, height: 200)
            }
        }
        // A window that isn't key keeps the click for itself.
        final class KeyWindow: NSWindow { override var isKeyWindow: Bool { true }; override var canBecomeKey: Bool { true } }
        final class FirstMouse<Content: View>: NSHostingView<Content> { override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } }
        let window = KeyWindow(contentRect: NSRect(x: -9000, y: -9000, width: 696, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = FirstMouse(rootView: Host(library: library) { opened.append($0) })
        window.alphaValue = 0
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        defer { window.close() }
        func send(_ type: NSEvent.EventType, _ x: CGFloat) throws {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 100), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        try send(.leftMouseDown, 110)
        try send(.leftMouseUp, 110)
        XCTAssertEqual(opened, ["A"], "A click still opens it")
        try send(.leftMouseDown, 110)
        for x in stride(from: CGFloat(130), through: 590, by: 20) { try send(.leftMouseDragged, x) }
        try send(.leftMouseUp, 590)
        XCTAssertEqual(library.menuPinned.map(\.title), ["B", "C", "A"])
        XCTAssertEqual(opened, ["A"], "Dragging opens nothing")
    }

    /// Only categories holding a visible noodlet are listed, in the fixed category order.
    @MainActor func testCategoriesListOnlyThoseWithVisibleNoodlets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = AppletLibrary(root: root, defaults: defaults, installExamples: false, watchChanges: false)
        var packages: [NoodletPackage] = []
        for (name, category) in [("Chess", "games"), ("Notes", "writing"), ("Todo", "productivity"), ("Plain", nil)] {
            let field = category.map { #","category":"\#($0)""# } ?? ""
            packages.append(try NoodletPackage.install([
                "noodlet.json": Data(#"{"version":1,"title":"\#(name)","runtime":"html","entry":"index.html"\#(field)}"#.utf8),
                "index.html": Data("<title>Test</title>".utf8),
            ], to: library.documents.appendingPathComponent("\(name).noodlet")))
        }
        for package in packages { library.remember(package) }
        library.scan()
        XCTAssertEqual(library.categories(in: .personal), ["games", "productivity", "writing"])

        // A sidebar with only categories needs a way to reach every visible applet.
        let groups = library.categoryGroups(in: .personal)
        XCTAssertEqual(groups.map(\.id), ["games", "productivity", "writing", "other"])
        XCTAssertEqual(groups.last?.entries.map(\.title), ["Plain"])

        library.hide(packages[1].key)
        XCTAssertEqual(library.categories(in: .personal), ["games", "productivity"], "A category holding only hidden noodlets is listed.")

        for package in [packages[0], packages[2]] { library.hide(package.key) }
        XCTAssertEqual(library.categories(in: .personal), [])
        XCTAssertEqual(library.categoryGroups(in: .personal).map(\.id), ["other"])
        library.hide(packages[3].key)
        XCTAssertTrue(library.categoryGroups(in: .personal).isEmpty)
    }

    /// Each space lists the categories of its own noodlets: this Mac's, or those Noodle Hub's bots made.
    @MainActor func testEachSpaceListsTheCategoriesOfItsNoodlets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = botLibrary(root: root, defaults: defaults)
        func noodlet(_ title: String, _ category: String) -> [String: Data] {
            ["noodlet.json": Data(#"{"version":1,"title":"\#(title)","runtime":"html","entry":"index.html","category":"\#(category)"}"#.utf8),
             "index.html": Data("<title>Test</title>".utf8)]
        }
        let chess = try botNoodlet(noodlet("Chess", "games"), named: "Chess", owner: "local", root: root)
        library.remember(try NoodletPackage(url: URL(fileURLWithPath: chess)))
        XCTAssertFalse(library.hasHub)
        let notes = try botNoodlet(noodlet("Notes", "writing"), named: "Notes", owner: "alfred", root: root, hub: true)
        library.remember(try NoodletPackage(url: URL(fileURLWithPath: notes)))
        XCTAssertTrue(library.hasHub)
        XCTAssertEqual(library.categories(in: .personal), ["games"])
        XCTAssertEqual(library.categories(in: .hub), ["writing"])
        let puzzle = try botNoodlet(noodlet("Puzzle", "games"), named: "Puzzle", owner: "local", root: root)
        let cards = try botNoodlet(noodlet("Cards", "games"), named: "Cards", owner: "alfred", root: root, hub: true)
        for path in [puzzle, cards] { library.remember(try NoodletPackage(url: URL(fileURLWithPath: path))) }
        XCTAssertEqual(library.categoryGroups(in: .personal).map { $0.entries.map(\.title) }, [["Chess", "Puzzle"]])
        library.hide(try NoodletPackage(url: URL(fileURLWithPath: chess)).key)
        XCTAssertEqual(library.categoryGroups(in: .personal).map { $0.entries.map(\.title) }, [["Puzzle"]])
    }

    @MainActor func testTrashingANoodletRemovesItAndEverythingItKept() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = AppletLibrary(root: root, defaults: defaults, installExamples: false, watchChanges: false)
        var packages: [NoodletPackage] = []
        for name in ["Kept", "Trashed"] {
            packages.append(try NoodletPackage.install([
                "noodlet.json": Data(#"{"version":1,"title":"\#(name)","runtime":"html","entry":"index.html"}"#.utf8),
                "index.html": Data("<title>Test</title>".utf8),
            ], to: library.documents.appendingPathComponent("\(name).noodlet")))
        }
        let secrets = AppletSecrets(storage: MemorySecrets())
        for package in packages {
            library.remember(package)
            library.pin(package.key)
            defaults.set(["network"], forKey: "permissions.\(package.key)")
            _ = try secrets.perform("set", name: "token", value: "x", account: "\(package.key).user")
            _ = try secrets.perform("set", name: "token", value: "x", account: "\(package.key).test")
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Data/\(package.key)/User"), withIntermediateDirectories: true)
            let thumbnails = root.appendingPathComponent("Thumbnails")
            try FileManager.default.createDirectory(at: thumbnails, withIntermediateDirectories: true)
            try Data([1]).write(to: thumbnails.appendingPathComponent("\(package.key).png"))
            try Data([1]).write(to: library.clip(of: package.key))
        }
        var trashed: [URL] = []
        try await library.trash(packages[1], secrets: secrets) {
            trashed.append($0)
            try FileManager.default.removeItem(at: $0)
        }

        let (kept, gone) = (packages[0].key, packages[1].key)
        XCTAssertEqual(trashed, [packages[1].url])
        XCTAssertEqual(library.entries.map(\.id), [kept])
        XCTAssertEqual(library.recent, [kept])
        XCTAssertEqual(library.pinned, [kept])
        XCTAssertEqual(Set(AppletPermissions.grants(defaults: defaults).keys), [kept])
        XCTAssertEqual(Set(secrets.names().keys), ["\(kept).user", "\(kept).test"])
        XCTAssertEqual(Set(AppletStorage.sizes(root: root).keys), [kept])
        for path in ["Data/\(gone)", "Thumbnails/\(gone).png", "Thumbnails/\(gone).mp4"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path), path)
        }
        for path in ["Data/\(kept)", "Thumbnails/\(kept).png", "Thumbnails/\(kept).mp4"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path), path)
        }
    }

    /// When the package cannot be moved to the Trash, nothing it kept is deleted.
    @MainActor func testAFailedTrashKeepsTheNoodletsData() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = AppletLibrary(root: root, defaults: defaults, installExamples: false, watchChanges: false)
        let package = try NoodletPackage.install([
            "noodlet.json": Data(#"{"version":1,"title":"Stuck","runtime":"html","entry":"index.html"}"#.utf8),
            "index.html": Data("<title>Test</title>".utf8),
        ], to: library.documents.appendingPathComponent("Stuck.noodlet"))
        let secrets = AppletSecrets(storage: MemorySecrets())
        _ = try secrets.perform("set", name: "token", value: "x", account: "\(package.key).user")
        defaults.set(["network"], forKey: "permissions.\(package.key)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Data/\(package.key)/User"), withIntermediateDirectories: true)
        library.scan()

        do {
            try await library.trash(package, secrets: secrets) { _ in throw CocoaError(.fileWriteNoPermission) }
            XCTFail("The failed move was not reported.")
        } catch {}
        XCTAssertEqual(library.entries.map(\.id), [package.key])
        XCTAssertEqual(Array(secrets.names().keys), ["\(package.key).user"])
        XCTAssertEqual(Array(AppletPermissions.grants(defaults: defaults).keys), [package.key])
        XCTAssertEqual(Array(AppletStorage.sizes(root: root).keys), [package.key])
    }

    /// Data left by a noodlet that was deleted or moved outside Applet goes at launch, found and
    /// deleted off the main thread; listed and running noodlets keep theirs.
    @MainActor func testLaunchRemovesDataOfNoodletsNoLongerListed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults)
        let package = try NoodletPackage(url: URL(fileURLWithPath:
            try botNoodlet(htmlNoodlet("Kept"), named: "Kept", owner: "kai", root: root)))
        // Known without being listed, as a noodlet a bot has opened only without a window.
        try library.know(package)
        let kept = package.key
        for key in [kept, "busy", "gone"] {
            let folder = root.appendingPathComponent("Data/\(key)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1]).write(to: folder.appendingPathComponent("file"))
            defaults.set(UUID().uuidString, forKey: "store.\(key).user")
        }
        let walk = library.walk
        library.walk = { XCTAssertFalse(Thread.isMainThread); return walk($0, $1, $2) }

        await library.removeOrphanedData { ["busy"] }

        XCTAssertEqual(Set(AppletStorage.sizes(root: root).keys), [kept, "busy"])
        XCTAssertEqual(Set(AppletStorage.stores(defaults: defaults).keys), [kept, "busy"])
    }

    /// What a noodlet on a disconnected drive saved waits for it, whenever the library tidies up.
    @MainActor func testDataOfNoodletsOnADisconnectedDriveStays() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let path = "/Volumes/\(UUID().uuidString)/Moss.noodlet", key = NoodletPackage.digest(Data(path.utf8)), id = UUID()
        for key in [key, "gone"] {
            let folder = root.appendingPathComponent("Data/\(key)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1]).write(to: folder.appendingPathComponent("file"))
        }
        try JSONSerialization.data(withJSONObject: [["id": id.uuidString, "path": path, "bookmark": ""]])
            .write(to: root.appendingPathComponent("NoodletLinks.json"))
        let library = botLibrary(root: root, defaults: defaults)

        for _ in 1...2 { await library.removeOrphanedData { [] } }

        XCTAssertEqual(Array(AppletStorage.sizes(root: root).keys), [key])
        XCTAssertTrue(library.knows(id), "Nor does its own app go")
    }

    /// What a bot's test runs saved goes at launch, unless a person has opened the noodlet; nothing else does.
    @MainActor func testLaunchRemovesTestDataOfNoodletsNobodyOpened() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults)
        var keys: [String: String] = [:]
        for name in ["Tested", "Used", "Opened", "Busy"] {
            let package = try NoodletPackage(url: URL(fileURLWithPath:
                try botNoodlet(htmlNoodlet(name), named: name, owner: "kai", root: root)))
            try library.know(package)
            if name == "Opened" { library.remember(package) }
            keys[name] = package.key
            for scope in name == "Tested" ? ["Testing"] : ["Testing", "User"] {
                for folder in ["Data", "Caches"] {
                    let folder = root.appendingPathComponent("\(folder)/\(package.key)/\(scope)")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try Data([1]).write(to: folder.appendingPathComponent("file"))
                }
            }
            for scope in ["test", "user"] { defaults.set(UUID().uuidString, forKey: "store.\(package.key).\(scope)") }
        }

        await library.removeTestData { [keys["Busy"]!] }

        for folder in ["Data", "Caches"] {
            let sizes = AppletStorage.sizes(in: root.appendingPathComponent(folder)).filter { $0.value > 0 }
            XCTAssertEqual(sizes, [keys["Used"]!: 1, keys["Opened"]!: 2, keys["Busy"]!: 2], folder)
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("\(folder)/\(keys["Used"]!)/User/file").path))
        }
        let stores = AppletStorage.stores(defaults: defaults).mapValues(\.count)
        XCTAssertEqual(stores, [keys["Tested"]!: 1, keys["Used"]!: 1, keys["Opened"]!: 2, keys["Busy"]!: 2])
        XCTAssertNil(defaults.string(forKey: "store.\(keys["Used"]!).test"))
    }

    /// A noodlet a bot only tested is still there, so Settings names it; one that is gone is a removed one.
    @MainActor func testSettingsNamesANoodletTheLibraryDoesNotList() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let library = botLibrary(root: root, defaults: defaults)
        let package = try NoodletPackage(url: URL(fileURLWithPath:
            try botNoodlet(htmlNoodlet("Tested"), named: "Tested", owner: "kai", root: root)))
        try library.know(package)
        await library.readUnlisted()
        XCTAssertEqual(noodletTitle(package.key, in: noodletEntries(library)), "Tested")
        XCTAssertEqual(noodletTitle("gone", in: noodletEntries(library)), "Removed Noodlet")
        XCTAssertTrue(library.entries.isEmpty, "naming it listed it")

        try FileManager.default.removeItem(at: package.url)
        await library.readUnlisted()
        XCTAssertEqual(noodletTitle(package.key, in: noodletEntries(library)), "Removed Noodlet")
    }

    /// A folder of noodlets that cannot be read may hold some, so nothing is deleted.
    @MainActor func testOrphanedDataStaysWhenTheLibraryCannotLookEverywhere() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "AppletLibraryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let folder = root.appendingPathComponent("Noodlets")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let library = botLibrary(root: root, defaults: defaults)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Data/hidden"), withIntermediateDirectories: true)
        try Data([1]).write(to: root.appendingPathComponent("Data/hidden/file"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)

        await library.removeOrphanedData { [] }

        XCTAssertEqual(Array(AppletStorage.sizes(root: root).keys), ["hidden"])
    }
}
