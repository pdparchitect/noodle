// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import AppletCore
import XCTest

@testable import NoodleApplet

/// Publishing a noodlet to GitHub: what goes, what never does, and what happens when either side has changed.
@MainActor final class GitHubPublishTests: XCTestCase {
    private var root: URL!, defaults: UserDefaults!, suite = "", library: AppletLibrary!, github: StandInRepo!, publisher: NoodletPublisher!, package: NoodletPackage!
    private let key = "ghp_" + String(repeating: "a1B2", count: 9)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "GitHubPublishTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
        library = botLibrary(root: root, defaults: defaults)
        github = StandInRepo()
        let keychain = MemorySecrets()
        try keychain.save(["login": "mossy-games", "token": "old", "refresh": "r1", "expires": "0"], account: "github")
        publisher = NoodletPublisher(library: library, github: GitHubAccount(storage: keychain, send: github.send, pause: { _ in }), pause: { _ in })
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
    private func publish(note: String = "", picture: Bool = false) async {
        publisher.publish(name: "mossy-path", note: note, picture: picture)
        await publisher.work?.value
    }
    private func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: package.url.appendingPathComponent(name)) }
    private var source: NoodletSource? { try? NoodletPackage(url: package.url).manifest.source }

    func testTheFirstTimeMakesARepoOnlyOnceAgreed() async throws {
        let thumbnail = library.root.appendingPathComponent("Thumbnails/\(package.key).png")
        try FileManager.default.createDirectory(at: thumbnail.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("window".utf8).write(to: thumbnail)
        let review = try await review()
        XCTAssertNil(review.target)
        XCTAssertEqual(review.changes.map(\.file), ["art/moss.svg", "index.html", "noodlet.json"], "Never a hidden file")
        XCTAssertEqual(review.picture, Data("window".utf8))
        XCTAssertTrue(github.writes.isEmpty, "Only asked about so far")

        await publish(picture: true)
        guard case .published(let target) = publisher.state else { return XCTFail("\(publisher.state) \(publisher.problem ?? "")") }
        XCTAssertEqual(target.name, "mossy-games/mossy-path")
        XCTAssertEqual(Set(github.files.keys), ["README.md", "art/moss.svg", "index.html", "noodlet.json", "preview.png"])
        XCTAssertEqual(github.messages, ["Initial commit", "Publish Mossy *Path*"])
        let readme = String(decoding: github.files["README.md"]!, as: UTF8.self)
        XCTAssertTrue(readme.contains("# Mossy \\*Path\\*") && readme.contains("https://get.usenoodle.app/mossy-games/mossy-path)") && readme.contains("preview.png"), readme)
        let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: github.files["noodlet.json"]!) as? [String: Any])
        XCTAssertNil(sent["source"])
        XCTAssertEqual(sent["extra"] as? Int, 7, "What Applet doesn't know stays")
        XCTAssertEqual(source?.repository, "https://github.com/mossy-games/mossy-path")
        XCTAssertEqual(source?.commit, github.head)
        XCTAssertEqual(github.renewals, 1, "The spent token is renewed once")
        XCTAssertEqual(publisher.items(for: try XCTUnwrap(library.entries.first)).title, "Publish Changes…")
        let again = try await self.review()
        XCTAssertTrue(again.changes.isEmpty, "\(again.changes)")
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
        XCTAssertEqual(github.blobs - blobs, 2)
        XCTAssertEqual(Set(github.files.keys), ["README.md", "LICENSE", "index.html", "noodlet.json", "hop.txt"])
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

    func testANoodletFromSomeoneElseGetsARepoOfItsOwn() async throws {
        try GitHubNoodlet(owner: "someone", repository: "path", folder: nil).record("abc", content: nil, in: package.url)
        library.scan()
        XCTAssertEqual(publisher.items(for: try XCTUnwrap(library.entries.first)).title, "Publish to GitHub…")
        let review = try await review()
        XCTAssertNil(review.target)
        XCTAssertEqual(review.original?.name, "someone/path")
        await publish()
        XCTAssertTrue(String(decoding: github.files["README.md"]!, as: UTF8.self).contains("Based on [someone/path]"))
        XCTAssertEqual(source?.repository, "https://github.com/mossy-games/mossy-path")
    }

    func testAReadmeItCameWithInstallsThisCopyInstead() async throws {
        let theirs = GitHubNoodlet(owner: "someone", repository: "path", folder: nil)
        try theirs.record("abc", content: nil, in: package.url)
        try write("# Path\n[Install](\(theirs.installPage.absoluteString))", "README.md")
        library.scan()
        _ = try await review()
        await publish()
        XCTAssertEqual(github.files["README.md"].map { String(decoding: $0, as: UTF8.self) },
                       "# Path\n[Install](https://get.usenoodle.app/mossy-games/mossy-path)")
        let again = try await review()
        XCTAssertTrue(again.changes.isEmpty, "\(again.changes)")
    }

    func testListsWhatHasChangesToPublish() async throws {
        await publisher.findChanges()
        XCTAssertTrue(publisher.changed.isEmpty, "Never published")
        _ = try await review()
        await publish()
        await publisher.findChanges()
        XCTAssertTrue(publisher.changed.isEmpty, "Just published")
        try write("<p>Second", "index.html")
        await publisher.findChanges()
        XCTAssertEqual(publisher.changed, [package.key])
        _ = try await review()
        await publish()
        XCTAssertTrue(publisher.changed.isEmpty, "Published again")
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
    private(set) var messages: [String] = [], writes: [String] = [], blobs = 0, made = 0, renewals = 0, commits = 0
    private var stored: [String: Data] = [:], trees: [String: [String: Data]] = [:], pending: [String: (String, String, String)] = [:]
    var head: String { String(format: "%040d", commits) }

    /// Someone else's commit.
    func advance() { lock.withLock { commits += 1; messages.append("Theirs") } }

    var send: GitHubAccount.Send {
        { request in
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
        case ("POST", "/git/blobs"):
            let data = Data(base64Encoded: body["content"] as! String)!, sha = PublishedFile(name: "", data: data).sha
            blobs += 1; stored[sha] = data
            return (["sha": sha], 201)
        case ("POST", "/git/trees"):
            guard body["base_tree"] as? String == "tree" + head else { return ([:], 422) }
            var next = files
            for item in body["tree"] as! [[String: Any]] { next[item["path"] as! String] = (item["sha"] as? String).flatMap { stored[$0] } }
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
