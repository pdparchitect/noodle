// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import XCTest
import NoodleCore
@testable import Noodle

/// A bot named in a message, with @ or by its full name, shows in colour as a link to its profile; never inside code or a link.
@MainActor final class MessageMentionTests: XCTestCase {
    func testMentionsAreLinkedToTheBotTheyWakeButNotInCodeOrLinks() {
        let lucky = AgentRecord(displayName: "Lucky Starling", harnessIdentifier: "codex")
        let source = "@Lucky Starling, see `Lucky Starling` and [@Lucky Starling](https://example.com). Thanks, Lucky Starling."
        let marked = MessageMention.marked(MessageMarkdownCache.render(source), agents: [lucky], colour: .red)
        let linked = marked.runs.filter { $0.link.flatMap(MessageMention.agent(in:)) != nil }
        XCTAssertEqual(linked.map { String(marked[$0.range].characters) }, ["@Lucky Starling", "Lucky Starling"])
        XCTAssertEqual(linked.first?.link.flatMap(MessageMention.agent(in:)), lucky.id)
        XCTAssertEqual(linked.first?.foregroundColor, .red)
        XCTAssertNil(MessageMention.agent(in: URL(string: "https://example.com")!))
    }
}
