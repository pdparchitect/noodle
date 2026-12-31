// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

final class CommandPaletteTests: XCTestCase {
    private typealias Entry = CommandPaletteEntry<String>

    private let entries: [Entry] = [
        Entry(id: "alfred", kind: .bot, title: "Alfred", keywords: ["Butler for the house"]),
        Entry(id: "team", kind: .group, title: "Launch Team", keywords: ["Alfred", "Blake"]),
        Entry(id: "kali", kind: .machine, title: "Kali"),
        Entry(id: "archive", kind: .command, title: "Archive Bot", keywords: ["Alfred"]),
        Entry(id: "new", kind: .command, title: "New Bot"),
        Entry(id: "research", kind: .browser, title: "Research"),
    ]

    private func ids(_ text: String) -> [String] { CommandPalette.results(entries, for: text).map(\.id) }

    func testAPrefixNarrowsToOneKind() {
        XCTAssertEqual(CommandPaletteQuery(">arch"), CommandPaletteQuery(scope: .commands, term: "arch"))
        XCTAssertEqual(CommandPaletteQuery("@ al"), CommandPaletteQuery(scope: .bots, term: "al"))
        XCTAssertEqual(CommandPaletteQuery("#"), CommandPaletteQuery(scope: .groups, term: ""))
        XCTAssertEqual(CommandPaletteQuery("!ka"), CommandPaletteQuery(scope: .library, term: "ka"))
        XCTAssertEqual(CommandPaletteQuery(" al "), CommandPaletteQuery(scope: nil, term: "al"))
        // Only the first character is a prefix.
        XCTAssertEqual(CommandPaletteQuery("a>b"), CommandPaletteQuery(scope: nil, term: "a>b"))
    }

    func testConversationCompletionFollowsTheSelectedNameAndKeepsItsSpelling() {
        for (typed, name, kind, suffix, accepted) in [
            ("emm", "Emma", CommandPaletteKind.bot, "a", "Emma"),
            ("@emm", "Émma", .bot, "a", "@Émma "),
            ("@Émm", "EMMA", .bot, "A", "@EMMA "),
            ("#launch t", "Launch Team", .group, "eam", "#Launch Team "),
            ("Launch ", "Launch Team", .group, "Team", "Launch Team"),
            ("@ ann l", "Ann Lee", .bot, "ee", "@Ann Lee "),
        ] {
            let offer = CommandPalette.completion(in: typed, for: Entry(id: name, kind: kind, title: name))
            XCTAssertEqual(offer?.suffix, suffix, typed)
            XCTAssertEqual(offer?.replacement, accepted, typed)
        }
    }

    func testOnlyAPartialConversationNameOffersCompletion() {
        for (input, index) in [("", 0), ("@", 0), ("#", 1), ("@Alfred ", 0), ("alfred", 0),
                               ("#al", 0), ("@la", 1), ("fred", 0), ("butler", 0), ("#alf", 1),
                               ("@Alfred hello", 0), ("!ka", 2), (">ar", 3), ("res", 5), ("la ", 1)] {
            XCTAssertNil(CommandPalette.completion(in: input, for: entries[index]), input)
        }
    }

    func testBlankShowsEverythingButCommandsAndAPrefixShowsAllOfItsKind() {
        XCTAssertEqual(ids(""), ["alfred", "team", "kali", "research"])
        XCTAssertEqual(ids(">"), ["archive", "new"])
        XCTAssertEqual(ids("@"), ["alfred"])
        XCTAssertEqual(ids("#"), ["team"])
        // Computers and browsers share one prefix.
        XCTAssertEqual(ids("!"), ["kali", "research"])
    }

    /// @ or #, a whole name and then more words is a message to it, unless the words are more of another's name.
    func testANameAndTextFindsWhoTheMessageIsFor() {
        XCTAssertEqual(ids("@alfred have a look"), ["alfred"])
        XCTAssertEqual(ids("@ALFRED, have a look"), ["alfred"])
        XCTAssertEqual(ids("#launch team are we ready?"), ["team"])
        for text in ["alfred have a look", "@alf have a look", "@alfreds have a look", "@launch team ready?", "!kali hello", ">new bot hello"] {
            XCTAssertEqual(ids(text), [], text)
        }
        let entries = [
            Entry(id: "lucky", kind: .bot, title: "Lucky"),
            Entry(id: "starling", kind: .bot, title: "Lucky Starling"),
            Entry(id: "other", kind: .bot, title: "Zoe"),
            Entry(id: "zoe", kind: .bot, title: "Zoé"),
        ]
        func found(_ text: String) -> [String] { CommandPalette.results(entries, for: text).map(\.id) }
        XCTAssertEqual(found("@lucky star"), ["starling"], "Still typing the longer name")
        XCTAssertEqual(found("@lucky starling hello"), ["starling"])
        XCTAssertEqual(found("@lucky hello"), ["lucky"])
        XCTAssertEqual(found("@zoe hello"), ["other", "zoe"], "Two of one name are both offered")
    }

    func testTitlesThatStartWithTheTermComeFirstThenWordsThenAnywhereThenKeywords() {
        let entries = [
            Entry(id: "keyword", kind: .bot, title: "Zed", keywords: ["Archivist"]),
            Entry(id: "inside", kind: .bot, title: "Search Archives"),
            Entry(id: "word", kind: .bot, title: "Old Archive"),
            Entry(id: "start", kind: .bot, title: "Archive"),
            Entry(id: "middle", kind: .bot, title: "Unarchived"),
        ]
        XCTAssertEqual(CommandPalette.results(entries, for: "arch").map(\.id), ["start", "inside", "word", "middle", "keyword"])
    }

    func testConversationsComeBeforeComputersAndCommandsWhenEquallyGood() {
        let entries = [
            Entry(id: "command", kind: .command, title: "Kick"),
            Entry(id: "computer", kind: .machine, title: "Kali"),
            Entry(id: "group", kind: .group, title: "Kitchen"),
            Entry(id: "bot", kind: .bot, title: "Kim"),
        ]
        // Bots and groups keep the order they were given, which is the most recent first.
        XCTAssertEqual(CommandPalette.results(entries, for: "k").map(\.id), ["group", "bot", "computer", "command"])
    }

    func testCaseAndAccentsNeverMatter() {
        let entries = [Entry(id: "cafe", kind: .bot, title: "Café Bot")]
        XCTAssertEqual(CommandPalette.results(entries, for: "CAFE").map(\.id), ["cafe"])
    }

    func testCommandsAreFoundByWhatTheyActOn() {
        XCTAssertEqual(ids("alfred"), ["alfred", "team", "archive"])
        XCTAssertEqual(ids(">alfred"), ["archive"])
        XCTAssertEqual(ids("@blake"), [])
    }

    func testCommandPaletteIsCommandKByDefault() {
        XCTAssertEqual(KeyboardShortcutPreferences().binding(for: .commandPalette)?.displayName, "⌘K")
    }
}
