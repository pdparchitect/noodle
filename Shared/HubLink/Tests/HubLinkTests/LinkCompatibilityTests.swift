// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@testable import HubLink
import XCTest

/// Apps update at their own pace, so a message from an older or newer app must still read.
final class LinkCompatibilityTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try LinkProtocol.decoder.decode(type, from: Data(json.utf8))
    }

    func testScreenContextIsOptionalAndSeparateFromTheComment() throws {
        struct OlderNote: Codable, Equatable {
            let version: Int
            let sourceAttachmentID: UUID
            let sourceFilename: String
            let quote: String?
            let comment: String
            let region: LinkAnnotation.Region?
        }
        let old = OlderNote(version: 2, sourceAttachmentID: UUID(), sourceFilename: "Print", quote: "Title",
                            comment: "Here", region: .init(x: 0, y: 0.25, width: 0.5, height: 0.25))
        let legacy = try LinkProtocol.encoder.encode(old)
        var note = try LinkProtocol.decoder.decode(LinkAnnotation.self, from: legacy)
        XCTAssertNil(note.pointContext)
        note.pointContext = "Context from Print"
        let current = try LinkProtocol.encoder.encode(note)
        XCTAssertEqual(try LinkProtocol.decoder.decode(OlderNote.self, from: current), old)
        XCTAssertEqual(try LinkProtocol.decoder.decode(LinkAnnotation.self, from: current), note)
    }

    /// Phones work out which conversation a Hub's deleted push record was about from its name, so
    /// the name must not change between a Hub and a phone of different versions.
    func testPushRecordNamesStayTheSame() {
        let conversation = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        XCTAssertEqual(LinkPush.recordName(topic: "abc", conversation: conversation),
                       "716a1b0a93e487e5cec902308aa2ed100b026dc1c76feeddb08d1163bad5b652")
    }

    func testLiveCardMetadataReadsWirePayloads() throws {
        let b = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let c = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!
        let request = try decode(LinkRequest.self,
            #"{"linkCard":{"conversationID":"00000000-0000-0000-0000-00000000000B","attachmentID":"00000000-0000-0000-0000-00000000000C"}}"#)
        XCTAssertEqual(request, .linkCard(conversationID: b, attachmentID: c))
        let response = try decode(LinkResponse.self,
            #"{"linkCard":{"_0":{"title":"Counter","image":"AQID","symbol":"square.grid.2x2"}}}"#)
        XCTAssertEqual(response, .linkCard(LinkCardInfo(title: "Counter", image: Data([1, 2, 3]), symbol: "square.grid.2x2")))
        let encoded = try LinkProtocol.encoder.encode(response)
        XCTAssertEqual(try LinkProtocol.decoder.decode(LinkResponse.self, from: encoded), response)
    }

    /// Admin requests as Noodle and Noodle Mobile send them; a draft never carries an admin flag.
    func testAdminRequestsReadAsSent() throws {
        let a = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let b = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let expected: [(String, LinkRequest)] = [
            (#"{"users":{}}"#, .users),
            (#"{"addUser":{"_0":{"name":"Bea"}}}"#, .addUser(LinkUserDraft(name: "Bea"))),
            (#"{"addUser":{"_0":{"name":"Bea","isAdmin":true}}}"#, .addUser(LinkUserDraft(name: "Bea"))),
            (#"{"updateUser":{"id":"\#(a)","_1":{"plan":"\#(b)","canPairDevices":false}}}"#,
             .updateUser(id: a, LinkUserDraft(plan: b, canPairDevices: false))),
            (#"{"removeUser":{"id":"\#(a)"}}"#, .removeUser(id: a)),
            (#"{"removeDevice":{"id":"\#(a)"}}"#, .removeDevice(id: a)),
            (#"{"inviteUser":{"id":"\#(a)"}}"#, .inviteUser(id: a)),
            (#"{"leave":{}}"#, .leave),
        ]
        for (json, request) in expected {
            XCTAssertEqual(try decode(LinkRequest.self, json), request, json)
            XCTAssertEqual(try LinkProtocol.decode(try LinkProtocol.encode(request)).get(), request, json)
        }

        let users = LinkUsers(users: [LinkUser(id: a, name: "Ada", plan: b, canPairDevices: true, isAdmin: false, devices: [
            LinkUserDevice(id: b, name: "iPhone", paired: Date(timeIntervalSince1970: 100), lastSeen: nil, isConnected: false),
        ])], plans: [LinkPlanChoice(id: b, name: "Family")])
        for response in [LinkResponse.users(users), .user(users.users[0])] {
            XCTAssertEqual(try LinkProtocol.decodeResponse(LinkProtocol.encode(response)), response)
        }
        XCTAssertEqual(LinkProtocol.decodeEvent(LinkProtocol.encode(LinkEvent.usersChanged)), .usersChanged)
        XCTAssertEqual(LinkProtocol.decodeEvent(Data(#"{"usersChanged":{}}"#.utf8)), .usersChanged)
    }

    /// What a Mac hosting a bot sends, and what the Hub answers it with.
    func testHostRequestsReadAsSent() throws {
        let a = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let b = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let c = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!
        let file = LinkAttachment(id: c, filename: "a.png", mediaType: "image/png", byteCount: 1)
        let expected: [(String, LinkRequest)] = [
            (#"{"host":{"_0":{"bots":{}}}}"#, .host(.bots)),
            (#"{"host":{"_0":{"publish":{"id":"\#(a)","_1":{"name":"Alfred","provider":""}}}}}"#,
             .host(.publish(id: a, LinkBotDraft(name: "Alfred", provider: "")))),
            (#"{"host":{"_0":{"messagePage":{"_0":{"conversationID":"\#(b)","after":3,"limit":100}}}}}"#,
             .host(.messagePage(LinkMessagePage(conversationID: b, after: 3, limit: 100)))),
            (#"{"host":{"_0":{"download":{"conversationID":"\#(b)","attachmentID":"\#(c)","offset":0}}}}"#,
             .host(.download(conversationID: b, attachmentID: c, offset: 0))),
            (#"{"host":{"_0":{"upload":{"conversationID":"\#(b)","attachment":{"id":"\#(c)","filename":"a.png","mediaType":"image/png","byteCount":1},"offset":0,"data":"CQ=="}}}}"#,
             .host(.upload(conversationID: b, attachment: file, offset: 0, data: Data([9])))),
            (#"{"host":{"_0":{"reply":{"_0":{"conversationID":"\#(b)","id":"\#(a)","body":"Tea?"}}}}}"#,
             .host(.reply(LinkHostedReply(conversationID: b, id: a, body: "Tea?")))),
            (#"{"host":{"_0":{"delivered":{"conversationID":"\#(b)","messageIDs":["\#(a)"]}}}}"#,
             .host(.delivered(conversationID: b, messageIDs: [a]))),
            (#"{"host":{"_0":{"phase":{"botID":"\#(a)","phase":"working"}}}}"#, .host(.phase(botID: a, phase: .working))),
            (#"{"host":{"_0":{"react":{"_0":{"conversationID":"\#(b)","messageID":"\#(a)","emoji":"👍","present":true}}}}}"#,
             .host(.react(LinkReactionChange(conversationID: b, messageID: a, emoji: "👍", present: true)))),
        ]
        for (json, request) in expected {
            XCTAssertEqual(try decode(LinkRequest.self, json), request, json)
            XCTAssertEqual(try LinkProtocol.decode(try LinkProtocol.encode(request)).get(), request, json)
        }
        // A reply's links and files may be left out.
        let reply = try decode(LinkHostedReply.self, #"{"conversationID":"\#(b)","id":"\#(a)","body":"Tea?"}"#)
        XCTAssertEqual(reply.attachmentIDs, [])
        XCTAssertEqual(reply.links, [])

        let bot = LinkHostedBot(id: a, conversations: [LinkGuestConversation(id: b, person: c, name: "Grace")])
        for response in [LinkResponse.hostedBots([bot]), .hostedBot(bot)] {
            XCTAssertEqual(try LinkProtocol.decodeResponse(LinkProtocol.encode(response)), response)
        }
        XCTAssertEqual(try decode(LinkResponse.self, #"{"hostedBots":{"_0":[{"id":"\#(a)","conversations":[{"id":"\#(b)","person":"\#(c)","name":"Grace"}]}]}}"#),
                       .hostedBots([bot]))
    }

    /// A Mac's bot in a group on the Hub: a reply from a Mac from before groups names no bot, a Hub from before lists
    /// no such members and says it cannot have them, and what a newer one sends reads back.
    func testHostedGroupMembersReadAcrossAppVersions() throws {
        let a = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let b = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let old = try decode(LinkHostedReply.self, #"{"conversationID":"\#(b)","id":"\#(a)","body":"Tea?"}"#)
        XCTAssertNil(old.botID)
        let reply = LinkHostedReply(conversationID: b, id: a, body: "Tea?", botID: a)
        XCTAssertEqual(try LinkProtocol.decode(try LinkProtocol.encode(.host(.reply(reply)))).get(), .host(.reply(reply)))

        let status = try decode(LinkStatus.self, #"{"hubName":"Mac mini","stopsBots":true}"#)
        XCTAssertFalse(status.hostsGroupMembers)
        let group = try decode(LinkGroup.self, #"{"id":"\#(b)","draft":{"name":"House","publicDescription":"","botIDs":["\#(a)"]},"createdAt":0}"#)
        XCTAssertNil(group.hostedMembers)

        var mixed = group
        mixed.hostedMembers = [LinkHostedMember(id: a, draft: LinkBotDraft(name: "Theo", provider: ""), available: false, deviceName: "Mac")]
        XCTAssertEqual(try decode(LinkGroup.self, String(decoding: try LinkProtocol.encoder.encode(mixed), as: UTF8.self)), mixed)
        let member = try decode(LinkHostedMember.self, #"{"id":"\#(a)","draft":{"name":"Theo","provider":""}}"#)
        XCTAssertFalse(member.available, "A member nobody says is there is offline")
        XCTAssertEqual(try decode(LinkRequest.self, #"{"hostedMembers":{}}"#), .hostedMembers)
        XCTAssertEqual(try LinkProtocol.decodeResponse(LinkProtocol.encode(.hostedMembers([member]))), .hostedMembers([member]))
    }

    /// A Hub from before devices showed its bots' activity says nothing of it, so they do not offer Show Activity; what a
    /// newer one sends reads back, and a device from before never asks.
    func testBotActivityReadsAcrossAppVersions() throws {
        let a = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        XCTAssertFalse(try decode(LinkStatus.self, #"{"hubName":"Mac mini","stopsBots":true,"hostsGroupMembers":true}"#).showsActivity)
        XCTAssertTrue(try decode(LinkStatus.self, #"{"hubName":"Mac mini","showsActivity":true}"#).showsActivity)

        XCTAssertEqual(try decode(LinkRequest.self, #"{"activity":{"_0":{"botID":"\#(a)"}}}"#), .activity(LinkActivityQuery(botID: a)))
        XCTAssertEqual(try decode(LinkRequest.self, #"{"watchActivity":{"_0":{"botID":"\#(a)","after":3}}}"#),
                       .watchActivity(LinkActivityQuery(botID: a, after: 3)))
        let activity = LinkActivity(lines: [HubActivityLine(id: a, date: Date(timeIntervalSince1970: 100), title: "Reply", detail: "Hi")],
                                    revision: 4)
        XCTAssertEqual(try decode(LinkActivity.self, #"{"lines":[{"id":"\#(a)","date":100,"title":"Reply","detail":"Hi"}],"revision":4}"#),
                       activity)
        XCTAssertEqual(LinkActivity(frame: activity.frame), activity)
        XCTAssertNil(LinkActivity(frame: Data()), "A keep-alive is no activity")
        XCTAssertEqual(try LinkProtocol.decodeResponse(LinkProtocol.encode(.activity(activity))), .activity(activity))
    }

    /// What a phone sends its owner's Mac to share a bot there through the Hubs the Mac joined.
    func testSharingThroughTheMacsHubsReadsAsSent() throws {
        let a = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let b = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let expected: [(String, LinkRequest)] = [
            (#"{"hubSharing":{"botID":"\#(a)"}}"#, .hubSharing(botID: a)),
            (#"{"shareOnHub":{"botID":"\#(a)","hub":"Studio key","people":["\#(b)"]}}"#,
             .shareOnHub(botID: a, hub: "Studio key", people: [b])),
        ]
        for (json, request) in expected {
            XCTAssertEqual(try decode(LinkRequest.self, json), request, json)
            XCTAssertEqual(try LinkProtocol.decode(try LinkProtocol.encode(request)).get(), request, json)
        }
        let sharing = LinkHubSharing(id: "Studio key", name: "Studio", people: [LinkPerson(id: b, name: "Grace")], sharedWith: [b])
        XCTAssertEqual(try LinkProtocol.decodeResponse(LinkProtocol.encode(.hubSharing([sharing]))), .hubSharing([sharing]))
        XCTAssertEqual(try decode(LinkResponse.self,
            #"{"hubSharing":{"_0":[{"id":"Studio key","name":"Studio","people":[{"id":"\#(b)","name":"Grace"}],"sharedWith":["\#(b)"]}]}}"#),
                       .hubSharing([sharing]))
    }

    /// Chat effects wait on the Hub until a device shows the conversation, which then takes the effect.
    func testChatEffectsReadAsSent() throws {
        let a = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let b = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let expected: [(String, LinkRequest)] = [
            (#"{"takeEffect":{"conversationID":"\#(b)"}}"#, .takeEffect(conversationID: b)),
            (#"{"host":{"_0":{"effect":{"conversationID":"\#(b)","id":"\#(a)","kind":"confetti"}}}}"#,
             .host(.effect(conversationID: b, id: a, kind: "confetti"))),
        ]
        for (json, request) in expected {
            XCTAssertEqual(try decode(LinkRequest.self, json), request, json)
            XCTAssertEqual(try LinkProtocol.decode(try LinkProtocol.encode(request)).get(), request, json)
        }
        for response in [LinkResponse.effect(LinkEffect(id: a, kind: "fireworks")), .effect(nil)] {
            XCTAssertEqual(try LinkProtocol.decodeResponse(LinkProtocol.encode(response)), response)
        }
        XCTAssertEqual(try decode(LinkResponse.self, #"{"effect":{"_0":{"id":"\#(a)","kind":"future-kind"}}}"#),
                       .effect(LinkEffect(id: a, kind: "future-kind")), "A kind this app does not know still reads")
        XCTAssertEqual(LinkProtocol.decodeEvent(Data(#"{"effectWaiting":{"conversationID":"\#(b)"}}"#.utf8)),
                       .effectWaiting(conversationID: b))
    }

    func testArchivingReadsAcrossAppVersions() throws {
        let id = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!, conversation = UUID()
        let bot = try decode(LinkBot.self,
            #"{"id":"\#(id)","conversationID":"\#(conversation)","draft":{"name":"Alfred","provider":"codex"},"createdAt":0}"#)
        XCTAssertNil(bot.archivedAt)
        let group = try decode(LinkGroup.self, #"{"id":"\#(id)","draft":{"name":"House","publicDescription":"","botIDs":[]},"createdAt":0}"#)
        XCTAssertNil(group.archivedAt)

        var archived = bot
        archived.archivedAt = Date(timeIntervalSinceReferenceDate: 100)
        XCTAssertEqual(try decode(LinkBot.self, String(decoding: try LinkProtocol.encoder.encode(archived), as: UTF8.self)), archived)

        let request = try decode(LinkRequest.self,
            #"{"archive":{"_0":{"id":"00000000-0000-0000-0000-00000000000A","archived":true}}}"#)
        XCTAssertEqual(request, .archive(LinkArchiveChange(id: id, archived: true)))
    }

    func testPinsReadAcrossAppVersions() throws {
        let id = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!, conversation = UUID()
        let bot = try decode(LinkBot.self,
            #"{"id":"\#(id)","conversationID":"\#(conversation)","draft":{"name":"Alfred","provider":"codex"},"createdAt":0}"#)
        XCTAssertNil(bot.pinnedAt)
        let group = try decode(LinkGroup.self, #"{"id":"\#(id)","draft":{"name":"House","publicDescription":"","botIDs":[]},"createdAt":0}"#)
        XCTAssertNil(group.pinnedAt)

        var pinned = bot
        pinned.pinnedAt = Date(timeIntervalSinceReferenceDate: 100)
        XCTAssertEqual(try decode(LinkBot.self, String(decoding: try LinkProtocol.encoder.encode(pinned), as: UTF8.self)), pinned)

        let request = try decode(LinkRequest.self,
            #"{"pin":{"_0":{"conversationID":"00000000-0000-0000-0000-00000000000A","pinned":true}}}"#)
        XCTAssertEqual(request, .pin(LinkPin(conversationID: id, pinned: true)))
        let event = LinkEvent.pinChanged(conversationID: id, pinnedAt: nil)
        XCTAssertEqual(LinkProtocol.decodeEvent(LinkProtocol.encode(event)), event)
    }

    /// A group from a Hub without mutes notifies; a level a newer app adds still reads, and is not muted.
    func testMutedGroupsReadAcrossAppVersions() throws {
        let id = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let group = try decode(LinkGroup.self, #"{"id":"\#(id)","draft":{"name":"House","publicDescription":"","botIDs":[]},"createdAt":0}"#)
        XCTAssertNil(group.notifications)
        XCTAssertFalse(group.isMuted)
        let status = try decode(LinkStatus.self, #"{"hubName":"Mac mini"}"#)
        XCTAssertFalse(status.mutesGroups)

        var muted = group
        muted.notifications = .muted
        XCTAssertEqual(try decode(LinkGroup.self, String(decoding: try LinkProtocol.encoder.encode(muted), as: UTF8.self)), muted)
        let later = try decode(LinkGroup.self,
            #"{"id":"\#(id)","draft":{"name":"House","publicDescription":"","botIDs":[]},"createdAt":0,"notifications":"mentions"}"#)
        XCTAssertFalse(later.isMuted)

        let request = try decode(LinkRequest.self,
            #"{"setNotifications":{"_0":{"conversationID":"00000000-0000-0000-0000-00000000000A","notifications":"muted"}}}"#)
        XCTAssertEqual(request, .setNotifications(LinkNotificationsChange(conversationID: id, notifications: .muted)))
        let event = LinkEvent.notificationsChanged(conversationID: id, notifications: .all)
        XCTAssertEqual(LinkProtocol.decodeEvent(LinkProtocol.encode(event)), event)
    }

    /// A Hub from before Mentions only offers neither it nor a level for all groups; one that does reads both ways.
    func testMentionsOnlyReadsAcrossAppVersions() throws {
        let id = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let old = try decode(LinkStatus.self, #"{"hubName":"Mac mini","mutesGroups":true}"#)
        XCTAssertFalse(old.notifiesMentions)
        XCTAssertNil(old.groupNotifications)

        var status = old
        status.notifiesMentions = true
        status.groupNotifications = .mentions
        XCTAssertEqual(try decode(LinkStatus.self, String(decoding: try LinkProtocol.encoder.encode(status), as: UTF8.self)), status)
        let group = try decode(LinkGroup.self,
            #"{"id":"\#(id)","draft":{"name":"House","publicDescription":"","botIDs":[]},"createdAt":0,"notifications":"mentions"}"#)
        XCTAssertEqual(group.notifications, .mentions)

        let request = try decode(LinkRequest.self, #"{"setGroupNotifications":{"_0":"mentions"}}"#)
        XCTAssertEqual(request, .setGroupNotifications(.mentions))
        let event = LinkEvent.groupNotificationsChanged(notifications: .mentions)
        XCTAssertEqual(LinkProtocol.decodeEvent(LinkProtocol.encode(event)), event)
    }

    func testFieldsAddedLaterMayBeMissing() throws {
        let id = UUID(), conversation = UUID()
        let message = try decode(LinkMessage.self,
            #"{"id":"\#(id)","conversationID":"\#(conversation)","author":{"you":{}},"body":"Hi","createdAt":0}"#)
        XCTAssertEqual(message.attachments, [])
        XCTAssertEqual(message.reactions, [])
        XCTAssertFalse(message.delivered)

        let draftJSON = #""draft":{"name":"Alfred","provider":"codex"}"#
        let bot = try decode(LinkBot.self, #"{"id":"\#(id)","conversationID":"\#(conversation)",\#(draftJSON),"createdAt":0}"#)
        XCTAssertNil(bot.phase)
        // From a Hub that does not say why a bot is paused.
        XCTAssertNil(bot.pause)
        // From a Hub that does not keep backgrounds.
        XCTAssertNil(bot.background)
        let group = try decode(LinkGroup.self, #"{"id":"\#(id)","draft":{"name":"Crew","publicDescription":"","botIDs":[]},"createdAt":0}"#)
        XCTAssertNil(group.background)
        // A phase added after this app was built reads as unknown rather than failing the whole bot.
        let napping = try decode(LinkBot.self,
            #"{"id":"\#(id)","conversationID":"\#(conversation)",\#(draftJSON),"createdAt":0,"phase":"napping"}"#)
        XCTAssertNil(napping.phase)

        let status = try decode(LinkStatus.self, #"{"hubName":"Hub","userName":"Ada","planName":"Default"}"#)
        XCTAssertEqual(status.harnesses, [])
        XCTAssertEqual(status.endpoints, [])
        XCTAssertEqual(status.protocolVersion, 1)
        // A Hub that cannot make invitations for devices never offers it.
        XCTAssertFalse(status.canPairDevices)
        // Nor does one without admins offer to manage its users.
        XCTAssertFalse(status.isAdmin)
        // Nor does one that drops comments on files say it keeps them.
        XCTAssertFalse(status.keepsAnnotations)
        // Nor does one from before pauses say it explains them.
        XCTAssertFalse(status.explainsPauses)

        let harness = try decode(LinkHarness.self, #"{"provider":"codex","providerName":"Codex"}"#)
        XCTAssertEqual(harness.models, [])
        XCTAssertFalse(harness.restrictsModels)
        let restricted = LinkHarness(provider: "codex", providerName: "Codex", profileName: nil,
                                     models: [LinkModel(id: "gpt-5", name: "GPT-5")], restrictsModels: true)
        XCTAssertEqual(try decode(LinkHarness.self, String(decoding: try LinkProtocol.encoder.encode(restricted), as: UTF8.self)), restricted)
        let model = try decode(LinkModel.self, #"{"id":"gpt-5","name":"GPT-5"}"#)
        XCTAssertEqual(model.efforts, [])
        XCTAssertNil(model.defaultEffort)
        let tunable = LinkModel(id: "gpt-5", name: "GPT-5", efforts: [LinkEffort(id: "xhigh", name: "Extra High")], defaultEffort: "xhigh")
        XCTAssertEqual(try decode(LinkModel.self, String(decoding: try LinkProtocol.encoder.encode(tunable), as: UTF8.self)), tunable)

        let draft = try decode(LinkBotDraft.self, #"{"name":"Alfred","provider":"codex"}"#)
        XCTAssertEqual(draft, LinkBotDraft(name: "Alfred", provider: "codex"))
        XCTAssertNil(draft.hubPicksFace, "A device that does not say keeps the icon it sent")
        var faceless = draft
        faceless.hubPicksFace = true
        XCTAssertEqual(try decode(LinkBotDraft.self, String(decoding: try LinkProtocol.encoder.encode(faceless), as: UTF8.self)), faceless)

        let file = try decode(LinkAttachment.self, #"{"id":"\#(id)","filename":"a.caf","mediaType":"audio/x-caf","byteCount":3}"#)
        XCTAssertNil(file.voice)
        let voice = LinkVoice(transcript: "Hello", duration: 2.5, waveform: [0.1, 0.9], localeIdentifier: "en_GB")
        let spoken = LinkAttachment(id: id, filename: "a.caf", mediaType: "audio/x-caf", byteCount: 3, voice: voice)
        XCTAssertEqual(try decode(LinkAttachment.self, String(decoding: try LinkProtocol.encoder.encode(spoken), as: UTF8.self)), spoken)
        XCTAssertNil(file.annotation)
        let comment = LinkAnnotation(version: 2, sourceAttachmentID: conversation, sourceFilename: "Photo.png", comment: "Crop here",
                                     region: LinkAnnotation.Region(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
        let marked = LinkAttachment(id: id, filename: "Annotation — Photo.png", mediaType: "image/png", byteCount: 3, annotation: comment)
        XCTAssertEqual(try decode(LinkAttachment.self, String(decoding: try LinkProtocol.encoder.encode(marked), as: UTF8.self)), marked)
        // A comment that does not read leaves a plain file rather than failing the message.
        let unreadable = try decode(LinkAttachment.self,
            #"{"id":"\#(id)","filename":"a.png","mediaType":"image/png","byteCount":3,"annotation":{"comment":7}}"#)
        XCTAssertNil(unreadable.annotation)

        let send = try decode(LinkOutgoingMessage.self, #"{"conversationID":"\#(conversation)","id":"\#(id)","body":"Hi"}"#)
        XCTAssertEqual(send.attachmentIDs, [])
    }

    func testFieldsAddedLaterAreIgnoredByOlderReaders() throws {
        let status = try decode(LinkStatus.self,
            #"{"hubName":"Hub","userName":"Ada","planName":"Default","harnesses":[],"endpoints":[],"protocolVersion":1,"weather":"sunny"}"#)
        XCTAssertEqual(status.hubName, "Hub")
    }
}

/// Version 1 exactly as the first release sends it. Every later release must still read
/// these, or older devices and Hubs stop understanding each other. Never edit an entry;
/// a new message gets a new entry.
final class LinkVersion1Tests: XCTestCase {
    private let a = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    private let b = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
    private let c = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!
    private let date = Date(timeIntervalSince1970: 1_790_000_000)

    private static let requests: [String: String] = [
        "enroll": #"{"request":{"enroll":{"deviceKey":"BEhnsDZStQfLMoSoKK4ZQvb0rOhU49qIX51h+o1GRTuRTSdeWLgusF4zPaU7KyvfPYKhUFhsFaMUDl8p2MoP7s8=","proof":"AQI=","deviceName":"Mac"}},"version":1}"#,
        "status": #"{"version":1,"request":{"status":{}}}"#,
        "subscribe": #"{"version":1,"request":{"subscribe":{}}}"#,
        "bots": #"{"request":{"bots":{}},"version":1}"#,
        "createBot": #"{"version":1,"request":{"createBot":{"_0":{"publicDescription":"Butler","profile":"00000000-0000-0000-0000-00000000000A","backstory":"A butler.","avatarSymbolName":"sparkles","avatarImageData":"AQI=","reasoningEffort":"high","avatarColorIndex":2,"provider":"claude-code","model":"opus","name":"Alfred"}}}}"#,
        "updateBot": #"{"version":1,"request":{"updateBot":{"_1":{"publicDescription":"Butler","provider":"claude-code","backstory":"A butler.","avatarImageData":"AQI=","model":"opus","avatarSymbolName":"sparkles","name":"Alfred","profile":"00000000-0000-0000-0000-00000000000A","avatarColorIndex":2,"reasoningEffort":"high"},"id":"00000000-0000-0000-0000-00000000000A"}}}"#,
        "deleteBot": #"{"request":{"deleteBot":{"id":"00000000-0000-0000-0000-00000000000A"}},"version":1}"#,
        "messages": #"{"version":1,"request":{"messages":{"conversationID":"00000000-0000-0000-0000-00000000000B","after":3}}}"#,
        "send": #"{"version":1,"request":{"send":{"_0":{"body":"Hi","conversationID":"00000000-0000-0000-0000-00000000000B","id":"00000000-0000-0000-0000-00000000000A","attachmentIDs":["00000000-0000-0000-0000-00000000000C"]}}}}"#,
        "upload": #"{"request":{"upload":{"attachment":{"filename":"Report.pdf","mediaType":"application\/pdf","byteCount":7,"id":"00000000-0000-0000-0000-00000000000C"},"data":"CQ==","conversationID":"00000000-0000-0000-0000-00000000000B","offset":0}},"version":1}"#,
        "download": #"{"version":1,"request":{"download":{"attachmentID":"00000000-0000-0000-0000-00000000000C","offset":0,"conversationID":"00000000-0000-0000-0000-00000000000B"}}}"#,
        "react": #"{"version":1,"request":{"react":{"_0":{"conversationID":"00000000-0000-0000-0000-00000000000B","messageID":"00000000-0000-0000-0000-00000000000A","emoji":"👍","present":true}}}}"#
    ]
    private static let responses: [String: String] = [
        "status": #"{"status":{"_0":{"endpoints":[{"host":"hub.local","port":38415}],"harnesses":[{"profile":"00000000-0000-0000-0000-00000000000B","profileName":"Work","provider":"codex","providerName":"Codex"}],"hubName":"Hub","planName":"Family","protocolVersion":1,"userName":"Ada"}}}"#,
        "bots": #"{"bots":{"_0":[{"conversationID":"00000000-0000-0000-0000-00000000000B","createdAt":1790000000,"draft":{"avatarColorIndex":2,"avatarImageData":"AQI=","avatarSymbolName":"sparkles","backstory":"A butler.","model":"opus","name":"Alfred","profile":"00000000-0000-0000-0000-00000000000A","provider":"claude-code","publicDescription":"Butler","reasoningEffort":"high"},"id":"00000000-0000-0000-0000-00000000000A"}]}}"#,
        "bot": #"{"bot":{"_0":{"conversationID":"00000000-0000-0000-0000-00000000000B","createdAt":1790000000,"draft":{"avatarColorIndex":2,"avatarImageData":"AQI=","avatarSymbolName":"sparkles","backstory":"A butler.","model":"opus","name":"Alfred","profile":"00000000-0000-0000-0000-00000000000A","provider":"claude-code","publicDescription":"Butler","reasoningEffort":"high"},"id":"00000000-0000-0000-0000-00000000000A"}}}"#,
        "messages": #"{"messages":{"_0":{"count":1,"messages":[{"attachments":[{"byteCount":7,"filename":"Report.pdf","id":"00000000-0000-0000-0000-00000000000C","mediaType":"application\/pdf"}],"author":{"bot":{"_0":"00000000-0000-0000-0000-00000000000C"}},"body":"Hi","conversationID":"00000000-0000-0000-0000-00000000000B","createdAt":1790000000,"delivered":true,"id":"00000000-0000-0000-0000-00000000000A"}]}}}"#,
        "message": #"{"message":{"_0":{"attachments":[{"byteCount":7,"filename":"Report.pdf","id":"00000000-0000-0000-0000-00000000000C","mediaType":"application\/pdf"}],"author":{"bot":{"_0":"00000000-0000-0000-0000-00000000000C"}},"body":"Hi","conversationID":"00000000-0000-0000-0000-00000000000B","createdAt":1790000000,"delivered":true,"id":"00000000-0000-0000-0000-00000000000A"}}}"#,
        "chunk": #"{"chunk":{"data":"CQ==","total":1}}"#,
        "done": #"{"done":{}}"#,
        "failure": #"{"failure":{"_0":"No"}}"#
    ]
    private static let events: [String: String] = [
        "conversationChanged": #"{"conversationChanged":{"conversationID":"00000000-0000-0000-0000-00000000000B","count":2}}"#,
        "botsChanged": #"{"botsChanged":{}}"#,
        "messageChanged": #"{"messageChanged":{"_0":{"attachments":[],"author":{"bot":{"_0":"00000000-0000-0000-0000-00000000000C"}},"body":"Hi","conversationID":"00000000-0000-0000-0000-00000000000B","createdAt":1790000000,"delivered":true,"id":"00000000-0000-0000-0000-00000000000A","reactions":[{"author":{"you":{}},"emoji":"👍"}]}}}"#,
        "botPhase": #"{"botPhase":{"botID":"00000000-0000-0000-0000-00000000000A","phase":"working"}}"#
    ]
    private static let invitation = #"{"endpoints":[{"host":"hub.local","port":38415}],"expires":1790000000,"hubKey":"BEhnsDZStQfLMoSoKK4ZQvb0rOhU49qIX51h+o1GRTuRTSdeWLgusF4zPaU7KyvfPYKhUFhsFaMUDl8p2MoP7s8=","hubName":"Hub","joinKey":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=","userName":"Ada","version":1}"#

    private var draft: LinkBotDraft {
        LinkBotDraft(name: "Alfred", provider: "claude-code", profile: a, model: "opus", reasoningEffort: "high",
                     publicDescription: "Butler", backstory: "A butler.", avatarSymbolName: "sparkles", avatarColorIndex: 2,
                     avatarImageData: Data([1, 2]))
    }
    private var attachment: LinkAttachment { LinkAttachment(id: c, filename: "Report.pdf", mediaType: "application/pdf", byteCount: 7) }
    private var message: LinkMessage {
        LinkMessage(id: a, conversationID: b, author: .bot(c), body: "Hi", createdAt: date, delivered: true, attachments: [attachment])
    }

    private var nextDraft: (connection: LinkConnectionDraft, computer: LinkComputerDraft, browser: LinkBrowserDraft) {
        (LinkConnectionDraft(id: a, name: "Notion", endpoint: URL(string: "https://mcp.notion.com/mcp")!, description: "Notes", instructions: "Search first."),
         LinkComputerDraft(template: "ubuntu", name: "Workbench", description: "Builds", symbol: "hammer", colour: 3),
         LinkBrowserDraft(name: "Work", description: "Research", symbol: "briefcase", colour: 2))
    }
    private var nextRequests: [String: LinkRequest] {
        let d = nextDraft
        return [
            "connections": .connections, "saveConnection": .saveConnection(d.connection), "deleteConnection": .deleteConnection(id: a),
            "assignConnections": .assignConnections(botID: a, connectionIDs: [b]),
            "signIn": .signIn(connectionID: a, redirect: URL(string: "noodle://sign-in")!),
            "finishSignIn": .finishSignIn(connectionID: a, callback: URL(string: "noodle://sign-in?code=x")!),
            "computers": .computers, "computerTemplates": .computerTemplates, "createComputer": .createComputer(requestID: a, d.computer),
            "updateComputer": .updateComputer(id: a, d.computer), "assignComputers": .assignComputers(botID: a, computerIDs: [b]),
            "deleteComputer": .deleteComputer(id: a), "browsers": .browsers, "createBrowser": .createBrowser(d.browser),
            "updateBrowser": .updateBrowser(id: a, d.browser), "deleteBrowser": .deleteBrowser(id: a),
            "assignBrowsers": .assignBrowsers(botID: a, browserIDs: [b]),
            "groups": .groups, "createGroup": .createGroup(group.draft), "updateGroup": .updateGroup(id: b, group.draft),
            "deleteGroup": .deleteGroup(id: b),
            "openSurface": .openSurface(conversationID: b, attachmentID: c), "linkPreview": .linkPreview(conversationID: b, attachmentID: c),
            "attachmentPreview": .attachmentPreview(conversationID: b, attachmentID: c, pixels: 720),
            "messagePageBefore": .messagePage(LinkMessagePage(conversationID: b, before: 120, limit: 50)),
            "messagePageAfter": .messagePage(LinkMessagePage(conversationID: b, after: 3, limit: 100)),
            "markRead": .markRead(LinkReadMark(conversationID: b, messageID: a)),
            "pushTopic": .pushTopic(LinkPushTopic(topic: "topic")), "noPushTopic": .pushTopic(LinkPushTopic(topic: nil)),
            "kick": .kick(botID: a), "confirmKick": .confirmKick(botID: a, confirmationID: b), "newSession": .newSession(botID: a),
            "organize": .organize(botID: a),
            "toolCatalog": .toolCatalog,
            "noodlet": .noodlet(conversationID: b, attachmentID: c), "noodletArchive": .noodletArchive(grant: a, offset: 524288),
            "noodletCall": .noodletCall(LinkNoodletCall(grant: a, id: b, offset: 0, total: 2, data: Data([1, 2]))),
            "people": .people, "shareBot": .shareBot(id: a, people: [b, c]),
            "setAvatar": .setAvatar(LinkAvatar(symbol: "leaf.fill", colour: 3, imageDigest: "abc")), "noAvatar": .setAvatar(nil),
            "personPicture": .picture(.person(b)),
            "annotatedUpload": .upload(conversationID: b, attachment: LinkAttachment(
                id: c, filename: "Annotation — Report.txt", mediaType: "text/plain", byteCount: 7,
                annotation: LinkAnnotation(version: 2, sourceAttachmentID: a, sourceFilename: "Report.pdf", sourceMessageID: b,
                                           quote: "Q3 revenue", comment: "Check this figure")), offset: 0, data: Data([9])),
        ]
    }
    private var group: LinkGroup {
        LinkGroup(id: b, draft: LinkGroupDraft(name: "House", publicDescription: "Staff", botIDs: [a]), createdAt: date, readUpTo: date)
    }
    private var nextResponses: [String: LinkResponse] {
        let d = nextDraft
        let connection = LinkConnection(draft: d.connection, iconData: Data([1]), botIDs: [b], signedIn: true, problem: nil)
        let computer = LinkComputer(id: a, name: "Workbench", description: "Builds", kind: "Linux", state: "Running", symbol: "hammer",
                                    colour: 3, icon: Data([2]), botIDs: [b])
        let browser = LinkBrowser(id: a, name: "Work", description: "Research", symbol: "briefcase", colour: 2, icon: Data([3]),
                                  paused: true, botIDs: [b])
        let marked = LinkAttachment(id: c, filename: "Annotation — Photo.png", mediaType: "image/png", byteCount: 9,
                                    annotation: LinkAnnotation(version: 2, sourceAttachmentID: a, sourceFilename: "Photo.png", comment: "Crop here",
                                                               region: LinkAnnotation.Region(x: 0.25, y: 0.5, width: 0.5, height: 0.25)))
        let link = LinkAttachment(id: c, filename: "Hacker News.webloc", mediaType: "application/x-webloc", byteCount: 180,
                                  url: URL(string: "noodlebrowser://00000000-0000-0000-0000-00000000000a?tab=00000000-0000-0000-0000-00000000000b"),
                                  card: LinkCardInfo(title: "Hacker News", detail: "https://news.ycombinator.com", image: Data([4]),
                                                     symbol: "globe", colour: 1, icon: Data([5]), capturedAt: date))
        return [
            "kickConfirmation": .kickConfirmation(LinkKickConfirmation(id: a, title: "Safeguards stopped Alfred", message: "Stopped.",
                                                                       confirmTitle: "Resume", offersNewSession: true)),
            "connections": .connections([connection]), "connection": .connection(connection),
            "computers": .computers([computer]), "computer": .computer(computer),
            "computerTemplates": .computerTemplates([LinkComputerTemplate(id: "ubuntu", name: "Ubuntu", description: "Linux", symbol: "terminal")]),
            "browsers": .browsers([browser]), "browser": .browser(browser), "picture": .picture(Data([6])), "noPicture": .picture(nil),
            "messagePage": .messages(LinkMessages(messages: [LinkMessage(id: a, conversationID: b, author: .bot(a), body: "Hi", createdAt: date,
                                                                         delivered: true)], count: 120, start: 70)),
            "linkMessage": .message(LinkMessage(id: a, conversationID: b, author: .bot(c), body: "Here", createdAt: date, delivered: true,
                                                attachments: [link])),
            "readBot": .bot(LinkBot(id: a, conversationID: b, draft: LinkBotDraft(name: "Alfred", provider: "codex"), createdAt: date,
                                    readUpTo: date)),
            "people": .people([LinkPerson(id: b, name: "Grace")]),
            "picturedPeople": .people([LinkPerson(id: b, name: "Grace", avatar: LinkAvatar(colour: 2, imageDigest: "abc")),
                                       LinkPerson(id: c, name: "Bea", avatar: LinkAvatar(symbol: "leaf.fill", colour: 1))]),
            "avatarStatus": .status(LinkStatus(hubName: "Hub", userName: "Ada", planName: "Family", harnesses: [], endpoints: [],
                                               userID: a, avatar: LinkAvatar(colour: 4, imageDigest: "abc"))),
            "ownBot": .bot(LinkBot(id: a, conversationID: b, draft: LinkBotDraft(name: "Alfred", provider: "codex"), createdAt: date,
                                   sharedWith: [c])),
            "sharedBot": .bot(LinkBot(id: a, conversationID: c, draft: LinkBotDraft(name: "Alfred", provider: ""), createdAt: date,
                                      owner: "Ada")),
            "toolCatalog": .toolCatalog([LinkToolPreset(id: "notion", name: "Notion", summary: "Pages.", instructions: "Search first.",
                                                        endpoint: URL(string: "https://mcp.notion.com/mcp")!, badge: "Experimental",
                                                        icon: Data([7]))]),
            "groups": .groups([group]), "group": .group(group),
            "noodlet": .noodlet(LinkNoodlet(grant: a, noodletID: b, revision: "abc", byteCount: 9, manifest: Data([3]))),
            "noodletAnswer": .noodletAnswer(Data([4])),
            "markedMessage": .message(LinkMessage(id: a, conversationID: b, author: .you, body: "See", createdAt: date, delivered: true,
                                                  attachments: [marked])),
            "annotationsStatus": .status(LinkStatus(hubName: "Hub", userName: "Ada", planName: "Family", harnesses: [], endpoints: [],
                                                    keepsAnnotations: true)),
            "pausesStatus": .status(LinkStatus(hubName: "Hub", userName: "Ada", planName: "Family", harnesses: [], endpoints: [],
                                               explainsPauses: true)),
            "pausedBot": .bot(LinkBot(id: a, conversationID: b, draft: LinkBotDraft(name: "Alfred", provider: "codex"), createdAt: date,
                                      phase: .offline, pause: LinkBotPause(summary: "Paused: plan limit", until: date, detail: "Used up."))),
        ]
    }
    private var nextEvents: [String: LinkEvent] {
        let computer = LinkComputer(id: a, name: "Workbench", kind: "Linux", state: "Running", symbol: "hammer")
        return [
            "connectionsChanged": .connectionsChanged, "signInPage": .signInPage(connectionID: a, url: URL(string: "https://example.com/auth")!),
            "computersChanged": .computersChanged, "computerCreated": .computerCreated(requestID: a, computer: computer, error: nil),
            "computerFailed": .computerCreated(requestID: a, computer: nil, error: "No space"), "browsersChanged": .browsersChanged,
            "surfaceOpened": .surfaceOpened(sessionID: a), "surfaceFailed": .surfaceFailed(reason: "The computer is stopped."),
            "readChanged": .readChanged(conversationID: b, upTo: date), "groupsChanged": .groupsChanged,
            "surfaceControls": .surfaceControls(controls: Gamepad(pads: [Gamepad.Pad(left: "left", right: "right")],
                                                                  buttons: [Gamepad.Button(key: "space", label: "Jump")], menu: "escape")),
        ]
    }

    /// Everything added after the first release, as the next release sends it: managing
    /// connections, computers and browsers, links with their cards, live views and their pictures.
    func testMessagesOfTheNextReleaseStillRead() throws {
        XCTAssertEqual(Set(Self.nextRequestJSON.keys), Set(nextRequests.keys))
        for (name, json) in Self.nextRequestJSON {
            XCTAssertEqual(try LinkProtocol.decode(Data(json.utf8)).get(), nextRequests[name], name)
        }
        XCTAssertEqual(Set(Self.nextResponseJSON.keys), Set(nextResponses.keys))
        for (name, json) in Self.nextResponseJSON {
            XCTAssertEqual(try LinkProtocol.decodeResponse(Data(json.utf8)), nextResponses[name], name)
        }
        XCTAssertEqual(Set(Self.nextEventJSON.keys), Set(nextEvents.keys))
        for (name, json) in Self.nextEventJSON {
            XCTAssertEqual(LinkProtocol.decodeEvent(Data(json.utf8)), nextEvents[name], name)
        }
    }

    /// A live view's video and what goes back up it, byte for byte.
    func testLiveViewsOfTheNextReleaseStillRead() throws {
        let hex = "010000000100000000000000070140890000000000004082c000000000000200000002670100000002680200000003650304"
        let bytes = Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(hex.dropFirst($0).prefix(2), radix: 16)! })
        let packet = SurfacePacket(sequence: 7, keyFrame: true, width: 800, height: 600,
                                   parameterSets: [Data([0x67, 1]), Data([0x68, 2])], sample: Data([0x65, 3, 4]))
        XCTAssertEqual(LinkSurface.message(bytes), .packets([packet]))
        let controls: [SurfaceControl] = [.input(.pointer(.down, x: 10, y: 20, clickCount: 2)), .input(.scroll(x: 1, y: 2, dx: 0, dy: -40)),
                                          .input(.key(.enter)), .input(.text("hi")), .view(width: 1206, height: 2622), .keyFrame,
                                          .rate(bitsPerSecond: 1_500_000), .input(.hold(key: "z", pressed: true))]
        XCTAssertEqual(Self.controlJSON.map { SurfaceControl(Data($0.utf8)) }, controls)
    }

    private static let nextRequestJSON: [String: String] = [
        "messagePageBefore": #"{"version":1,"request":{"messagePage":{"_0":{"before":120,"limit":50,"conversationID":"00000000-0000-0000-0000-00000000000B"}}}}"#,
        "messagePageAfter": #"{"version":1,"request":{"messagePage":{"_0":{"conversationID":"00000000-0000-0000-0000-00000000000B","after":3,"limit":100}}}}"#,
        "markRead": #"{"version":1,"request":{"markRead":{"_0":{"conversationID":"00000000-0000-0000-0000-00000000000B","messageID":"00000000-0000-0000-0000-00000000000A"}}}}"#,
        "pushTopic": #"{"version":1,"request":{"pushTopic":{"_0":{"topic":"topic"}}}}"#,
        "noPushTopic": #"{"version":1,"request":{"pushTopic":{"_0":{}}}}"#,
        "kick": #"{"version":1,"request":{"kick":{"botID":"00000000-0000-0000-0000-00000000000A"}}}"#,
        "confirmKick": #"{"version":1,"request":{"confirmKick":{"botID":"00000000-0000-0000-0000-00000000000A","confirmationID":"00000000-0000-0000-0000-00000000000B"}}}"#,
        "newSession": #"{"version":1,"request":{"newSession":{"botID":"00000000-0000-0000-0000-00000000000A"}}}"#,
        "organize": #"{"version":1,"request":{"organize":{"botID":"00000000-0000-0000-0000-00000000000A"}}}"#,
        "toolCatalog": #"{"version":1,"request":{"toolCatalog":{}}}"#,
        "assignBrowsers": #"{"version":1,"request":{"assignBrowsers":{"botID":"00000000-0000-0000-0000-00000000000A","browserIDs":["00000000-0000-0000-0000-00000000000B"]}}}"#,
        "assignComputers": #"{"request":{"assignComputers":{"botID":"00000000-0000-0000-0000-00000000000A","computerIDs":["00000000-0000-0000-0000-00000000000B"]}},"version":1}"#,
        "assignConnections": #"{"version":1,"request":{"assignConnections":{"botID":"00000000-0000-0000-0000-00000000000A","connectionIDs":["00000000-0000-0000-0000-00000000000B"]}}}"#,
        "browsers": #"{"version":1,"request":{"browsers":{}}}"#,
        "computerTemplates": #"{"version":1,"request":{"computerTemplates":{}}}"#,
        "computers": #"{"version":1,"request":{"computers":{}}}"#,
        "connections": #"{"version":1,"request":{"connections":{}}}"#,
        "createBrowser": #"{"version":1,"request":{"createBrowser":{"_0":{"description":"Research","symbol":"briefcase","colour":2,"name":"Work"}}}}"#,
        "createComputer": #"{"version":1,"request":{"createComputer":{"requestID":"00000000-0000-0000-0000-00000000000A","_1":{"template":"ubuntu","description":"Builds","symbol":"hammer","colour":3,"name":"Workbench"}}}}"#,
        "deleteBrowser": #"{"version":1,"request":{"deleteBrowser":{"id":"00000000-0000-0000-0000-00000000000A"}}}"#,
        "deleteComputer": #"{"version":1,"request":{"deleteComputer":{"id":"00000000-0000-0000-0000-00000000000A"}}}"#,
        "deleteConnection": #"{"version":1,"request":{"deleteConnection":{"id":"00000000-0000-0000-0000-00000000000A"}}}"#,
        "finishSignIn": #"{"version":1,"request":{"finishSignIn":{"connectionID":"00000000-0000-0000-0000-00000000000A","callback":"noodle:\/\/sign-in?code=x"}}}"#,
        "linkPreview": #"{"version":1,"request":{"linkPreview":{"attachmentID":"00000000-0000-0000-0000-00000000000C","conversationID":"00000000-0000-0000-0000-00000000000B"}}}"#,
        "attachmentPreview": #"{"version":1,"request":{"attachmentPreview":{"attachmentID":"00000000-0000-0000-0000-00000000000C","conversationID":"00000000-0000-0000-0000-00000000000B","pixels":720}}}"#,
        "openSurface": #"{"version":1,"request":{"openSurface":{"attachmentID":"00000000-0000-0000-0000-00000000000C","conversationID":"00000000-0000-0000-0000-00000000000B"}}}"#,
        "saveConnection": #"{"version":1,"request":{"saveConnection":{"_0":{"id":"00000000-0000-0000-0000-00000000000A","description":"Notes","endpoint":"https:\/\/mcp.notion.com\/mcp","instructions":"Search first.","name":"Notion"}}}}"#,
        "signIn": #"{"version":1,"request":{"signIn":{"redirect":"noodle:\/\/sign-in","connectionID":"00000000-0000-0000-0000-00000000000A"}}}"#,
        "updateBrowser": #"{"version":1,"request":{"updateBrowser":{"id":"00000000-0000-0000-0000-00000000000A","_1":{"description":"Research","symbol":"briefcase","colour":2,"name":"Work"}}}}"#,
        "updateComputer": #"{"version":1,"request":{"updateComputer":{"id":"00000000-0000-0000-0000-00000000000A","_1":{"template":"ubuntu","description":"Builds","symbol":"hammer","colour":3,"name":"Workbench"}}}}"#,
        "groups": #"{"version":1,"request":{"groups":{}}}"#,
        "createGroup": #"{"version":1,"request":{"createGroup":{"_0":{"name":"House","publicDescription":"Staff","botIDs":["00000000-0000-0000-0000-00000000000A"]}}}}"#,
        "updateGroup": #"{"version":1,"request":{"updateGroup":{"id":"00000000-0000-0000-0000-00000000000B","_1":{"name":"House","publicDescription":"Staff","botIDs":["00000000-0000-0000-0000-00000000000A"]}}}}"#,
        "deleteGroup": #"{"version":1,"request":{"deleteGroup":{"id":"00000000-0000-0000-0000-00000000000B"}}}"#,
        "noodlet": #"{"version":1,"request":{"noodlet":{"attachmentID":"00000000-0000-0000-0000-00000000000C","conversationID":"00000000-0000-0000-0000-00000000000B"}}}"#,
        "noodletArchive": #"{"version":1,"request":{"noodletArchive":{"grant":"00000000-0000-0000-0000-00000000000A","offset":524288}}}"#,
        "noodletCall": #"{"version":1,"request":{"noodletCall":{"_0":{"grant":"00000000-0000-0000-0000-00000000000A","id":"00000000-0000-0000-0000-00000000000B","offset":0,"total":2,"data":"AQI="}}}}"#,
        "people": #"{"version":1,"request":{"people":{}}}"#,
        "shareBot": #"{"version":1,"request":{"shareBot":{"id":"00000000-0000-0000-0000-00000000000A","people":["00000000-0000-0000-0000-00000000000B","00000000-0000-0000-0000-00000000000C"]}}}"#,
        "setAvatar": #"{"version":1,"request":{"setAvatar":{"_0":{"symbol":"leaf.fill","colour":3,"imageDigest":"abc"}}}}"#,
        "noAvatar": #"{"version":1,"request":{"setAvatar":{}}}"#,
        "personPicture": #"{"version":1,"request":{"picture":{"_0":{"person":{"_0":"00000000-0000-0000-0000-00000000000B"}}}}}"#,
        "annotatedUpload": #"{"version":1,"request":{"upload":{"conversationID":"00000000-0000-0000-0000-00000000000B","attachment":{"id":"00000000-0000-0000-0000-00000000000C","filename":"Annotation — Report.txt","mediaType":"text\/plain","byteCount":7,"annotation":{"version":2,"sourceAttachmentID":"00000000-0000-0000-0000-00000000000A","sourceFilename":"Report.pdf","sourceMessageID":"00000000-0000-0000-0000-00000000000B","quote":"Q3 revenue","comment":"Check this figure"}},"offset":0,"data":"CQ=="}}}"#
    ]
    private static let nextResponseJSON: [String: String] = [
        "kickConfirmation": #"{"kickConfirmation":{"_0":{"id":"00000000-0000-0000-0000-00000000000A","title":"Safeguards stopped Alfred","message":"Stopped.","confirmTitle":"Resume","offersNewSession":true}}}"#,
        "messagePage": #"{"messages":{"_0":{"count":120,"start":70,"messages":[{"attachments":[],"reactions":[],"author":{"bot":{"_0":"00000000-0000-0000-0000-00000000000A"}},"id":"00000000-0000-0000-0000-00000000000A","conversationID":"00000000-0000-0000-0000-00000000000B","createdAt":1790000000,"body":"Hi","delivered":true}]}}}"#,
        "browser": #"{"browser":{"_0":{"name":"Work","symbol":"briefcase","botIDs":["00000000-0000-0000-0000-00000000000B"],"id":"00000000-0000-0000-0000-00000000000A","icon":"Aw==","colour":2,"description":"Research","paused":true}}}"#,
        "browsers": #"{"browsers":{"_0":[{"paused":true,"id":"00000000-0000-0000-0000-00000000000A","symbol":"briefcase","botIDs":["00000000-0000-0000-0000-00000000000B"],"colour":2,"name":"Work","icon":"Aw==","description":"Research"}]}}"#,
        "computer": #"{"computer":{"_0":{"state":"Running","name":"Workbench","symbol":"hammer","botIDs":["00000000-0000-0000-0000-00000000000B"],"id":"00000000-0000-0000-0000-00000000000A","icon":"Ag==","colour":3,"description":"Builds","kind":"Linux"}}}"#,
        "computerTemplates": #"{"computerTemplates":{"_0":[{"symbol":"terminal","id":"ubuntu","name":"Ubuntu","description":"Linux"}]}}"#,
        "computers": #"{"computers":{"_0":[{"icon":"Ag==","colour":3,"kind":"Linux","description":"Builds","botIDs":["00000000-0000-0000-0000-00000000000B"],"id":"00000000-0000-0000-0000-00000000000A","symbol":"hammer","name":"Workbench","state":"Running"}]}}"#,
        "connection": #"{"connection":{"_0":{"signedIn":true,"botIDs":["00000000-0000-0000-0000-00000000000B"],"draft":{"id":"00000000-0000-0000-0000-00000000000A","description":"Notes","endpoint":"https:\/\/mcp.notion.com\/mcp","instructions":"Search first.","name":"Notion"},"iconData":"AQ=="}}}"#,
        "connections": #"{"connections":{"_0":[{"signedIn":true,"botIDs":["00000000-0000-0000-0000-00000000000B"],"draft":{"id":"00000000-0000-0000-0000-00000000000A","description":"Notes","endpoint":"https:\/\/mcp.notion.com\/mcp","instructions":"Search first.","name":"Notion"},"iconData":"AQ=="}]}}"#,
        "linkMessage": #"{"message":{"_0":{"reactions":[],"id":"00000000-0000-0000-0000-00000000000A","attachments":[{"id":"00000000-0000-0000-0000-00000000000C","mediaType":"application\/x-webloc","filename":"Hacker News.webloc","card":{"icon":"BQ==","symbol":"globe","colour":1,"title":"Hacker News","capturedAt":1790000000,"detail":"https:\/\/news.ycombinator.com","image":"BA=="},"byteCount":180,"url":"noodlebrowser:\/\/00000000-0000-0000-0000-00000000000a?tab=00000000-0000-0000-0000-00000000000b"}],"body":"Here","delivered":true,"createdAt":1790000000,"conversationID":"00000000-0000-0000-0000-00000000000B","author":{"bot":{"_0":"00000000-0000-0000-0000-00000000000C"}}}}}"#,
        "noPicture": #"{"picture":{}}"#,
        "picture": #"{"picture":{"_0":"Bg=="}}"#,
        "toolCatalog": #"{"toolCatalog":{"_0":[{"id":"notion","name":"Notion","summary":"Pages.","instructions":"Search first.","endpoint":"https:\/\/mcp.notion.com\/mcp","badge":"Experimental","icon":"Bw=="}]}}"#,
        "readBot": #"{"bot":{"_0":{"id":"00000000-0000-0000-0000-00000000000A","conversationID":"00000000-0000-0000-0000-00000000000B","draft":{"name":"Alfred","provider":"codex"},"createdAt":1790000000,"readUpTo":1790000000}}}"#,
        "people": #"{"people":{"_0":[{"id":"00000000-0000-0000-0000-00000000000B","name":"Grace"}]}}"#,
        "picturedPeople": #"{"people":{"_0":[{"id":"00000000-0000-0000-0000-00000000000B","name":"Grace","avatar":{"colour":2,"imageDigest":"abc"}},{"id":"00000000-0000-0000-0000-00000000000C","name":"Bea","avatar":{"symbol":"leaf.fill","colour":1}}]}}"#,
        "avatarStatus": #"{"status":{"_0":{"hubName":"Hub","userName":"Ada","planName":"Family","harnesses":[],"endpoints":[],"protocolVersion":1,"canPairDevices":false,"isAdmin":false,"canShareBots":false,"userID":"00000000-0000-0000-0000-00000000000A","avatar":{"colour":4,"imageDigest":"abc"}}}}"#,
        "ownBot": #"{"bot":{"_0":{"id":"00000000-0000-0000-0000-00000000000A","conversationID":"00000000-0000-0000-0000-00000000000B","draft":{"name":"Alfred","provider":"codex"},"createdAt":1790000000,"sharedWith":["00000000-0000-0000-0000-00000000000C"]}}}"#,
        "sharedBot": #"{"bot":{"_0":{"id":"00000000-0000-0000-0000-00000000000A","conversationID":"00000000-0000-0000-0000-00000000000C","draft":{"name":"Alfred","provider":""},"createdAt":1790000000,"owner":"Ada"}}}"#,
        "groups": #"{"groups":{"_0":[{"id":"00000000-0000-0000-0000-00000000000B","draft":{"name":"House","publicDescription":"Staff","botIDs":["00000000-0000-0000-0000-00000000000A"]},"createdAt":1790000000,"readUpTo":1790000000}]}}"#,
        "group": #"{"group":{"_0":{"id":"00000000-0000-0000-0000-00000000000B","draft":{"name":"House","publicDescription":"Staff","botIDs":["00000000-0000-0000-0000-00000000000A"]},"createdAt":1790000000,"readUpTo":1790000000}}}"#,
        "noodlet": #"{"noodlet":{"_0":{"grant":"00000000-0000-0000-0000-00000000000A","noodletID":"00000000-0000-0000-0000-00000000000B","revision":"abc","byteCount":9,"manifest":"Aw=="}}}"#,
        "noodletAnswer": #"{"noodletAnswer":{"_0":"BA=="}}"#,
        "markedMessage": #"{"message":{"_0":{"id":"00000000-0000-0000-0000-00000000000A","conversationID":"00000000-0000-0000-0000-00000000000B","author":{"you":{}},"body":"See","createdAt":1790000000,"delivered":true,"attachments":[{"id":"00000000-0000-0000-0000-00000000000C","filename":"Annotation — Photo.png","mediaType":"image\/png","byteCount":9,"annotation":{"version":2,"sourceAttachmentID":"00000000-0000-0000-0000-00000000000A","sourceFilename":"Photo.png","comment":"Crop here","region":{"x":0.25,"y":0.5,"width":0.5,"height":0.25}}}]}}}"#,
        "annotationsStatus": #"{"status":{"_0":{"hubName":"Hub","userName":"Ada","planName":"Family","harnesses":[],"endpoints":[],"protocolVersion":1,"keepsAnnotations":true}}}"#,
        "pausesStatus": #"{"status":{"_0":{"hubName":"Hub","userName":"Ada","planName":"Family","harnesses":[],"endpoints":[],"protocolVersion":1,"explainsPauses":true}}}"#,
        "pausedBot": #"{"bot":{"_0":{"id":"00000000-0000-0000-0000-00000000000A","conversationID":"00000000-0000-0000-0000-00000000000B","draft":{"name":"Alfred","provider":"codex"},"createdAt":1790000000,"phase":"offline","pause":{"summary":"Paused: plan limit","until":1790000000,"detail":"Used up.","kickable":false}}}}"#
    ]
    private static let nextEventJSON: [String: String] = [
        "browsersChanged": #"{"browsersChanged":{}}"#,
        "computerCreated": #"{"computerCreated":{"requestID":"00000000-0000-0000-0000-00000000000A","computer":{"name":"Workbench","symbol":"hammer","id":"00000000-0000-0000-0000-00000000000A","colour":0,"kind":"Linux","botIDs":[],"state":"Running"}}}"#,
        "computerFailed": #"{"computerCreated":{"error":"No space","requestID":"00000000-0000-0000-0000-00000000000A"}}"#,
        "computersChanged": #"{"computersChanged":{}}"#,
        "connectionsChanged": #"{"connectionsChanged":{}}"#,
        "signInPage": #"{"signInPage":{"connectionID":"00000000-0000-0000-0000-00000000000A","url":"https:\/\/example.com\/auth"}}"#,
        "surfaceFailed": #"{"surfaceFailed":{"reason":"The computer is stopped."}}"#,
        "surfaceOpened": #"{"surfaceOpened":{"sessionID":"00000000-0000-0000-0000-00000000000A"}}"#,
        "readChanged": #"{"readChanged":{"conversationID":"00000000-0000-0000-0000-00000000000B","upTo":1790000000}}"#,
        "groupsChanged": #"{"groupsChanged":{}}"#,
        "surfaceControls": #"{"surfaceControls":{"controls":{"pads":[{"left":"left","right":"right"}],"buttons":[{"key":"space","label":"Jump"}],"menu":"escape"}}}"#
    ]
    private static let controlJSON = [
        #"{"input":{"_0":{"pointer":{"_0":"down","clickCount":2,"x":10,"y":20}}}}"#,
        #"{"input":{"_0":{"scroll":{"dx":0,"dy":-40,"x":1,"y":2}}}}"#,
        #"{"input":{"_0":{"key":{"_0":"enter"}}}}"#,
        #"{"input":{"_0":{"text":{"_0":"hi"}}}}"#,
        #"{"view":{"height":2622,"width":1206}}"#,
        #"{"keyFrame":{}}"#,
        #"{"rate":{"bitsPerSecond":1500000}}"#,
        #"{"input":{"_0":{"hold":{"key":"z","pressed":true}}}}"#
    ]

    func testVersion1RequestsStillRead() throws {
        let expected: [String: LinkRequest] = [
            "enroll": .enroll(deviceKey: try LinkPublicKey(x963: Data(base64Encoded: "BEhnsDZStQfLMoSoKK4ZQvb0rOhU49qIX51h+o1GRTuRTSdeWLgusF4zPaU7KyvfPYKhUFhsFaMUDl8p2MoP7s8=")!), proof: Data([1, 2]), deviceName: "Mac"), "status": .status, "subscribe": .subscribe, "bots": .bots,
            "createBot": .createBot(draft), "updateBot": .updateBot(id: a, draft), "deleteBot": .deleteBot(id: a),
            "messages": .messages(conversationID: b, after: 3),
            "send": .send(LinkOutgoingMessage(conversationID: b, id: a, body: "Hi", attachmentIDs: [c])),
            "upload": .upload(conversationID: b, attachment: attachment, offset: 0, data: Data([9])),
            "download": .download(conversationID: b, attachmentID: c, offset: 0),
            "react": .react(LinkReactionChange(conversationID: b, messageID: a, emoji: "👍", present: true)),
        ]
        XCTAssertEqual(Set(Self.requests.keys), Set(expected.keys))
        for (name, json) in Self.requests {
            XCTAssertEqual(try LinkProtocol.decode(Data(json.utf8)).get(), expected[name], name)
        }
    }

    func testVersion1ResponsesStillRead() throws {
        let status = LinkStatus(hubName: "Hub", userName: "Ada", planName: "Family",
                                harnesses: [LinkHarness(provider: "codex", providerName: "Codex", profile: b, profileName: "Work")],
                                endpoints: [LinkEndpoint(host: "hub.local", port: 38415)])
        let bot = LinkBot(id: a, conversationID: b, draft: draft, createdAt: date)
        let expected: [String: LinkResponse] = [
            "status": .status(status), "bots": .bots([bot]), "bot": .bot(bot),
            "messages": .messages(LinkMessages(messages: [message], count: 1)), "message": .message(message),
            "chunk": .chunk(data: Data([9]), total: 1), "done": .done, "failure": .failure("No"),
        ]
        XCTAssertEqual(Set(Self.responses.keys), Set(expected.keys))
        for (name, json) in Self.responses {
            XCTAssertEqual(try LinkProtocol.decodeResponse(Data(json.utf8)), expected[name], name)
        }
    }

    func testVersion1EventsStillRead() {
        let expected: [String: LinkEvent] = [
            "conversationChanged": .conversationChanged(conversationID: b, count: 2), "botsChanged": .botsChanged,
            "messageChanged": .messageChanged(LinkMessage(id: a, conversationID: b, author: .bot(c), body: "Hi", createdAt: date,
                                                          delivered: true, reactions: [LinkReaction(author: .you, emoji: "👍")])),
            "botPhase": .botPhase(botID: a, phase: .working),
        ]
        for (name, json) in Self.events {
            XCTAssertEqual(LinkProtocol.decodeEvent(Data(json.utf8)), expected[name], name)
        }
    }

    /// Devices no longer lend tools to the Hub's bots; the Hub's bots use only the Hub's own.
    func testDeviceToolMessagesAreRetired() {
        let requests = [
            #"{"version":1,"request":{"publishTools":{"botID":"00000000-0000-0000-0000-00000000000A","catalogue":"W10="}}}"#,
            #"{"version":1,"request":{"toolResult":{"result":"e30=","callID":"00000000-0000-0000-0000-00000000000A"}}}"#,
        ]
        for json in requests {
            XCTAssertThrowsError(try LinkProtocol.decode(Data(json.utf8)).get(), json)
        }
        let call = #"{"toolCall":{"botID":"00000000-0000-0000-0000-00000000000B","callID":"00000000-0000-0000-0000-00000000000A","request":"e30="}}"#
        XCTAssertNil(LinkProtocol.decodeEvent(Data(call.utf8)))
    }

    func testVersion1InvitationsStillRead() throws {
        let invitation = try LinkProtocol.decoder.decode(LinkInvitation.self, from: Data(Self.invitation.utf8))
        XCTAssertEqual(invitation.hubName, "Hub")
        XCTAssertEqual(invitation.userName, "Ada")
        XCTAssertEqual(invitation.endpoints, [LinkEndpoint(host: "hub.local", port: 38415)])
        XCTAssertEqual(invitation.expires, date)
        XCTAssertEqual(invitation.version, 1)
    }

    /// When a paused bot resumes reads in the device's own time zone, with the day only when it is not today.
    func testAPauseSaysWhenTheBotResumesWhereTheDeviceIs() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let locale = Locale(identifier: "en_GB")
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: 9))!
        let pause = LinkBotPause(summary: "Paused: plan limit", until: now.addingTimeInterval(5 * 3600 + 20 * 60))
        XCTAssertEqual(pause.shown(now: now, calendar: calendar, locale: locale), "Paused: plan limit, resumes at 14:20")
        let tomorrow = LinkBotPause(summary: "Paused: plan limit", until: now.addingTimeInterval(26 * 3600))
        XCTAssertTrue(tomorrow.shown(now: now, calendar: calendar, locale: locale).hasPrefix("Paused: plan limit, resumes 23 Oct"),
                      tomorrow.shown(now: now, calendar: calendar, locale: locale))
        // Without a time, or once it has passed, only the reason.
        XCTAssertEqual(LinkBotPause(summary: "Paused: recovery interrupted").shown(now: now), "Paused: recovery interrupted")
        XCTAssertEqual(LinkBotPause(summary: "Paused: plan limit", until: now.addingTimeInterval(-1)).shown(now: now), "Paused: plan limit")
    }
}
