// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import NoodleMobile
import NoodlePatch
import Testing
import UIKit

/// A .patch or .diff file opens in a review, whose Viewed ticks this phone remembers and whose lines take comments.
@MainActor @Suite struct PatchReviewTests {
    private let diff = """
    diff --git a/Sources/App.swift b/Sources/App.swift
    --- a/Sources/App.swift
    +++ b/Sources/App.swift
    @@ -1,2 +1,3 @@
     let name: String
    +let version: Int
     let build: Int
    diff --git a/Sources/Views/Card.swift b/Sources/Views/Card.swift
    --- a/Sources/Views/Card.swift
    +++ b/Sources/Views/Card.swift
    @@ -1 +1 @@
    -struct Card {}
    +struct Card: View {}
    diff --git a/README.md b/README.md
    --- a/README.md
    +++ b/README.md
    @@ -1 +1 @@
    -# App
    +# The App

    """

    private let bot = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Wren", provider: "claude"),
                              createdAt: Date(timeIntervalSince1970: 0))

    private func file(_ name: String, mediaType: String = "application/octet-stream", voice: Bool = false,
                      url: String? = nil) -> LinkAttachment {
        LinkAttachment(id: UUID(), filename: name, mediaType: mediaType, byteCount: 1,
                       voice: voice ? LinkVoice(transcript: nil, duration: 1, waveform: [], localeIdentifier: nil) : nil,
                       url: url.flatMap(URL.init(string:)))
    }

    @Test func patchesAreToldByNameOrMediaType() {
        #expect(file("change.patch").isPatchFile)
        #expect(file("CHANGE.DIFF").isPatchFile)
        #expect(file("change", mediaType: "text/x-patch").isPatchFile)
        #expect(!file("notes.txt", mediaType: "text/plain").isPatchFile)
        #expect(!file("change.patch", voice: true).isPatchFile)
        #expect(!file("change.patch", url: "https://example.com/change.patch").isPatchFile)
    }

    @Test func filesAreGroupedByFolderFilteredAndHiddenOnceViewed() throws {
        let model = PatchReviewModel(patch: try #require(Patch(diff)), viewed: []) { _ in }
        #expect(model.folders.map(\.path) == ["", "Sources", "Sources/Views"])
        #expect(model.folders.map { $0.files.map(\.name) } == [["README.md"], ["App.swift"], ["Card.swift"]])

        model.filter = "card"
        #expect(model.folders.map(\.path) == ["Sources/Views"])
        model.filter = ""

        model.setViewed("README.md", true)
        #expect(model.viewedCount == 1)
        #expect(model.folders.first?.viewed == 1)
        model.hidesViewed = true
        #expect(model.folders.map(\.path) == ["Sources", "Sources/Views"])
    }

    @Test func viewedFilesAreRememberedOnThisPhonePerAttachment() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        let patch = file("change.patch"), other = file("other.patch")
        let thread = HubThread.bot(bot)
        let model = PatchReviewModel(patch: try #require(Patch(diff)), viewed: chats.viewedPatchFiles(patch, in: thread)) {
            chats.saveViewedPatchFiles($0, for: patch, in: thread)
        }
        model.setViewed("Sources/App.swift", true)
        model.setViewed("README.md", true)
        model.setViewed("README.md", false)

        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(relaunched.viewedPatchFiles(patch, in: thread) == ["Sources/App.swift"])
        #expect(relaunched.viewedPatchFiles(other, in: thread) == [])
    }

    // MARK: Picking lines

    private let long = """
    diff --git a/Sources/App.swift b/Sources/App.swift
    --- a/Sources/App.swift
    +++ b/Sources/App.swift
    @@ -1,3 +1,4 @@
     one
    -two
    +two again
    +three
     four
    @@ -20,2 +21,2 @@
     twenty
    -last
    +the last

    """

    /// Two hunks of 20-point lines, the second under its header, as the list lays them out.
    private var frames: [Int: [Int: CGRect]] { [0: lines(5, from: 100), 1: lines(3, from: 230)] }

    private func lines(_ count: Int, from top: CGFloat) -> [Int: CGRect] {
        var frames: [Int: CGRect] = [:]
        for line in 0..<count { frames[line] = CGRect(x: 0, y: top + CGFloat(line) * 20, width: 300, height: 20) }
        return frames
    }

    /// A drag starts on the line under the finger, wherever on it, and not on a hunk's header or past the lines.
    @Test func aDragStartsAnywhereOnALine() throws {
        let number = try #require(PatchReviewModel.line(at: CGPoint(x: 4, y: 125), in: frames))
        #expect(number.hunk == 0 && number.line == 1)
        let code = try #require(PatchReviewModel.line(at: CGPoint(x: 280, y: 255), in: frames))
        #expect(code.hunk == 1 && code.line == 1)
        #expect(PatchReviewModel.line(at: CGPoint(x: 100, y: 215), in: frames)?.line == nil)
        #expect(PatchReviewModel.line(at: CGPoint(x: 100, y: 40), in: frames)?.line == nil)
    }

    /// A drag picks up or down from the line it started on, stays in that hunk however far it goes, and keeps what it
    /// picked once the finger lifts.
    @Test func aDragPicksLinesWithinItsHunk() throws {
        let model = PatchReviewModel(patch: try #require(Patch(long)), viewed: []) { _ in }
        let path = "Sources/App.swift"
        model.beginDrag(path: path, hunk: 0, line: 2)
        #expect(model.selection?.lines == (2...2))
        #expect(model.canDragOn(down: true) && model.canDragOn(down: false))
        model.drag(to: 165, in: frames)
        #expect(model.selection?.lines == (2...3))
        model.drag(to: 105, in: frames)
        #expect(model.selection?.lines == (0...2))
        #expect(!model.canDragOn(down: false))
        // Over the next hunk it stays on its own hunk's last line, and the list has nothing more to scroll to.
        model.drag(to: 260, in: frames)
        #expect(model.selection?.hunk == 0 && model.selection?.lines == (2...4))
        #expect(!model.canDragOn(down: true))
        #expect(model.selectedCount(in: path) == 3)
        #expect(model.selectedCount(in: "README.md") == 0)

        model.endDrag()
        model.drag(to: 105, in: frames)
        #expect(model.selection?.lines == (2...4))
        #expect(!model.canDragOn(down: false))
        #expect(model.selectedQuote == "Sources/App.swift:2-4\n+two again\n+three\n four")
    }

    /// A drag scrolls the list only near its top or bottom, faster the nearer, and one that starts there only once it
    /// moves on towards the edge.
    @Test func aDragNearAnEdgeScrolls() {
        func speed(_ y: CGFloat, from start: CGFloat) -> CGFloat {
            PatchReviewModel.scrollSpeed(at: y, from: start, top: 100, bottom: 700)
        }
        #expect(speed(400, from: 300) == 0)
        #expect(speed(650, from: 300) > 0)
        #expect(speed(690, from: 300) > speed(650, from: 300))
        #expect(speed(900, from: 300) == PatchReviewModel.topSpeed)
        #expect(speed(150, from: 300) < 0)
        #expect(speed(20, from: 300) == -PatchReviewModel.topSpeed)
        // Held still near the bottom, or dragged back up from it.
        #expect(speed(680, from: 680) == 0)
        #expect(speed(660, from: 690) == 0)
        #expect(speed(695, from: 680) > 0)
    }

    /// The menu goes over the first line picked while that is in view, and otherwise over the one the finger reached,
    /// so it shows after more than a screenful was picked; under a line with no room above it.
    @Test func theMenuStaysInView() {
        func place(_ anchor: Int, _ head: Int, in lines: [Int: CGRect], from top: CGFloat) -> (Int, Bool) {
            let place = PatchReviewModel.menuPlace(for: .init(path: "a", hunk: 0, anchor: anchor, head: head), in: lines,
                                                   visible: CGRect(x: 0, y: top, width: 300, height: 600), height: 50)
            return (place.line, place.above)
        }
        var lines = self.lines(5, from: 100)
        #expect(place(1, 3, in: lines, from: 0) == (1, true))
        #expect(place(3, 1, in: lines, from: 0) == (1, true))
        #expect(place(0, 4, in: lines, from: 125) == (4, true))
        #expect(place(1, 3, in: lines, from: 110) == (1, false))
        // Scrolled so far away that the list let go of the first line.
        lines[0] = nil
        #expect(place(0, 4, in: lines, from: 0) == (4, true))
    }

    // MARK: Comments

    /// Comments on the patch show under the last line they quote and count on their file, while they wait above the
    /// composer and once sent. Those on the whole patch, or on another file of the conversation, do not.
    @Test func commentsShowUnderTheLinesTheyQuote() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        let patch = file("change.patch"), other = file("other.patch")
        let model = PatchReviewModel(patch: try #require(Patch(diff)), viewed: [], notes: { chats.annotations(on: patch, in: self.bot) }) { _ in }
        #expect(model.comments.isEmpty)

        func comment(_ words: String, on source: LinkAttachment, quote: String?) throws {
            try chats.annotationDrafts.save(AnnotationRequest(sourceAttachmentID: source.id, sourceFilename: source.filename, quote: quote),
                                            comment: words, in: bot.conversationID)
        }
        model.drag(path: "Sources/App.swift", hunk: 0, from: 0, to: 1)
        let quote = try #require(model.selectedQuote)
        try comment("Why both?", on: patch, quote: quote)
        try comment("Looks good", on: patch, quote: nil)
        try comment("Not this one", on: other, quote: quote)
        #expect(Set(model.comments.keys) == ["Sources/App.swift"])
        let waiting = try #require(model.comments["Sources/App.swift"])
        #expect(waiting.map(\.text) == ["Why both?"])
        #expect(waiting.first?.hunk == 0 && waiting.first?.line == 1)

        _ = try chats.queue("Two things", files: chats.annotationDrafts.take(in: bot.conversationID), to: bot)
        #expect(chats.annotationDrafts.drafts(in: bot.conversationID).isEmpty)
        #expect(model.comments["Sources/App.swift"] == waiting)

        try comment("Rename it", on: patch, quote: quote)
        #expect(model.comments["Sources/App.swift"]?.map(\.text) == ["Why both?", "Rename it"])
    }
}
