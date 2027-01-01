// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubWire
import XCTest

/// Every message the link carries, held to the JSON recorded in Fixtures/wire-golden.json, so moving or
/// porting the protocol types cannot change the wire unnoticed. Compared as JSON values rather than bytes,
/// since key order and number formatting differ between Foundations. Run with HUBLINK_RECORD_WIRE=1 to
/// record the fixture again after a deliberate change.
final class LinkWireGoldenTests: XCTestCase {
    func testNoodletDecisionAndNotificationLifetime() throws {
        var bot = LinkWireSamples.minimalBot
        let id = UUID()
        let ask = LinkNoodletPermission(id: id, title: "Clouds", text: "Clouds wants the camera.", macOnly: false)
        bot.permissionQuestions = [ask]
        let sent = LinkProtocol.encode(LinkResponse.bot(bot))
        XCTAssertEqual(try LinkProtocol.decodeResponse(sent), .bot(bot))
        XCTAssertTrue(bot.permissionQuestions == [ask])
        let posted = LinkApproval.changes(listed: [], known: [], questions: [ask])
        XCTAssertEqual(posted.pending, [id])
        let same = LinkApproval.changes(listed: [], known: posted.pending, questions: [ask])
        XCTAssertTrue(same.gone.isEmpty)
        let removed = LinkApproval.changes(listed: [], known: same.pending, questions: [])
        XCTAssertEqual(removed.gone, [id])
        let os = LinkNoodletPermission(id: UUID(), title: "Clouds", text: "Camera", macOnly: true)
        XCTAssertTrue(LinkApproval.changes(listed: [], known: [], questions: [os]).pending.isEmpty)
        let old = LinkProtocol.encode(LinkResponse.bot(LinkWireSamples.minimalBot))
        guard case .bot(let older) = try LinkProtocol.decodeResponse(old) else { return XCTFail() }
        XCTAssertNil(older.permissionQuestions)
    }
    private static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/wire-golden.json")

    func testLibraryAvailabilityIsOptionalInBothDirections() throws {
        enum Old: Codable, Equatable { case noodlets([LinkKeptNoodlet]) }
        let old = try LinkProtocol.encoder.encode(Old.noodlets([]))
        XCTAssertEqual(try LinkProtocol.decodeResponse(old), .noodlets([], unavailable: nil))
        for unavailable in [true, false] {
            let data = LinkProtocol.encode(LinkResponse.noodlets([], unavailable: unavailable, disabled: !unavailable))
            XCTAssertEqual(try LinkProtocol.decoder.decode(Old.self, from: data), .noodlets([]))
        }
    }

    func testSharingIsOptionalForOlderAppsAndHubs() throws {
        struct Old: Codable, Equatable { let id: UUID; let manifest: Data }
        let encoder = LinkProtocol.encoder, decoder = LinkProtocol.decoder
        let old = Old(id: UUID(), manifest: Data("{}".utf8))
        var item = try decoder.decode(LinkKeptNoodlet.self, from: encoder.encode(old))
        XCTAssertNil(item.share)
        item.share = .init(ownerID: UUID(), ownerName: "Ada", sourceID: UUID(), isOwner: false)
        XCTAssertEqual(try decoder.decode(Old.self, from: encoder.encode(item)), old)
        var status = LinkStatus(hubName: "Home", userName: "Sam", planName: "", harnesses: [], endpoints: [])
        XCTAssertNil(try decoder.decode(LinkStatus.self, from: encoder.encode(status)).acceptsNoodlets)
        for value in [false, true] {
            status.acceptsNoodlets = value
            XCTAssertEqual(try decoder.decode(LinkStatus.self, from: encoder.encode(status)).acceptsNoodlets, value)
        }
    }

    func testControllerSupportIsOptionalInBothDirections() throws {
        struct OlderCard: Codable, Equatable {
            let title: String
            let isGame: Bool?
        }
        struct OlderListing: Codable, Equatable {
            let id: UUID
            let manifest: Data
        }
        let oldCard = OlderCard(title: "Chess", isGame: true)
        let oldListing = OlderListing(id: UUID(), manifest: Data(#"{"title":"Chess","category":"games"}"#.utf8))
        let encoder = LinkProtocol.encoder, decoder = LinkProtocol.decoder
        var card = try decoder.decode(LinkCardInfo.self, from: encoder.encode(oldCard))
        var listing = try decoder.decode(LinkKeptNoodlet.self, from: encoder.encode(oldListing))
        XCTAssertNil(card.previewRevision)
        card.previewRevision = "r1"
        XCTAssertNil(card.hasControls)
        XCTAssertTrue(card.supportsController)
        XCTAssertFalse(LinkCardInfo(title: "Notes", isGame: false).supportsController)
        XCTAssertNil(listing.hasControls)
        for supported in [false, true] {
            card.hasControls = supported
            XCTAssertEqual(card.supportsController, supported)
            listing.hasControls = supported
            let cardData = try encoder.encode(card), listingData = try encoder.encode(listing)
            XCTAssertEqual(try decoder.decode(OlderCard.self, from: cardData), oldCard)
            XCTAssertEqual(try decoder.decode(OlderListing.self, from: listingData), oldListing)
            XCTAssertEqual(try decoder.decode(LinkCardInfo.self, from: cardData), card)
            XCTAssertEqual(try decoder.decode(LinkKeptNoodlet.self, from: listingData), listing)
        }
    }

    func testEveryMessageMatchesTheGolden() throws {
        let samples = LinkWireSamples.all
        XCTAssertEqual(Set(samples.map(\.label)).count, samples.count, "Sample labels must be unique")

        if ProcessInfo.processInfo.environment["HUBLINK_RECORD_WIRE"] == "1" {
            var recorded: [String: Any] = [:]
            for sample in samples {
                recorded[sample.label] = try JSONSerialization.jsonObject(with: try sample.encode(), options: .fragmentsAllowed)
            }
            let data = try JSONSerialization.data(withJSONObject: recorded, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try FileManager.default.createDirectory(at: Self.fixture.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (data + Data("\n".utf8)).write(to: Self.fixture)
            XCTFail("Recorded \(samples.count) samples to \(Self.fixture.path). Run again without HUBLINK_RECORD_WIRE to compare.")
            return
        }

        let golden = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.fixture)) as? [String: Any])
        XCTAssertEqual(Set(golden.keys).subtracting(samples.map(\.label)).sorted(), [], "Golden entries without a sample")
        for sample in samples {
            guard let expected = golden[sample.label] else {
                XCTFail("\(sample.label): no golden JSON; record it with HUBLINK_RECORD_WIRE=1")
                continue
            }
            let expectedData = try JSONSerialization.data(withJSONObject: expected, options: .fragmentsAllowed)
            let encoded = try JSONValue.parse(sample.encode())
            let wanted = try JSONValue.parse(expectedData)
            XCTAssertEqual(encoded, wanted, "\(sample.label) encodes differently.\nencoded: \(encoded)\ngolden:  \(wanted)")
            do {
                if let mismatch = try sample.mismatch(expectedData) {
                    XCTFail("\(sample.label): the golden JSON decodes to something else: \(mismatch)")
                }
            } catch {
                XCTFail("\(sample.label): the golden JSON does not decode: \(error)")
            }
        }
    }

    /// Fields a sender leaves out, or values from a newer app, read as these defaults. Encoding always writes
    /// them, so the golden fixture cannot show these branches.
    func testMissingAndUnknownFieldsReadAsDefaults() throws {
        func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
            try LinkProtocol.decoder.decode(type, from: Data(json.utf8))
        }
        let a = "00000000-0000-0000-0000-00000000000A", b = "00000000-0000-0000-0000-00000000000B"
        let ida = UUID(uuidString: a)!, idb = UUID(uuidString: b)!

        let status = try decode(LinkStatus.self, #"{"hubName":"Hub"}"#)
        XCTAssertEqual(status, LinkStatus(hubName: "Hub", userName: "", planName: "", harnesses: [], endpoints: [], protocolVersion: 1))

        XCTAssertEqual(try decode(LinkHarness.self, #"{"provider":"claude"}"#),
                       LinkHarness(provider: "claude", providerName: "claude", profileName: nil))
        XCTAssertEqual(try decode(LinkModel.self, #"{"id":"m","name":"M"}"#), LinkModel(id: "m", name: "M"))
        XCTAssertEqual(try decode(LinkAvatar.self, #"{}"#), LinkAvatar())
        XCTAssertEqual(try decode(LinkBotPause.self, #"{}"#), LinkBotPause(summary: "Paused"))
        XCTAssertEqual(try decode(LinkBotDraft.self, #"{"name":"Ada","provider":"claude"}"#), LinkBotDraft(name: "Ada", provider: "claude"))

        let bot = try decode(LinkBot.self, #"""
            {"id":"\#(a)","conversationID":"\#(b)","draft":{"name":"Ada","provider":"claude"},"createdAt":1700000000,
             "phase":"dreaming","pause":{"summary":5}}
            """#)
        XCTAssertNil(bot.phase)
        XCTAssertNil(bot.pause)
        XCTAssertNil(bot.statusSetAt)
        XCTAssertFalse(bot.isStatusStale())
        XCTAssertEqual(bot.sharedWith, [])
        XCTAssertEqual(bot.tasks, [])
        XCTAssertFalse(bot.canCall)

        // A task from a Hub without priorities or creation times, and priorities a newer Hub might send.
        let task = try decode(LinkTask.self, #"{"id":"\#(a)","title":"Ship","state":"open","conversationID":"\#(b)","updatedAt":1700000000}"#)
        XCTAssertEqual(task, LinkTask(id: ida, title: "Ship", state: .open, conversationID: idb, updatedAt: Date(timeIntervalSince1970: 1_700_000_000)))
        XCTAssertNil(task.priority)
        XCTAssertEqual(task.rank, .normal)
        XCTAssertNil(task.createdAt)
        XCTAssertNil(task.messageID)
        for priority in [#""urgent""#, "5", "null"] {
            let ranked = try decode(LinkTask.self, #"""
                {"id":"\#(a)","title":"Ship","state":"waiting","waitingOn":{"you":{}},"conversationID":"\#(b)","updatedAt":1700000000,
                 "priority":\#(priority)}
                """#)
            XCTAssertEqual(ranked.rank, .normal, priority)
            XCTAssertEqual(ranked.waitingOn, .you, priority)
        }
        // A message ID a newer Hub might write another way opens the task at the end, and keeps the rest of it.
        for messageID in [#""not-a-uuid""#, "5", "null", #"{"id":"\#(b)"}"#] {
            let anchored = try decode(LinkTask.self, #"""
                {"id":"\#(a)","title":"Ship","state":"waiting","waitingOn":{"you":{}},"conversationID":"\#(b)","updatedAt":1700000000,
                 "priority":"high","createdAt":1690000000,"messageID":\#(messageID)}
                """#)
            XCTAssertNil(anchored.messageID, messageID)
            XCTAssertEqual(anchored, LinkTask(id: ida, title: "Ship", state: .waiting, waitingOn: .you, conversationID: idb,
                                              updatedAt: Date(timeIntervalSince1970: 1_700_000_000), priority: .high,
                                              createdAt: Date(timeIntervalSince1970: 1_690_000_000)), messageID)
        }
        XCTAssertEqual(try decode(LinkTask.self, #"""
            {"id":"\#(a)","title":"Ship","state":"open","conversationID":"\#(b)","updatedAt":1700000000,"messageID":"\#(a)"}
            """#).messageID, ida)

        let user = try decode(LinkUser.self, #"{"id":"\#(a)","name":"Bo","plan":"\#(b)","canPairDevices":false,"isAdmin":false,"devices":[]}"#)
        XCTAssertFalse(user.isSuspended)

        XCTAssertEqual(try decode(LinkMessage.self, #"{"id":"\#(a)","conversationID":"\#(b)","author":{"you":{}},"createdAt":1700000000}"#),
                       LinkMessage(id: ida, conversationID: idb, author: .you, body: "", createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                                   delivered: false))
        let attachment = try decode(LinkAttachment.self, #"""
            {"id":"\#(a)","byteCount":3,"annotation":{"version":"x"},"pixelSize":{"width":0,"height":5}}
            """#)
        XCTAssertEqual(attachment, LinkAttachment(id: ida, filename: "Attachment", mediaType: "application/octet-stream", byteCount: 3))
        XCTAssertEqual(try decode(LinkOutgoingMessage.self, #"{"conversationID":"\#(a)","id":"\#(b)","body":"Hi"}"#),
                       LinkOutgoingMessage(conversationID: ida, id: idb, body: "Hi"))
        XCTAssertEqual(try decode(LinkHostedReply.self, #"{"conversationID":"\#(a)","id":"\#(b)"}"#),
                       LinkHostedReply(conversationID: ida, id: idb, body: ""))

        XCTAssertEqual(try decode(LinkCallRecord.self, #"{"botID":"\#(a)","unanswered":"busy"}"#),
                       LinkCallRecord(botID: ida, unanswered: .missed))
        XCTAssertEqual(try decode(LinkIncomingCall.self, #"{"id":"\#(a)","botID":"\#(b)","conversationID":"\#(b)"}"#),
                       LinkIncomingCall(id: ida, botID: idb, conversationID: idb, reason: "", secondsLeft: 45))
        // A Hub that sent the end as a time rings for however long is left by this device's clock.
        let expiring = try decode(LinkIncomingCall.self, #"""
            {"id":"\#(a)","botID":"\#(b)","conversationID":"\#(b)","expiresAt":\#(Date().timeIntervalSince1970 + 3600)}
            """#)
        XCTAssertEqual(expiring.secondsLeft, 3600, accuracy: 60)

        let form = try decode(LinkSignInForm.self, #"{"token":"\#(a)","fields":[{"kind":"password"},{"kind":"passkey"}]}"#)
        XCTAssertEqual(form, LinkSignInForm(token: ida, host: "", pageHost: "", secure: false, crossOrigin: true,
                                            fields: [LinkSignInField(kind: .password)]))
        XCTAssertEqual(try decode(LinkSignInFill.self, #"{"conversationID":"\#(a)","attachmentID":"\#(b)","token":"\#(a)"}"#),
                       LinkSignInFill(source: .card(conversationID: ida, attachmentID: idb), token: ida))

        let invitation = try decode(LinkInvitation.self, #"""
            {"hubKey":"\#(LinkWireSamples.hubKey.x963.base64EncodedString())","joinKey":"\#(LinkWireSamples.joinKey.base64EncodedString())",
             "expires":1700000900}
            """#)
        XCTAssertEqual(invitation, LinkInvitation(hubName: "Noodle Hub", hubKey: LinkWireSamples.hubKey, endpoints: [], userName: "",
                                                  joinKey: LinkWireSamples.joinKey, expires: Date(timeIntervalSince1970: 1_700_000_900),
                                                  version: 1))
        XCTAssertEqual(try decode(Gamepad.self, #"{"pads":[{"left":"a"}]}"#), Gamepad(pads: [Gamepad.Pad(left: "a")]))
        XCTAssertNil(try? decode(LinkPublicKey.self, #""AAEC""#), "A key that is not a P-256 point does not read")
    }

    /// A device built before priorities, creation times and the message a task is about reads a newer Hub's tasks
    /// whole: it skips the new fields and keeps each task's state and whom it waits on.
    func testATaskListFromANewerHubReadsOnAnOlderDevice() throws {
        let sent = LinkWireSamples.tasks + [LinkWireSamples.rankedTask, LinkWireSamples.anchoredTask]
        let read = try LinkProtocol.decoder.decode([TaskBeforePriorities].self, from: LinkProtocol.encoder.encode(sent))
        XCTAssertEqual(read.map(\.id), sent.map(\.id))
        XCTAssertEqual(read.map(\.state.rawValue), sent.map(\.state.rawValue))
        XCTAssertEqual(read.map(\.waitingOn), [nil, .you, .bot(LinkWireSamples.id(0x02)), nil, .you])
        XCTAssertEqual(read.map(\.updatedAt), sent.map(\.updatedAt))
    }

    /// Lists put higher priority first, then the most recently changed. Tasks from a Hub without priorities are all
    /// normal, so they keep their order by change.
    func testTasksOrderByPriorityThenTheMostRecentChange() {
        func task(_ title: String, _ priority: LinkTask.Priority?, _ updated: TimeInterval) -> LinkTask {
            LinkTask(id: UUID(), title: title, state: .open, conversationID: UUID(), updatedAt: Date(timeIntervalSince1970: updated),
                     priority: priority)
        }
        let tasks = [task("Low new", .low, 9), task("Normal old", nil, 1), task("High old", .high, 2), task("Normal new", .normal, 8),
                     task("High new", .high, 7)]
        XCTAssertEqual(tasks.sorted(by: LinkTask.precedes).map(\.title), ["High new", "High old", "Normal new", "Normal old", "Low new"])
        let unranked = tasks.map { task($0.title, nil, $0.updatedAt.timeIntervalSince1970) }
        XCTAssertEqual(unranked.sorted(by: LinkTask.precedes).map(\.title), ["Low new", "Normal new", "High new", "High old", "Normal old"])
        XCTAssertNil(task("", .normal, 0).priority, "Normal goes out as before priorities")
    }
}

/// `LinkTask` as devices released before priorities, creation times and the message a task is about have it, field for field.
private struct TaskBeforePriorities: Decodable {
    enum State: String, Decodable { case open, waiting }
    enum Waiting: Decodable, Equatable { case you, bot(UUID) }

    var id: UUID
    var title: String
    var state: State
    var waitingOn: Waiting?
    var note: String?
    var conversationID: UUID
    var updatedAt: Date
}

/// A JSON value compared by meaning: object key order and how a number is written do not matter,
/// but a boolean never equals a number.
private indirect enum JSONValue: Decodable, Equatable, CustomStringConvertible {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    static func parse(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(Double.self) { self = .number(value) }
        else if let value = try? c.decode(String.self) { self = .string(value) }
        else if let value = try? c.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    var description: String {
        switch self {
        case .null: "null"
        case .bool(let value): "\(value)"
        case .number(let value): "\(value)"
        case .string(let value): "\"\(value)\""
        case .array(let values): "[\(values.map(\.description).joined(separator: ","))]"
        case .object(let fields): "{\(fields.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ","))}"
        }
    }
}
