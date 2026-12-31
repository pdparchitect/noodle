// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleEmoji

final class EmojiCompletionTests: XCTestCase {
    private func request(_ text: String, recent: [String] = []) -> EmojiCompletion? {
        EmojiCompletion.request(in: text, selection: NSRange(location: text.utf16.count, length: 0), recent: recent)
    }

    func testOpensAtWordBoundariesOnly() {
        for text in [":s", ":pi", ":ok", "OK :sm", "(:sm", "[:sm", "{:sm", "\n:sm", "😋 :Sm"] {
            XCTAssertNotNil(request(text), text)
        }
        for text in [":", ":)", ":D", ":p", "OK :P", ":o", ":x", ":1", "10:30", "https://", "note:this", "a:smile:", "😋:sm", ":znotanemoji"] {
            XCTAssertNil(request(text), text)
        }
        XCTAssertNil(EmojiCompletion.request(in: ":sm", selection: NSRange(location: 1, length: 1)))
        XCTAssertNil(EmojiCompletion.request(in: ":sm", selection: NSRange(location: 7, length: 0)))
    }

    func testCodeAndUnfinishedFences() {
        for text in ["before ` :sm", "``a ` :sm", "```swift\n :smile:", "~~~\r\n:sm", "    :sm", "````\n```\n:sm"] {
            XCTAssertNil(request(text), text)
        }
        for text in ["`x` :sm", "``a ` b`` :sm", "```swift\n\n```\n:sm", "~~~\r\n~~~\r\n:sm"] {
            XCTAssertNotNil(request(text), text)
        }
    }

    func testRanksNamesBeforeTagsAndRecentlyUsedWithinEachGroup() {
        XCTAssertEqual(request(":sm")?.matches.prefix(2).map(\.emoji), ["😄", "😏"])
        XCTAssertEqual(request(":happy")?.matches.first?.emoji, "😄")
        XCTAssertEqual(request(":sm", recent: ["😀", "😏"])?.matches.first?.emoji, "😏")
        XCTAssertEqual(request(":smile", recent: ["😃"])?.matches.first?.emoji, "😄")
        XCTAssertEqual(request(":thumbsup")?.matches.first?.emoji, "👍")
        XCTAssertTrue(request(":smi")!.matches.count <= request(":sm")!.matches.count)
    }

    func testOnlyExactNamesWithAClosingColonExpand() {
        for (name, emoji) in [("smile", "😄"), ("SMILE", "😄"), ("thumbsup", "👍"), ("+1", "👍"), ("heart", "❤️")] {
            let found = request("Hello :\(name):")
            XCTAssertEqual(found?.isComplete, true)
            XCTAssertEqual(found?.matches.map(\.emoji), [emoji])
        }
        XCTAssertEqual(request(":smile")?.isComplete, false)
        XCTAssertNil(request(":happy:"))
        XCTAssertNil(request(":sm:"))
    }

    func testEveryCataloguedAliasExpandsToItsEmoji() {
        var names = Set<String>()
        for row in emojiNames.split(separator: "\n") {
            let fields = row.split(separator: " ")
            for alias in fields[1].split(separator: ",") {
                XCTAssertTrue(names.insert(String(alias)).inserted, String(alias))
                XCTAssertEqual(request(":\(alias):")?.matches.first?.emoji, String(fields[0]), String(alias))
            }
        }
    }

    func testUTF16SelectionIncludesTheWholeEditedName() throws {
        let text = "🧑🏽‍💻 (:smile:) ok"
        let caret = NSRange(location: "🧑🏽‍💻 (:sm".utf16.count, length: 0)
        let found = try XCTUnwrap(EmojiCompletion.request(in: text, selection: caret))
        XCTAssertEqual(found.query, "sm")
        XCTAssertEqual((text as NSString).replacingCharacters(in: found.range, with: "😄"), "🧑🏽‍💻 (😄) ok")
    }
}
