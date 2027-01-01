// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import NoodletWeb

@MainActor final class InternetPolicyTests: XCTestCase {
    func testRestrictedPackagePolicyIsIndependentOfOfflineMode() throws {
        let root = FileManager.default.temporaryDirectory
        let url = try NoodletPackageSite.url(UUID().uuidString)
        func headers(offline: Bool, restricted: Bool) -> [String: String] {
            NoodletPackageSite.reply(to: url, method: "GET", range: nil, root: root, offline: offline,
                                     restrictInternet: restricted).headers
        }
        let blocked = headers(offline: false, restricted: true)
        let policy = try XCTUnwrap(blocked["Content-Security-Policy"])
        for directive in ["default-src 'self'", "connect-src 'self'", "frame-src 'none'", "worker-src 'none'", "webrtc 'block'"] {
            XCTAssertTrue(policy.contains(directive))
        }
        XCTAssertEqual(blocked["X-DNS-Prefetch-Control"], "off")
        XCTAssertFalse(try XCTUnwrap(headers(offline: true, restricted: false)["Content-Security-Policy"]).contains("worker-src"))
        XCTAssertEqual(headers(offline: false, restricted: false)["Content-Security-Policy"], "frame-ancestors 'self'")
    }

    func testBlockedWritesStayBlockedAndLocalSavesContinue() async {
        let store = MemoryStore()
        var attempts = 0
        let bridge = NoodletBridge(store: store, localNetwork: true, onInternetAttempt: { attempts += 1 }, log: { _, _ in })
        defer { bridge.stop() }
        let body = ["url": "https://remote.invalid/upload", "method": "POST", "id": "1", "body": "aGk="]
        let (response, error) = await bridge.handle(operation: "fetch", body: body)
        XCTAssertNil(response)
        XCTAssertEqual(error, "Internet access is off for this noodlet.")
        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(bridge.features.contains("local-network"))
        let write = await bridge.handle(operation: "write", body: ["path": "note", "data": "aGk="])
        XCTAssertNil(write.1)
        let read = await bridge.handle(operation: "read", body: ["path": "note"])
        XCTAssertEqual(read.0 as? String, "aGk=")
        let secrets = await bridge.handle(operation: "secret", body: ["action": "names"])
        XCTAssertEqual(secrets.0 as? [String], ["key"])
        XCTAssertEqual(attempts, 1)
    }

    func testLocalRequestAndCancelledPageDoNotAskForInternet() async {
        let bridge = NoodletBridge(store: MemoryStore(), onInternetAttempt: { XCTFail("Unexpected prompt") }, log: { _, _ in })
        let refused = await bridge.handle(operation: "fetch", body: ["id": "one", "url": "http://127.0.0.1/"])
        XCTAssertEqual(refused.1, WebNetwork.localRefusal)
        bridge.stop()
        let stopped = await bridge.handle(operation: "fetch", body: ["id": "two", "url": "https://remote.invalid/"])
        XCTAssertNotNil(stopped.1)
    }

    func testLocalGrantDoesNotFollowAnInternetRedirect() async throws {
        let local = try XCTUnwrap(URL(string: "http://127.0.0.1/start"))
        let remote = try XCTUnwrap(URL(string: "https://remote.invalid/"))
        let attempt = expectation(description: "Internet redirect")
        let policy = RedirectPolicy(mode: "follow", localNetwork: true, onInternetAttempt: { attempt.fulfill() })
        let response = try XCTUnwrap(HTTPURLResponse(url: local, statusCode: 302, httpVersion: nil, headerFields: nil))
        let task = URLSession.shared.dataTask(with: local)
        defer { task.cancel() }
        for url in [local, remote] {
            policy.urlSession(.shared, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: url)) { next in
                XCTAssertEqual(next?.url, url == local ? local : nil)
            }
        }
        await fulfillment(of: [attempt], timeout: 2)
    }
}
