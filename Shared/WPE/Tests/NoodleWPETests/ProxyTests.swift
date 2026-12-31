// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleWPE
import NoodletWeb
import XCTest

final class ProxyTests: XCTestCase {
    func testPublicWebPolicyChecksIPv6AndEmbeddedIPv4() {
        for address in ["::1", "fe80::1", "fd00::1", "::ffff:127.0.0.1", "::ffff:192.168.1.1", "64:ff9b::a00:1"] {
            XCTAssertFalse(WebNetwork.isPublic(address: address), address)
        }
        for address in ["2606:2800:21f:cb07:6820:80da:af6b:8b2c", "::ffff:8.8.8.8"] {
            XCTAssertTrue(WebNetwork.isPublic(address: address), address)
        }
    }

    func testPublicAddressesAssignedToThisServerAreLocal() throws {
        let ipv4 = "93.184.215.14", mapped = "::ffff:93.184.215.14", ipv6 = "2606:2800:21f:cb07:6820:80da:af6b:8b2c"
        let snapshot = try XCTUnwrap(WPEWebKit.interfaceAddresses())
        XCTAssertTrue(snapshot.contains(try XCTUnwrap(WPEWebKit.numeric("127.0.0.1"))))
        var local = Set<Data>()
        XCTAssertTrue(WPEWebKit.permits(ipv4) { local })
        local.insert(try XCTUnwrap(WPEWebKit.numeric(ipv4)))
        XCTAssertFalse(WPEWebKit.permits(ipv4) { local })
        XCTAssertFalse(WPEWebKit.permits(mapped) { local })
        XCTAssertTrue(WPEWebKit.permits(ipv6) { local })
        local = [try XCTUnwrap(WPEWebKit.numeric(ipv6)), try XCTUnwrap(WPEWebKit.numeric(mapped))]
        XCTAssertFalse(WPEWebKit.permits(ipv4) { local })
        XCTAssertFalse(WPEWebKit.permits(ipv6) { local })
        local.removeAll()
        XCTAssertTrue(WPEWebKit.permits(ipv4) { local })
        XCTAssertFalse(WPEWebKit.permits(ipv4) { nil })
    }

    // The subprocess serves two loopback origins and never forwards a request. Only the
    // first origin is allowed in this test's WPE process. A redirect needs a fresh decision.
    func testPrivateAndSharedSessionsCheckRedirectsAndRespectLocalAccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ready = root.appendingPathComponent("port")
        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        fixture.arguments = ["-I", "-c", """
            import http.server, pathlib, signal, sys, threading
            signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGTERM})
            class Page(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    if self.path == '/redirect':
                        self.send_response(302)
                        self.send_header('Location', 'http://127.0.0.2:%d/page' % second.server_port)
                    else:
                        self.send_response(200)
                        self.send_header('Content-Type', 'text/html')
                    self.end_headers()
                    self.wfile.write(b'<title>Fixture</title>')
            with http.server.HTTPServer(('127.0.0.1', 0), Page) as first, http.server.HTTPServer(('127.0.0.2', 0), Page) as second:
                threading.Thread(target=second.serve_forever, daemon=True).start()
                pathlib.Path(sys.argv[1]).write_text(str(first.server_port))
                first.serve_forever()
            """, ready.path]
        try fixture.run()
        defer {
            if fixture.isRunning { fixture.terminate() }
            fixture.waitUntilExit()
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: ready.path) {
            try await Task.sleep(for: .milliseconds(30))
        }
        let port = try XCTUnwrap(UInt16(String(contentsOf: ready, encoding: .utf8)))
        nw_start(nil, UUID().uuidString) { String(cString: $0!) == "127.0.0.1" }
        for shared in [false, true] {
            for (path, local, expected) in [("page", false, true), ("redirect", false, false), ("redirect", true, true)] {
                let data = root.appendingPathComponent(UUID().uuidString)
                let cache = data.appendingPathComponent("Cache")
                try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
                var downloads = NWSessionCallbacks()
                let session = shared ? try XCTUnwrap(nw_session_new(data.path, cache.path, data.path, 0, local, &downloads, nil)) : nil
                defer { if let session { nw_session_free(session) } }
                let load = Load()
                var callbacks = NWCallbacks()
                callbacks.navigate = { _, _, _, _ in true }
                callbacks.respond = { _, _, _, _, _, _, _ in 1 }
                callbacks.committed = { _, _ in }
                callbacks.ended = { context, _ in
                    XCTFail("WebKit ended before the page finished loading.")
                    Load.from(context).finish(false)
                }
                callbacks.loaded = { context, error, _ in Load.from(context).finish(error == nil) }
                let context = Unmanaged.passRetained(load)
                defer { context.release() }
                var error: UnsafeMutablePointer<CChar>?
                defer { nw_free(error) }
                let made = data.path.withCString { directory in
                    cache.path.withCString { cacheDirectory in
                        var setup = NWPageSetup()
                        setup.data_directory = directory
                        setup.cache_directory = cacheDirectory
                        setup.width = 320
                        setup.height = 200
                        setup.session = session
                        setup.local_network = local
                        return nw_page_new(&setup, &callbacks, context.toOpaque(), &error)
                    }
                }
                let page = try XCTUnwrap(made, error.map { String(cString: $0) } ?? "Page creation failed.")
                nw_page_load(page, "http://127.0.0.1:\(port)/\(path)")
                await fulfillment(of: [load.done], timeout: 8)
                nw_page_stop(page)
                XCTAssertEqual(load.succeeded, expected, "shared \(shared), local \(local), \(path)")
            }
        }
    }

    // WebKit sends a load-finished event after a failure. Record only the first outcome.
    private final class Load {
        let done = XCTestExpectation(description: "page load")
        var succeeded: Bool?
        static func from(_ context: UnsafeMutableRawPointer?) -> Load {
            Unmanaged<Load>.fromOpaque(context!).takeUnretainedValue()
        }
        func finish(_ success: Bool) {
            guard succeeded == nil else { return }
            succeeded = success
            done.fulfill()
        }
    }
}
