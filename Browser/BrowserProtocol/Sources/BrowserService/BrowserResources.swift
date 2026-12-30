// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import Foundation

public enum BrowserResources {
    public static let bundle = resolve(in: .main)

    static func resolve(in application: Bundle) -> Bundle {
        // SwiftPM's native accessor can look beside the app or in the build tree.
        // Packaged apps keep their resources inside the signed sandbox boundary.
        if let resources = application.resourceURL,
           let bundled = Bundle(url: resources.appendingPathComponent("BrowserProtocol_BrowserService.bundle")) {
            return bundled
        }
        return Bundle.module
    }

    /// The source of one of the scripts that run in pages.
    static func script(_ name: String) throws -> String {
        guard let folder = bundle.url(forResource: "Resources", withExtension: nil) else { throw BrowserError("Missing browser scripts.") }
        return try String(contentsOf: folder.appendingPathComponent(name + ".js"), encoding: .utf8)
    }
}
