// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import XCTest

final class HarnessVersionPresentationTests: XCTestCase {
    /// What a harness's version line says beside its version, on every app: nothing while current, the newer release
    /// while one is out, and Update required, even before a newer release, when the installed one lacks what Noodle needs.
    func testUpdateBadge() {
        XCTAssertNil(HarnessVersionReport(installedVersion: "2.0.0", latestVersion: "2.0.0").updateBadge)
        XCTAssertNil(HarnessVersionReport(installedVersion: "2.0.0").updateBadge)
        XCTAssertEqual(HarnessVersionReport(installedVersion: "1.0.0", latestVersion: "2.0.0").updateBadge, "Update available — 2.0.0")
        XCTAssertEqual(HarnessVersionReport(installedVersion: "1.0.0", latestVersion: "2.0.0", compatibilityIssue: "Missing --acp").updateBadge,
                       "Update required")
        XCTAssertEqual(HarnessVersionReport(installedVersion: "1.0.0", compatibilityIssue: "Missing --acp").updateBadge, "Update required")
    }

    #if !os(Windows)
    /// Outside Windows the update commands stay the ones run in Terminal, and Antigravity's release is the Mac's.
    func testUnixUpdateCommands() {
        XCTAssertEqual(HarnessVersionPolicy.updateGuide(for: .init(provider: .codex, executablePath: "/fixture/codex")).command,
                       "curl -fsSL https://chatgpt.com/codex/install.sh | sh")
        XCTAssertEqual(HarnessVersionPolicy.updateGuide(for: .init(provider: .claudeCode, executablePath: "/fixture/claude")).command, "claude update")
        XCTAssertEqual(HarnessVersionPolicy.latestURL(for: .init(provider: .antigravity, executablePath: "/fixture/agy"))?.lastPathComponent,
                       "darwin_arm64.json")
    }
    #endif
}
