// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleSettingsUI

/// What Applet, Browser and Computer say about the apps they are companions of.
@MainActor final class ParentAppTests: XCTestCase {
    func testAReleaseInstallsWhatTheWebsiteOffers() {
        XCTAssertEqual(ParentApp.noodle.installURL(for: "com.pdparchitect.noodle").lastPathComponent, "Noodle-Installer.pkg")
        XCTAssertEqual(ParentApp.hub.installURL(for: "com.pdparchitect.noodle.hub").lastPathComponent, "Noodle-Hub-Installer.pkg")
    }

    /// A development build pairs with development apps, which are built rather than downloaded.
    func testADevelopmentBuildLinksToTheSource() {
        XCTAssertEqual(ParentApp.noodle.installURL(for: "com.pdparchitect.noodle.local").host(), "github.com")
        for app in ParentApp.allCases {
            XCTAssertNotEqual(app.installURL(for: "com.pdparchitect.noodle.local").pathExtension, "pkg")
        }
    }

    func testAnAppInTheTrashIsNotInstalled() {
        let app = URL(fileURLWithPath: "/Applications/Noodle.app"), trashed = URL(fileURLWithPath: "/Users/a/.Trash/Noodle.app")
        XCTAssertEqual(ParentApp.installed(among: [trashed, app]), app)
        XCTAssertNil(ParentApp.installed(among: [trashed]))
    }
}
