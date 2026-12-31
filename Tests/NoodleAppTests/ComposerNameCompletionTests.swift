// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import XCTest
import NoodleCore
@testable import Noodle

@MainActor final class ComposerNameCompletionTests: XCTestCase {
    private func returnKey(_ flags: NSEvent.ModifierFlags, keyCode: UInt16 = 36) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
                         keyCode: keyCode)!
    }

    /// Return sends; Shift-Return and the keypad's Shift-Enter break the line at the selection. Any other
    /// modifier, or text still being composed by an input method, is left to the editor.
    func testShiftReturnBreaksTheLineAndEverythingElseIsLeftAlone() {
        let editor = NSTextView(frame: .zero)
        editor.isEditable = true
        editor.string = "Hi 👋 world"
        editor.setSelectedRange(NSRange(location: 5, length: 1))
        XCTAssertFalse(ComposerNameCompletion.insertLineBreak(for: returnKey([]), in: editor))
        XCTAssertEqual(editor.string, "Hi 👋 world")
        XCTAssertTrue(ComposerNameCompletion.insertLineBreak(for: returnKey(.shift), in: editor))
        XCTAssertEqual(editor.string, "Hi 👋\nworld")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 6, length: 0))
        XCTAssertTrue(ComposerNameCompletion.insertLineBreak(for: returnKey(.shift, keyCode: 76), in: editor))
        XCTAssertEqual(editor.string, "Hi 👋\n\nworld")
        for flags: NSEvent.ModifierFlags in [.command, .option, [.shift, .command], [.shift, .control]] {
            XCTAssertFalse(ComposerNameCompletion.insertLineBreak(for: returnKey(flags), in: editor), "\(flags)")
        }
        editor.setMarkedText("composing", selectedRange: NSRange(location: 0, length: 0), replacementRange: editor.selectedRange())
        XCTAssertFalse(ComposerNameCompletion.insertLineBreak(for: returnKey(.shift), in: editor))
    }

    /// The @ menu lists the bots, then, below a separator, the people the conversation's bots are shared with.
    func testNameMenuListsPeopleBelowTheBots() {
        let mara = AgentRecord(displayName: "Mara"), mary = AgentRecord(displayName: "Mary")
        let request = AgentNameCompletion.request(in: "@", selection: NSRange(location: 1, length: 0))!
        XCTAssertEqual(ComposerNameCompletion.entries(for: request, agents: [mara, mary], preferredIDs: [mary.id],
                                                      separatesPreferredAgents: true, people: ["Grace"]),
                       [.bot(mary), .separator, .bot(mara), .separator, .person("Grace")])
        XCTAssertEqual(ComposerNameCompletion.entries(for: request, agents: [mara], preferredIDs: [], separatesPreferredAgents: false,
                                                      people: []), [.bot(mara)])
        let grace = AgentNameCompletion.request(in: "@Gr", selection: NSRange(location: 3, length: 0))!
        XCTAssertEqual(ComposerNameCompletion.entries(for: grace, agents: [mara], preferredIDs: [], separatesPreferredAgents: false,
                                                      people: ["Grace", "Bea"]), [.person("Grace")])
    }

    /// The @ menu shows a bot's description on one line, cut to 72 characters.
    func testNameMenuTitlesCollapseAndShortenDescriptions() {
        let mara = AgentRecord(displayName: "Mara", publicDescription: "  Reviews\n ideas.  ")
        XCTAssertEqual(ComposerNameCompletion.menuTitle(for: mara, showDescriptions: false), "Mara")
        XCTAssertEqual(ComposerNameCompletion.menuTitle(for: mara, showDescriptions: true), "Mara  Reviews ideas.")
        XCTAssertEqual(ComposerNameCompletion.menuTitle(for: AgentRecord(displayName: "Ruby"), showDescriptions: true), "Ruby")
        let long = AgentRecord(displayName: "Long", publicDescription: String(repeating: "x", count: 200))
        XCTAssertEqual(ComposerNameCompletion.menuTitle(for: long, showDescriptions: true),
                       "Long  " + String(repeating: "x", count: 72) + "…")
    }

    /// Menu avatars are round, full colour and follow the bot's photo, colour and symbol. Unreadable
    /// photo data falls back to the generated avatar.
    func testNameMenuAvatarsAreRoundAndFollowTheBotsAppearance() throws {
        let photo = NSImage(size: NSSize(width: 80, height: 40), flipped: false) { rect in
            NSColor.systemOrange.setFill()
            rect.fill()
            return true
        }.tiffRepresentation
        let avatar = try XCTUnwrap(ComposerNameCompletion.menuAvatar(for: AgentRecord(displayName: "Mara", avatarImageData: photo)))
        let pixels = try bitmap(avatar)
        XCTAssertLessThan(try XCTUnwrap(pixels.colorAt(x: 0, y: 0)).alphaComponent, 0.1)
        XCTAssertGreaterThan(try XCTUnwrap(pixels.colorAt(x: pixels.pixelsWide / 2, y: pixels.pixelsHigh / 2)).alphaComponent, 0.9)
        XCTAssertFalse(avatar.isTemplate)
        XCTAssertEqual(avatar.size, NSSize(width: 16, height: 16))

        let generated = AgentRecord(displayName: "Generated", accentSeed: 0)
        let generatedImage = try XCTUnwrap(ComposerNameCompletion.menuAvatar(for: generated))
        let generatedPixels = try bitmap(generatedImage)
        XCTAssertEqual(generatedPixels.pixelsWide, 32)
        XCTAssertEqual(generatedPixels.pixelsHigh, 32)
        XCTAssertLessThan(try XCTUnwrap(generatedPixels.colorAt(x: 0, y: 0)).alphaComponent, 0.1)
        XCTAssertGreaterThan(try XCTUnwrap(generatedPixels.colorAt(x: 8, y: 16)).alphaComponent, 0.9)
        var customized = generated
        customized.avatarColorIndex = 2
        XCTAssertGreaterThan(try difference(ComposerNameCompletion.menuAvatar(for: customized), generatedImage), 0.01)
        customized = generated
        customized.avatarSymbolName = "heart.fill"
        XCTAssertGreaterThan(try difference(ComposerNameCompletion.menuAvatar(for: customized), generatedImage), 0.005)
        customized = generated
        customized.avatarImageData = Data([0, 1, 2])
        XCTAssertLessThan(try difference(ComposerNameCompletion.menuAvatar(for: customized), generatedImage), 0.002)
    }

    /// An app with its own agent pictures, such as a mark in its accent, shows them in the menu instead of Noodle's.
    func testTheMenuShowsTheAppsOwnAgentPictureWhenItHasOne() throws {
        let agent = AgentRecord(displayName: "Mara", accentSeed: 0)
        let own = try XCTUnwrap(ComposerNameCompletion { _ in AnyView(Circle().fill(Color.red)) }.menuImage(for: agent))
        XCTAssertEqual(own.size, NSSize(width: 16, height: 16))
        let centre = try XCTUnwrap(try bitmap(own).colorAt(x: 16, y: 16)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(centre.redComponent, 0.9)
        XCTAssertLessThan(centre.greenComponent, 0.5)
        XCTAssertLessThan(try difference(ComposerNameCompletion().menuImage(for: agent), try XCTUnwrap(ComposerNameCompletion.menuAvatar(for: agent))), 0.002,
                          "without one, Noodle's avatar")
    }

    private func withEditor(_ test: (ComposerNameCompletion, NSTextView, UserDefaults) throws -> Void) rethrows {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 480, height: 80),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let editor = ComposerTextView(frame: window.contentView!.bounds)
        window.contentView = editor
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticSpellingCorrectionEnabled = false
        window.makeFirstResponder(editor)
        let suite = "ComposerNameCompletionTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set([String](), forKey: "Noodle.composer.recentEmoji")
        let completion = ComposerNameCompletion(defaults: defaults)
        completion.attach(to: editor, agents: [AgentRecord(displayName: "Ada"), AgentRecord(displayName: "Mara")])
        defer {
            completion.detach()
            window.close()
            defaults.removePersistentDomain(forName: suite)
        }
        try test(completion, editor, defaults)
    }

    private func key(_ code: UInt16, _ characters: String = "") -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private func type(_ text: String, in editor: NSTextView, with completion: ComposerNameCompletion) {
        for character in text {
            XCTAssertFalse(completion.handle(key(0, String(character))))
            editor.insertText(String(character), replacementRange: editor.selectedRange())
        }
    }

    func testKeyboardChoiceKeepsFocusAndUndoRestoresTypedName() {
        withEditor { completion, editor, defaults in
            type("Hi 👋 :sm", in: editor, with: completion)
            XCTAssertTrue(completion.handle(key(125)))
            XCTAssertTrue(completion.handle(key(126)))
            XCTAssertTrue(completion.handle(key(125)))
            XCTAssertTrue(completion.handle(returnKey([])))
            XCTAssertEqual(editor.string, "Hi 👋 😏")
            XCTAssertTrue(editor.window?.firstResponder === editor)
            XCTAssertEqual(defaults.stringArray(forKey: "Noodle.composer.recentEmoji"), ["😏"])
            XCTAssertFalse(completion.handle(returnKey([])), "A second Return belongs to the sender")
            editor.undoManager?.undo()
            XCTAssertEqual(editor.string, "Hi 👋 :sm")
        }
    }

    func testClosingColonAndUndoDoNotOpenAnotherList() {
        withEditor { completion, editor, _ in
            type("(:smile:", in: editor, with: completion)
            XCTAssertEqual(editor.string, "(😄")
            editor.undoManager?.undo()
            XCTAssertEqual(editor.string, "(:smile:")
            XCTAssertFalse(completion.handle(returnKey([])))
        }
    }

    func testEscapeLeavesTheDraftAndTypingAgainNarrowsMentions() {
        withEditor { completion, editor, _ in
            type(":sm", in: editor, with: completion)
            XCTAssertTrue(completion.handle(key(53)))
            XCTAssertEqual(editor.string, ":sm")
            XCTAssertFalse(completion.handle(returnKey([])))
            type(" @ma", in: editor, with: completion)
            XCTAssertTrue(completion.handle(key(48)))
            XCTAssertEqual(editor.string, ":sm Mara ")
        }
    }

    func testDeleteWidensTheListAndTabChoosesTheFirstMatch() {
        withEditor { completion, editor, _ in
            type(":smir", in: editor, with: completion)
            for _ in 0..<2 {
                XCTAssertFalse(completion.handle(key(51, "\u{7f}")))
                editor.deleteBackward(nil)
            }
            XCTAssertTrue(completion.handle(key(48)))
            XCTAssertEqual(editor.string, "😄")
        }
    }

    func testPasteMarkedTextAndCaretChangesStayOutOfTheWay() {
        withEditor { completion, editor, _ in
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            pasteboard.setString(":smile: :sm", forType: .string)
            XCTAssertTrue(editor.readSelection(from: pasteboard, type: .string))
            XCTAssertEqual(editor.string, ":smile: :sm")
            XCTAssertFalse(completion.handle(returnKey([])))
            type(" :sm", in: editor, with: completion)
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            XCTAssertFalse(completion.handle(key(48)))
            editor.setMarkedText(":sm", selectedRange: NSRange(location: 3, length: 0), replacementRange: editor.selectedRange())
            XCTAssertTrue(editor.hasMarkedText())
            XCTAssertFalse(completion.handle(returnKey([])))
            XCTAssertFalse(completion.handle(key(53)))
        }
    }

    private func bitmap(_ image: NSImage) throws -> NSBitmapImageRep {
        NSBitmapImageRep(cgImage: try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
    }

    /// Mean per-channel difference between two images of the same size, from 0 to 1.
    private func difference(_ lhs: NSImage?, _ rhs: NSImage) throws -> CGFloat {
        let a = try bitmap(try XCTUnwrap(lhs)), b = try bitmap(rhs)
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return 1 }
        var total: CGFloat = 0
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide {
                let c = try XCTUnwrap(a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let d = try XCTUnwrap(b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                total += abs(c.redComponent - d.redComponent) + abs(c.greenComponent - d.greenComponent)
                    + abs(c.blueComponent - d.blueComponent) + abs(c.alphaComponent - d.alphaComponent)
            }
        }
        return total / CGFloat(a.pixelsWide * a.pixelsHigh * 4)
    }
}
