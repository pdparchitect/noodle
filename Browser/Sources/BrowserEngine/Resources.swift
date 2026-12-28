// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

public enum BrowserResources {
    public static let bundle = resolve(in: .main)

    static func resolve(in application: Bundle) -> Bundle {
        // SwiftPM's native accessor can look beside the app or in the build tree.
        // Packaged apps keep their resources inside the signed sandbox boundary.
        if let resources = application.resourceURL,
           let bundled = Bundle(url: resources.appendingPathComponent("NoodleBrowser_BrowserEngine.bundle")) {
            return bundled
        }
        return Bundle.module
    }
}
