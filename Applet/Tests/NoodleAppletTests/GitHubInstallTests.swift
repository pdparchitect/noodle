// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import AppletCore
import XCTest

@testable import NoodleApplet

/// Installing a noodlet from a GitHub repo: its link, what is fetched and refused, and the copy it leaves.
final class GitHubInstallTests: XCTestCase {
    private let scheme = AppletBuildIdentity.current.urlScheme

    func testALinkNamesARepoAndMaybeAFolder() throws {
        let plain = try XCTUnwrap(GitHubNoodlet(link: URL(string: "\(scheme)://install?repo=mossy-games/mossy.path")!))
        XCTAssertEqual(plain, GitHubNoodlet(owner: "mossy-games", repository: "mossy.path", folder: nil))
        let folder = try XCTUnwrap(GitHubNoodlet(link: URL(string: "\(scheme)://install?repo=a/b&folder=games/Path%20One")!))
        XCTAssertEqual(folder.folder, "games/Path One")
        for bad in ["\(scheme)://install", "\(scheme)://install?repo=a", "\(scheme)://install?repo=a/b/c", "\(scheme)://install?repo=a/..",
                    "\(scheme)://install?repo=-a/b", "\(scheme)://install?repo=a/b%3Fx", "\(scheme)://install?repo=a/b&folder=../c",
                    "\(scheme)://install?repo=a/b&folder=/c", "\(scheme)://install?repo=a/b&repo=c/d", "\(scheme)://install?repo=a/b&run=1",
                    "\(scheme)://open?repo=a/b", "\(scheme)://\(UUID().uuidString)", "https://install?repo=a/b"] {
            XCTAssertNil(GitHubNoodlet(link: URL(string: bad)!), bad)
        }
    }

    @MainActor func testNothingIsInLibraryUntilInstalled() async throws {
        let setup = try Setup()
        defer { setup.remove() }
        let source = GitHubNoodlet(owner: "mossy-games", repository: "mossy-path", folder: nil)
        let github = StandInGitHub(try htmlNoodlet("Mossy Path").merging([
            "LICENSE": Data("MIT".utf8), ".github/workflows/x.yml": Data("no".utf8), "art/tree one.png": Data([1, 2, 3]),
        ]) { $1 })
        let installer = NoodletInstaller(library: setup.library, fetch: github.fetch)
        installer.ask(source)
        await installer.loading?.value
        guard case .ready(let download) = installer.state else { return XCTFail("\(installer.state)") }
        XCTAssertEqual(download.package.manifest.title, "Mossy Path")
        XCTAssertEqual(download.commit, StandInGitHub.commit)
        setup.library.scan()
        XCTAssertTrue(setup.library.entries.isEmpty, "Only asked about so far")
        XCTAssertTrue(github.asked.allSatisfy { $0.scheme == "https" && ["api.github.com", "raw.githubusercontent.com"].contains($0.host) })

        try await installer.install()
        XCTAssertNil(installer.source)
        let first = try XCTUnwrap(setup.library.entries.first).package
        XCTAssertEqual(try first.names(), ["LICENSE", "art/tree one.png", "index.html", "noodlet.json"])
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: first.url.appendingPathComponent("noodlet.json"))) as? [String: Any]
        var noted = try XCTUnwrap(manifest?["source"] as? [String: Any])
        XCTAssertEqual((noted.removeValue(forKey: "content") as? String)?.count, 64)
        XCTAssertEqual(noted.removeValue(forKey: "page") as? Int, NoodletReadme.format)
        XCTAssertEqual(noted as? [String: String], ["repository": "https://github.com/mossy-games/mossy-path", "commit": StandInGitHub.commit])

        // Asked for again, however its link writes the names, it is the one already here.
        let before = github.asked.count
        installer.ask(GitHubNoodlet(owner: "Mossy-Games", repository: "mossy-path", folder: nil))
        await installer.loading?.value
        guard case .installed(let entry) = installer.state else { return XCTFail("\(installer.state)") }
        XCTAssertEqual(entry.package.url, first.url)
        XCTAssertEqual(github.asked.count, before, "nothing to fetch")
        let again = try await installer.install()
        XCTAssertNil(again)
        XCTAssertEqual(setup.library.entries.count, 1)
        // Another folder of the repo is another noodlet.
        installer.ask(GitHubNoodlet(owner: "mossy-games", repository: "mossy-path", folder: "two"))
        guard case .loading = installer.state else { return XCTFail("\(installer.state)") }
        installer.cancel()
    }

    /// The picture Applet published it with shows in the library before the noodlet has run, and is no file of its own.
    @MainActor func testItComesWithThePictureItWasPublishedWith() async throws {
        let setup = try Setup()
        defer { setup.remove() }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 6, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), own = png + Data([0])
        func installed(_ files: [String: Data]) async throws -> (LibraryEntry, Data?) {
            let installer = NoodletInstaller(library: setup.library, fetch: StandInGitHub(try htmlNoodlet("Path").merging(files) { $1 }).fetch)
            installer.ask(GitHubNoodlet(owner: "a", repository: "b\(setup.library.entries.count)", folder: nil))
            await installer.loading?.value
            let package = try await installer.install()
            let entry = try XCTUnwrap(setup.library.entries.first { $0.id == package?.key })
            return (entry, try? Data(contentsOf: setup.library.thumbnail(of: entry)))
        }
        let (entry, picture) = try await installed([".github/preview.png": png])
        XCTAssertEqual(picture, png)
        XCTAssertEqual(try entry.package.names(), ["index.html", "noodlet.json"])
        let both = try await installed([".github/preview.png": png, "preview.png": own]).1
        XCTAssertEqual(both, own, "Its own goes first")
        let broken = try await installed([".github/preview.png": Data("version https://git-lfs.github.com/spec/v1".utf8)]).1
        XCTAssertNil(broken, "Installed all the same")
    }

    /// A noodlet deleted in the Finder leaves what it was allowed behind for a while; one installed at its place gets none of it.
    @MainActor func testAnInstalledNoodletInheritsNoPermissions() async throws {
        let setup = try Setup()
        defer { setup.remove() }
        let place = setup.library.documents.appendingPathComponent("Mossy Path.\(AppletBuildIdentity.current.fileExtension)")
        let old = try NoodletPackage.install(try htmlNoodlet("Mossy Path"), to: place)
        setup.library.scan()
        let oldLink = try setup.library.linkID(for: old)
        setup.defaults.set(["camera"], forKey: "permissions.\(old.key)")
        try FileManager.default.removeItem(at: place)

        let installer = NoodletInstaller(library: setup.library, fetch: StandInGitHub(try htmlNoodlet("Mossy Path")).fetch)
        installer.ask(GitHubNoodlet(owner: "a", repository: "b", folder: nil))
        await installer.loading?.value
        try await installer.install()
        let new = try XCTUnwrap(setup.library.entries.first).package
        XCTAssertEqual(new.key, old.key)
        XCTAssertNil(setup.defaults.object(forKey: "permissions.\(new.key)"))
        XCTAssertNotEqual(try setup.library.linkID(for: new), oldLink)
    }

    @MainActor func testCancellingLeavesNothing() async throws {
        let setup = try Setup()
        defer { setup.remove() }
        let installer = NoodletInstaller(library: setup.library, fetch: StandInGitHub(try htmlNoodlet("Path")).fetch)
        installer.ask(GitHubNoodlet(owner: "a", repository: "b", folder: nil))
        await installer.loading?.value
        guard case .ready(let download) = installer.state else { return XCTFail("\(installer.state)") }
        installer.cancel()
        XCTAssertFalse(FileManager.default.fileExists(atPath: download.package.url.path))
        XCTAssertNil(installer.source)
        setup.library.scan()
        XCTAssertTrue(setup.library.entries.isEmpty)
    }

    func testAFolderOfARepoIsTakenAlone() async throws {
        let files = try htmlNoodlet("One").reduce(into: ["README.md": Data()]) { $0["games/one/" + $1.key] = $1.value }
            .merging(["games/one-more/index.html": Data()]) { $1 }
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: stage) }
        let download = try await GitHubNoodlet(owner: "a", repository: "b", folder: "games/one")
            .download(into: stage, fetch: StandInGitHub(files).fetch)
        XCTAssertEqual(try download.package.names(), ["index.html", "noodlet.json"])
    }

    func testWhatCannotBeInstalledIsRefused() async throws {
        let good = try htmlNoodlet("One")
        func refusal(_ github: StandInGitHub, file: StaticString = #filePath, line: UInt = #line) async -> String {
            let stage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: stage) }
            do {
                _ = try await GitHubNoodlet(owner: "a", repository: "b", folder: nil).download(into: stage, fetch: github.fetch)
                XCTFail("Installed", file: file, line: line)
                return ""
            } catch { return error.localizedDescription }
        }
        var message = await refusal(StandInGitHub(["README.md": Data()]))
        XCTAssertTrue(message.contains("no noodlet"), message)
        message = await refusal(StandInGitHub(good, status: 404))
        XCTAssertTrue(message.contains("private"), message)
        message = await refusal(StandInGitHub(good, status: 403))
        XCTAssertTrue(message.contains("later"), message)
        let large = StandInGitHub(good, sizes: ["index.html": GitHubNoodlet.maximumSize + 1])
        message = await refusal(large)
        XCTAssertTrue(message.contains("large"), message)
        XCTAssertFalse(large.asked.contains { $0.host == "raw.githubusercontent.com" }, "Refused before any file is fetched")
        message = await refusal(StandInGitHub(good, modes: ["index.html": "120000"]))
        XCTAssertTrue(message.contains("link"), message)
        message = await refusal(StandInGitHub(good.merging(["a.bin": Data("version https://git-lfs.github.com/spec/v1\noid x".utf8)]) { $1 }))
        XCTAssertTrue(message.contains("LFS"), message)
        message = await refusal(StandInGitHub(good, truncated: true))
        XCTAssertTrue(message.contains("large"), message)
    }

    @MainActor private struct Setup {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "GitHubInstallTests." + UUID().uuidString
        let defaults: UserDefaults
        let library: AppletLibrary
        init() throws {
            defaults = UserDefaults(suiteName: suite)!
            library = botLibrary(root: root, defaults: defaults)
        }
        func remove() {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
    }
}

/// GitHub's answers for one repo holding `files`, with nothing sent anywhere.
final class StandInGitHub: @unchecked Sendable {
    static let commit = "4f2c91a0000000000000000000000000000000aa"
    private let files: [String: Data], status: Int, sizes: [String: Int], modes: [String: String], truncated: Bool
    private let lock = NSLock()
    private var urls: [URL] = []
    var asked: [URL] { lock.withLock { urls } }

    init(_ files: [String: Data], status: Int = 200, sizes: [String: Int] = [:], modes: [String: String] = [:], truncated: Bool = false) {
        self.files = files; self.status = status; self.sizes = sizes; self.modes = modes; self.truncated = truncated
    }

    @Sendable func fetch(_ url: URL) async throws -> (Data, Int) {
        lock.withLock { urls.append(url) }
        guard status == 200 else { return (Data(), status) }
        let answer: Any
        if url.path.hasSuffix("/commits/HEAD") {
            answer = ["sha": Self.commit, "commit": ["committer": ["date": "2026-12-27T10:00:00Z"]]] as [String: Any]
        } else if url.path.hasSuffix("/git/trees/\(Self.commit)") {
            let tree = files.map { name, data in
                ["path": name, "mode": modes[name] ?? "100644", "type": "blob", "size": sizes[name] ?? data.count] as [String: Any]
            }
            answer = ["tree": tree + [["path": "art", "mode": "040000", "type": "tree"]], "truncated": truncated] as [String: Any]
        } else {
            let name = url.path.components(separatedBy: "/\(Self.commit)/").last ?? ""
            return files[name].map { ($0, 200) } ?? (Data(), 404)
        }
        return (try JSONSerialization.data(withJSONObject: answer), 200)
    }
}
