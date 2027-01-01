// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
import Testing
@testable import NoodleWindowsApp

struct LiveViewTests {
    @Test func computerAndNoodletCardsOpenTheirOwnItem() {
        let id = UUID()
        let link = CompanionLink.computer(id, terminal: nil, view: nil)
        #expect(LiveCard.item(in: link.url) == .computer(id))
        #expect(LiveCard.item(in: CompanionLink.noodlet(id).url) == .noodlet(id))
        #expect(LiveCard.item(in: CompanionLink.browser(id, tab: nil).url) == nil)
        #expect(LiveCard.item(in: URL(string: "https://example.com")) == nil)
        #expect(LiveCard.item(in: nil) == nil)
    }

    @Test func hubCardsFollowTheCurrentPlanWithoutRemovingOtherAttachments() throws {
        let id = UUID()
        let links: [URL?] = [CompanionLink.computer(id, terminal: UUID(), view: nil).url,
                             CompanionLink.noodlet(id).url, CompanionLink.browser(id, tab: nil).url,
                             URL(string: "https://example.com"), nil]
        let files = links.map { LinkAttachment(id: UUID(), filename: "item", mediaType: "text/plain", byteCount: 1, url: $0) }
        func shown(_ status: LinkStatus?) -> [Bool] { files.map { $0.isShown(on: status) } }
        var status = LinkStatus(hubName: "Hub", userName: "Ada", planName: "", harnesses: [], endpoints: [])
        let all = [true, true, true, true, true]
        #expect(shown(nil) == all)
        status.offersComputers = false
        #expect(shown(status) == [false, true, true, true, true])
        status.offersNoodlets = false
        #expect(shown(status) == [false, false, true, true, true])
        status.offersComputers = true
        #expect(shown(status) == [true, false, true, true, true])
        status.offersNoodlets = true
        status.streamsNoodlets = false
        #expect(shown(status) == all)

        let data = try JSONEncoder().encode(status)
        var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy["offersComputers"] = nil
        legacy["offersNoodlets"] = nil
        let decoded = try JSONDecoder().decode(LinkStatus.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(shown(decoded) == all)
    }

    @Test func pointerUsesSurfacePointsAndIgnoresLetterbox() {
        let view = CGSize(width: 640, height: 600), size = CGSize(width: 1280, height: 800)
        #expect(SurfaceGeometry.surfacePoint(CGPoint(x: 320, y: 300), in: view, surface: size) == CGPoint(x: 640, y: 400))
        #expect(SurfaceGeometry.surfacePoint(CGPoint(x: 320, y: 10), in: view, surface: size) == nil)
    }

    @Test func multipleNALUnitsAndInvalidLengths() {
        var packet = SurfacePacket(sequence: 1, keyFrame: true, width: 10, height: 10,
                                   parameterSets: [Data([103]), Data([104])], sample: Data([0,0,0,2,101,1,0,0,0,1,6]))
        #expect(packet.annexB == Data([0,0,0,1,103,0,0,0,1,104,0,0,0,1,101,1,0,0,0,1,6]))
        for malformed: [UInt8] in [[], [0], [0,0,0,0], [0,0,0,2,1], [255,255,255,255], [0,0,0,1,1,0]] {
            packet.sample = Data(malformed)
            #expect(packet.annexB == nil)
        }
    }

    @Test func missingMediaFoundationExplainsHowToEnableIt() {
        do {
            _ = try LiveDecoder(open: { _ in -1 })
            Issue.record("Expected the decoder to fail")
        } catch {
            #expect(error.localizedDescription.contains("Media Feature Pack"))
        }
    }

    /// One solid red 64 x 48 H.264 frame, made with a colour source. The surface is twice that size in points.
    static let redFrame = SurfacePacket(sequence: 1, keyFrame: true, width: 128, height: 96, parameterSets: [
        Data([103,66,192,10,217,4,123,1,16,0,0,3,0,16,0,0,3,3,40,241,34,100,128]), Data([104,203,131,203,32])
    ], sample: Data([0,0,0,29,101,136,132,4,188,70,40,0,10,139,199,0,1,40,216,224,0,47,173,39,39,39,93,117,215,93,117,215,128]))

    @Test func mediaFoundationDecodesARealKeyFrame() throws {
        var packet = Self.redFrame
        let decoder = try LiveDecoder()
        var output = try decoder.decode(packet)
        // Like the viewer, allow one more key frame if this decoder buffered the first.
        if output == nil {
            packet.sequence = 2
            output = try decoder.decode(packet)
        }
        let picture = try #require(output)
        #expect(picture.width == 64)
        #expect(picture.height == 48)
        #expect(picture.pixels.count == 64 * 48 * 4)
        #expect(picture.pixels[3] == 255)
        #expect(picture.pixels[2] > 230 && picture.pixels[0] < 20 && picture.pixels[1] < 20)
    }
}

@MainActor
struct LiveSessionTests {
    @Test func guestPasteRejectsInvalidTextAndChangedFocus() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Computer")
        let agent = root.appendingPathComponent("Resources/Windows/guest/NoodleAgent.cs")
        let tests = root.appendingPathComponent("Tests/WindowsGuestTests/PasteTests.cs")
        let program = FileManager.default.temporaryDirectory.appendingPathComponent("GuestPaste-\(UUID()).exe")
        defer { try? FileManager.default.removeItem(at: program) }
        try await compileStandIn(agent, to: program, arguments: [
            "/r:System.Web.Extensions.dll", "/r:System.Windows.Forms.dll", "/main:Noodle.PasteTests",
            tests.withUnsafeFileSystemRepresentation { String(cString: $0!) }
        ])
        let process = Process()
        process.executableURL = program
        process.arguments = [String(SurfacePaste.maximumBytes)]
        try process.run()
        await process.ended()
        #expect(process.terminationStatus == 0)
    }

    @Test func pastesOnlyOnAnExplicitRequestToTheCurrentDesktop() async {
        let (frames, sender) = AsyncThrowingStream<Data, Error>.makeStream()
        let session = LiveSession()
        let text = String(repeating: "a", count: 4097) + "\r\né🍌"
        var requests = [String]()
        var reads = 0
        var step = 0
        session.changed = {
            guard session.picture != nil else { return }
            @MainActor func paste() { session.paste(focused: { true }, read: { reads += 1; return text }) }
            switch step {
            case 0:
                step = 1
                paste()
                #expect(reads == 0)
                #expect(session.pasteProblem != nil)
            case 1 where session.pasteAvailable:
                step = 2
                session.paste(focused: { false }, read: { reads += 1; return text })
                var focus = true
                session.paste(focused: { focus }, read: { focus = false; return text })
                for invalid in ["", "a\0b", String(repeating: "é", count: SurfacePaste.maximumBytes / 2 + 1)] {
                    session.paste(focused: { true }, read: { invalid })
                    #expect(session.pasteProblem != nil)
                }
                #expect(requests.isEmpty)
                paste()
                paste()
                #expect(reads == 1)
                #expect(session.pastePending)
            case 2 where !session.pastePending && session.pasteProblem == "Denied":
                step = 3
                paste()
            case 3 where !session.pastePending:
                step = 4
                #expect(session.pasteProblem == nil)
                session.paste(focused: { true }, read: { session.close(); return text })
            default: break
            }
        }
        let first = LiveViewTests.redFrame
        var second = first
        second.sequence += 1
        sender.yield(SurfacePacket.encode([first, second]))
        sender.yield(SurfacePaste.available(true).encoded)
        sender.yield(SurfacePaste.failed("Denied").encoded)
        sender.yield(SurfacePaste.accepted.encoded)
        sender.finish()
        await session.follow(LiveStream(frames: frames, send: { data in
            if case .input(.paste(let value))? = SurfaceControl(data) { requests.append(value) }
        }, cancel: {}))
        #expect(step == 4)
        #expect(reads == 2)
        #expect(requests == [text, text])
        #expect(!session.pasteAvailable)
        #expect(!session.pastePending)
    }

    @Test func joiningMidStreamRequestsOneKeyFrameAndReturnsInput() async {
        let (frames, sender) = AsyncThrowingStream<Data, Error>.makeStream()
        let session = LiveSession()
        var controls = [SurfaceControl]()
        var input = DesktopInput()
        var shown = [UInt64]()
        var cancellations = 0
        // Send two samples together to accommodate a decoder buffering its first picture.
        func pictures(from sequence: UInt64) -> Data {
            var first = LiveViewTests.redFrame
            first.sequence = sequence
            var second = first
            second.sequence += 1
            return SurfacePacket.encode([first, second])
        }
        session.changed = {
            // The notice follows the first two dependent frames, before a key frame arrives.
            if session.notice == .starting, session.picture == nil { #expect(controls == [.keyFrame]) }
            if session.notice == nil { sender.finish() }
            guard let picture = session.picture, shown.last != picture.sequence else { return }
            shown.append(picture.sequence)
            guard shown.count == 1 else { return }
            let point = SurfaceGeometry.surfacePoint(CGPoint(x: 320, y: 300),
                                                     in: CGSize(width: 640, height: 600), surface: picture.surface)
            if let down = input.pointer(.down, at: point) { session.send(.input(down)) }
            if let up = input.pointer(.up, at: nil) { session.send(.input(up)) }
            if let text = input.character(233) { session.send(.input(text)) }
        }
        sender.yield(LinkProtocol.encode(LinkEvent.surfaceOpened(sessionID: UUID())))
        var delta = SurfacePacket(sequence: 7, keyFrame: false, recovery: true, width: 128, height: 96,
                                  parameterSets: [], sample: Data())
        sender.yield(SurfacePacket.encode([delta]))
        delta.sequence = 8
        delta.recovery = false
        sender.yield(SurfacePacket.encode([delta]))
        sender.yield(SurfaceStatus(notice: .starting).encoded)
        sender.yield(pictures(from: 9))
        // Finish after the first pair, including any pictures queued by the click, even if input fails.
        sender.yield(SurfaceStatus(notice: nil).encoded)
        await session.follow(LiveStream(frames: frames, send: { data in
            guard let control = SurfaceControl(data) else { return }
            controls.append(control)
            if control == .input(.pointer(.up, x: 64, y: 48)) {
                sender.yield(pictures(from: 11))
            }
        }, cancel: { cancellations += 1 }))
        session.close()
        #expect(cancellations == 1)
        #expect(shown.contains { $0 >= 11 })
        // The decoder may request one further key frame while buffering its first picture.
        #expect(controls.first == .keyFrame)
        #expect(controls.suffix(3) == [.input(.pointer(.down, x: 64, y: 48)),
                                       .input(.pointer(.up, x: 64, y: 48)), .input(.text("é"))])
        #expect((4...5).contains(controls.count))
    }

    @Test func aFailureAfterOpenedKeepsTheHubsReasonAndCancels() async {
        let (frames, sender) = AsyncThrowingStream<Data, Error>.makeStream()
        var cancelled = false
        let session = LiveSession()
        sender.yield(LinkProtocol.encode(LinkEvent.surfaceOpened(sessionID: UUID())))
        sender.yield(LinkProtocol.encode(LinkEvent.surfaceFailed(reason: "Update Noodle Computer.")))
        sender.finish()
        await session.follow(LiveStream(frames: frames, send: { _ in }, cancel: { cancelled = true }))
        #expect(session.failure == "Update Noodle Computer.")
        #expect(cancelled)
        #expect(session.picture == nil)
    }

    @Test func closingWhileConnectingCancelsALateStream() async {
        let (frames, _) = AsyncThrowingStream<Data, Error>.makeStream()
        var cancelled = false
        let session = LiveSession()
        session.close()
        await session.follow(LiveStream(frames: frames, send: { _ in }, cancel: { cancelled = true }))
        #expect(cancelled)
        #expect(session.failure == nil)
    }

    @Test func aRefusedStreamKeepsTheServerMessage() async {
        let (frames, sender) = AsyncThrowingStream<Data, Error>.makeStream()
        let session = LiveSession()
        sender.yield(LinkProtocol.encode(LinkResponse.failure("That computer is no longer available.")))
        sender.finish()
        await session.follow(LiveStream(frames: frames, send: { _ in }, cancel: {}))
        #expect(session.failure == "That computer is no longer available.")
    }

    @Test func reportsSizeOnOpenAndOnlyWhenItChanges() async {
        let (frames, sender) = AsyncThrowingStream<Data, Error>.makeStream()
        var sent = [SurfaceControl]()
        let session = LiveSession()
        session.size = CGSize(width: 800, height: 600)
        session.changed = {
            session.size = CGSize(width: 640, height: 480)
        }
        sender.yield(LinkProtocol.encode(LinkEvent.surfaceOpened(sessionID: UUID())))
        sender.yield(SurfaceStatus(notice: .starting).encoded)
        sender.yield(SurfaceStatus(notice: nil).encoded)
        sender.finish()
        await session.follow(LiveStream(frames: frames, send: { data in
            if let control = SurfaceControl(data) { sent.append(control) }
        }, cancel: {}))
        session.close()
        #expect(sent == [.view(width: 800, height: 600), .view(width: 640, height: 480)])
    }

    @Test func twoHubsMayHaveTheSameComputerID() {
        let first = NSObject(), second = NSObject(), id = UUID()
        #expect(ComputerWindow.Key(hub: ObjectIdentifier(first), item: .computer(id)) !=
                ComputerWindow.Key(hub: ObjectIdentifier(second), item: .computer(id)))
    }

    @Test func theComputerButtonNamesASingleViewAndOpensAChoice() {
        func action(_ desktop: Bool?, files: Bool = true, live: Bool = true, terminal: Bool = false, offered: Bool = true) -> String? {
            let computer = LinkComputer(id: UUID(), name: "Box", kind: "linux", state: "Running", symbol: "pc", hasDesktop: desktop)
            let status = LinkStatus(hubName: "Hub", userName: "Ada", planName: "", harnesses: [], endpoints: [],
                                    browsesComputerFiles: files, opensComputerTerminals: terminal, hasLibrary: live, offersComputers: offered)
            return ComputerWindow.action(for: computer, status: status)
        }
        #expect(action(true, terminal: true, offered: false) == nil)
        #expect(action(true) == "Open")
        #expect(action(false, terminal: true) == "Open")
        #expect(action(true, files: false, terminal: true) == "Open")
        #expect(action(false, files: false, terminal: true) == "Terminal")
        #expect(action(false) == "Files")
        #expect(action(true, live: false) == "Files")
        #expect(action(nil, files: false) == "Desktop")
        #expect(action(false, files: false) == nil)
        #expect(action(true, files: false, live: false) == nil)
    }
}

struct DesktopInputTests {
    @Test func tripleClickUsesTheWindowsIntervalAndResets() {
        var input = DesktopInput()
        func click(_ time: TimeInterval, x: Double = 1, secondary: Bool = false) -> Int {
            input.clickCount(at: CGPoint(x: x, y: 2), secondary: secondary, now: time, interval: 0.3)
        }
        #expect(click(0) == 1)
        #expect(click(0.1) == 2)
        #expect(click(0.2) == 3)
        #expect(click(0.3) == 1)
        #expect(click(0.7) == 1)
        #expect(click(0.8, x: 20) == 1)
        #expect(click(0.9, x: 20, secondary: true) == 1)
        #expect(click(1, x: 20) == 1)
    }

    @Test func releasesTheSecondaryButtonEvenOutsideThePicture() {
        var input = DesktopInput()
        #expect(input.pointer(.down, at: CGPoint(x: 1, y: 2), secondary: true) == .secondary(.down, x: 1, y: 2))
        #expect(input.pointer(.move, at: CGPoint(x: 3, y: 4)) == .secondary(.drag, x: 3, y: 4))
        #expect(input.pointer(.up, at: nil) == .secondary(.up, x: 3, y: 4))
        #expect(input.pointer(.up, at: nil) == nil)
        #expect(input.pointer(.move, at: CGPoint(x: 2, y: 3)) == .pointer(.move, x: 2, y: 3))
    }

    @Test func sendsUnicodeWithoutRepeatingNamedKeys() {
        var input = DesktopInput()
        #expect(input.character(13) == nil)
        #expect(input.character(32) == nil)
        #expect(input.character(0xd83d) == nil)
        #expect(input.character(0xde00) == .text("😀"))
        #expect(input.character(233) == .text("é"))
    }
}

struct ComputerFilesTests {
    @Test func aDownloadDoesNotLoseThePreviousFileIfTheCopyCannotBeRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("copy")
        let destination = folder.appendingPathComponent("résumé.txt")
        try Data("first".utf8).write(to: destination)
        #expect(throws: (any Error).self) { try ComputerFilesPane.save(copy, to: destination) }
        #expect(try Data(contentsOf: destination) == Data("first".utf8))
        try Data("second".utf8).write(to: copy)
        try ComputerFilesPane.save(copy, to: destination)
        #expect(try Data(contentsOf: destination) == Data("second".utf8))
    }
}
