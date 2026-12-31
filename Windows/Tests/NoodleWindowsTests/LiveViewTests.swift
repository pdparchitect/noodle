// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodleCore
import Testing
@testable import NoodleWindowsApp

struct LiveViewTests {
    @Test func onlyComputerCardsOpenComputers() {
        let id = UUID()
        let link = CompanionLink.computer(id, terminal: nil, view: nil)
        #expect(LiveComputer.id(in: link.url) == id)
        #expect(LiveComputer.id(in: CompanionLink.noodlet(id).url) == nil)
        #expect(LiveComputer.id(in: URL(string: "https://example.com")) == nil)
        #expect(LiveComputer.id(in: nil) == nil)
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
    @Test func mediaFoundationDecodesARealKeyFrame() throws {
        var packet = SurfacePacket(sequence: 1, keyFrame: true, width: 128, height: 96, parameterSets: [
            Data([103,66,192,10,217,4,123,1,16,0,0,3,0,16,0,0,3,3,40,241,34,100,128]), Data([104,203,131,203,32])
        ], sample: Data([0,0,0,29,101,136,132,4,188,70,40,0,10,139,199,0,1,40,216,224,0,47,173,39,39,39,93,117,215,93,117,215,128]))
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
