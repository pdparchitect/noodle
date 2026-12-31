// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import NoodleWPE
import XCTest

final class WPETests: XCTestCase {
    func testSandboxStartupDiagnostics() {
        func problem(_ path: String) -> String? {
            WPEWebKit.sandboxProblem(bubblewrap: URL(fileURLWithPath: path))
        }
        XCTAssertNil(problem("/bin/true"))
        XCTAssertTrue(problem("/bin/false")?.contains("AppArmor") == true)
        XCTAssertTrue(problem("/missing/bwrap")?.contains("bubblewrap package") == true)
    }

    /// The WebKit a Server host carries plays media only through the GStreamer plugins and fetches only through the TLS
    /// module it carries, never a mix of those and the system's.
    func testABundledWebKitUsesOnlyWhatItCarries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let webkit = root.appendingPathComponent("webkit"), data = root.appendingPathComponent("data")
        XCTAssertEqual(WPEWebKit.environment(webkit: webkit, data: data), [:], "Without one, the system's WebKit is used as it is")
        try FileManager.default.createDirectory(at: webkit.appendingPathComponent("lib/gstreamer-1.0"), withIntermediateDirectories: true)
        let expected: [String: String] = [
            "GST_PLUGIN_SYSTEM_PATH_1_0": webkit.path + "/lib/gstreamer-1.0",
            "GST_PLUGIN_PATH_1_0": "",
            "GST_PLUGIN_SCANNER": webkit.path + "/libexec/gst-plugin-scanner",
            "GST_REGISTRY_1_0": data.path + "/gstreamer-registry.bin",
            "GIO_MODULE_DIR": webkit.path + "/lib/gio/modules",
        ]
        XCTAssertEqual(WPEWebKit.environment(webkit: webkit, data: data), expected)
    }

    /// A picture's premultiplied blue, green, red and alpha become a PNG's straight red, green, blue and alpha.
    func testAPictureBecomesAPNGInItsOwnColours() throws {
        // Two pixels: opaque blue, and red at half alpha, premultiplied; each row padded to 12 bytes.
        let pixels = Data([255, 0, 0, 255, 0, 0, 128, 128, 9, 9, 9, 9])
        let png = try WPEPicture(width: 2, height: 1, stride: 12, pixels: pixels).png()
        XCTAssertEqual(Array(png.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        // The header says 2 by 1, 8 bits a channel, RGBA.
        XCTAssertEqual(Array(png[16..<26]), [0, 0, 0, 2, 0, 0, 0, 1, 8, 6])
        XCTAssertThrowsError(try WPEPicture(width: 2, height: 1, stride: 4, pixels: pixels).png())
    }
}
