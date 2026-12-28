// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodleCore
import XCTest

/// Where each harness keeps its account inside a home: one table, which profiles, bots' logins and their sandboxes
/// all read, on the Mac and the server alike.
final class HarnessAccountFolderTests: XCTestCase {
    func testEachHarnessKeepsItsAccountInItsOwnFolder() {
        XCTAssertEqual(HarnessProvider.codex.accountFolder, ".codex")
        XCTAssertEqual(HarnessProvider.claudeCode.accountFolder, ".claude")
        XCTAssertEqual(HarnessProvider.fx.accountFolder, ".fx")
        XCTAssertEqual(HarnessProvider.grokBuild.accountFolder, ".grok")
        XCTAssertEqual(HarnessProvider.muse.accountFolder, ".config/muse")
        XCTAssertEqual(HarnessProvider.openCode.accountFolder, ".local/share/opencode")
        XCTAssertEqual(HarnessProvider.antigravity.accountFolder, ".gemini/antigravity-cli")
        XCTAssertEqual(HarnessProvider.copilot.accountFolder, ".copilot")
        XCTAssertEqual(HarnessProvider.devin.accountFolder, ".local/share/devin")
        XCTAssertNil(HarnessProvider.apple.accountFolder, "Apple Intelligence has no account")
    }
}
