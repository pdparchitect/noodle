// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubWire
import XCTest

/// A list of harness logins shows a profile on every row or on none, so rows read alike.
final class HarnessProfileLabelTests: XCTestCase {
    private let bedrock = UUID()

    func testEveryLoginShowsItsProfileOnceAnyHasOne() {
        let harnesses = [
            LinkHarness(provider: "claude", providerName: "Claude Code", profileName: nil),
            LinkHarness(provider: "claude", providerName: "Claude Code", profile: bedrock, profileName: "Bedrock"),
            LinkHarness(provider: "codex", providerName: "Codex", profileName: nil),
        ]
        XCTAssertEqual(LinkHarness.profileLabels(harnesses), ["Default", "Bedrock", "Default"])
    }

    func testNoLoginShowsAProfileWhileNoneHasOne() {
        let harnesses = [
            LinkHarness(provider: "claude", providerName: "Claude Code", profileName: nil),
            LinkHarness(provider: "codex", providerName: "Codex", profileName: nil),
        ]
        XCTAssertEqual(LinkHarness.profileLabels(harnesses), [nil, nil])
    }

    /// A bot's profile no longer lent is kept in the list without its name, and is not its harness's own login.
    func testAProfileWithoutItsNameIsNotCalledDefault() {
        let harnesses = [
            LinkHarness(provider: "codex", providerName: "Codex", profile: UUID(), profileName: nil),
            LinkHarness(provider: "codex", providerName: "Codex", profile: bedrock, profileName: "Bedrock"),
        ]
        XCTAssertEqual(LinkHarness.profileLabels(harnesses), [nil, "Bedrock"])
    }

    func testLoginsOtherThanLentHarnessesFollowTheSameRule() {
        XCTAssertEqual(HarnessProfileLabel.labels([(isOwnLogin: true, name: nil), (isOwnLogin: false, name: "Work")]),
                       [HarnessProfileLabel.defaultName, "Work"])
        XCTAssertEqual(HarnessProfileLabel.labels([(isOwnLogin: true, name: nil)]), [nil])
    }
}
