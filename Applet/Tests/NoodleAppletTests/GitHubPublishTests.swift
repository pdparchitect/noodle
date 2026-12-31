// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import XCTest

@testable import NoodleApplet

/// Publishing a noodlet to GitHub: what goes, what never does, and what happens when either side has changed.
@MainActor final class GitHubPublishTests: XCTestCase {
    private var root: URL!, defaults: UserDefaults!, suite = "", library: AppletLibrary!, github: StandInRepo!, publisher: NoodletPublisher!, package: NoodletPackage!, opened: [URL] = []
    private let key = "ghp_" + String(repeating: "a1B2", count: 9)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "GitHubPublishTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
        library = botLibrary(root: root, defaults: defaults)
        github = StandInRepo()
        let keychain = MemorySecrets()
        try keychain.save(["login": "mossy-games", "token": "old", "refresh": "r1", "expires": "0"], account: "github")
        let account = GitHubAccount(storage: keychain, send: github.send, pause: { _ in })
        await account.reading?.value
        publisher = NoodletPublisher(library: library, github: account, pause: { _ in }, open: { [unowned self] in opened.append($0) })
        package = try NoodletPackage.install([
            "noodlet.json": Data(#"{"version":1,"title":"Mossy *Path*","runtime":"html","entry":"index.html","summary":"Hop home.","extra":7}"#.utf8),
            "index.html": Data("<p>One".utf8), "art/moss.svg": Data("<svg/>".utf8),
        ], to: library.documents.appendingPathComponent("Mossy.\(AppletBuildIdentity.current.fileExtension)"))
        try Data("SECRET=1".utf8).write(to: package.url.appendingPathComponent(".env"))
        library.scan()
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    private func review(file: StaticString = #filePath, line: UInt = #line) async throws -> NoodletPublisher.Review {
        publisher.ask(try XCTUnwrap(library.entries.first))
        await publisher.work?.value
        guard case .ready(let review) = publisher.state else { XCTFail("\(publisher.state)", file: file, line: line); throw CancellationError() }
        return review
    }
    private func publish(note: String = "", picture: Bool = false, clip: Bool = false, post: Bool = false) async {
        publisher.publish(name: "mossy-path", note: note, picture: picture, clip: clip, post: post)
        await publisher.work?.value
    }
    /// A Hub's noodlets belong to the people who use it, so no menu offers to publish them.
    func testAHubsNoodletIsNotOfferedForPublishing() throws {
        XCTAssertNotNil(publisher.items(for: try XCTUnwrap(library.entries.first)))
        let path = try botNoodlet(htmlNoodlet("Board"), named: "Board", owner: "ada", root: root, hub: true)
        let board = try NoodletPackage(url: URL(fileURLWithPath: path))
        library.remember(board)
        XCTAssertNil(publisher.items(for: try XCTUnwrap(library.entries.first { $0.id == board.key })))
    }

    /// Marks the noodlet private in its manifest, as its bot does.
    private func markPrivate() throws {
        let file = package.url.appendingPathComponent("noodlet.json")
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        manifest["private"] = true
        try JSONSerialization.data(withJSONObject: manifest).write(to: file)
    }

    /// Its menu still offers it, and choosing it says why not, before anything is asked of GitHub.
    func testAPrivateNoodletIsRefusedWhenPublishingIsChosen() async throws {
        try markPrivate()
        library.scan()
        try XCTUnwrap(publisher.items(for: XCTUnwrap(library.entries.first))).publish()
        await publisher.work?.value
        guard case .refused("It’s marked as private.") = publisher.state else { return XCTFail("\(publisher.state)") }
        XCTAssertEqual(publisher.entry?.id, package.key)
        XCTAssertTrue(github.messages.isEmpty)
        await publish()
        XCTAssertTrue(github.messages.isEmpty)
    }

    func testMissingManifestStopsEvenTheFirstCheck() throws {
        let entry = try XCTUnwrap(library.entries.first)
        try FileManager.default.removeItem(at: package.url.appendingPathComponent("noodlet.json"))
        publisher.ask(entry)
        guard case .refused(let reason) = publisher.state else { return XCTFail("\(publisher.state)") }
        XCTAssertTrue(reason.contains("noodlet.json"))
        XCTAssertTrue(github.writes.isEmpty)
    }

    func testUnreadableManifestAfterReviewDoesNotCreateARepo() async throws {
        _ = try await review()
        try write("{", "noodlet.json")
        await publish()
        guard case .refused(let reason) = publisher.state else { return XCTFail("\(publisher.state)") }
        XCTAssertTrue(reason.contains("noodlet.json"))
        XCTAssertTrue(github.writes.isEmpty)
    }

    func testLosingTheManifestBeforeTheBranchMovesLeavesTheOldVersionInPlace() async throws {
        _ = try await review()
        await publish()
        try write("<p>Two", "index.html")
        _ = try await review()
        let before = github.head
        github.asked = { [unowned self] path in
            guard path.hasSuffix("/git/commits") else { return }
            do { try self.write("{", "noodlet.json") } catch { XCTFail(error.localizedDescription) }
        }
        await publish()
        guard case .refused(let reason) = publisher.state else { return XCTFail("\(publisher.state)") }
        XCTAssertTrue(reason.contains("noodlet.json"))
        XCTAssertEqual(github.head, before)
    }

    func testThePersonCanMarkOnePrivateAndBack() throws {
        func items() throws -> NoodletPublishItems { try XCTUnwrap(publisher.items(for: XCTUnwrap(library.entries.first))) }
        XCTAssertFalse(try items().isPrivate)
        try items().togglePrivate()
        XCTAssertTrue(try items().isPrivate)
        XCTAssertTrue(String(decoding: try Data(contentsOf: package.url.appendingPathComponent("noodlet.json")), as: UTF8.self).contains(#""extra" : 7"#),
                      "The rest of the manifest stays")
        try items().togglePrivate()
        XCTAssertFalse(try items().isPrivate)
    }

    /// Its bot may mark it while the person looks at what would go, before the library has seen it.
    func testANoodletMarkedPrivateDuringTheReviewStaysHere() async throws {
        _ = try await review()
        try markPrivate()
        await publish()
        guard case .refused("It’s marked as private.") = publisher.state else { return XCTFail("\(publisher.state)") }
        XCTAssertTrue(github.messages.isEmpty)
    }

    /// One published before has no changes to send and isn't offered to share, and what is on GitHub stays.
    func testAPublishedNoodletMadePrivateSendsNothingMore() async throws {
        _ = try await review()
        await publish()
        let sent = github.messages
        try markPrivate()
        try Data("<p>Two".utf8).write(to: package.url.appendingPathComponent("index.html"))
        library.scan()
        await publisher.findChanges()
        XCTAssertTrue(publisher.changed.isEmpty)
        let items = try XCTUnwrap(publisher.items(for: XCTUnwrap(library.entries.first)))
        XCTAssertNil(items.share)
        XCTAssertNil(items.installPage)
        XCTAssertNotNil(items.page)
        items.publish()
        await publisher.work?.value
        guard case .refused("It’s marked as private.") = publisher.state else { return XCTFail("\(publisher.state)") }
        XCTAssertEqual(github.messages, sent)
    }

    private var readme: String { String(decoding: github.files["README.md"] ?? Data(), as: UTF8.self) }
    /// Gives the noodlet a picture of its window, as presenting it does.
    @discardableResult private func window(_ colour: NSColor) throws -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        colour.setFill()
        NSRect(x: 0, y: 0, width: 60, height: 40).fill()
        NSGraphicsContext.current = nil
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let thumbnail = library.root.appendingPathComponent("Thumbnails/\(package.key).png")
        try FileManager.default.createDirectory(at: thumbnail.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: thumbnail)
        return data
    }
    private func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: package.url.appendingPathComponent(name)) }
    /// Changes these of its manifest's fields, as its bot does.
    private func manifest(_ changes: [String: String?]) throws {
        let url = package.url.appendingPathComponent("noodlet.json")
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for (name, value) in changes { fields[name] = value }
        try JSONSerialization.data(withJSONObject: fields).write(to: url)
    }
    private var source: NoodletSource? { try? NoodletPackage(url: package.url).manifest.source }

    func testTheFirstTimeMakesARepoOnlyOnceAgreed() async throws {
        let window = try window(.systemTeal)
        let review = try await review()
        XCTAssertNil(review.target)
        XCTAssertEqual(review.changes.map(\.file), ["README.md", "art/moss.svg", "index.html", "noodlet.json"], "Never a hidden file")
        XCTAssertEqual(review.picture, window)
        XCTAssertTrue(github.writes.isEmpty, "Only asked about so far")

        await publish(picture: true)
        guard case .published(let target) = publisher.state else { return XCTFail("\(publisher.state) \(publisher.problem ?? "")") }
        XCTAssertEqual(target.name, "mossy-games/mossy-path")
        XCTAssertEqual(Set(github.files.keys), [".github/card.png", ".github/icon.png", ".github/preview.png", "README.md", "art/moss.svg", "index.html", "noodlet.json"])
        XCTAssertEqual(github.messages, ["Initial commit", "Publish Mossy *Path*"])
        XCTAssertEqual(github.homepage, "https://get.usenoodle.app/github/mossy-games/mossy-path")
        XCTAssertEqual(github.topics, ["noodle", "noodlet", "noodle-applet", "macos"])
        let readme = String(decoding: github.files["README.md"]!, as: UTF8.self)
        XCTAssertTrue(readme.contains(">Mossy *Path*</h1>") && readme.contains("\"https://get.usenoodle.app/github/mossy-games/mossy-path\"") && readme.contains(".github/preview.png"), readme)
        let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: github.files["noodlet.json"]!) as? [String: Any])
        XCTAssertNil(sent["source"])
        XCTAssertEqual(sent["extra"] as? Int, 7, "What Applet doesn't know stays")
        XCTAssertEqual(source?.repository, "https://github.com/mossy-games/mossy-path")
        XCTAssertEqual(source?.commit, github.head)
        XCTAssertEqual(github.renewals, 1, "The spent token is renewed once")
        XCTAssertEqual(publisher.items(for: try XCTUnwrap(library.entries.first))?.title, "Publish Changes…")
        let again = try await self.review()
        XCTAssertTrue(again.changes.isEmpty, "\(again.changes)")
    }

    /// Adds files with nothing much in them, in folders of their own.
    private func add(_ names: String...) throws {
        for name in names {
            let file = package.url.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(name.utf8).write(to: file)
        }
    }
    private func going() throws -> [String] { try PublishedFile.all(in: NoodletPackage(url: package.url)).map(\.name) }

    /// Its install page waits for the files it lists, so each has to be there.
    func testEveryAssetItListsGoes() async throws {
        let manifest = package.url.appendingPathComponent("noodlet.json")
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        fields["assets"] = ["art/moss.svg"]
        try JSONSerialization.data(withJSONObject: fields).write(to: manifest)
        _ = try await review()
        fields["ignore"] = ["art/"]
        try JSONSerialization.data(withJSONObject: fields).write(to: manifest)
        publisher.ask(try XCTUnwrap(library.entries.first))
        await publisher.work?.value
        guard case .failed(let message) = publisher.state else { return XCTFail("\(publisher.state)") }
        XCTAssertTrue("\(message)".contains("art/moss.svg"), "\(message)")
    }

    func testWhatItIgnoresNeverGoes() async throws {
        try add("notes.txt", "art/moss.psd", "build/out.js")
        try write("*.psd\n/build/\n", ".gitignore")
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: package.url.appendingPathComponent("noodlet.json"))) as? [String: Any])
        fields["ignore"] = ["notes.txt"]
        try JSONSerialization.data(withJSONObject: fields).write(to: package.url.appendingPathComponent("noodlet.json"))
        let review = try await review()
        XCTAssertEqual(review.changes.map(\.file), ["README.md", "art/moss.svg", "index.html", "noodlet.json"])
        await publish()
        XCTAssertTrue(Set(github.files.keys).isDisjoint(with: ["notes.txt", "art/moss.psd", "build/out.js", ".gitignore"]), "\(github.files.keys)")
        await publisher.findChanges()
        XCTAssertTrue(publisher.changed.isEmpty, "Just published")

        // Ignored only now, one that is there already goes, and Changed says so though no other file was touched.
        try write("*.psd\n/build/\n*.svg\n", ".gitignore")
        await publisher.findChanges()
        XCTAssertEqual(publisher.changed, [package.key])
        let again = try await self.review()
        XCTAssertEqual(again.changes.map { "\($0.file) \($0.kind.rawValue)" }, ["art/moss.svg Removed"])
    }

    /// What people add on GitHub stays, but a file of the noodlet's own that it ignores goes, whatever it is called.
    func testAnIgnoredFileGoesFromTheRepoWhateverItsName() async throws {
        try add("CHANGELOG.md", "readme-internal.txt", "notices/draft.txt")
        _ = try await review()
        await publish()
        XCTAssertTrue(Set(github.files.keys).isSuperset(of: ["CHANGELOG.md", "readme-internal.txt", "notices/draft.txt"]), "\(github.files.keys)")
        github.files["LICENSE"] = Data("Mine".utf8)

        try write("CHANGELOG.md\nreadme-internal.txt\nnotices/\n", ".gitignore")
        let again = try await review()
        XCTAssertEqual(again.changes.map { "\($0.file) \($0.kind.rawValue)" }, ["CHANGELOG.md Removed", "notices/draft.txt Removed", "readme-internal.txt Removed"])
        await publish()
        XCTAssertTrue(Set(github.files.keys).isDisjoint(with: ["CHANGELOG.md", "readme-internal.txt", "notices/draft.txt"]), "\(github.files.keys)")
        XCTAssertTrue(Set(github.files.keys).isSuperset(of: ["LICENSE", "README.md"]), "\(github.files.keys)")
    }

    /// Mac apps often save an accent apart from its letter, and people type them as one: Git on a Mac takes both for the same.
    func testIgnoresNamesHoweverTheirAccentsAreWritten() throws {
        try add("re\u{301}sume\u{301}.txt", "caf\u{e9}/menu.txt")
        try write("r\u{e9}sum\u{e9}.txt\ncafe\u{301}/\n", ".gitignore")
        XCTAssertEqual(try going(), ["art/moss.svg", "index.html", "noodlet.json"])
    }

    func testIgnoresAsGitDoes() throws {
        try FileManager.default.removeItem(at: package.url.appendingPathComponent("art"))
        let files = ["a.log", "keep.log", "deep/a.log", "deep/er/b.txt", "deep/er/c.md", "dist/x.js", "src/dist/y.js", "#odd", "file1", "filex", "one.TMP"]
        for name in files { try add(name) }
        func left(_ rules: String, _ file: String = ".gitignore") throws -> [String] {
            try write(rules, file)
            defer { try? FileManager.default.removeItem(at: package.url.appendingPathComponent(file)) }
            let going = Set(try going())
            return files.filter { !going.contains($0) }
        }
        XCTAssertEqual(try left("# comment\n\n"), [])
        XCTAssertEqual(try left("*.log\r\n!keep.log\r\n"), ["a.log", "deep/a.log"], "The last that matches decides")
        XCTAssertEqual(try left("/a.log"), ["a.log"], "Only beside the list")
        XCTAssertEqual(try left("dist/  "), ["dist/x.js", "src/dist/y.js"], "A folder anywhere")
        XCTAssertEqual(try left("a.log/"), [], "Only folders")
        XCTAssertEqual(try left("dist/\n!dist/x.js"), ["dist/x.js", "src/dist/y.js"], "Nothing comes back from an ignored folder")
        XCTAssertEqual(try left("deep/*.txt"), [], "A star stays in its folder")
        XCTAssertEqual(try left("deep/**/*.txt"), ["deep/er/b.txt"])
        XCTAssertEqual(try left("deep/**/a.log"), ["deep/a.log"])
        XCTAssertEqual(try left("**/dist/*.js"), ["dist/x.js", "src/dist/y.js"])
        XCTAssertEqual(try left("deep/**"), ["deep/a.log", "deep/er/b.txt", "deep/er/c.md"])
        XCTAssertEqual(try left("\\#odd\nfile[0-9]"), ["#odd", "file1"])
        XCTAssertEqual(try left("*.tmp"), ["one.TMP"], "As Git does on a Mac")
        XCTAssertEqual(try left("/er/*.md", "deep/.gitignore"), ["deep/er/c.md"], "A folder's own list")
        XCTAssertEqual(try left("*"), files)
        XCTAssertEqual(try { try write("*", ".gitignore"); return try going() }(), ["index.html", "noodlet.json"], "It can't run without these")
    }

    func testItsManifestHasTheLastWordOnWhatIsIgnored() throws {
        try add("dist/game.js", "dist/game.map")
        try write("dist/\n", ".gitignore")
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: package.url.appendingPathComponent("noodlet.json"))) as? [String: Any])
        fields["ignore"] = ["!dist/", "*.map"]
        try JSONSerialization.data(withJSONObject: fields).write(to: package.url.appendingPathComponent("noodlet.json"))
        XCTAssertEqual(try going(), ["art/moss.svg", "dist/game.js", "index.html", "noodlet.json"])
    }

    func testChangesSendOnlyWhatDiffersAndKeepWhatPeopleKeepBesideIt() async throws {
        _ = try await review()
        await publish()
        github.files["README.md"] = Data("My own words".utf8)
        github.files["LICENSE"] = Data("MIT".utf8)
        github.advance()
        try write("<p>Two", "index.html")
        try write("hop", "hop.txt")
        try FileManager.default.removeItem(at: package.url.appendingPathComponent("art/moss.svg"))
        let review = try await review()
        XCTAssertEqual(review.changes.map { "\($0.file) \($0.kind.rawValue)" }, ["hop.txt New", "index.html Changed", "art/moss.svg Removed"])
        XCTAssertTrue(review.movedOn, "The person is told the repo changed")
        let blobs = github.blobs
        await publish(note: "Adds hopping")
        guard case .published = publisher.state else { return XCTFail("\(publisher.state) \(publisher.problem ?? "")") }
        XCTAssertEqual(github.blobs - blobs, 2, "Their own README stays, and its pictures with it")
        XCTAssertEqual(Set(github.files.keys), [".github/icon.png", "README.md", "LICENSE", "index.html", "noodlet.json", "hop.txt"])
        XCTAssertEqual(github.files["README.md"], Data("My own words".utf8))
        XCTAssertEqual(github.messages.last, "Adds hopping")
    }

    func testOnlyWhatThePersonSawGoes() async throws {
        _ = try await review()
        try write("const key = '\(key)'", "index.html")
        await publish()
        XCTAssertTrue(publisher.problem?.contains("index.html changed") == true, publisher.problem ?? "")
        XCTAssertEqual(Set(github.files.keys), ["README.md"], "Nothing of it was sent")
        await publisher.findChanges()
        XCTAssertEqual(publisher.changed, [package.key], "Still to publish")
        XCTAssertTrue(publisher.published.isEmpty, "A repo made for it is not a noodlet in it")
        // The next look goes on with the repo already made, and points at the key.
        guard case .ready(let review) = publisher.state else { return XCTFail("\(publisher.state)") }
        XCTAssertEqual(review.target?.name, "mossy-games/mossy-path")
        XCTAssertEqual(review.changes.first { $0.file == "index.html" }?.keyLine, 1)
        await publish()
        XCTAssertEqual(github.made, 1)
        XCTAssertTrue(String(decoding: github.files["README.md"]!, as: UTF8.self).contains("Install in Noodle Applet"))
    }

    func testNeverOverwritesWhatArrivedMeanwhile() async throws {
        _ = try await review()
        await publish()
        try write("<p>Two", "index.html")
        _ = try await review()
        github.files["index.html"] = Data("<p>Theirs".utf8)
        github.advance()
        await publish()
        XCTAssertTrue(publisher.problem?.contains("changed on GitHub") == true, publisher.problem ?? "")
        XCTAssertEqual(github.files["index.html"], Data("<p>Theirs".utf8))
        // And between looking again and the last step.
        _ = try await review()
        github.beforeMove = { [github] in github!.advance() }
        await publish()
        XCTAssertTrue(publisher.problem?.contains("changed on GitHub") == true, publisher.problem ?? "")
        XCTAssertEqual(github.files["index.html"], Data("<p>Theirs".utf8))
    }

    func testAFileGitHubWouldRefuseIsCaughtBeforeAnythingIsSent() async throws {
        let file = package.url.appendingPathComponent("pak0.pak")
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 40 * 1_048_576 + 1)
        try handle.close()
        publisher.ask(try XCTUnwrap(library.entries.first))
        await publisher.work?.value
        guard case .failed(let message) = publisher.state else { return XCTFail("\(publisher.state)") }
        XCTAssertEqual("\(message)", "pak0.pak is larger than 40 MB, the most GitHub takes for one file. Ask your bot to compress or split it.")
        XCTAssertTrue(github.writes.isEmpty)
    }

    func testSaysWhichFileGitHubRefusedAndWhy() async throws {
        try write("huge", "pak0.pak")
        _ = try await review()
        github.refusal = (Data("huge".utf8), ["message": "Sorry, your input was too large to process."], 422)
        await publish()
        XCTAssertEqual(publisher.problem, "GitHub refused pak0.pak (4 bytes): Sorry, your input was too large to process.")
        github.refusal = (Data("huge".utf8), [:], 502)
        await publish()
        XCTAssertEqual(publisher.problem, "GitHub couldn’t take pak0.pak (4 bytes, error 502). Try again later.")
        github.refusal = nil
        await publish()
        guard case .published = publisher.state else { return XCTFail("\(publisher.state) \(publisher.problem ?? "")") }
    }

    /// Publishes, asking to cancel when GitHub is asked for `step`.
    private func publish(cancellingAt step: String) async -> Bool {
        var could = false
        github.asked = { [unowned self] path in
            guard path.hasSuffix(step) else { return }
            github.asked = nil
            could = publisher.canCancel
            publisher.cancel()
        }
        publisher.publish(name: "mossy-path", note: "", picture: false, clip: false, post: true)
        await publisher.work?.value
        github.asked = nil
        return could
    }

    func testCancellingLeavesWhatIsPublishedAsItWas() async throws {
        _ = try await review()
        await publish()
        try write("<p>Two", "index.html")
        for step in ["/git/blobs", "/git/trees", "/git/commits"] {
            _ = try await review()
            let before = (github.files, github.commits, source)
            let could = await publish(cancellingAt: step)
            XCTAssertTrue(could, step)
            XCTAssertNil(publisher.entry, step)
            XCTAssertNil(publisher.problem, step)
            XCTAssertEqual(github.files, before.0, step)
            XCTAssertEqual(github.commits, before.1, step)
            XCTAssertEqual(source, before.2, step)
            XCTAssertEqual(opened, [], step)
        }
        XCTAssertEqual(publisher.changed, [package.key], "Still there to publish")
        _ = try await review()
        await publish()
        XCTAssertEqual(github.files["index.html"], Data("<p>Two".utf8))
    }

    /// A repo Applet didn't note would stand in the way of the next try.
    func testCancellingTheFirstTimeGoesOnWithTheSameRepoLater() async throws {
        _ = try await review()
        let could = await publish(cancellingAt: "/git/blobs")
        XCTAssertTrue(could)
        XCTAssertNil(publisher.entry)
        XCTAssertEqual(source?.repository, "https://github.com/mossy-games/mossy-path")
        XCTAssertEqual(publisher.published, [])
        XCTAssertEqual(publisher.items(for: try XCTUnwrap(library.entries.first))?.title, "Publish Changes…", "The library knows of it")
        _ = try await review()
        await publish()
        XCTAssertNil(publisher.problem)
        XCTAssertEqual(github.files["index.html"], Data("<p>One".utf8))
    }

    /// Stopped while GitHub makes the repo or takes the new version, Applet wouldn't know whether it did.
    func testCannotCancelWhatGitHubMayHaveDone() async throws {
        for step in ["/user/repos", "/git/refs/heads/main"] {
            _ = try await review()
            let could = await publish(cancellingAt: step)
            XCTAssertFalse(could, step)
            guard case .published = publisher.state else { return XCTFail("\(step) \(publisher.state)") }
            XCTAssertEqual(source?.commit, github.head, step)
            XCTAssertTrue(publisher.canCancel, step)
            try write("<p>Two", "index.html")
        }
        XCTAssertEqual(github.files["index.html"], Data("<p>Two".utf8))
    }

    func testANoodletFromSomeoneElseGetsARepoOfItsOwn() async throws {
        try GitHubNoodlet(owner: "someone", repository: "path", folder: nil).record("abc", content: nil, in: package.url)
        library.scan()
        XCTAssertEqual(publisher.items(for: try XCTUnwrap(library.entries.first))?.title, "Publish to GitHub…")
        let review = try await review()
        XCTAssertNil(review.target)
        XCTAssertEqual(review.original?.name, "someone/path")
        await publish()
        XCTAssertTrue(String(decoding: github.files["README.md"]!, as: UTF8.self).contains("Based on <a href=\"https://github.com/someone/path\">someone/path</a>"))
        XCTAssertEqual(source?.repository, "https://github.com/mossy-games/mossy-path")
    }

    func testATryThatFailedKeepsTheCreditForTheNext() async throws {
        try GitHubNoodlet(owner: "someone", repository: "path", folder: "games/moss").record("abc", content: nil, in: package.url)
        library.scan()
        _ = try await review()
        // Its bot changes a file meanwhile, so the repo is made and nothing sent.
        try write("<title>Changed</title>", "index.html")
        await publish()
        XCTAssertNotNil(publisher.problem)
        XCTAssertEqual(source?.repository, "https://github.com/mossy-games/mossy-path")
        guard case .ready(let again) = publisher.state else { return XCTFail("\(publisher.state)") }
        XCTAssertEqual(again.original?.name, "someone/path/games/moss")
        await publish()
        XCTAssertNil(publisher.problem)
        XCTAssertTrue(readme.contains(">someone/path/games/moss</a>"), readme)
        XCTAssertNil(source?.startedAs, "Kept only until it is published")
        XCTAssertFalse(String(decoding: github.files["noodlet.json"] ?? Data(), as: UTF8.self).contains("startedAs"))
    }

    func testAReadmeItCameWithInstallsThisCopyInstead() async throws {
        let theirs = GitHubNoodlet(owner: "someone", repository: "path", folder: nil)
        try theirs.record("abc", content: nil, in: package.url)
        try write("# Path\n[Install](\(theirs.installPage.absoluteString))", "README.md")
        library.scan()
        _ = try await review()
        await publish()
        XCTAssertEqual(github.files["README.md"].map { String(decoding: $0, as: UTF8.self) },
                       "# Path\n[Install](https://get.usenoodle.app/github/mossy-games/mossy-path)")
        let again = try await review()
        XCTAssertTrue(again.changes.isEmpty, "\(again.changes)")
    }

    /// The words and the link of the last post drafted.
    private func draft() throws -> [String] {
        let page = try XCTUnwrap(opened.last), parts = try XCTUnwrap(URLComponents(url: page, resolvingAgainstBaseURL: false))
        XCTAssertTrue(page.absoluteString.hasPrefix("https://x.com/intent/post?"))
        XCTAssertFalse(page.absoluteString.contains("+"), "X reads one as a space")
        XCTAssertEqual(parts.queryItems?.map(\.name), ["text", "url"], "No hashtags")
        return parts.queryItems?.compactMap(\.value) ?? []
    }

    func testDraftsAPostOnlyOncePublishedAndWhenWanted() async throws {
        let link = "https://get.usenoodle.app/github/mossy-games/mossy-path"
        _ = try await review()
        github.beforeMove = { [github] in github?.advance() }
        await publish(post: true)
        XCTAssertNotNil(publisher.problem)
        XCTAssertEqual(opened, [], "Nothing to post about when it failed")
        github.beforeMove = nil

        _ = try await review()
        await publish(post: true)
        XCTAssertEqual(try draft(), ["I made Mossy *Path* with Noodle. Hop home.", link])

        try write("<p>Two", "index.html")
        _ = try await review()
        await publish(note: "Fog + rain & frogs", post: true)
        XCTAssertEqual(try draft(), ["New version of Mossy *Path*, made with Noodle: Fog + rain & frogs", link])

        try write("<p>Three", "index.html")
        _ = try await review()
        await publish(post: true)
        XCTAssertEqual(try draft(), ["New version of Mossy *Path*, made with Noodle.", link])

        try write("<p>Four", "index.html")
        _ = try await review()
        await publish()
        XCTAssertEqual(opened.count, 3, "Turned off")
    }

    func testAPostAboutOnlyANewPageDoesNotCallItANewVersion() async throws {
        let link = "https://get.usenoodle.app/github/mossy-games/mossy-path"
        _ = try await review()
        await publish()
        github.files["README.md"] = Data(readme.replacingOccurrences(of: "app/github/", with: "app/").utf8)
        let review = try await review()
        XCTAssertEqual(review.changes.map(\.file), ["README.md"])
        await publish(post: true)
        XCTAssertEqual(try draft(), ["Mossy *Path*, made with Noodle: Hop home.", link])
        // What the person says is new still is.
        github.files["README.md"] = Data(readme.replacingOccurrences(of: "app/github/", with: "app/").utf8)
        _ = try await self.review()
        await publish(note: "A better page", post: true)
        XCTAssertEqual(try draft(), ["New version of Mossy *Path*, made with Noodle: A better page", link])
    }

    func testAPostFitsAndSaysWhenItBeganAsSomeoneElses() throws {
        let link = URL(string: "https://get.usenoodle.app/github/a/b")!
        func words(_ post: NoodletPost) -> String { URLComponents(url: post.page, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? "" }
        XCTAssertEqual(words(NoodletPost(title: "Path", about: "", isNew: true, original: "someone/path", link: link)),
                       "I made my own version of Path with Noodle.")
        let long = words(NoodletPost(title: "Path", about: String(repeating: "word ", count: 90), isNew: true, original: nil, link: link))
        XCTAssertLessThanOrEqual(long.count, 256, "X counts a link as 23 of its 280")
        XCTAssertTrue(long.hasSuffix("word…"), long)
    }

    func testPublishesWithoutTagsWhenGitHubRefusesThem() async throws {
        github.refusesTopics = true
        _ = try await review()
        await publish()
        guard case .published = publisher.state else { return XCTFail("\(publisher.state) \(publisher.problem ?? "")") }
        XCTAssertEqual(github.topics, [])
    }

    /// The page's button says what its install page offers first.
    func testAPageOffersToPlayANoodletThatRunsOnTheWeb() async throws {
        for (fields, image, label) in [("", "button.svg", "Install in Noodle Applet"),
                                       (#","category":"games""#, "button.svg", "Install in Noodle Applet"),
                                       (#","web":true,"category":"games""#, "button-play.svg", "Play in Browser"),
                                       (#","web":true"#, "button-try.svg", "Try in Browser")] {
            try write(#"{"version":1,"title":"Mossy","runtime":"html","entry":"index.html"\#(fields)}"#, "noodlet.json")
            let page = try XCTUnwrap(NoodletReadme(NoodletPackage(url: package.url), own: nil, there: nil, picture: nil, original: nil))
            let text = page.text(for: nil, picture: false)
            XCTAssertTrue(text.contains("<img src=\"https://get.usenoodle.app/\(image)\" alt=\"\(label)\">"), text)
        }
    }

    func testItsOwnWordsGoInTheMiddleOfThePage() async throws {
        try write(#"{"version":1,"title":"Mossy <Path>","runtime":"html","entry":"index.html","permissions":["camera"],"controls":{"buttons":[{"key":"space","label":"Hop"}],"menu":"escape"},"window":{"mini":{"width":200,"height":200}}}"#, "noodlet.json")
        try write("# Mossy Path\n\n## How to Play\n\n- Hop on moss.\n", "README.md")
        library.scan()
        _ = try await review()
        await publish()
        XCTAssertEqual(readme.components(separatedBy: "Mossy &lt;Path&gt;</h1>").count, 2, readme)
        XCTAssertFalse(readme.contains("# Mossy Path"), "One title")
        let order = ["button.svg", "## How to Play", "| <kbd>Space</kbd> | Hop |", "Asks before it uses the camera.", "mini window", "Noodle Applet</a>, for Mac"].map { readme.range(of: $0)?.lowerBound }
        XCTAssertFalse(order.contains(nil), readme)
        XCTAssertEqual(order.compactMap { $0 }, order.compactMap { $0 }.sorted())
        XCTAssertEqual(try String(contentsOf: package.url.appendingPathComponent("README.md"), encoding: .utf8), "# Mossy Path\n\n## How to Play\n\n- Hop on moss.\n", "Its own file stays as it was")
        let settled = try await review()
        XCTAssertTrue(settled.changes.isEmpty, "\(settled.changes)")

        try write("## How to Play\n\n- Hop faster.\n", "README.md")
        let next = try await review()
        XCTAssertEqual(next.changes.map(\.file), ["README.md"])
        await publish()
        XCTAssertTrue(readme.contains("Hop faster") && !readme.contains("Hop on moss"), readme)
    }

    func testWhatPeopleWroteOnGitHubStaysUntilItsOwnReadmeChanges() async throws {
        try write("# Mossy Path\n\nHop on moss.\n", "README.md")
        library.scan()
        _ = try await review()
        await publish()
        github.files["README.md"] = Data(readme.replacingOccurrences(of: "Hop on moss.", with: "Hop on moss.\n\nMy story.").utf8)
        github.advance()
        let written = try await review()
        XCTAssertTrue(written.changes.isEmpty, "\(written.changes)")
        try manifest(["title": "Mossy Road"])
        _ = try await review()
        await publish()
        XCTAssertTrue(readme.contains("Mossy Road</h1>") && readme.contains("Hop on moss.\n\nMy story."), readme)

        try write("# Mossy Path\n\nHop faster.\n", "README.md")
        let next = try await review()
        XCTAssertEqual(next.changes.map(\.file), ["README.md"])
        await publish()
        XCTAssertTrue(readme.contains("Hop faster.") && !readme.contains("Hop on moss."), readme)
    }

    func testThePageKeepsUpAndKeepsWhatPeopleWroteOnGitHub() async throws {
        _ = try await review()
        await publish()
        github.files["README.md"] = Data(readme.replacingOccurrences(of: "<!-- /noodlet-top -->", with: "<!-- /noodlet-top -->\n\nMy story.").utf8)
        github.advance()
        let written = try await review()
        XCTAssertTrue(written.changes.isEmpty, "\(written.changes)")
        try manifest(["title": "Mossy Road", "color": "#336699", "summary": nil])
        let icon = github.files[".github/icon.png"]
        _ = try await review()
        await publish()
        XCTAssertTrue(readme.contains("Mossy Road</h1>") && readme.contains("My story.") && !readme.contains("Hop home."), readme)
        XCTAssertNotEqual(github.files[".github/icon.png"], icon)
        // Without Applet's marks the page is all theirs.
        github.files["README.md"] = Data("Mine now".utf8)
        github.advance()
        try manifest(["title": "Mossy Lane"])
        let left = try await review()
        XCTAssertEqual(left.changes.map(\.file), ["noodlet.json"])
        await publish()
        XCTAssertEqual(readme, "Mine now")
    }

    func testANewPictureGoesOnlyOnceAgreed() async throws {
        try window(.systemTeal)
        _ = try await review()
        await publish(picture: true)
        let preview = github.files[".github/preview.png"]
        XCTAssertTrue(readme.contains("<img src=\".github/preview.png\""), readme)
        let same = try await review()
        XCTAssertNil(same.picture, "Already there")
        XCTAssertTrue(same.changes.isEmpty, "\(same.changes)")
        let next = try window(.systemPink)
        let review = try await review()
        XCTAssertEqual(review.picture, next)
        await publish(picture: false)
        XCTAssertEqual(github.files[".github/preview.png"], preview)
        XCTAssertTrue(readme.contains(".github/preview.png"), "The one before stays")
        _ = try await self.review()
        await publish(picture: true)
        XCTAssertEqual(github.files[".github/preview.png"], next)
    }

    /// The page shows the picture itself; it used to be drawn into another.
    func testTheBannerItUsedToHaveGoes() async throws {
        try window(.systemTeal)
        _ = try await review()
        await publish(picture: true)
        github.files[".github/banner.png"] = Data("old".utf8)
        github.files["README.md"] = Data(readme.replacingOccurrences(of: ".github/preview.png", with: ".github/banner.png").utf8)
        github.advance()
        let review = try await review()
        XCTAssertEqual(review.changes.map(\.file), ["README.md"])
        await publish()
        XCTAssertNil(github.files[".github/banner.png"])
        XCTAssertTrue(readme.contains(".github/preview.png") && !readme.contains("banner"), readme)
    }

    func testATallPictureDoesNotFillThePage() throws {
        func page(_ width: Int, _ height: Int) throws -> String {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let picture = bitmap.representation(using: .png, properties: [:])
            return try XCTUnwrap(NoodletReadme(package, own: nil, there: nil, picture: picture, original: nil)).text(for: nil, picture: true)
        }
        XCTAssertTrue(try page(1280, 820).contains("<img src=\".github/preview.png\" alt="))
        XCTAssertTrue(try page(780, 1560).contains("<img src=\".github/preview.png\" width=\"310\" alt="))
    }

    /// A word or two alone on a second line looks like a mistake.
    func testALongSummaryDoesNotLeaveAWordOnItsOwn() async throws {
        try manifest(["summary": "Something is always on; save films, bookmark moments and pick up where you left off."])
        _ = try await review()
        await publish()
        XCTAssertTrue(readme.contains("save films, bookmark moments and&nbsp;pick&nbsp;up&nbsp;where&nbsp;you&nbsp;left&nbsp;off.</p>"), readme)
    }

    /// Applet used to put it among the noodlet's own files.
    func testThePictureAppletPutBesideItsFilesMoves() async throws {
        let window = try window(.systemTeal)
        _ = try await review()
        await publish(picture: true)
        func before() {
            github.files[".github/preview.png"] = nil
            github.files["preview.png"] = window
            github.advance()
        }
        before()
        let review = try await review()
        XCTAssertNil(review.picture, "It is no new one")
        XCTAssertEqual(review.changes.map(\.file), ["preview.png", ".github/preview.png"])
        XCTAssertEqual(review.changes.map(\.kind), [.removed, .added])
        await publish()
        XCTAssertEqual(github.files[".github/preview.png"], window)
        XCTAssertNil(github.files["preview.png"])
        // One the person keeps back leaves the one before, moved.
        before()
        try self.window(.systemPink)
        _ = try await self.review()
        await publish(picture: false)
        XCTAssertEqual(github.files[".github/preview.png"], window)
        XCTAssertNil(github.files["preview.png"])
        // Another picture there is the person's.
        github.files["preview.png"] = Data("mine".utf8)
        github.advance()
        _ = try await self.review()
        await publish(picture: true)
        XCTAssertEqual(github.files["preview.png"], Data("mine".utf8))
    }

    func testAPictureOfItsOwnStaysAmongItsFiles() async throws {
        let own = try window(.systemTeal)
        try own.write(to: package.url.appendingPathComponent("preview.png"))
        _ = try await review()
        await publish(picture: true)
        XCTAssertEqual(github.files["preview.png"], own)
        XCTAssertTrue(readme.contains("<img src=\"preview.png\""), readme)
        XCTAssertNil(github.files[".github/preview.png"])
        let same = try await review()
        XCTAssertTrue(same.changes.isEmpty, "\(same.changes)")
    }

    func testItsLinkHasACardThatKeepsUp() async throws {
        try window(.systemTeal)
        _ = try await review()
        await publish(picture: true)
        let card = try XCTUnwrap(github.files[".github/card.png"]), drawn = try XCTUnwrap(NSBitmapImageRep(data: card))
        XCTAssertEqual([drawn.pixelsWide, drawn.pixelsHigh], [1200, 628], "The shape X shows whole")
        // The badge names it, so a new name needs a new card.
        try manifest(["title": "Mossy Road"])
        _ = try await review()
        await publish(picture: true)
        let renamed = try XCTUnwrap(github.files[".github/card.png"])
        XCTAssertNotEqual(renamed, card)
        // A picture the person keeps back is not in the card either.
        try window(.systemPink)
        _ = try await review()
        await publish(picture: false)
        XCTAssertEqual(github.files[".github/card.png"], renamed)
        // A page from before there were cards gets one.
        github.files["README.md"] = Data(readme.replacing(#/ card:[0-9a-f]+/#, with: "").utf8)
        github.files[".github/card.png"] = nil
        github.advance()
        try window(.systemPink)
        let before = try await review()
        XCTAssertEqual(before.changes.map(\.file), ["README.md"])
        await publish(picture: true)
        XCTAssertNotNil(github.files[".github/card.png"])
        let same = try await review()
        XCTAssertTrue(same.changes.isEmpty, "\(same.changes)")
    }

    func testItsVideoGoesOnlyOnceAgreed() async throws {
        let video = library.clip(of: package.key), name = ".github/preview.mp4"
        try FileManager.default.createDirectory(at: video.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: video)
        let first = try await review()
        XCTAssertEqual(first.clip, Data("one".utf8))
        XCTAssertTrue(first.changes.contains { $0.file == name && $0.kind == .added }, "The person sees that it goes")
        await publish(clip: true)
        XCTAssertEqual(github.files[name], Data("one".utf8))
        let same = try await review()
        XCTAssertNil(same.clip, "Already there")
        XCTAssertTrue(same.changes.isEmpty, "\(same.changes)")
        try Data("two".utf8).write(to: video)
        let next = try await review()
        XCTAssertEqual(next.changes.map(\.file), [name], "A new video alone can be published")
        await publish(clip: false)
        XCTAssertEqual(github.files[name], Data("one".utf8))
        _ = try await review()
        await publish(clip: true)
        XCTAssertEqual(github.files[name], Data("two".utf8))
        // With no video here, the one there stays.
        try FileManager.default.removeItem(at: video)
        let gone = try await review()
        XCTAssertTrue(gone.changes.isEmpty, "\(gone.changes)")
    }

    func testListsWhatHasChangesToPublish() async throws {
        await publisher.findChanges()
        XCTAssertTrue(publisher.changed.isEmpty, "Never published")
        XCTAssertTrue(publisher.published.isEmpty, "Never published")
        _ = try await review()
        await publish()
        await publisher.findChanges()
        XCTAssertTrue(publisher.changed.isEmpty, "Just published")
        XCTAssertEqual(publisher.published, [package.key])
        try write("<p>Second", "index.html")
        await publisher.findChanges()
        XCTAssertEqual(publisher.changed, [package.key])
        _ = try await review()
        await publish()
        XCTAssertTrue(publisher.changed.isEmpty, "Published again")
        XCTAssertEqual(publisher.published, [package.key], "With or without changes")
        // The same change made on GitHub and here leaves nothing to publish once it is compared.
        try write("<p>Third!", "index.html")
        github.files["index.html"] = Data("<p>Third!".utf8)
        github.advance()
        await publisher.findChanges()
        XCTAssertEqual(publisher.changed, [package.key])
        let review = try await review()
        XCTAssertTrue(review.changes.isEmpty)
        XCTAssertTrue(publisher.changed.isEmpty)
        try write("<p>Fourth", "index.html")
        publisher.github.disconnect()
        await publisher.findChanges()
        XCTAssertTrue(publisher.changed.isEmpty, "No account to publish with")
        XCTAssertTrue(publisher.published.isEmpty, "No account to publish with")
    }

    /// A noodlet's page is written when it is published, so a new way of writing it reaches GitHub only by publishing again.
    func testANewKindOfPageIsAChangeToPublish() async throws {
        _ = try await review()
        await publish()
        XCTAssertEqual(source?.page, NoodletReadme.format)
        XCTAssertTrue(publisher.changed.isEmpty, "Just published")
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: package.url.appendingPathComponent("noodlet.json"))) as? [String: Any])
        var published = try XCTUnwrap(fields["source"] as? [String: Any])
        published["page"] = nil
        fields["source"] = published
        try JSONSerialization.data(withJSONObject: fields).write(to: package.url.appendingPathComponent("noodlet.json"))
        github.files["README.md"] = Data(readme.replacingOccurrences(of: "app/github/", with: "app/").utf8)
        library.scan()
        await publisher.findChanges()
        XCTAssertEqual(publisher.changed, [package.key], "Its own files are the same")
        let review = try await review()
        XCTAssertEqual(review.changes.map(\.file), ["README.md"])
        await publish()
        XCTAssertTrue(readme.contains("app/github/mossy-games/mossy-path"))
        XCTAssertTrue(publisher.changed.isEmpty)
        // One whose page is already right needs only a look.
        published["commit"] = github.head
        fields["source"] = published
        try JSONSerialization.data(withJSONObject: fields).write(to: package.url.appendingPathComponent("noodlet.json"))
        await publisher.findChanges()
        XCTAssertEqual(publisher.changed, [package.key])
        let again = try await self.review()
        XCTAssertTrue(again.changes.isEmpty)
        XCTAssertTrue(publisher.changed.isEmpty)
    }

    /// When this fails, the page Applet writes has changed. If published noodlets need the new one, raise
    /// `NoodletReadme.format`, which lists them all under Changed. Then put the new digest here.
    func testThePageIsTheOneItsFormatStandsFor() async throws {
        _ = try await review()
        await publish()
        XCTAssertEqual("\(NoodletReadme.format) \(NoodletPackage.digest(Data(readme.utf8)).prefix(12))", "1 63a66839b4c0")
    }

    func testSharesAPublishedNoodletAgain() async throws {
        XCTAssertNil(publisher.items(for: try XCTUnwrap(library.entries.first))?.share, "Nothing to link to")
        github.beforeMove = { [github] in github?.advance() }
        _ = try await review()
        await publish()
        XCTAssertNil(publisher.items(for: try XCTUnwrap(library.entries.first))?.share, "A repo made for it is not a noodlet in it")
        github.beforeMove = nil
        _ = try await review()
        await publish()
        XCTAssertEqual(opened, [])
        try XCTUnwrap(publisher.items(for: try XCTUnwrap(library.entries.first))?.share)()
        XCTAssertEqual(try draft(), ["Mossy *Path*, made with Noodle: Hop home.", "https://get.usenoodle.app/github/mossy-games/mossy-path"])
    }

    func testFindsKeysAndLeavesOrdinaryCodeAlone() {
        for bad in ["\n\nlet a = \"\(key)\"", "\n\n-----BEGIN RSA PRIVATE KEY-----", "\n\napiKey: 'abcdefghijkl123'", "\n\nAKIA" + String(repeating: "Z", count: 16)] {
            XCTAssertEqual(PublishedFile.keyLine(in: Data(bad.utf8)), 3, bad)
        }
        for fine in ["const token = nextToken(input)", "input type=\"password\" placeholder=\"Password\"", "noodle.secrets.get('openai')", "secret: ''"] {
            XCTAssertNil(PublishedFile.keyLine(in: Data(fine.utf8)), fine)
        }
        XCTAssertEqual(NoodletPublisher.suggestedName("The Mössy Path!"), "the-mossy-path")
        XCTAssertEqual(NoodletPublisher.suggestedName("🌙"), "noodlet")
        XCTAssertEqual(PublishedFile(name: "a", data: Data("hello\n".utf8)).sha, "ce013625030ba8dba906f756967f9e9ca394464a", "As git names it")
    }
}

/// One repo on GitHub, kept in memory, answering as its API does.
private final class StandInRepo: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    var files: [String: Data] = [:]
    var beforeMove: (() -> Void)?
    /// Told of each change asked for, before it is made.
    var asked: (@MainActor (String) -> Void)?
    var refusesTopics = false
    private(set) var homepage = "", topics: [String] = []
    private(set) var messages: [String] = [], writes: [String] = [], blobs = 0, made = 0, renewals = 0, commits = 0
    private var stored: [String: Data] = [:], trees: [String: [String: Data]] = [:], pending: [String: (String, String, String)] = [:]
    var head: String { String(format: "%040d", commits) }

    /// A file it won't take, and what it answers.
    var refusal: (Data, [String: Any], Int)?
    /// Someone else's commit.
    func advance() { lock.withLock { commits += 1; messages.append("Theirs") } }

    var send: GitHubAccount.Send {
        { request in
            if request.httpMethod != "GET", let path = request.url?.path { await self.asked?(path) }
            let (answer, status) = self.lock.withLock { self.answer(request) }
            return (try JSONSerialization.data(withJSONObject: answer), status)
        }
    }
    private func answer(_ request: URLRequest) -> ([String: Any], Int) {
        let path = request.url!.path, method = request.httpMethod ?? "GET"
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        if path == "/login/oauth/access_token" {
            guard body["refresh_token"] as? String == "r1", renewals == 0 else { return (["error": "bad_refresh_token"], 200) }
            renewals += 1
            return (["access_token": "new", "refresh_token": "r2", "expires_in": 28_800], 200)
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer new" else { return ([:], 401) }
        if method != "GET" { writes.append(path) }
        if path == "/user/repos" {
            guard made == 0 else { return ([:], 422) }
            homepage = body["homepage"] as? String ?? ""
            made = 1; commits = 1; messages = ["Initial commit"]
            files = ["README.md": Data("# mossy-path".utf8)]
            return (["full_name": "mossy-games/\(body["name"]!)"], 201)
        }
        let repo = "/repos/mossy-games/mossy-path"
        guard made == 1, path.hasPrefix(repo) else { return ([:], 404) }
        switch (method, String(path.dropFirst(repo.count))) {
        case ("GET", ""): return (["default_branch": "main"], 200)
        case ("GET", "/git/ref/heads/main"): return (["object": ["sha": head]], 200)
        case ("GET", "/git/commits/\(head)"): return (["tree": ["sha": "tree" + head]], 200)
        case ("GET", "/git/trees/tree\(head)"):
            return (["truncated": false, "tree": files.map { ["type": "blob", "path": $0.key, "sha": PublishedFile(name: $0.key, data: $0.value).sha] }], 200)
        case ("GET", let blob) where blob.hasPrefix("/git/blobs/"):
            guard let data = files.first(where: { PublishedFile(name: $0.key, data: $0.value).sha == blob.dropFirst(11) })?.value else { return ([:], 404) }
            return (["content": data.base64EncodedString(options: .lineLength64Characters)], 200)
        case ("PUT", "/topics"):
            guard !refusesTopics else { return ([:], 403) }
            topics = body["names"] as! [String]
            return (["names": topics], 200)
        case ("POST", "/git/blobs"):
            let data = Data(base64Encoded: body["content"] as! String)!, sha = PublishedFile(name: "", data: data).sha
            if let (refused, answer, status) = refusal, data == refused { return (answer, status) }
            blobs += 1; stored[sha] = data
            return (["sha": sha], 201)
        case ("POST", "/git/trees"):
            guard body["base_tree"] as? String == "tree" + head else { return ([:], 422) }
            var next = files
            for item in body["tree"] as! [[String: Any]] { next[item["path"] as! String] = (item["sha"] as? String).flatMap { sha in stored[sha] ?? files.values.first { PublishedFile(name: "", data: $0).sha == sha } } }
            let sha = "made\(trees.count)"; trees[sha] = next
            return (["sha": sha], 201)
        case ("POST", "/git/commits"):
            let sha = String(format: "%040d", commits + 1)
            pending[sha] = (body["tree"] as! String, (body["parents"] as! [String])[0], body["message"] as! String)
            return (["sha": sha], 201)
        case ("PATCH", "/git/refs/heads/main"):
            beforeMove?()
            let (tree, parent, message) = pending[body["sha"] as! String]!
            guard parent == head, body["force"] as? Bool == false else { return ([:], 422) }
            commits += 1; files = trees[tree]!; messages.append(message)
            return ([:], 200)
        default: return ([:], 404)
        }
    }
}
