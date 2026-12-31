// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if !os(Windows)
@testable import CommandOutput
import XCTest

@MainActor final class ShellCompletionTests: XCTestCase {
    private let shell = ShellCompletion("example", commands: [
        CommandSyntax("item [list] [--person <person>]", "Lists items."),
        CommandSyntax("item edit <item> on|off [--person <person>] [--field <field> ...]", "Changes an item."),
        CommandSyntax("import <file>", "Reads a file."),
        CommandSyntax("export <folder>", "Writes a folder."),
    ])

    func testStaticCompletionNeedsNoService() async {
        let inputs: [([String], ShellCompletion.Candidates)] = [
            (["item"], .words(["edit", "list"])),
            (["item", "--p"], .words(["--person"])),
            (["item", "list", "--f"], .words([])),
            (["item", "edit", "One"], .words(["off", "on"])),
            (["item", "edit", "One", "--person", "Ada", "on", "--p"], .words([])),
            (["item", "edit", "One", "--field", "a=b", "on", "--f"], .words(["--field"])),
            (["import"], .files), (["export"], .folders), (["--config"], .files),
        ]
        for (words, expected) in inputs {
            let cursor = words.last?.hasPrefix("--") == true && words.last != "--config" ? words.count - 1 : words.count
            let result = await shell.candidates(words, at: cursor) { _, _ in XCTFail("Unexpected lookup"); return [] }
            XCTAssertEqual(result, expected, "\(words)")
        }
    }

    func testContextAndShellCharacters() async {
        let words = ["item", "edit", "A", "--person", "A B", "--config", "/tmp/a b"]
        let result = await shell.candidates(words, at: 2) { kind, context in
            XCTAssertEqual(kind, "<item>")
            XCTAssertEqual(context.configuration?.path, "/tmp/a b")
            XCTAssertEqual(context.person, "A B")
            return ["A\nsecond suggestion", "B", "Ada's $HOME; *", "Ada's $HOME; *"]
        }
        XCTAssertEqual(result, .words(["Ada's $HOME; *"]))
        XCTAssertEqual(ShellCompletion.unquote(#"Ada\'s\ \$HOME\;\ \*"#), "Ada's $HOME; *")
        XCTAssertEqual(ShellCompletion.unquote(#""one folder/file""#), "one folder/file")
    }
}
#endif
