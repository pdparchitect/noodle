// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Network
import XCTest
@testable import NoodletRuntime
@testable import NoodletWeb

/// The public web is open to every noodlet. This device and the network it is on are open only
/// to one that declares local-network and that the person allowed.
@MainActor final class WebNetworkLocalTests: XCTestCase {
    /// Answers every request with `body`, "ok" unless given, on this Mac's loopback address, to
    /// anyone. `length` is the size it claims, if not the body's.
    private func server(body: Data = Data("ok".utf8), length: Int? = nil) async throws -> UInt16 {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let head = "HTTP/1.1 200 OK\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: \(length ?? body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .main)
        addTeardownBlock { listener.cancel() }
        await fulfillment(of: [ready], timeout: 5)
        return try XCTUnwrap(listener.port?.rawValue)
    }

    func testLocalNetworkIsKnownAsAPermission() throws {
        var manifest = NoodletManifest(title: "Remote")
        manifest.permissions = ["local-network"]
        XCTAssertNoThrow(try manifest.validate())
        XCTAssertFalse(manifest.streams, "the Hub never streams a noodlet that asks for the network it is on")
    }

    func testTheDeviceAndItsNetworkStayClosedUnlessAllowed() async {
        let network = WebNetwork(localNetwork: false)
        for url in ["http://127.0.0.1:9/", "http://127.1:9/", "http://2130706433:9/", "http://localhost:9/",
                    "http://[::1]:9/", "http://[::ffff:127.0.0.1]:9/", "http://0.0.0.0:9/"] {
            do {
                _ = try await network.fetch(["id": "local", "url": url])
                XCTFail("\(url) was fetched")
            } catch {
                XCTAssertEqual(error.localizedDescription, WebNetwork.localRefusal, url)
            }
        }
    }

    func testAllowedTheNetworkItIsOnIsOpen() async throws {
        let port = try await server()
        let answer = try await WebNetwork(localNetwork: true).fetch(["id": "local", "url": "http://127.0.0.1:\(port)/"])
        let file = try XCTUnwrap(answer["file"] as? URL)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try Data(contentsOf: file), Data("ok".utf8))
    }

    /// Nothing to declare and nothing to allow for the public web; a name that leads nowhere
    /// fails as it would in a browser.
    func testThePublicWebIsOpenWithoutAsking() async {
        do {
            _ = try await WebNetwork(localNetwork: false).fetch(["id": "web", "url": "https://noodlet.invalid/"])
            XCTFail("a name that leads nowhere answered")
        } catch {
            XCTAssertNotEqual(error.localizedDescription, WebNetwork.localRefusal)
            XCTAssertFalse(error.localizedDescription.contains("noodlet.json"), error.localizedDescription)
        }
    }

    func testAddressesAreSortedIntoPublicAndLocal() {
        for local in ["127.0.0.1", "10.1.2.3", "172.16.0.1", "192.168.1.1", "169.254.1.1", "100.64.0.1", "0.0.0.0",
                      "224.0.0.1", "255.255.255.255", "::1", "::", "fe80::1", "fd00::1", "ff02::1", "::ffff:192.168.1.1",
                      "64:ff9b::a00:1"] {
            XCTAssertFalse(WebNetwork.isPublic(address: local), local)
        }
        for open in ["93.184.215.14", "8.8.8.8", "2606:2800:21f:cb07:6820:80da:af6b:8b2c", "::ffff:8.8.8.8", "64:ff9b::808:808"] {
            XCTAssertTrue(WebNetwork.isPublic(address: open), open)
        }
    }

    func testARedirectToTheLocalNetworkIsNotFollowedUnlessAllowed() {
        func follows(localNetwork: Bool) -> Bool {
            let policy = RedirectPolicy(mode: "follow", localNetwork: localNetwork)
            let from = HTTPURLResponse(url: URL(string: "https://example.com/")!, statusCode: 302, httpVersion: nil, headerFields: nil)!
            var followed = false
            policy.urlSession(.shared, task: URLSession.shared.dataTask(with: URL(string: "https://example.com/")!),
                              willPerformHTTPRedirection: from, newRequest: URLRequest(url: URL(string: "http://127.0.0.1:9/")!)) {
                followed = $0 != nil
            }
            return followed
        }
        XCTAssertFalse(follows(localNetwork: false))
        XCTAssertTrue(follows(localNetwork: true))
    }

    /// A large download, such as a game's assets, reaches the page whole; one that says it is
    /// larger than the limit is refused before it is downloaded.
    func testALargeResponseReachesThePageWhole() async throws {
        let body = Data((0..<20 * 1_048_576).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 16) })
        let port = try await server(body: body)
        let tooLarge = try await server(body: Data(count: 4096), length: WebNetwork.responseLimit + 1)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noodlet")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("<title>Page</title>".utf8).write(to: root.appendingPathComponent("index.html"))
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var manifest = NoodletManifest(title: "Page")
        manifest.permissions = ["local-network"]
        let page = NoodletPage(root: root, manifest: manifest, store: MemoryStore(), dataStore: .nonPersistent(),
                               frame: CGRect(x: 0, y: 0, width: 320, height: 240), localNetwork: true) { _, _ in }
        defer { page.stop() }
        try await page.load()
        let answer = try await page.evaluate("""
            const response = await noodle.fetch('http://127.0.0.1:\(port)/game.pck');
            const bytes = new Uint8Array(await response.arrayBuffer());
            let sum = 0;
            for (let i = 0; i < bytes.length; i += 4093) sum = (sum + bytes[i] * (i % 251)) % 1000003;
            const refused = await fetch('http://127.0.0.1:\(tooLarge)/').then(() => 'fetched', error => error.message);
            return [response.status, bytes.length, sum, refused];
            """)
        var sum = 0
        for i in stride(from: 0, to: body.count, by: 4093) { sum = (sum + Int(body[i]) * (i % 251)) % 1_000_003 }
        XCTAssertEqual(answer, #"[200,\#(body.count),\#(sum),"Error: Response exceeds 1 GiB."]"#)
    }

    /// What the page loads itself, outside fetch, keeps to the same rule.
    func testThePagesOwnRequestsKeepToTheSameRule() async throws {
        let port = try await server()
        for allowed in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noodlet")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data("<title>Page</title>".utf8).write(to: root.appendingPathComponent("index.html"))
            addTeardownBlock { try? FileManager.default.removeItem(at: root) }
            var manifest = NoodletManifest(title: "Page")
            if allowed { manifest.permissions = ["local-network"] }
            let page = NoodletPage(root: root, manifest: manifest, store: MemoryStore(), dataStore: .nonPersistent(),
                                   frame: CGRect(x: 0, y: 0, width: 320, height: 240), localNetwork: allowed) { _, _ in }
            defer { page.stop() }
            try await page.load()
            let features = try await page.evaluate("return noodle.features")
            XCTAssertEqual(features.contains("\"local-network\""), allowed, features)
            let answer = try await page.evaluate("""
                return await new Promise(done => {
                  const request = new XMLHttpRequest();
                  request.onload = () => done(request.responseText);
                  request.onerror = () => done('blocked');
                  request.open('GET', 'http://127.0.0.1:\(port)/');
                  request.send();
                })
                """)
            XCTAssertEqual(answer, allowed ? "\"ok\"" : "\"blocked\"", "allowed: \(allowed)")
        }
    }

    /// Answers with its count of requests so far, so a kept answer shows as an old number. The path says how:
    /// `/hour` may be kept for an hour, `/never` not at all, `/broken` fails, `/moved` leads to `/quiet`, and
    /// anything else says nothing.
    private func counter() async throws -> (port: UInt16, asked: () -> Int) {
        final class Count: @unchecked Sendable { var value = 0 }
        let count = Count(), listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                count.value += 1
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first ?? ""
                let kept = path == "/hour" ? "Cache-Control: max-age=3600\r\n" : path == "/never" ? "Cache-Control: no-store\r\n" : ""
                let body = "\(count.value)"
                let status = path == "/broken" ? "500 Broken" : path == "/moved" ? "302 Found\r\nLocation: /quiet" : "200 OK"
                connection.send(content: Data("HTTP/1.1 \(status)\r\n\(kept)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8),
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .main)
        addTeardownBlock { listener.cancel() }
        await fulfillment(of: [ready], timeout: 5)
        return (try XCTUnwrap(listener.port?.rawValue), { count.value })
    }

    private func cacheFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func get(_ url: String, in cache: URLCache?, _ more: [String: Any] = [:]) async throws -> String {
        let network = WebNetwork(localNetwork: true, cache: cache)
        let answer = try await network.fetch(["id": "get", "url": url].merging(more) { $1 })
        let file = try XCTUnwrap(answer["file"] as? URL)
        defer { try? FileManager.default.removeItem(at: file) }
        return try String(contentsOf: file, encoding: .utf8)
    }

    /// As in a browser: kept as long as the server says, and the page's own `cache` setting has the last word.
    func testAnswersAreKeptAsTheServerAndThePageSay() async throws {
        let (port, asked) = try await counter(), base = "http://127.0.0.1:\(port)"
        let cache = try XCTUnwrap(WebNetwork.cache(at: cacheFolder()))
        func ask(_ path: String, _ mode: String = "default") async throws -> String {
            try await get(base + path, in: cache, ["cache": mode])
        }
        var answers = [try await ask("/hour"), try await ask("/hour")]
        XCTAssertEqual(answers, ["1", "1"], "Kept for the hour the server gives")
        answers = [try await ask("/hour", "reload"), try await ask("/hour"), try await ask("/hour", "no-store"), try await ask("/hour")]
        XCTAssertEqual(answers, ["2", "2", "3", "2"])
        answers = [try await ask("/quiet"), try await ask("/quiet"), try await ask("/quiet", "force-cache")]
        XCTAssertEqual(answers, ["4", "5", "5"], "Kept without a word from the server, but used only when the page asks")
        answers = [try await ask("/never", "force-cache"), try await ask("/never", "force-cache")]
        XCTAssertEqual(answers, ["6", "7"], "Never kept against the server's word")
        answers = [try await ask("/broken", "force-cache"), try await ask("/broken", "force-cache")]
        XCTAssertEqual(answers, ["8", "9"], "A failure is not kept")
        answers = [try await ask("/moved", "force-cache"), try await ask("/moved", "force-cache")]
        XCTAssertEqual(answers, ["5", "5"], "Found again through a redirect")
        XCTAssertEqual(asked(), 10, "The redirect itself is asked for once")
        do {
            _ = try await ask("/hour", "sometimes")
            XCTFail("An unknown setting was taken")
        } catch { XCTAssertEqual(error.localizedDescription, "Invalid cache mode.") }
    }

    /// Without a connection no name is found, and what the page prefers from the cache still comes from there.
    func testWhatIsKeptIsThereOffline() async throws {
        let url = URL(string: "https://noodlet.invalid/cover")!, cache = try XCTUnwrap(WebNetwork.cache(at: cacheFolder()))
        let network = WebNetwork(cache: cache)
        cache.storeCachedResponse(CachedURLResponse(
            response: HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "5"])!,
            data: Data("cover".utf8)), for: URLRequest(url: url))
        let answer = try await network.fetch(["id": "a", "url": url.absoluteString, "cache": "force-cache"])
        let file = try XCTUnwrap(answer["file"] as? URL)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try Data(contentsOf: file), Data("cover".utf8))
        do {
            _ = try await network.fetch(["id": "b", "url": url.absoluteString])
            XCTFail("Found what is nowhere")
        } catch { XCTAssertEqual(error.localizedDescription, "Could not find noodlet.invalid.") }
    }

    /// One account never sees what another was sent.
    func testWhatIsAskedWithCredentialsIsNeverKept() async throws {
        let (port, _) = try await counter(), url = "http://127.0.0.1:\(port)/hour"
        let cache = try XCTUnwrap(WebNetwork.cache(at: cacheFolder()))
        for header in ["Authorization", "Cookie", "X-API-Key"] {
            let first = try await get(url, in: cache, ["headers": [header: "a"], "cache": "force-cache"])
            let second = try await get(url, in: cache, ["headers": [header: "b"], "cache": "force-cache"])
            XCTAssertNotEqual(first, second, header)
        }
        let kept = [try await get(url, in: cache, ["headers": ["Accept": "text/plain"]]), try await get(url, in: cache, ["headers": ["Accept": "text/plain"]])]
        XCTAssertEqual(kept, ["7", "7"])
    }

    /// Off keeps nothing, and lets go of what was kept.
    func testWithoutALimitNothingIsKept() async throws {
        let (port, _) = try await counter(), url = "http://127.0.0.1:\(port)/hour", folder = cacheFolder()
        _ = try await get(url, in: WebNetwork.cache(at: folder))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertNil(WebNetwork.cache(at: folder, limit: 0))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let answers = [try await get(url, in: nil), try await get(url, in: nil)]
        XCTAssertEqual(answers, ["2", "3"])
    }

    /// The page's fetch passes its `cache` setting on.
    func testThePagesFetchUsesTheCache() async throws {
        let (port, asked) = try await counter()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noodlet")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("<title>Page</title>".utf8).write(to: root.appendingPathComponent("index.html"))
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let page = NoodletPage(root: root, manifest: NoodletManifest(title: "Page"), store: MemoryStore(), dataStore: .nonPersistent(),
                               localNetwork: true, cache: WebNetwork.cache(at: cacheFolder())) { _, _ in }
        defer { page.stop() }
        try await page.load()
        let answer = try await page.evaluate("""
            const ask = async cache => (await fetch('http://127.0.0.1:\(port)/quiet', {cache})).text();
            return [await ask('default'), await ask('force-cache'), await ask('no-store')];
            """)
        XCTAssertEqual(answer, #"["1","1","2"]"#)
        XCTAssertEqual(asked(), 2)
    }
}
