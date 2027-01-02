// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppIntents
import CloudKit
import Foundation
import HubLink
import NoodleWallpaperCore
import Observation
import SwiftUI
import UIKit
@testable import NoodleMobile
import Synchronization
import Testing
import UniformTypeIdentifiers

/// A Hub with one bot that answers every message, reached over QUIC like the real one.
private actor FakeHub {
    var bot = LinkBot(id: UUID(), conversationID: UUID(),
                      draft: LinkBotDraft(name: "Scout", provider: "claude"), createdAt: Date(timeIntervalSince1970: 0))
    var toolOptions = LinkToolRequestOptions(choices: [])
    var toolLookups = 0
    var toolAnswers: [UUID?] = []
    var savedTool: LinkConnection?
    var deletedTools: [UUID] = []
    enum ToolOutage { case list, delete }
    private var toolOutage: ToolOutage?
    func failTools(_ outage: ToolOutage?) { toolOutage = outage }
    func editTool(_ connection: LinkConnection) { savedTool = connection }
    func finishToolSignIn() {
        guard let savedTool else { return }
        self.savedTool?.signedIn = true
        toolOptions = .init(choices: [.init(id: savedTool.id, name: savedTool.draft.name)])
    }

    var comparisons: [LinkReactionSync] = []
    func appendForComparison(_ message: LinkMessage) { messages.append(message) }

    func setReactions(_ reactions: [LinkReaction], at cursor: LinkReactionCursor, index: Int = 0) {
        bot.reactionCursor = cursor
        messages[index].reactions = reactions
    }

    func setToolOwner(_ name: String?) { bot.owner = name }
    func offer(_ options: LinkToolRequestOptions) { toolOptions = options }

    @discardableResult func askForTool(id: UUID = UUID(), state: LinkToolRequest.State = .waiting) -> LinkToolRequest {
        let request = LinkToolRequest(id: id, botID: bot.id, conversationID: bot.conversationID, catalogueID: "gmail",
                                      name: "Gmail", summary: "Read email", iconName: "gmail", reason: "Find my receipt",
                                      createdAt: Date(timeIntervalSince1970: 50), expiresAt: Date(timeIntervalSince1970: 4_000_000_000), state: state)
        messages.removeAll { $0.id == id }
        messages.append(LinkMessage(id: id, conversationID: bot.conversationID, author: .bot(bot.id), body: "Please connect Gmail.",
                                    createdAt: Date(), delivered: true, toolRequest: request))
        return request
    }

    var created: [LinkBot] = []
    var groups: [LinkGroup] = []
    /// Files by ID, as uploaded or given to the bot's messages.
    var files: [UUID: (attachment: LinkAttachment, data: Data)] = [:]
    var downloads = 0
    var pictureFetches = 0
    var cardFetches = 0
    var previewFetches = 0
    /// The small picture the Hub makes of a file, as a red square.
    static let preview = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    }
    /// Bot edits as the phone sent them.
    var edits: [LinkBotDraft] = []
    /// Where the phone asked to hear of unread replies, in order.
    var pushTopics: [String?] = []
    var messages: [LinkMessage] = []
    var pageRequests = 0
    var pagesWhenListed: [Int] = []
    /// Where it listens, which it tells the phone when pairing, as the real Hub does.
    var endpoints: [LinkEndpoint] = []

    /// Sends answered with a timeout. When `keepsFailedSends`, the message is taken all the same, as when only the answer is lost.
    var failingSends = 0
    var keepsFailedSends = false
    var acceptedSendRequests = 0

    func listen(at endpoint: LinkEndpoint) { endpoints = [endpoint] }

    /// The live streams phones opened, each told at once that the Hub took it on, as the real Hub does.
    var followers: [any LinkServerStream] = []

    func follow(_ stream: any LinkServerStream) {
        followers.append(stream)
        if holdsFollows { held.append(stream) } else { stream.send(Data()) }
    }

    /// Streams not yet taken on, as by a Hub slow to answer, until `releaseFollows`.
    var holdsFollows = false
    var held: [any LinkServerStream] = []

    func holdFollows() { holdsFollows = true }

    func releaseFollows() {
        holdsFollows = false
        held.forEach { $0.send(Data()) }
        held = []
    }

    func push(_ event: LinkEvent) { followers.last?.send(LinkProtocol.encode(event)) }

    func endStreams() { followers.forEach { $0.close() } }

    /// Whether the Hub turns live streams down, answering each with a refusal instead of taking it on.
    var refusesFollows = false

    func refuseFollows(_ refusing: Bool) { refusesFollows = refusing }

    /// Conversations whose messages do not load, as on a lossy link.
    var failingConversations: Set<UUID> = []

    func failLoading(_ conversationID: UUID) { failingConversations.insert(conversationID) }

    func failSends(_ count: Int, keeping: Bool = false) {
        failingSends = count
        keepsFailedSends = keeping
    }

    func bodies(saying body: String) -> Int { messages.count { $0.body == body } }

    func setPicture(_ data: Data) { bot.draft.avatarImageData = data }

    func setStatus(_ status: String?) { bot.status = status }

    /// Held calls the Hub refuses to decide, and the decisions it took, in order.
    var failingApprovals: Set<UUID> = []
    var decisions: [LinkApprovalDecision] = []
    var allowances: [LinkApprovalAllowance] = []
    func hold(_ approvals: [LinkApproval], failing: Set<UUID> = [], grants: [LinkApprovalGrant]? = nil) {
        bot.approvals = approvals
        bot.approvalGrants = grants
        failingApprovals = failing
    }
    func give(_ task: LinkTask) { bot.tasks.append(task) }
    func setPause(_ pause: LinkBotPause?) { bot.pause = pause }
    func suspend(until date: Date?) { bot.suspendedUntil = date }
    func setArchived(_ archived: Bool) { bot.archivedAt = archived ? Date() : nil }
    func takesCalls() { bot.canCall = true }

    /// The small copies of background files the phone asks for, by media name.
    var backgroundFiles: [String: Data] = [:]
    var backgroundFetches = 0
    /// A background's pieces as they arrive.
    var backgroundUpload = Data()

    func setBackground(_ background: LinkBackground, compact: Data? = nil) {
        bot.background = background
        if let media = background.media { backgroundFiles[media] = compact }
    }

    /// Whether the Hub keeps bots the user's Mac runs for their groups.
    var hostsGroupMembers = false
    var schedulesGroupArchive: Bool?
    private(set) var archiveCommands: [LinkGroupArchiveSchedule] = []

    func editGroup(_ id: UUID, draft: LinkGroupDraft) {
        let index = groups.firstIndex { $0.id == id }!
        groups[index].draft = draft
    }

    func warnAboutArchive(of id: UUID, at date: Date) -> LinkMessage {
        schedulesGroupArchive = true
        let notice = LinkMessage(id: UUID(), conversationID: id, author: .system, body: "Archives soon.",
                                 createdAt: Date(), delivered: true)
        let index = groups.firstIndex { $0.id == id }!
        groups[index].archiveAt = date
        groups[index].archiveWarningID = notice.id
        messages.append(notice)
        return notice
    }
    /// Bots the user's Mac runs, as the Hub offers them for groups, and their pictures.
    var hosted: [LinkHostedMember] = []
    var hostedPictures: [UUID: Data] = [:]
    var hostedPictureFetches = 0

    /// A bot the user's Mac runs, with its picture, in a group beside Scout, as the Hub lists it: the picture apart.
    func addHostedMember(named name: String, picture: Data) -> UUID {
        hostsGroupMembers = true
        var draft = LinkBotDraft(name: name, provider: "")
        draft.avatarImageDigest = LinkPicture.digest(picture)
        let member = LinkHostedMember(id: UUID(), draft: draft, available: true, deviceName: "Mac")
        hosted.append(member)
        hostedPictures[member.id] = picture
        groups.append(LinkGroup(id: UUID(), draft: LinkGroupDraft(name: "House", botIDs: [bot.id, member.id]),
                                createdAt: Date(timeIntervalSince1970: 5), hostedMembers: [member]))
        return member.id
    }

    /// A group of Scout, made on another device, with something already said in it.
    func addGroup(named name: String, saying body: String) -> LinkGroup {
        let group = LinkGroup(id: UUID(), draft: LinkGroupDraft(name: name, botIDs: [bot.id]), createdAt: Date(timeIntervalSince1970: 5))
        groups.append(group)
        messages.append(LinkMessage(id: UUID(), conversationID: group.id, author: .bot(bot.id), body: body,
                                    createdAt: Date(timeIntervalSince1970: 30), delivered: true))
        return group
    }

    func data(of id: UUID) -> Data? { files[id]?.data }

    func botSays(_ body: String, in conversationID: UUID) {
        messages.append(LinkMessage(id: UUID(), conversationID: conversationID, author: .bot(bot.id), body: body,
                                    createdAt: Date(), delivered: true))
    }

    func botSays(_ body: String) {
        messages.append(LinkMessage(id: UUID(), conversationID: bot.conversationID, author: .bot(bot.id), body: body,
                                    createdAt: Date(), delivered: true))
    }

    /// A notice the Hub posts itself, such as the bot being back on its first harness.
    func notice(_ body: String) {
        messages.append(LinkMessage(id: UUID(), conversationID: bot.conversationID, author: .system, body: body,
                                    createdAt: Date(), delivered: true))
    }

    /// A noodlet the bot shares, as a link.
    func botSharesNoodlet(_ name: String) -> LinkAttachment {
        let attachment = LinkAttachment(id: UUID(), filename: "\(name).noodlet", mediaType: "application/x-noodlet", byteCount: 0,
                                        url: URL(string: "noodlet://\(UUID().uuidString)"))
        messages.append(LinkMessage(id: UUID(), conversationID: bot.conversationID, author: .bot(bot.id), body: "Play this",
                                    createdAt: Date(), delivered: true, attachments: [attachment]))
        return attachment
    }

    /// A message from the bot carrying a file.
    func botSends(_ data: Data, named filename: String, mediaType: String) -> LinkAttachment {
        let attachment = LinkAttachment(id: UUID(), filename: filename, mediaType: mediaType, byteCount: data.count)
        files[attachment.id] = (attachment, data)
        messages.append(LinkMessage(id: UUID(), conversationID: bot.conversationID, author: .bot(bot.id), body: "Here it is",
                                    createdAt: Date(timeIntervalSince1970: 20), delivered: true, attachments: [attachment]))
        return attachment
    }

    init() {
        messages = [LinkMessage(id: UUID(), conversationID: bot.conversationID, author: .bot(bot.id), body: "Hello",
                                createdAt: Date(timeIntervalSince1970: 10), delivered: true)]
    }

    /// The conversations of the pages asked for since `slowPages`, in order, and how many were asked for at once at most.
    var pageOrder: [UUID] = []
    var pagesInFlight = 0
    var mostPagesInFlight = 0
    /// How long each page takes, as over a slow link.
    var pageDelay: Duration = .zero
    /// The terms the phone searched the Hub for.
    var searches: [String] = []

    func slowPages(_ delay: Duration) {
        pageDelay = delay
        pageOrder = []
        mostPagesInFlight = 0
    }

    private var compared: (@MainActor @Sendable () async throws -> Void)?

    func afterNextComparison(_ action: @escaping @MainActor @Sendable () async throws -> Void) { compared = action }

    private var uploaded: (@MainActor @Sendable () async throws -> Void)?
    private var failingUploads = 0

    func failUploads(_ count: Int) { failingUploads = count }

    func bytesKept(of attachment: UUID) -> Int? { files[attachment]?.data.count }

    func afterNextUpload(_ action: @escaping @MainActor @Sendable () async throws -> Void) { uploaded = action }

    func answer(_ data: Data) async -> LinkResponse {
        if let compared, case .success(.reactionSync) = LinkProtocol.decode(data) {
            self.compared = nil
            let response = reply(to: data)
            do { try await compared() } catch { Issue.record(error) }
            return response
        }
        if let uploaded, case .success(.upload) = LinkProtocol.decode(data) {
            self.uploaded = nil
            let response = reply(to: data)
            do { try await uploaded() } catch { Issue.record(error) }
            return response
        }
        guard pageDelay > .zero, case .success(.messagePage(let page)) = LinkProtocol.decode(data) else { return reply(to: data) }
        pageOrder.append(page.conversationID)
        pagesInFlight += 1
        mostPagesInFlight = max(mostPagesInFlight, pagesInFlight)
        try? await Task.sleep(for: pageDelay)
        pagesInFlight -= 1
        return reply(to: data)
    }

    func reply(to data: Data) -> LinkResponse {
        switch LinkProtocol.decode(data) {
        // Following the event stream checks the Hub status again after enrollment.
        case .success(.enroll), .success(.status):
            return .status(LinkStatus(hubName: "Studio", userName: "Petko", planName: "", harnesses: [], endpoints: endpoints,
                                      hostsGroupMembers: hostsGroupMembers, hasLibrary: true, schedulesGroupArchive: schedulesGroupArchive))
        case .success(.toolRequestOptions(let id, _)) where id == bot.id:
            toolLookups += 1
            return .toolRequestOptions(toolOptions)
        case .success(.answerToolRequest(let id, let requestID, let account)) where id == bot.id:
            toolAnswers.append(account)
            askForTool(id: requestID, state: account == nil ? .declined : .connected)
            return .done
        case .success(.saveConnection(let draft)):
            let connection = LinkConnection(draft: draft)
            savedTool = connection
            return .connection(connection)
        case .success(.deleteConnection(let id)):
            guard toolOutage != .delete else { return .failure("Unavailable") }
            deletedTools.append(id)
            if savedTool?.id == id { savedTool = nil }
            return .done
        case .success(.connections):
            guard toolOutage != .list else { return .failure("Unavailable") }
            return .connections(savedTool.map { [$0] } ?? [])
        case .success(.signIn):
            return .done
        case .success(.bots):
            // As the real Hub answers a device that fetches pictures itself.
            return .bots(([bot] + created).map(\.withoutPicture))
        case .success(.picture(.bot(let id))) where id == bot.id:
            pictureFetches += 1
            return .picture(bot.draft.avatarImageData)
        case .success(.picture(.bot(let id))) where hostedPictures[id] != nil:
            hostedPictureFetches += 1
            return .picture(hostedPictures[id])
        case .success(.hostedMembers) where hostsGroupMembers:
            return .hostedMembers(hosted)
        case .success(.updateBot(let id, let draft)) where id == bot.id:
            edits.append(draft)
            let picture = draft.avatarImageData ?? (draft.avatarImageDigest == nil ? nil : bot.draft.avatarImageData)
            bot.draft = draft
            bot.draft.avatarImageData = picture
            return .bot(bot)
        case .success(.deleteBot(let id)):
            created.removeAll { $0.id == id }
            return .done
        case .success(.groups):
            return .groups(groups)
        case .success(.createGroup(let draft)):
            let group = LinkGroup(id: UUID(), draft: draft, createdAt: Date())
            groups.append(group)
            return .group(group)
        case .success(.updateGroup(let id, let draft)):
            guard let index = groups.firstIndex(where: { $0.id == id }) else { return .failure("No such group.") }
            groups[index].draft = draft
            if let command = draft.archiveSchedule {
                archiveCommands.append(command)
                groups[index].draft.archiveSchedule = nil
                groups[index].archiveWarningID = nil
                groups[index].archiveAt = command == .never ? nil : Date(timeIntervalSince1970: 4_000_000_000)
            }
            return .group(groups[index])
        case .success(.deleteGroup(let id)):
            groups.removeAll { $0.id == id }
            return .done
        case .success(.archive(let change)):
            let date: Date? = change.archived ? Date() : nil
            if change.id == bot.id { bot.archivedAt = date }
            else if let index = groups.firstIndex(where: { $0.id == change.id }) { groups[index].archivedAt = date }
            else { return .failure("There is no such bot.") }
            return .done
        case .success(.createBot(let draft)):
            let new = LinkBot(id: UUID(), conversationID: UUID(), draft: draft, createdAt: Date())
            created.append(new)
            return .bot(new)
        case .success(.messages(let conversationID, let after)):
            let messages = messages.filter { $0.conversationID == conversationID }
            return .messages(LinkMessages(messages: Array(messages.dropFirst(after)), count: messages.count))
        case .success(.messagePage(let page)) where failingConversations.contains(page.conversationID):
            return .failure("The Hub did not answer in time.")
        case .success(.messagePage(let page)):
            pageRequests += 1
            let messages = messages.filter { $0.conversationID == page.conversationID }
            if let after = page.after {
                let start = min(after, messages.count)
                return .messages(LinkMessages(messages: Array(messages[start..<min(start + page.limit, messages.count)]),
                                              count: messages.count, start: start))
            }
            let end = min(page.before ?? messages.count, messages.count), start = max(0, end - page.limit)
            return .messages(LinkMessages(messages: Array(messages[start..<end]), count: messages.count, start: start))
        case .success(.searchMessages(let request)):
            searches.append(request.term)
            let search = ConversationSearch(request.term)
            return .messageMatches(messages.compactMap { message in
                search?.snippet(of: message.body).map {
                    LinkMessageMatch(conversationID: message.conversationID, messageID: message.id, createdAt: message.createdAt, snippet: $0)
                }
            })
        case .success(.pushTopic(let registration)):
            pushTopics.append(registration.topic)
            return .done
        case .success(.markRead(let mark)):
            guard let message = messages.first(where: { $0.id == mark.messageID }) else { return .failure("No such message.") }
            bot.readUpTo = max(bot.readUpTo ?? .distantPast, message.createdAt)
            return .done
        case .success(.reactionSync(let query)):
            comparisons.append(query)
            guard let cursor = bot.reactionCursor else { return .failure("Not ready") }
            return .reactionPage(.init(cursor: cursor, reset: false,
                                       items: messages.map { .init(messageID: $0.id, reactions: $0.reactions) }))
        case .success(.react(let change)):
            guard let index = messages.firstIndex(where: { $0.id == change.messageID }) else { return .failure("No such message.") }
            let reaction = LinkReaction(author: .you, emoji: change.emoji, part: change.part)
            messages[index].reactions.removeAll { $0 == reaction }
            if change.present { messages[index].reactions.append(reaction) }
            return .message(messages[index])
        case .success(.upload(_, let attachment, let offset, let data)):
            if failingUploads > 0 {
                failingUploads -= 1
                return .failure("The Hub did not answer in time.")
            }
            var file = files[attachment.id] ?? (attachment, Data())
            // A first piece starts the file over.
            if offset == 0 { file.data = Data() }
            guard offset == file.data.count else { return .failure("Pieces out of order.") }
            file.data.append(data)
            files[attachment.id] = file
            return .done
        case .success(.download(_, let id, let offset)):
            guard let file = files[id] else { return .failure("No such file.") }
            if offset == 0 { downloads += 1 }
            let end = min(offset + LinkProtocol.chunkSize, file.data.count)
            return .chunk(data: file.data.subdata(in: offset..<end), total: file.data.count)
        case .success(.send) where failingSends > 0 && !keepsFailedSends:
            failingSends -= 1
            return .failure("The Hub did not answer in time.")
        case .success(.send(let outgoing)):
            acceptedSendRequests += 1
            if messages.contains(where: { $0.id == outgoing.id }) { return .message(messages.first { $0.id == outgoing.id }!) }
            let attachments = outgoing.attachmentIDs.compactMap { files[$0]?.attachment }
            guard attachments.count == outgoing.attachmentIDs.count else { return .failure("A file is missing.") }
            let sent = LinkMessage(id: outgoing.id, conversationID: outgoing.conversationID, author: .you, body: outgoing.body,
                                   createdAt: Date(), delivered: true, attachments: attachments)
            messages.append(sent)
            messages.append(LinkMessage(id: UUID(), conversationID: outgoing.conversationID, author: .bot(bot.id),
                                        body: "You said: \(outgoing.body)", createdAt: Date(), delivered: true))
            if failingSends > 0 {
                failingSends -= 1
                return .failure("The Hub did not answer in time.")
            }
            return .message(sent)
        case .success(.setBackground(let choice)) where choice.conversationID == bot.conversationID:
            bot.background = LinkBackground(preset: choice.preset)
            return .background(bot.background!)
        case .success(.uploadBackground(let piece)) where piece.conversationID == bot.conversationID
            || groups.contains(where: { $0.id == piece.conversationID }):
            if piece.offset == 0 { backgroundUpload = Data() }
            guard piece.offset == backgroundUpload.count else { return .failure("Pieces out of order.") }
            backgroundUpload.append(piece.data)
            guard backgroundUpload.count == piece.byteCount else { return .done }
            let kept = LinkBackground(media: "\(UUID()).jpg", mediaKind: "image")
            guard let index = groups.firstIndex(where: { $0.id == piece.conversationID }) else {
                setBackground(kept, compact: backgroundUpload)
                return .background(kept)
            }
            groups[index].background = kept
            backgroundFiles[kept.media!] = backgroundUpload
            return .background(kept)
        case .success(.backgroundMedia(let fetch)) where fetch.conversationID == bot.conversationID && fetch.compact:
            guard fetch.media == bot.background?.media, let data = backgroundFiles[fetch.media] else { return .failure("No such background.") }
            if fetch.offset == 0 { backgroundFetches += 1 }
            let end = min(fetch.offset + LinkProtocol.chunkSize, data.count)
            return .chunk(data: data.subdata(in: fetch.offset..<end), total: data.count)
        case .success(.kick(let id)) where id == bot.id:
            restarts.append("kick")
            return kickConfirmation.map(LinkResponse.kickConfirmation) ?? .done
        case .success(.confirmKick(let id, let confirmationID)) where id == bot.id:
            restarts.append("confirm \(confirmationID)")
            return .done
        case .success(.newSession(let id)) where id == bot.id:
            restarts.append("new session")
            return .done
        case .success(.organize(let id)) where id == bot.id:
            restarts.append("organize")
            return .done
        case .success(.noodlets):
            pagesWhenListed.append(pageRequests)
            return .noodlets(noodlets)
        case .success(.arrangePins(let order)):
            pinOrders.append(order)
            return .done
        case .success(.pin(let pin)):
            if pin.conversationID == bot.conversationID { bot.pinnedAt = pin.pinned ? Date() : nil }
            pins.append(pin)
            return .done
        case .success(.takeEffect(let id)) where id == bot.conversationID:
            defer { effect = nil }
            takes += 1
            return .effect(effect)
        case .success(.hubSharing(let id)) where id == bot.id:
            return .hubSharing(hubSharing)
        case .success(.shareOnHub(let id, let hub, let people)) where id == bot.id:
            guard let index = hubSharing.firstIndex(where: { $0.id == hub }) else { return .failure("No such Hub.") }
            hubSharing[index].sharedWith = people
            return .hubSharing(hubSharing)
        case .success(.computers):
            return .computers(computers)
        case .success(.browsers):
            return .browsers(browsers)
        case .success(.updateComputer(let id, let draft)):
            guard let index = computers.firstIndex(where: { $0.id == id }) else { return .failure("No such computer.") }
            computers[index].name = draft.name
            // As the Hub's apps do: no description keeps the one it has, and an empty one clears it.
            if let description = draft.description { computers[index].description = description.isEmpty ? nil : description }
            return .computer(computers[index])
        case .success(.updateBrowser(let id, let draft)):
            guard let index = browsers.firstIndex(where: { $0.id == id }) else { return .failure("No such browser.") }
            browsers[index].name = draft.name
            if let description = draft.description { browsers[index].description = description.isEmpty ? nil : description }
            return .browser(browsers[index])
        case .success(.deleteComputer(let id)):
            computers.removeAll { $0.id == id }
            return .done
        case .success(.deleteBrowser(let id)):
            browsers.removeAll { $0.id == id }
            return .done
        case .success(.linkCard):
            cardFetches += 1
            return .linkCard(LinkCardInfo(title: "Racer"))
        case .success(.linkPreview):
            return .picture(Data("racer picture".utf8))
        case .success(.attachmentPreview(_, let id, _)):
            guard files[id] != nil else { return .failure("No such file.") }
            previewFetches += 1
            return .picture(Self.preview)
        case .success(.decideApproval(let decision)):
            guard bot.approvals.contains(where: { $0.id == decision.approvalID }) else { return .failure("This approval was already decided.") }
            guard !failingApprovals.contains(decision.approvalID) else { return .failure("The service is down.") }
            decisions.append(decision)
            bot.approvals.removeAll { $0.id == decision.approvalID }
            return .done
        case .success(.allowApprovals(let allowance)):
            guard let held = bot.approvals.first(where: { $0.id == allowance.approvalID }) else { return .failure("This approval was already decided.") }
            allowances.append(allowance)
            bot.approvals.removeAll { $0.tool == held.tool }
            bot.approvalGrants = [LinkApprovalGrant(id: UUID(), providerTitle: held.providerTitle, tool: held.tool,
                                                    until: Date().addingTimeInterval(allowance.seconds))]
            return .done
        case .success(.stopApprovals(let stop)):
            bot.approvalGrants?.removeAll { $0.id == stop.grantID }
            return .done
        default:
            return .failure("Not in this test.")
        }
    }

    /// The chat effect waiting in Scout's conversation, taken once, and how often the phone asked.
    var effect: LinkEffect?
    var takes = 0

    func setEffect(_ effect: LinkEffect?) { self.effect = effect }

    /// As the owner's Mac answers: the Hubs it joined, whose people its bot can be shared with.
    var hubSharing: [LinkHubSharing] = []

    func setHubSharing(_ sharing: [LinkHubSharing]) { hubSharing = sharing }

    /// Pins as the phone sent them.
    var pins: [LinkPin] = []
    /// Kick, confirmations and new sessions, as the phone asked for them.
    var restarts: [String] = []
    /// What Kick asks first, or nil to restart at once.
    var kickConfirmation: LinkKickConfirmation?

    func askBeforeKick(_ confirmation: LinkKickConfirmation?) { kickConfirmation = confirmation }

    /// This user's computers and browsers on the Hub.
    var computers: [LinkComputer] = []
    var browsers: [LinkBrowser] = []

    /// This user's noodlets on the Hub, and the orders the phone put their pins in.
    var noodlets: [LinkKeptNoodlet] = []
    var pinOrders: [[UUID]] = []

    func keepNoodlet(_ manifest: String, by bot: UUID, openedAt: Date? = nil) -> UUID {
        let id = UUID()
        noodlets.append(LinkKeptNoodlet(id: id, manifest: Data(manifest.utf8), botID: bot, openedAt: openedAt))
        return id
    }

    func revisePicture(_ id: UUID, to revision: String) {
        guard let index = noodlets.firstIndex(where: { $0.id == id }) else { return }
        noodlets[index].pictureRevision = revision
    }

    func requireStream(_ id: UUID) {
        guard let i = noodlets.firstIndex(where: { $0.id == id }) else { return }
        noodlets[i].streamOnly = true
        noodlets[i].pictureRevision = "old"
        noodlets[i].clipRevision = "old"
    }

    func keep(_ computer: LinkComputer, _ browser: LinkBrowser) {
        computers.append(computer)
        browsers.append(browser)
    }
}

/// Whether something happened, set from any thread.
private final class Flag: Sendable {
    private let raised = Mutex(false)
    var isRaised: Bool { raised.withLock { $0 } }
    func raise() { raised.withLock { $0 = true } }
}

/// Whether a view that read what `read` reads would be drawn again after `change`.
@MainActor private func redraws(_ read: () -> Void, after change: () async throws -> Void) async rethrows -> Bool {
    let changed = Flag()
    withObservationTracking(read) { changed.raise() }
    try await change()
    return changed.isRaised
}

/// The pauses `follow` took before trying again.
private final class Pauses: Sendable {
    private let taken = Mutex<[Duration]>([])
    var all: [Duration] { taken.withLock { $0 } }
    func take(_ pause: Duration) { taken.withLock { $0.append(pause) } }
}

/// Stands in for CloudKit, keeping the topics subscribed to.
private actor RecordedSubscriptions: PushSubscriptions {
    var topics: Set<String> = []
    var failing = false

    func fail() { failing = true }

    func subscribe(topic: String) throws {
        if failing { throw LinkError("Not signed in to iCloud.") }
        topics.insert(topic)
    }

    func unsubscribe(topic: String) { topics.remove(topic) }
}

@MainActor @Suite struct HubChatsTests {
    private func paired(to hub: FakeHub, directory: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString),
                        admits: @escaping @Sendable (LinkPublicKey) -> Bool = { _ in true },
                        spaceList: SpaceList? = nil) async throws -> (HubChats, LinkServer) {
        await TestHubPairing.begin()
        defer { TestHubPairing.end() }
        let identity = LinkIdentity()
        let server = try LinkServer(identity: identity, port: 0, admits: admits) { _, data in
            if case .success(.subscribe) = LinkProtocol.decode(data) {
                // Refused in so many words, as a Hub that will not take the stream on answers.
                if await hub.refusesFollows { return .response(LinkProtocol.encode(LinkResponse.failure("Not now."))) }
                return .stream { stream in Task { await hub.follow(stream) } }
            }
            return .response(LinkProtocol.encode(await hub.answer(data)))
        }
        try await server.start()
        let endpoint = LinkEndpoint(host: "127.0.0.1", port: try #require(server.port))
        await hub.listen(at: endpoint)
        let invitation = LinkInvitation(hubName: "Studio", hubKey: identity.publicKey, endpoints: [endpoint],
                                        userName: "Petko", joinKey: LinkIdentity().privateKey.rawRepresentation, expires: Date().addingTimeInterval(600))
        let pairing = HubPairing(directory: directory, deviceName: "iPhone")
        await pairing.join(invitation.url().absoluteString)
        try #require(pairing.hub != nil)
        return (HubChats(pairing: pairing, spaceList: spaceList ?? spaces(in: directory)), server)
    }

    private func spaces(in directory: URL) -> SpaceList { SpaceList(file: directory.appendingPathComponent("spaces.json")) }

    @Test func toolChoicesArePrivateAndRecheckedBeforeAnswering() async throws {
        let hub = FakeHub(), request = await hub.askForTool()
        let work = LinkToolChoice(id: UUID(), name: "Work"), personal = LinkToolChoice(id: UUID(), name: "Personal")
        await hub.offer(.init(choices: [work, personal]))
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let thread = HubThread.bot(await hub.bot)
        let action = ToolRequestAction(chats: chats, thread: thread, request: request)
        #expect(try await action.connect()?.choices == [work, personal])
        await hub.offer(.init(choices: [LinkToolChoice(id: work.id, name: "Renamed")]))
        await #expect(throws: LinkError.self) { try await action.answer(work) }
        #expect(await hub.toolAnswers.isEmpty)
        await hub.offer(.init(choices: [personal]))
        #expect(try await action.connect()?.choices == [personal])
        try await action.answer(personal)
        #expect(await hub.toolAnswers == [personal.id])
        #expect(chats.messages(of: thread).last?.requestedTool?.state == .connected)
        #expect(await hub.savedTool == nil)
        await hub.offer(.init(choices: [], connectionName: personal.name))
        await hub.setToolOwner("Sam")
        try await chats.reload()
        let before = await hub.toolLookups
        #expect(!action.owner)
        await #expect(throws: CancellationError.self) { try await action.loadOptions() }
        #expect(await hub.toolLookups == before)
    }

    @Test func toolRequestChangesCloseOldDecisions() async throws {
        let hub = FakeHub(), request = await hub.askForTool()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let bot = await hub.bot, thread = HubThread.bot(bot)
        let action = ToolRequestAction(chats: chats, thread: thread, request: request)
        #expect(throws: LinkError.self) { try request.validate(bot: bot, current: request, now: request.expiresAt) }
        var row = try #require(chats.messages(of: thread).last)
        let old = row
        row.toolRequest = await hub.askForTool(id: request.id, state: .withdrawn)
        #expect(chats.line(for: thread, showing: .latestMessage) == "Wants to Use Gmail")
        let changed = try await redraws({ _ = chats.line(for: thread, showing: .latestMessage) }) {
            try await chats.apply(.messageChanged(row))
        }
        #expect(changed)
        try await chats.apply(.messageChanged(old))
        #expect(chats.line(for: thread, showing: .latestMessage) == "Asked to use Gmail")
        await #expect(throws: LinkError.self) { try await action.answer(nil) }
        #expect(await hub.toolAnswers.isEmpty)
        row.author = .you
        #expect(row.requestedTool == nil)
    }

    @Test func toolSetupHintAndNotNowNeverCreateAnAccount() async throws {
        let hub = FakeHub(), request = await hub.askForTool()
        let hint = "Connect on the Mac."
        await hub.offer(.init(choices: [], setupHint: hint))
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let thread = HubThread.bot(await hub.bot)
        let action = ToolRequestAction(chats: chats, thread: thread, request: request)
        do {
            _ = try await action.connect()
            Issue.record("Missing setup hint")
        } catch { #expect(error.localizedDescription == hint) }
        try await action.answer(nil)
        #expect(await hub.toolAnswers == [nil])
        #expect(await hub.savedTool == nil)
        #expect(chats.messages(of: thread).last?.requestedTool?.state == .declined)
    }

    @Test func toolSignInSurvivesLeavingTheCardAndOnlyGrantsItsOwnAccount() async throws {
        let hub = FakeHub(), request = await hub.askForTool()
        let preset = LinkToolPreset(id: "gmail", name: "Gmail", summary: "Read email", instructions: "",
                                    endpoint: URL(string: "https://example.com/tool")!)
        await hub.offer(.init(choices: [], preset: preset))
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        let thread = HubThread.bot(await hub.bot)
        try await Self.waitUntil(within: .seconds(5)) { chats.isConnected && chats.isLoaded }
        enum Outcome { case cancel, browserCancel, failure, connected }
        for outcome in [Outcome.cancel, .browserCancel, .failure, .connected] {
            // The action and the task owned by the card go away before the browser finishes.
            let tap = Task { try await ToolRequestAction(chats: chats, thread: thread, request: request).connect() }
            #expect(try await tap.value == nil)
            tap.cancel()
            chats.shownConversation = UUID()
            try await Self.waitUntil(within: .seconds(5)) { !chats.connections.isEmpty }
            let saved = try #require(await hub.savedTool)
            #expect(saved.draft.name == "Gmail")
            #expect(chats.toolCards.signingIn(request.id))
            let other = LinkConnection(draft: LinkConnectionDraft(preset: preset), signedIn: true)
            chats.toolCards.updated([other])
            #expect(await hub.toolAnswers.isEmpty)
            switch outcome {
            case .cancel: chats.toolCards.cancel(request.id)
            case .browserCancel: #expect(chats.toolCards.browserFailed(saved.id, error: CancellationError()))
            case .failure: #expect(chats.toolCards.browserFailed(saved.id, error: LinkError("Could not sign in.")))
            case .connected:
                await hub.finishToolSignIn()
                try await chats.apply(.connectionsChanged)
            }
            try await Self.waitUntil(within: .seconds(5)) { !chats.toolCards.signingIn(request.id) }
            #expect(!chats.toolCards.signingIn(request.id))
            if outcome != .connected {
                #expect(await hub.deletedTools.last == saved.id)
                #expect(await hub.toolAnswers.isEmpty)
                #expect(chats.messages(of: thread).last?.requestedTool?.state == .waiting)
            } else {
                #expect(await hub.toolAnswers == [saved.id])
                #expect(await hub.deletedTools.count == 3)
                #expect(chats.messages(of: thread).last?.requestedTool?.state == .connected)
            }
        }
    }

    enum DraftChange: CaseIterable, Sendable { case edited, signedIn, assigned }

    @Test(arguments: DraftChange.allCases)
    func cancelledAccountRetriesCleanupOnReconnectOrBeforeAnotherSignIn(change: DraftChange) async throws {
        let hub = FakeHub(), request = await hub.askForTool()
        let preset = LinkToolPreset(id: "gmail", name: "Gmail", summary: "Read email", instructions: "",
                                    endpoint: URL(string: "https://example.com/tool")!)
        await hub.offer(.init(choices: [], preset: preset))
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        let action = ToolRequestAction(chats: chats, thread: .bot(await hub.bot), request: request)
        try await Self.waitUntil(within: .seconds(5)) { chats.isConnected && chats.isLoaded }

        func cancelled(while outage: FakeHub.ToolOutage) async throws -> LinkConnection {
            #expect(try await action.connect() == nil)
            try await Self.waitUntil(within: .seconds(5)) { !chats.connections.isEmpty }
            let saved = try #require(await hub.savedTool)
            #expect(saved.draft.name == "Gmail")
            await hub.failTools(outage)
            chats.toolCards.cancel(request.id)
            try await Self.waitUntil(within: .seconds(5)) { !chats.toolCards.signingIn(request.id) }
            #expect(await hub.savedTool == saved)
            return saved
        }

        let first = try await cancelled(while: .list)
        await hub.failTools(nil)
        try await chats.reload()
        #expect(await hub.deletedTools == [first.id])
        let second = try await cancelled(while: .delete)
        await #expect(throws: LinkError.self) { try await action.connect() }
        #expect(await hub.savedTool == second)
        await hub.failTools(nil)
        var edited = try await cancelled(while: .list)
        #expect(await hub.deletedTools == [first.id, second.id])
        switch change {
        case .edited: edited.draft.name = "Work"
        case .signedIn: edited.signedIn = true
        case .assigned: edited.botIDs = [UUID()]
        }
        await hub.editTool(edited)
        await hub.failTools(nil)
        try await chats.reload()
        #expect(await hub.savedTool == edited)
        #expect(await hub.deletedTools == [first.id, second.id])
        #expect(await hub.toolAnswers.isEmpty)
    }

    /// The live stream opens even when a conversation does not load, as on a lossy link: the rest
    /// still load, the failure is kept, and what the Hub pushes arrives.
    @Test func followingOpensTheLiveStreamWhenAConversationDoesNotLoad() async throws {
        let hub = FakeHub()
        let crew = await hub.addGroup(named: "Crew", saying: "Morning")
        let scout = await hub.bot
        await hub.failLoading(scout.conversationID)
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        for _ in 0..<100 where !chats.isConnected || chats.error == nil || chats.messages(of: crew).isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(chats.isConnected)
        #expect(await hub.followers.count == 1)
        #expect(chats.agents.map(\.id) == [scout.id])
        #expect(chats.messages(of: crew).map(\.body) == ["Morning"])
        #expect(chats.error == "The Hub did not answer in time.")

        await hub.push(.botPhase(botID: scout.id, phase: .working))
        for _ in 0..<50 where chats.agent(scout.id)?.phase != .working { try await Task.sleep(for: .milliseconds(100)) }
        #expect(chats.agent(scout.id)?.phase == .working)
    }

    /// Each failure waits longer before trying again, up to half a minute; once the Hub answers
    /// again, the next wait starts over from a second.
    @Test func reconnectingWaitsLongerEachTimeAndStartsOverOnceConnected() async throws {
        let hub = FakeHub()
        let (phone, server) = try await paired(to: hub)
        defer { server.stop() }
        // The Hub refuses each stream, so every try fails as soon as it is answered; a refusal is
        // not the Hub taking the stream on, so the backoff does not start over. A key refused in
        // the handshake instead, on a busy machine, can go unheard until the connect timeout, up
        // to 10 s a try.
        await hub.refuseFollows(true)
        let pauses = Pauses()
        let chats = HubChats(pairing: phone.pairing, networkChanges: { AsyncStream { _ in } },
                             pause: { pause in
                                 pauses.take(pause)
                                 try await Task.sleep(for: .milliseconds(20))
                             },
                             backoff: HubBackoff(jitter: { 1 }))
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        try await Self.waitUntil { pauses.all.count >= 6 }
        #expect(Array(pauses.all.prefix(6)) == [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30)])
        #expect(chats.connectionProblem != nil)
        #expect(chats.outage.isOffline)
        #expect(chats.outage.offlineSince == nil)
        #expect(!chats.outage.showsBanner)
        #expect(chats.outage.nextChange == nil)
        #expect(!chats.isConnected)

        await hub.refuseFollows(false)
        try await Self.waitUntil { chats.isConnected }
        #expect(chats.isConnected)
        #expect(chats.connectionProblem == nil)
        #expect(!chats.outage.isOffline)
        #expect(chats.outage.offlineSince == nil)
        let connected = pauses.all.count
        await hub.endStreams()
        try await Self.waitUntil { pauses.all.count > connected }
        #expect(pauses.all.dropFirst(connected).first == .seconds(1))
    }

    /// Waits until a condition holds, for as long as a busy CI machine may need; the caller then asserts it.
    private static func waitUntil(within limit: Duration = .seconds(60), _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: limit)
        while ContinuousClock.now < end, !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// A change of network, as on joining Wi-Fi, connects at once instead of waiting out the pause.
    @Test func aNetworkChangeConnectsAtOnce() async throws {
        let hub = FakeHub()
        let (phone, server) = try await paired(to: hub)
        defer { server.stop() }
        let pauses = Pauses()
        let (changes, change) = AsyncStream.makeStream(of: Void.self)
        let chats = HubChats(pairing: phone.pairing, networkChanges: { changes }, pause: { pause in
            pauses.take(pause)
            try await Task.sleep(for: .seconds(3600))
        })
        // Each try fails as soon as it is answered, as in the backoff test above.
        await hub.refuseFollows(true)
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        try await Self.waitUntil { !pauses.all.isEmpty }
        #expect(pauses.all.count == 1)

        await hub.refuseFollows(false)
        change.yield()
        try await Self.waitUntil { chats.isConnected }
        #expect(chats.isConnected)
        #expect(pauses.all.count == 1, "Connected without waiting out the pause")
    }

    /// Try Again connects at once too.
    @Test func tryAgainConnectsAtOnce() async throws {
        let hub = FakeHub()
        let (phone, server) = try await paired(to: hub)
        defer { server.stop() }
        let pauses = Pauses()
        let chats = HubChats(pairing: phone.pairing, networkChanges: { AsyncStream { _ in } }, pause: { pause in
            pauses.take(pause)
            try await Task.sleep(for: .seconds(3600))
        })
        // Each try fails as soon as it is answered, as in the backoff test above.
        await hub.refuseFollows(true)
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        try await Self.waitUntil { !pauses.all.isEmpty && chats.connectionProblem != nil }
        #expect(chats.connectionProblem != nil)

        await hub.refuseFollows(false)
        chats.tryAgain()
        try await Self.waitUntil { chats.isConnected }
        #expect(chats.isConnected)
        #expect(pauses.all.count == 1)
    }

    /// The app coming back to the front starts connecting, and then becomes active: that leaves the connection under
    /// way to finish, rather than dropping it and waiting before starting over.
    @Test func comingBackLeavesAConnectionUnderWayToFinish() async throws {
        let hub = FakeHub()
        let (phone, server) = try await paired(to: hub)
        defer { server.stop() }
        let pauses = Pauses()
        let chats = HubChats(pairing: phone.pairing, networkChanges: { AsyncStream { _ in } }, pause: { pause in
            pauses.take(pause)
            try await Task.sleep(for: .seconds(3600))
        })
        await hub.holdFollows()
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        for _ in 0..<100 where await hub.followers.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(chats.isConnecting)

        chats.resume()
        await hub.releaseFollows()
        for _ in 0..<100 where !chats.isConnected && pauses.all.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(chats.isConnected)
        #expect(pauses.all.isEmpty)
        #expect(await hub.followers.count == 1)
    }

    /// A chat effect waits on the Hub until the phone shows its conversation: the phone hears of it, takes it
    /// once, and asks no more until it hears of another.
    @Test func aChatEffectIsTakenOnceWhenItsConversationIsShown() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let scout = await hub.bot
        #expect(!chats.hasWaitingEffect(in: scout.conversationID))
        let confetti = LinkEffect(id: UUID(), kind: "confetti")
        await hub.setEffect(confetti)
        try await chats.apply(.effectWaiting(conversationID: scout.conversationID))
        #expect(chats.hasWaitingEffect(in: scout.conversationID))
        #expect(await chats.takeEffect(in: scout.conversationID) == confetti)
        #expect(await chats.takeEffect(in: scout.conversationID) == nil)
        #expect(await hub.takes == 1, "Not asked again until another is heard of")
    }

    /// Nothing is taken while the app is in the background, so the effect still waits; one this phone cannot draw is
    /// taken all the same, so it does not wait for ever, and plays nothing.
    @Test func aChatEffectPlaysOnlyWithTheAppInFrontAndOnlyIfThePhoneDrawsIt() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let scout = await hub.bot
        let fireworks = LinkEffect(id: UUID(), kind: "fireworks")
        await hub.setEffect(fireworks)
        try await chats.apply(.effectWaiting(conversationID: scout.conversationID))
        #expect(await chats.effectToPlay(in: scout.conversationID, appInFront: false) == nil)
        #expect(chats.hasWaitingEffect(in: scout.conversationID), "Still waiting")
        #expect(await hub.takes == 0)
        let played = await chats.effectToPlay(in: scout.conversationID, appInFront: true)
        #expect(played?.effect == .fireworks)
        #expect(played?.id == fireworks.id)

        await hub.setEffect(LinkEffect(id: UUID(), kind: "future-kind"))
        try await chats.apply(.effectWaiting(conversationID: scout.conversationID))
        #expect(await chats.effectToPlay(in: scout.conversationID, appInFront: true) == nil)
        #expect(!chats.hasWaitingEffect(in: scout.conversationID))
        #expect(await hub.takes == 2)
    }

    /// On the owner's own Mac, a bot there is shared through the Hubs the Mac joined, one at a time, a person at a time.
    @Test func aBotOnTheOwnersMacIsSharedThroughTheHubsItJoined() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let scout = await hub.bot, grace = LinkPerson(id: UUID(), name: "Grace"), bea = LinkPerson(id: UUID(), name: "Bea")
        #expect(await chats.hubSharing(scout) == [])
        await hub.setHubSharing([LinkHubSharing(id: "studio", name: "Studio", people: [grace, bea], sharedWith: [bea.id]),
                                 LinkHubSharing(id: "office", name: "Office", people: [grace], sharedWith: [])])
        let listed = await chats.hubSharing(scout)
        #expect(listed.map(\.name) == ["Studio", "Office"])
        #expect(BotSharingSummary(listed, people: { $0.sharedWith.count })?.count == 1)
        let shared = try await chats.toggleSharing(scout, with: grace.id, on: try #require(listed.first))
        #expect(Set(shared.first { $0.id == "studio" }?.sharedWith ?? []) == [bea.id, grace.id])
        #expect(shared.first { $0.id == "office" }?.sharedWith == [])
        #expect(BotSharingSummary(shared, people: { $0.sharedWith.count })?.count == 2)
        let unshared = try await chats.toggleSharing(scout, with: bea.id, on: try #require(shared.first { $0.id == "studio" }))
        #expect(unshared.first { $0.id == "studio" }?.sharedWith == [grace.id])
    }

    /// Kick restarts at once or brings back the Hub's question, whose answer names it; New Session and Organize go straight through.
    @Test func kickAndNewSessionReachTheHub() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let scout = await hub.bot

        #expect(try await chats.kick(scout) == nil)
        let question = LinkKickConfirmation(id: UUID(), title: "Safeguards stopped Scout", message: "Stopped.",
                                            confirmTitle: "Resume", offersNewSession: true)
        await hub.askBeforeKick(question)
        let asked = try #require(try await chats.kick(scout))
        #expect(asked == question)
        try await chats.confirmKick(asked, for: scout)
        try await chats.startNewSession(scout)
        try await chats.organize(scout)
        #expect(await hub.restarts == ["kick", "kick", "confirm \(question.id)", "new session", "organize"])
    }

    /// A long conversation opens on its newest page; scrolling back brings the rest.
    @Test func aLongConversationOpensOnItsNewestPage() async throws {
        let hub = FakeHub()
        for index in 1..<120 { await hub.botSays("Message \(index)") }
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }

        try await chats.reload()
        let scout = try #require(chats.agents.first)
        #expect(chats.messages(of: scout).count == 50)
        #expect(chats.messages(of: scout).last?.body == "Message 119")
        #expect(chats.hasEarlier(scout))
        while chats.hasEarlier(scout) { try await chats.loadEarlier(scout) }
        #expect(chats.messages(of: scout).map(\.body) == ["Hello"] + (1..<120).map { "Message \($0)" })
    }

    @Test func playUsesTheDisplayedGameAfterRecentsChangeAndOnReturn() async throws {
        let hub = FakeHub(), scout = await hub.bot
        let spy = await hub.keepNoodlet(#"{"title":"Sly Spy","category":"games","controls":{}}"#, by: scout.id)
        let flight = await hub.keepNoodlet(#"{"title":"Sky Flight","category":"games","controls":{}}"#, by: scout.id)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let console = Console()
        await console.show([chats])
        let first = try #require(console.selected)
        #expect(first.id == .own(.noodlet(flight)))
        console.play(first)
        let menu = console.menu(for: first)
        let card = try #require(menu.choices.last)
        #expect(card.title == "Sly Spy" && card.source == .own(.noodlet(spy)))

        _ = await hub.keepNoodlet(#"{"title":"Arcade","category":"games","controls":{}}"#, by: scout.id, openedAt: Date())
        try await chats.apply(.noodletsChanged)
        #expect(console.titles.first?.item.title == "Arcade")
        menu.open(card)
        #expect(console.playing?.item.source == card.source)
        console.leave()
        #expect(console.selected?.item.source == card.source)
        console.board.intro.skip()
        console.respond(.choose)
        #expect(console.playing?.item.source == card.source)
    }

    @Test func pionUsesLiveViewsAcrossLibraryPlayChatAndRelaunch() async throws {
        let hub = FakeHub(), bot = await hub.bot
        let id = await hub.keepNoodlet(#"{"title":"Pion Game","category":"games","controls":{}}"#, by: bot.id)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let folder = NoodletPreview.folder.appendingPathComponent(directory.lastPathComponent)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("\(id)-old.png")
        let clip = folder.appendingPathComponent("\(id)-old.mp4")
        for file in [image, clip] { try Data([1, 2, 3]).write(to: file) }
        let thread = try #require(chats.listedThreads.first)
        let attachment = LinkAttachment(id: UUID(), filename: "Game", mediaType: "application/x-noodlet",
                                        byteCount: 0, url: URL(string: "pion-applet://\(id)"),
                                        card: LinkCardInfo(title: "Game", streamOnly: true))
        let shared = try #require(attachment.live(in: thread))
        #expect(shared.streamsOnly(in: chats.library))
        #expect(!chats.library.streamsOnly(id))
        await hub.requireStream(id)
        try await chats.apply(.noodletsChanged)
        let entry = try #require(HubChats.library(of: [chats]).first { $0.listing.id == id })
        #expect(entry.live.streamOnly)
        let console = Console()
        await console.show([chats])
        #expect(console.selected?.item.streamOnly == true)
        #expect(await BotWidgetPublisher.source(chats: [chats], spaces: []).artwork.isEmpty)
        #expect(PhoneSearch.items(chats.pairing, library: chats.library, bots: [], groups: []).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: image.path))
        #expect(!FileManager.default.fileExists(atPath: clip.path))
        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(relaunched.library.streamsOnly(id))
        #expect(relaunched.library.noodlets.first?.pictureRevision == nil)
        #expect(relaunched.library.noodlets.first?.clipRevision == nil)
        let preview = await relaunched.library.pictureFile(of: id)
        let movie = try await relaunched.library.clip(of: id)
        #expect(preview == nil && movie == nil)
    }

    /// Play lists controller-ready titles in each category by recency then name. Other games stay in the Library.
    @Test func playShowsTheNoodletsTheHubKeeps() async throws {
        let hub = FakeHub(), scout = await hub.bot
        let notes = await hub.keepNoodlet(#"{"title":"Notes","category":"creativity","controls":{}}"#, by: scout.id, openedAt: Date(timeIntervalSince1970: 50))
        let racer = await hub.keepNoodlet(#"{"title":"Racer","controls":{}}"#, by: scout.id)
        let chess = await hub.keepNoodlet(#"{"title":"Chess","category":"games"}"#, by: scout.id)
        let snake = await hub.keepNoodlet(#"{"title":"Snake","category":"games","controls":{}}"#, by: scout.id, openedAt: Date(timeIntervalSince1970: 60))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()

        let console = Console()
        await console.show([chats])
        #expect(console.shelves.map(\.id) == ["games", "creativity"])
        #expect(console.titles.map(\.id) == [snake, racer, notes].map { .own(.noodlet($0)) })
        let unsupported = HubChats.library(of: [chats]).first { $0.listing.id == chess }
        #expect(unsupported?.controllerNote == "No controller support")
        #expect(console.titles.first?.detail == scout.draft.name)

        // Another device's bot made one: the Hub says so.
        let maze = await hub.keepNoodlet(#"{"title":"Maze","category":"games","controls":{}}"#, by: scout.id)
        try await chats.apply(.noodletsChanged)
        #expect(console.titles.map(\.id).contains(.own(.noodlet(maze))))
        // Known at launch, before the Hub answers.
        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(relaunched.library.noodlets.count == 5)
    }

    /// A space of the person's own holds what its bots made or use; pins mix those with chats, in the order the person put
    /// them in.
    @Test func theLibraryFollowsTheSpaceAndItsThingsArePinnedAmongTheChats() async throws {
        let hub = FakeHub(), scout = await hub.bot
        let chess = await hub.keepNoodlet(#"{"title":"Chess","category":"games"}"#, by: scout.id)
        let other = await hub.keepNoodlet(#"{"title":"Other"}"#, by: UUID())
        let computer = LinkComputer(id: UUID(), name: "Bench", kind: "Linux", state: "Stopped", symbol: "terminal", botIDs: [scout.id])
        let browser = LinkBrowser(id: UUID(), name: "Work")
        await hub.keep(computer, browser)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let list = spaces(in: directory)
        let (chats, server) = try await paired(to: hub, directory: directory, spaceList: list)
        defer { server.stop() }
        try await chats.reload()
        let key = CurrentHub.space(of: chats.pairing), chat = chats.spaceMember(of: scout)
        func member(_ id: UUID) -> CustomSpace.Member { CustomSpace.Member(hub: key, id: id) }
        func held(_ stored: String, _ custom: [CustomSpace] = []) -> Set<UUID> {
            Set(HubChats.library(in: HubChats.spaces(stored, of: [chats], custom: custom), of: [chats]).map(\.listing.id))
        }
        let work = CustomSpace(name: "Work", members: [chat], pins: [])
        #expect(held("") == [chess, other, computer.id, browser.id])
        #expect(held(key) == [chess, other, computer.id, browser.id])
        #expect(held(work.id.uuidString, [work]) == [chess, computer.id])

        for pin in [chat, member(chess), member(computer.id)] { try list.setPinned(true, pin, in: CustomSpace.allID) }
        try list.arrangePins([member(computer.id), chat, member(chess)], in: CustomSpace.allID)
        func pinned(_ pins: [CustomSpace.Member]) -> [HomePin<String>] {
            HomePin.resolved(pins, rows: [(chat, "Scout")], library: HubChats.library(of: [chats]))
        }
        #expect(pinned(chats.allPins + [member(UUID())]).map(\.id) == [member(computer.id), chat, member(chess)])

        // In the Hub's own space the Hub keeps them.
        try await chats.setPinned(true, chess)
        try await chats.setPinned(true, scout.conversationID)
        #expect(chats.hubPins == [member(chess), chat])
        try await chats.arrangePins([scout.conversationID, chess])
        #expect(chats.hubPins == [chat, member(chess)])
        #expect(await hub.pinOrders == [[scout.conversationID, chess]])
        // Computers and browsers are known at launch too, so their pins show before the Hub answers.
        try await chats.setPinned(true, browser.id)
        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(relaunched.hubPins == [chat, member(chess), member(browser.id)])
    }

    /// A message sent before the conversation has loaded still lands after what was already said.
    @Test func messagesKeepTheirOrderWhenSentBeforeTheConversationLoads() async throws {
        let hub = FakeHub()
        await hub.botSays("Earlier")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }

        try await chats.send("Hi", to: await hub.bot)
        let bodies = chats.messages(of: await hub.bot).map(\.body)
        #expect(Array(bodies.prefix(3)) == ["Hello", "Earlier", "Hi"])
    }

    /// A bot's picture is fetched once, apart from the list, and an edit does not send it back.
    @Test func botPicturesAreFetchedOnceAndNotSentBack() async throws {
        let hub = FakeHub()
        let picture = Data(repeating: 5, count: 2_000_000)
        await hub.setPicture(picture)
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }

        try await chats.reload()
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        #expect(scout.draft.avatarImageData == picture)
        #expect(await hub.pictureFetches == 1)

        var renamed = scout
        renamed.draft.name = "Ranger"
        try await chats.update(renamed)
        #expect(await hub.edits.last?.avatarImageData == nil)
        #expect(await hub.bot.draft.avatarImageData == picture)
        #expect(await hub.bot.draft.name == "Ranger")
    }

    /// A bot the user's Mac runs shows its own picture in a group on the Hub, as the Hub's bots do, fetched once
    /// apart from the lists. It showed a generic symbol.
    @Test func botsTheUsersMacRunsShowTheirPicturesInGroups() async throws {
        let hub = FakeHub()
        let picture = Data(repeating: 7, count: 4_000)
        let theo = await hub.addHostedMember(named: "Theo", picture: picture)
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }

        try await chats.reload()
        try await chats.reload()
        let house = try #require(chats.groups.first { $0.draft.name == "House" })
        let member = try #require(chats.members(of: house).first { $0.id == theo })
        #expect(member.draft.avatarImageData == picture)
        #expect(chats.hostedBot(theo)?.draft.avatarImageData == picture)
        #expect(chats.hostedMembers.first { $0.id == theo }?.draft.avatarImageData == picture)
        // Kept apart from the Hub's bots' pictures, so fetching theirs does not forget it.
        #expect(await hub.hostedPictureFetches == 1)
    }

    /// The Shared list leaves out a computer or browser that is gone from the Hub, and nothing before the Hub listed any.
    @Test func sharedLeavesOutWhatWasDeletedFromTheHub() async throws {
        let hub = FakeHub()
        let computer = LinkComputer(id: UUID(), name: "Workbench", kind: "Linux", state: "Stopped", symbol: "terminal")
        let browser = LinkBrowser(id: UUID(), name: "Work", description: "Sign-ins")
        let links = ["noodlecomputer://\(computer.id)?view=web", "noodlecomputer://\(UUID())", "noodlebrowser://\(browser.id)",
                     "noodlebrowser://\(UUID())", "noodlet://\(UUID())"].map {
            LinkAttachment(id: UUID(), filename: "Link.webloc", mediaType: "application/x-webloc", byteCount: 1, url: URL(string: $0))
        }
        let message = LinkMessage(id: UUID(), conversationID: UUID(), author: .bot(UUID()), body: "", createdAt: Date(), delivered: true, attachments: links)
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.loadComputers()
        try await chats.loadBrowsers()
        #expect(chats.shared(in: [message]).map(\.id) == links.map(\.id))
        await hub.keep(computer, browser)
        try await chats.loadComputers()
        try await chats.loadBrowsers()
        #expect(chats.shared(in: [message]).map(\.id) == [0, 2, 4].map { links[$0].id })
    }

    /// Computers and browsers on the Hub are renamed and described from the phone, an empty description
    /// clears one, and deleting one first says which bots lose it.
    @Test func computersAndBrowsersAreEditedFromThePhone() async throws {
        let hub = FakeHub()
        let scout = await hub.bot
        let computer = LinkComputer(id: UUID(), name: "Workbench", kind: "Linux", state: "Stopped", symbol: "terminal", botIDs: [scout.id])
        let browser = LinkBrowser(id: UUID(), name: "Work", description: "Sign-ins")
        await hub.keep(computer, browser)
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        try await chats.loadComputers()
        try await chats.loadBrowsers()

        try await chats.updateComputer(computer, name: "Bench", description: "For builds")
        #expect(chats.computers.map(\.name) == ["Bench"])
        #expect(chats.computers.first?.description == "For builds")
        try await chats.updateBrowser(browser, name: "Office", description: "")
        #expect(chats.browsers.map(\.name) == ["Office"])
        #expect(chats.browsers.first?.description == nil)

        #expect(chats.users(of: HubCompanion(computer).botIDs).pictureIDs == [scout.id])
        #expect(chats.users(of: HubCompanion(browser).botIDs).usage == nil)
        let shared = LinkBrowser(id: UUID(), name: "Web", botIDs: [UUID(), scout.id])
        let users = chats.users(of: HubCompanion(shared).botIDs, editing: scout.id)
        #expect(users.pictureIDs == [scout.id])
        #expect(users.otherCount == 1)
        #expect(users.usage == "Used by Scout and one other bot")
        #expect(chats.deletionSummary(.computer, computer.id) == "It moves to the Trash on the Hub, and Scout loses it.")
        #expect(chats.deletionSummary(.browser, browser.id) == "Its sign-ins and history are erased for good.")
        try await chats.deleteBrowser(try #require(chats.browsers.first))
        #expect(chats.browsers.isEmpty)
        #expect(await hub.computers.map(\.name) == ["Bench"])
    }

    @Test func agentsListWithTheirLatestMessage() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }

        try await chats.reload()

        #expect(chats.agents.map(\.draft.name) == ["Scout"])
        #expect(chats.latestMessage(of: try #require(chats.agents.first))?.body == "Hello")
    }

    /// A bot's tasks leave the list while it is archived or suspended until someone unsuspends it, as on the Mac,
    /// and come back with it. A bot suspended for a while keeps its tasks listed.
    @Test func tasksOfArchivedAndIndefinitelySuspendedBotsAreNotListed() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let conversationID = await hub.bot.conversationID
        await hub.give(LinkTask(id: UUID(), title: "Ship it", state: .open, conversationID: conversationID, updatedAt: Date()))
        func listed() async throws -> [String] {
            try await chats.reload()
            return TaskEntry.listed(in: chats.threads.map { (chats: chats, thread: $0) }, filter: .allOpen).map(\.task.title)
        }

        #expect(try await listed() == ["Ship it"])
        await hub.suspend(until: Date().addingTimeInterval(3600))
        #expect(try await listed() == ["Ship it"], "A bot suspended for a while keeps its tasks listed")
        await hub.suspend(until: LinkSuspensionChoice.indefinitely.until())
        #expect(try await listed().isEmpty)
        await hub.suspend(until: nil)
        #expect(try await listed() == ["Ship it"])
        await hub.setArchived(true)
        #expect(try await listed().isEmpty)
    }

    /// Tasks waiting on the person stay first; within each group the higher priority comes first, then the most
    /// recently changed. Tasks from a Hub without priorities keep their order by change, and a task without a creation
    /// time arrives without one.
    @Test func tasksRankByPriorityWithinEachGroup() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let conversationID = await hub.bot.conversationID
        let began = Date(timeIntervalSince1970: 1_700_000_000)
        func task(_ title: String, waiting: Bool = false, _ priority: LinkTask.Priority?, _ updated: TimeInterval,
                  createdAt: Date? = nil) -> LinkTask {
            LinkTask(id: UUID(), title: title, state: waiting ? .waiting : .open, waitingOn: waiting ? .you : nil,
                     conversationID: conversationID, updatedAt: began.addingTimeInterval(updated), priority: priority, createdAt: createdAt)
        }
        for listed in [task("Tidy up", .low, 6), task("Write the notes", nil, 5), task("Fix the build", .high, 1, createdAt: began),
                       task("Approve the plan", waiting: true, nil, 4), task("Sign the form", waiting: true, .high, 2)] {
            await hub.give(listed)
        }
        try await chats.reload()

        let listed = TaskEntry.listed(in: chats.threads.map { (chats: chats, thread: $0) }, filter: .allOpen)
        #expect(listed.map(\.task.title) == ["Sign the form", "Approve the plan", "Fix the build", "Write the notes", "Tidy up"])
        #expect(listed.first { $0.task.title == "Fix the build" }?.task.createdAt == began)
        #expect(listed.first { $0.task.title == "Write the notes" }?.task.createdAt == nil)
        #expect(listed.first { $0.task.title == "Tidy up" }?.task.rank == .low)
    }

    /// Opening a task the bot pointed to a message lands on that message: earlier pages load until the phone has it. A task
    /// pointing to none opens at the end, as one pointing to a message no longer there does.
    @Test func openingATaskLandsOnTheMessageItIsAbout() async throws {
        let hub = FakeHub()
        for index in 1..<120 { await hub.botSays("Message \(index)") }
        let asked = try #require((await hub.messages).first { $0.body == "Message 3" })
        let conversationID = await hub.bot.conversationID
        await hub.give(LinkTask(id: UUID(), title: "Book the venue", state: .waiting, waitingOn: .you, conversationID: conversationID,
                                updatedAt: Date(timeIntervalSince1970: 1_700_000_000), messageID: asked.id))
        await hub.give(LinkTask(id: UUID(), title: "Tidy the notes", state: .open, conversationID: conversationID,
                                updatedAt: Date(timeIntervalSince1970: 1_600_000_000)))
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()

        let listed = TaskEntry.listed(in: chats.threads.map { (chats: chats, thread: $0) }, filter: .allOpen)
        let venue = try #require(listed.first { $0.task.title == "Book the venue" })
        #expect(venue.task.messageID == asked.id)
        #expect(!chats.messages(of: venue.thread).contains { $0.id == asked.id }, "It is before the newest page.")
        venue.landOnItsMessage()
        #expect(chats.landing(in: venue.thread) == asked.id)
        #expect(await chats.loadUntil(asked.id, in: venue.thread))
        #expect(chats.messages(of: venue.thread).contains { $0.id == asked.id })
        chats.landed(in: venue.thread)
        #expect(chats.landing(in: venue.thread) == nil)

        let notes = try #require(listed.first { $0.task.title == "Tidy the notes" })
        #expect(notes.task.messageID == nil)
        notes.landOnItsMessage()
        #expect(chats.landing(in: notes.thread) == nil)
        #expect(await chats.loadUntil(UUID(), in: notes.thread) == false)
        #expect(!chats.hasEarlier(notes.thread), "It looked through the whole conversation.")
    }

    @Test func sendingShowsMyMessageAndTheReply() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        try await chats.send("Hi there", to: scout)

        #expect(chats.messages(of: scout).map(\.body) == ["Hello", "Hi there", "You said: Hi there"])
        #expect(chats.messages(of: scout)[1].author == .you)
    }

    @Test func aNewAgentIsMadeOnTheHubAndListed() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()

        let agent = try await chats.create(LinkBotDraft(name: "Atlas", provider: "codex"))

        #expect(agent.draft.name == "Atlas")
        #expect(chats.agents.map(\.draft.name).contains("Atlas"))
        #expect(await hub.created.map(\.draft.provider) == ["codex"])
    }

    @Test func pinnedAgentsComeFirstAndStayPinned() async throws {
        let hub = FakeHub()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        // A newer agent with no messages sorts above Scout, whose only message is from 1970.
        let atlas = try await chats.create(LinkBotDraft(name: "Atlas", provider: "codex"))
        #expect(chats.sortedThreads.map(\.id) == [atlas.id, scout.id])

        try chats.togglePin(scout)

        #expect(chats.isPinned(scout))
        #expect(chats.sortedThreads.map(\.id) == [scout.id, atlas.id])
        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"), spaceList: spaces(in: directory))
        #expect(relaunched.isPinned(scout))

        // In the order they were pinned, which can be changed, as on the Mac.
        try chats.togglePin(atlas)
        #expect(chats.sortedThreads.map(\.id) == [scout.id, atlas.id])
        // Pinned by an earlier version, on this phone alone.
        try JSONEncoder().encode([scout.id, UUID()]).write(to: directory.appendingPathComponent("pins.json"))
        #expect(relaunched.pinsFromBefore == [chats.spaceMember(of: scout)])
    }

    /// In a Hub's own space pins are the Hub's; All's follow the person.
    @Test func pinsInAHubsSpaceAreKeptOnTheHub() async throws {
        let hub = FakeHub()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        try await chats.setPinned(true, scout.conversationID)

        #expect(chats.isPinned(scout, onHub: true))
        #expect(!chats.isPinned(scout))
        #expect(await hub.pins == [LinkPin(conversationID: scout.conversationID, pinned: true)])
        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(relaunched.isPinned(scout, onHub: true))
        // Unpinned on another device.
        try await chats.apply(.pinChanged(conversationID: scout.conversationID, pinnedAt: nil))
        #expect(!chats.isPinned(scout, onHub: true))
    }

    /// A Hub's pins keep the order they were pinned in, as on the Mac, however recent their conversations.
    @Test func pinsInAHubsSpaceKeepTheirOrder() async throws {
        let (chats, server) = try await paired(to: FakeHub())
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let atlas = try await chats.create(LinkBotDraft(name: "Atlas", provider: "codex"))
        try await chats.apply(.pinChanged(conversationID: atlas.conversationID, pinnedAt: Date(timeIntervalSinceReferenceDate: 2)))
        try await chats.apply(.pinChanged(conversationID: scout.conversationID, pinnedAt: Date(timeIntervalSinceReferenceDate: 1)))

        let threads = chats.listedThreads.map { (chats, $0) }
        #expect(HubChats.sorted(threads, pins: chats.hubPins).map(\.1.id) == [scout.id, atlas.id])
    }

    /// A space the person made holds only its members, named by their Hub and conversation there as on the Mac,
    /// with its own pins first in the order they were pinned.
    @Test func aCustomSpaceShowsItsMembersWithItsPins() async throws {
        let (chats, server) = try await paired(to: FakeHub())
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let atlas = try await chats.create(LinkBotDraft(name: "Atlas", provider: "codex"))
        _ = try await chats.create(LinkBotDraft(name: "Nova", provider: "codex"))
        let member = chats.spaceMember(of: atlas)
        #expect(member == CustomSpace.Member(hub: chats.pairing.hub?.key.x963.base64EncodedString(), id: atlas.conversationID))
        let space = CustomSpace(name: "Work", members: [chats.spaceMember(of: scout), member,
                                                        CustomSpace.Member(hub: "left", id: UUID())],
                                pins: [chats.spaceMember(of: scout)])

        // Scout is older than Atlas, but pinned.
        #expect(HubChats.threads(in: space, of: [chats]).map(\.1.id) == [scout.id, atlas.id])
        #expect(!chats.isPinned(scout))
    }

    /// A space lists only the held calls whose conversation is in it, by the rule tasks go by, and counts the others, as
    /// they expire; All lists every one. Calls of bots outside the space used to show in it.
    @Test func heldCallsFollowTheShownSpace() async throws {
        let hub = FakeHub()
        let group = await hub.addGroup(named: "House", saying: "Hi all")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first), house = try #require(chats.groups.first)
        let calls = [("direct", scout.conversationID), ("in_group", group.id), ("unknown", UUID())]
        let held = calls.map { tool, conversation in
            ApprovalEntry(chats: chats, bot: scout, approval: LinkApproval(id: UUID(), conversationID: conversation, providerTitle: "Linear",
                                                                           tool: tool, input: "{}", reason: "r", createdAt: Date()))
        }
        func shown(_ members: [CustomSpace.Member]) -> (tools: [String], elsewhere: Int) {
            let threads = HubChats.threads(in: CustomSpace(name: "Work", members: members), of: [chats]).map { (chats: $0, thread: $1) }
            let shown = ApprovalEntry.shown(held, in: threads)
            return (shown.listed.map(\.approval.tool), shown.elsewhere)
        }

        let all = ApprovalEntry.shown(held, in: nil)
        #expect(all.listed.map(\.approval.tool) == ["direct", "in_group", "unknown"])
        #expect(all.elsewhere == 0)
        // One whose conversation is not known here goes with its bot's own.
        let withScout = shown([chats.spaceMember(of: scout)])
        #expect(withScout.tools == ["direct", "unknown"] && withScout.elsewhere == 1)
        let withHouse = shown([chats.spaceMember(of: house)])
        #expect(withHouse.tools == ["in_group"] && withHouse.elsewhere == 2)
        let empty = shown([])
        #expect(empty.tools.isEmpty && empty.elsewhere == 3)

        #expect(LinkApproval.elsewhere(1) == "1 more in another space")
        #expect(LinkApproval.elsewhere(2) == "2 more in other spaces")
    }

    private func held(_ tool: String, at seconds: TimeInterval, title: String = "Linear") -> LinkApproval {
        LinkApproval(id: UUID(), conversationID: UUID(), providerTitle: title, tool: tool, input: "{}", reason: "r",
                     createdAt: Date(timeIntervalSince1970: 1_800_000_000 + seconds))
    }

    /// Approve All decides the calls it was given, oldest first, skips one decided elsewhere, and says once how many failed.
    @Test func severalHeldCallsAreDecidedOldestFirst() async throws {
        let hub = FakeHub()
        let first = held("suspend", at: 1), gone = held("suspend", at: 2), failing = held("delete", at: 3), last = held("suspend", at: 4)
        await hub.hold([last, failing, gone, first], failing: [failing.id])
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let entries = ApprovalEntry.listed(in: [chats])
        #expect(entries.map(\.id) == [first.id, gone.id, failing.id, last.id])
        #expect(ApprovalEntry.groups(entries).map { $0.map(\.id) } == [[first.id, gone.id, last.id], [failing.id]])

        // Decided on the Mac meanwhile, and one held since, which nobody saw here.
        let unseen = held("suspend", at: 5)
        await hub.hold([last, failing, first, unseen], failing: [failing.id])
        let problem = await ApprovalEntry.decideAll(entries.shuffled(), approve: true)
        #expect(problem == "1 of 3 could not be approved: The service is down.")
        let approved = await hub.decisions
        #expect(approved.map(\.approvalID) == [first.id, last.id])
        #expect(approved.allSatisfy { $0.approve })
        #expect(Set(ApprovalEntry.listed(in: [chats]).map(\.id)) == [failing.id, unseen.id])

        let declined = await ApprovalEntry.decideAll(ApprovalEntry.listed(in: [chats]).filter { $0.id == unseen.id }, approve: false)
        #expect(declined == nil)
        let decision = await hub.decisions.last, scout = await hub.bot
        #expect(decision == LinkApprovalDecision(botID: scout.id, approvalID: unseen.id, approve: false))
    }

    /// Once a Hub cannot be reached, the rest of its calls are counted but not tried one by one.
    @Test func aHubOutOfReachIsAskedOnce() async throws {
        let hub = FakeHub()
        await hub.hold([held("a", at: 1), held("b", at: 2), held("c", at: 3)])
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        @MainActor final class Tries { var count = 0 }
        let tries = Tries()
        let problem = await ApprovalEntry.decideAll(ApprovalEntry.listed(in: [chats]), approve: false, isWaiting: { _ in true }, decide: { _ in
            tries.count += 1
            throw LinkError("The Hub did not answer in time.")
        }, listAgain: { _ in false })
        #expect(tries.count == 1)
        #expect(problem == "3 of 3 could not be declined: The Hub did not answer in time.")
    }

    /// Calls to tools of two connections stay apart, and the menu says how many each choice decides.
    @Test func severalHeldCallsAreNamedAsOnTheMac() async throws {
        let hub = FakeHub()
        await hub.hold([held("save_issue", at: 1), held("save_issue", at: 2, title: "Jira"), held("save_issue", at: 3)])
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let groups = ApprovalEntry.groups(ApprovalEntry.listed(in: [chats]))
        #expect(groups.map(\.count) == [2, 1])
        #expect(ApprovalSeveralItems.title(approve: true, count: 2, scope: groups[0][0].scope) == "Approve All 2 from Scout · save_issue")
        #expect(ApprovalSeveralItems.title(approve: false, count: 3, scope: nil) == "Decline All 3")

        // Several are approved at once only where each row shows its whole call.
        #expect(ApprovalSeveralItems.offers(groups[0], approve: true))
        var long = held("save_issue", at: 4)
        long.input = #"{"title":"One","body":"Two"}"#
        let more = groups[0] + [ApprovalEntry(chats: chats, bot: groups[0][0].bot, approval: long)]
        #expect(!ApprovalSeveralItems.offers(more, approve: true) && ApprovalSeveralItems.offers(more, approve: false))
    }

    /// Approving for a while names the call that waits, and what runs shows in the bot's spaces until it is stopped or ends.
    @Test func aToolApprovedForAWhileShowsUntilStopped() async throws {
        let hub = FakeHub()
        let group = await hub.addGroup(named: "House", saying: "Hi all")
        let call = held("save_issue", at: 1)
        await hub.hold([call, held("save_issue", at: 2)], grants: [])
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first), house = try #require(chats.groups.first { $0.id == group.id })
        #expect(scout.approvalGrants == [])
        try await chats.allow(call, of: scout, for: .hour)
        let allowances = await hub.allowances
        #expect(allowances == [LinkApprovalAllowance(botID: scout.id, approvalID: call.id, seconds: 3600)])
        #expect(ApprovalEntry.listed(in: [chats]).isEmpty)

        func running(_ members: [CustomSpace.Member]?, now: Date = Date()) -> [String] {
            let threads = members.map { HubChats.threads(in: CustomSpace(name: "Work", members: $0), of: [chats]).map { (chats: $0, thread: $1) } }
            return ApprovalGrantEntry.running(in: [chats], threads: threads, now: now).map(\.grant.tool)
        }
        #expect(running(nil) == ["save_issue"])
        #expect(running([chats.spaceMember(of: scout)]) == ["save_issue"])
        #expect(running([chats.spaceMember(of: house)]) == ["save_issue"], "a group of the bot's")
        #expect(running([]).isEmpty)
        #expect(running(nil, now: Date().addingTimeInterval(3700)).isEmpty, "ended, though the Hub was not heard from since")

        let grant = try #require(ApprovalGrantEntry.running(in: [chats], threads: nil).first)
        try await chats.stopAllowing(grant.grant, of: grant.bot)
        #expect(running(nil).isEmpty)
        #expect(chats.agents.first?.approvalGrants == [])
    }

    @Test func widgetObserverCoalescesAHundredChangesAndFlushesTheLastOne() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let spaces = spaces(in: directory)
        let hub = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"), spaceList: spaces)
        let publisher = BotWidgetPublisher(shelf: nil)
        let observer = WidgetObserver(publisher: publisher, configurations: { false })
        observer.watch([hub], spaces: spaces, order: "")
        for change in 0..<100 {
            hub.error = "Offline \(change)"
            await Task.yield()
        }
        #expect(observer.gathers == 0)
        try await Self.waitUntil(within: .seconds(5)) { observer.gathers > 0 }
        #expect(observer.gathers == 1)
        hub.error = "Offline again"
        observer.flush()
        try await Self.waitUntil(within: .seconds(5)) { observer.gathers == 2 }
        #expect(observer.gathers == 2)
    }

    @Test func widgetSourceKeepsLibraryOrderMembershipAndUnchangedDigests() async throws {
        let hub = FakeHub(), scout = await hub.bot
        let first = await hub.keepNoodlet(#"{"title":"Notes"}"#, by: scout.id, openedAt: Date())
        let second = await hub.keepNoodlet(#"{"title":"Chess","category":"games"}"#, by: UUID())
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let member = chats.spaceMember(of: scout)
        let space = CustomSpace(name: "Work", members: [member], pins: [member])
        let builder = WidgetSource()
        let source = await BotWidgetPublisher.source(chats: [chats], spaces: [space], builder: builder)
        let key = CurrentHub.space(of: chats.pairing)
        #expect(source.artwork.map(\.item.uuid) == [first, second])
        #expect(source.artwork.first?.item.spaces == [WidgetSpace.allID, key, space.id.uuidString])
        #expect(source.artwork.last?.item.spaces == [WidgetSpace.allID, key])
        #expect(source.artwork.first?.cache.path == chats.noodletCache.path)
        #expect(source.pins[space.id.uuidString] == [WidgetBot.id(hub: key, conversationID: scout.conversationID)])
        let same = await BotWidgetPublisher.source(chats: [chats], spaces: [space], builder: builder)
        #expect(source == same)
        #expect(await builder.hashes == 2)
        await hub.revisePicture(first, to: "updated")
        try await chats.apply(.noodletsChanged)
        let changed = await BotWidgetPublisher.source(chats: [chats], spaces: [space], builder: builder)
        #expect(await builder.hashes == 3)
        #expect(changed.artwork.first?.item.artwork != source.artwork.first?.item.artwork)
        #expect(changed.artwork.last == source.artwork.last)
    }

    /// The widgets offer each space's bots as the list orders them, with the Hub's pins in its space and a space's own
    /// in one the person made. Groups are left out. A widget's bot opens on its Hub, named by its key.
    @Test func widgetsListTheBotsOfEachSpace() async throws {
        let hub = FakeHub()
        _ = await hub.addGroup(named: "House", saying: "Hi all")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let atlas = try await chats.create(LinkBotDraft(name: "Atlas", provider: "codex"))
        try await chats.apply(.pinChanged(conversationID: scout.conversationID, pinnedAt: Date()))
        let work = CustomSpace(name: "Work", members: [chats.spaceMember(of: scout), chats.spaceMember(of: atlas)],
                               pins: [chats.spaceMember(of: atlas)])

        let source = await BotWidgetPublisher.source(chats: [chats], spaces: [work])

        let key = CurrentHub.space(of: chats.pairing)
        let id = { (bot: LinkBot) in WidgetBot.id(hub: key, conversationID: bot.conversationID) }
        // In All the Hub's pins are not All's, so the newest comes first.
        #expect(source.bots.map(\.id) == [id(atlas), id(scout)])
        #expect(source.bots.map(\.face.name) == ["Atlas", "Scout"])
        #expect(source.bots.allSatisfy { $0.hubName == "Studio" })
        #expect(source.spaces == [WidgetSpace(id: key, name: "Studio", bots: [id(scout), id(atlas)]),
                                  WidgetSpace(id: work.id.uuidString, name: "Work", bots: [id(atlas), id(scout)])])

        let route = CurrentHub.route(to: WidgetLink(hub: key, conversationID: atlas.conversationID), in: [chats.pairing])
        #expect(route == NotificationRoute(topic: PushTopic.topic(for: chats.pairing), conversation: atlas.conversationID))
        #expect(CurrentHub.route(to: WidgetLink(hub: "left", conversationID: atlas.conversationID), in: [chats.pairing]) == nil)
    }

    /// Edit Spaces' delete only asks about the space swiped or tapped; nothing is deleted until the person confirms.
    @Test func deletingASpaceAsksAboutIt() {
        let (work, home) = (CustomSpace(name: "Work"), CustomSpace(name: "Home"))
        #expect(SpaceEditor.asked(IndexSet(integer: 1), in: [work, home]) == home)
        #expect(SpaceEditor.asked(IndexSet(integer: 2), in: [work, home]) == nil)
        #expect(SpaceEditor.asked([], in: [work, home]) == nil)
    }

    /// The title menu ticks All once the chosen space is gone: deleted on another device, or its Hub left.
    @Test func aSpaceGoneLeavesAllTicked() {
        let work = CustomSpace(name: "Work")
        func ticked(_ stored: String, _ spaces: [CustomSpace]) -> [String] {
            let selection = Spaces(stored: stored, hubs: [("studio", "Studio")], custom: spaces)
            return AgentsView.commands(for: selection, show: { _ in }).filter(\.isShown).map(\.id)
        }
        #expect(ticked(work.id.uuidString, [work]) == [work.id.uuidString])
        #expect(ticked("studio", []) == ["studio"])
        #expect(ticked(work.id.uuidString, []) == [""])
        #expect(ticked("left", [work]) == [""])
    }

    @Test func twoHubsKeepTheirOwnPinsAndCustomSpacesAcrossSelections() async throws {
        let list = spaces(in: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let (first, firstServer) = try await paired(to: FakeHub(), spaceList: list)
        defer { firstServer.stop() }
        let (second, secondServer) = try await paired(to: FakeHub(), spaceList: list)
        defer { secondServer.stop() }
        try await first.reload()
        try await second.reload()
        let scout = try #require(first.agents.first)
        let other = try #require(second.agents.first)
        let atlas = try await first.create(LinkBotDraft(name: "Atlas", provider: "codex"))
        try second.togglePin(other)
        try await first.setPinned(true, scout.conversationID)
        let firstKey = CurrentHub.space(of: first.pairing)
        let secondKey = CurrentHub.space(of: second.pairing)
        let members = [second.spaceMember(of: other), first.spaceMember(of: scout), first.spaceMember(of: atlas)]
        let work = CustomSpace(name: "Work", members: members, pins: [members[2], members[0]])
        let hubs = [first, second]
        func selection(_ key: String) -> Spaces {
            HubChats.spaces(key, of: hubs, custom: [work], order: secondKey)
        }
        func ids(_ key: String) -> [UUID] {
            HubChats.threads(in: selection(key), of: hubs).map(\.1.id)
        }
        var selected = ""
        let commands = AgentsView.commands(for: selection(work.id.uuidString)) { selected = $0 }
        #expect(commands.map(\.id) == ["", secondKey, firstKey, work.id.uuidString])
        #expect(commands.filter(\.isShown).map(\.id) == [work.id.uuidString])
        commands.first { $0.id == secondKey }?.show()
        #expect(selected == secondKey)
        #expect(ids("") == [other.id, atlas.id, scout.id])
        #expect(ids(firstKey) == [scout.id, atlas.id])
        #expect(ids(secondKey) == [other.id])
        #expect(ids(work.id.uuidString) == [atlas.id, other.id, scout.id])
        #expect(ids("left") == ids(""))
        #expect(HubChats.threads(in: work, of: [first]).map(\.1.id) == [atlas.id, scout.id])
        #expect(ids(work.id.uuidString) == [atlas.id, other.id, scout.id])
    }

    /// Group Info lists the group's bots first, so one can be removed without hunting, then those in the space shown,
    /// then the rest, each by name; All, or the group's own Hub's space, holds every bot and adds no tier.
    @Test func groupMembersListMembersThenSpaceThenTheRest() {
        func bot(_ name: String) -> LinkBot {
            LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: name, provider: "claude"),
                    createdAt: Date(timeIntervalSince1970: 0))
        }
        let (atlas, nova, scout, zed) = (bot("Atlas"), bot("Nova"), bot("Scout"), bot("Zed"))
        let bots = [zed, scout, nova, atlas]
        let work = CustomSpace(name: "Work", members: [CustomSpace.Member(hub: "studio", id: scout.conversationID),
                                                      CustomSpace.Member(hub: "other", id: nova.conversationID)])
        func order(_ space: String, members: [LinkBot]) -> [String] {
            let spaces = Spaces(stored: space, hubs: [("studio", "Studio"), ("other", "Other")], custom: [work])
            let inSpace = GroupEditor.inSpace(spaces, hub: "studio")
            return GroupEditor.ordered(bots, members: Set(members.map(\.id)), inSpace: inSpace).map(\.draft.name)
        }

        #expect(order(work.id.uuidString, members: [zed]) == ["Zed", "Scout", "Atlas", "Nova"])
        #expect(order(work.id.uuidString, members: [scout, zed]) == ["Scout", "Zed", "Atlas", "Nova"])
        #expect(order("", members: [zed]) == ["Zed", "Atlas", "Nova", "Scout"])
        #expect(order("studio", members: [nova]) == ["Nova", "Atlas", "Scout", "Zed"])
        #expect(order("other", members: []) == ["Atlas", "Nova", "Scout", "Zed"])
    }

    /// As in the Mac sidebar: bots by name or description, ignoring case and accents; what was said is the Hub's to search.
    @Test func searchFindsAgentsByNameAndDescription() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        var draft = LinkBotDraft(name: "Zoë", provider: "codex")
        draft.publicDescription = "Keeps the garden"
        let zoe = try await chats.create(draft)
        let cases: [(String, [UUID])] = [("zoe", [zoe.id]), ("SCOUT", [scout.id]), ("  garden ", [zoe.id]), ("hello", []), ("nobody", [])]
        for (query, expected) in cases {
            let search = try #require(ConversationSearch(query))
            #expect(search.sections(chats.sortedThreads.map { chats.searchCandidate($0, id: $0.id) }).bots == expected, "\(query)")
        }
    }

    /// The phone asks the Hub, which searches every conversation, and hands back what it found.
    @Test func searchingMessagesAsksTheHub() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let matches = try await chats.searchMessages(try #require(ConversationSearch("hello")))
        #expect(matches.map(\.snippet) == ["Hello"])
        #expect(await hub.searches == ["hello"])
    }

    @Test func anEditedAgentShowsItsNewDetails() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        var scout = try #require(chats.agents.first)
        scout.draft.name = "Scout II"

        try await chats.update(scout)

        #expect(chats.agents.map(\.draft.name) == ["Scout II"])
        #expect(await hub.bot.draft.name == "Scout II")
    }

    /// Ticked among a bot's tools, Image Generation applies at once, as the other tools do, and leaves
    /// the rest of the bot as the Hub has it.
    @Test func imageGenerationIsTickedAmongTheToolsAtOnce() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        var scout = try #require(chats.agents.first)
        scout.draft.name = "Unsaved"

        try await chats.setImageGeneration(true, for: scout)

        #expect(await hub.bot.draft.imageGeneration)
        #expect(await hub.bot.draft.name == "Scout")
        #expect(chats.agents.first?.draft.imageGeneration == true)
        try await chats.setImageGeneration(false, for: scout)
        #expect(await hub.bot.draft.imageGeneration == false)
    }

    @Test func aRelaunchShowsWhatWasLastSyncedBeforeTheHubAnswers() async throws {
        let hub = FakeHub()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        try await chats.reload()
        #expect(chats.isLoaded)
        server.stop()

        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))

        let scout = try #require(relaunched.agents.first)
        #expect(scout.draft.name == "Scout")
        #expect(relaunched.latestMessage(of: scout)?.body == "Hello")
    }

    @Test func distinctWindowsKeepBothConversationsAndReadMarksWhenReopenedOffline() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = FakeHub()
        let group = await hub.addGroup(named: "Garden", saying: "Earlier")
        let (first, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        let bot = await hub.bot
        try await first.reload()
        let second = HubChats(pairing: first.pairing)
        for (window, thread, body) in [(first, HubThread.bot(bot), "Update for Scout"), (second, .group(group), "Update for Garden")] {
            let id = thread.conversationID
            await hub.botSays(body, in: id)
            try await window.apply(.conversationChanged(conversationID: id, count: 2))
            let message = try #require(window.latestMessage(of: thread))
            #expect(message.body == body)
            try await window.apply(.readChanged(conversationID: id, upTo: message.createdAt))
        }
        let reopened = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPad"))
        #expect(reopened.latestMessage(of: bot)?.body == "Update for Scout")
        #expect(reopened.latestMessage(of: group)?.body == "Update for Garden")
        #expect(!reopened.isUnread(bot))
        #expect(!reopened.isUnread(group))
    }

    /// The phone keeps each conversation's latest messages for the next launch, not all it ever loaded; earlier ones
    /// load again as the person scrolls back.
    @Test func aRelaunchKeepsTheLatestMessagesOfALongConversation() async throws {
        let hub = FakeHub()
        for index in 1..<260 { await hub.botSays("Message \(index)") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        while chats.hasEarlier(scout) { try await chats.loadEarlier(scout) }
        #expect(chats.messages(of: scout).count == 260)

        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(relaunched.messages(of: scout).count == 200)
        #expect(relaunched.messages(of: scout).first?.body == "Message 60")
        #expect(relaunched.latestMessage(of: scout)?.body == "Message 259")
        #expect(relaunched.hasEarlier(scout))
        try await relaunched.loadEarlier(scout)
        #expect(relaunched.messages(of: scout).first?.body == "Message 10")
    }

    /// A burst of changes, as when the app comes back, is written once, a moment later and off the main thread; reading
    /// the file never misses the latest.
    @Test func theLastSyncIsWrittenOnceForABurstOfChanges() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("json")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = ChatsCacheFile.at(url)
        for name in ["Scout", "Atlas", "Nova"] {
            let bot = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: name, provider: "claude"), createdAt: Date())
            file.save(ChatsCache(agents: [bot], conversations: [:], read: [:]))
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(ChatsCacheFile.at(url) === file)
        #expect(file.load()?.agents.map(\.draft.name) == ["Nova"])
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func noAgentsIsOnlyKnownOnceTheHubHasAnswered() {
        let chats = HubChats(pairing: HubPairing(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString), deviceName: "iPhone"))
        #expect(chats.agents.isEmpty)
        #expect(!chats.isLoaded)
    }

    @Test func controllerNoteAndRequestFollowTheGameAndItsMaker() async throws {
        let hub = FakeHub()
        let scout = await hub.bot
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let id = UUID()
        func game(controls: Bool = false, maker: UUID) -> NoodleMobile.LibraryItem {
            NoodleMobile.LibraryItem(chats: chats, listing: LibraryListing(id: id, kind: .noodlet, title: "Puck", category: "games",
                                                             hasControls: controls, bots: [maker]))
        }
        let item = game(maker: scout.id)
        let supported = game(controls: true, maker: scout.id)
        let other = game(maker: UUID())
        #expect(item.controllerNote == "No controller support")
        #expect(item.controllerSupportBot == nil)
        #expect(supported.controllerNote == nil)

        let following = Task { await chats.follow() }
        defer { following.cancel() }
        try await Self.waitUntil { chats.isConnected && chats.isLoaded }
        let originalMessages = chats.messages(of: scout)
        #expect(originalMessages.map(\.body) == ["Hello"])
        #expect(supported.controllerSupportBot == nil)
        #expect(other.controllerNote == item.controllerNote)
        #expect(other.controllerSupportBot == nil)
        chats.setDraft("My notes", for: scout)
        await hub.suspend(until: Date().addingTimeInterval(3600))
        try await chats.reload()
        #expect(item.controllerSupportBot == nil)
        #expect(chats.pauseColor(for: .bot(scout)) == .secondary)
        await hub.suspend(until: nil)
        await hub.setArchived(true)
        try await chats.reload()
        #expect(item.controllerSupportBot == nil)
        await hub.setArchived(false)
        await hub.setPause(LinkBotPause(summary: "Paused"))
        try await chats.reload()
        #expect(item.controllerSupportBot == nil)
        #expect(chats.pauseColor(for: .bot(scout)) == .orange)
        await hub.setPause(nil)
        try await chats.reload()
        for phase in [LinkBotPhase.starting, .failed, .offline] {
            try await chats.apply(.botPhase(botID: scout.id, phase: phase))
            #expect(item.controllerSupportBot == nil)
            #expect(item.prepareControllerSupportRequest(for: scout.conversationID, in: [item]) == nil)
        }
        try await chats.apply(.botPhase(botID: scout.id, phase: .ready))
        #expect(item.controllerSupportBot?.id == scout.id)
        #expect(item.prepareControllerSupportRequest(for: UUID(), in: [item]) == nil)
        #expect(item.prepareControllerSupportRequest(for: scout.conversationID, in: []) == nil)
        #expect(item.prepareControllerSupportRequest(for: scout.conversationID, in: [supported]) == nil)
        #expect(other.prepareControllerSupportRequest(for: scout.conversationID, in: [item]) == nil)
        #expect(chats.draft(for: scout) == "My notes")

        try await chats.apply(.botPhase(botID: scout.id, phase: .working))
        let link = ChatLink(hub: CurrentHub.name(of: chats.pairing), thread: scout.id)
        #expect(item.prepareControllerSupportRequest(for: scout.conversationID, in: [item]) == link)
        #expect(item.prepareControllerSupportRequest(for: scout.conversationID, in: [item]) == link)
        let draft = chats.draft(for: scout)
        #expect(draft == item.listing.addingControllerSupportRequest(to: "My notes"))
        #expect(draft.contains("Puck"))
        #expect(await hub.acceptedSendRequests == 0)
        #expect(chats.messages(of: scout) == originalMessages)
    }

    /// A draft of nothing but blank lines or spaces is not kept, so the field comes back empty, at its usual size.
    @Test func aBlankDraftIsNotKept() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        try FileManager.default.createDirectory(at: chats.pairing.directory, withIntermediateDirectories: true)
        let scout = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Scout", provider: "claude"),
                            createdAt: Date(timeIntervalSince1970: 0))
        let atlas = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Atlas", provider: "codex"),
                            createdAt: Date(timeIntervalSince1970: 0))
        chats.setDraft("Hello\n", for: scout)
        chats.setDraft("\n", for: scout)
        #expect(chats.draft(for: scout) == "")
        #expect(HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone")).draft(for: scout) == "")

        // One saved before blank drafts were dropped comes back empty too.
        try JSONEncoder().encode([atlas.conversationID: " \n "])
            .write(to: chats.pairing.directory.appendingPathComponent("drafts.json"), options: .atomic)
        #expect(HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone")).draft(for: atlas) == "")
    }

    @Test func aDeletedBotLeavesTheListThePinsAndTheSavedCopy() async throws {
        let hub = FakeHub()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let atlas = try await chats.create(LinkBotDraft(name: "Atlas", provider: "codex"))
        try chats.togglePin(atlas)

        try await chats.delete(atlas)

        #expect(!chats.agents.contains { $0.id == atlas.id })
        #expect(!chats.isPinned(atlas))
        #expect(await hub.created.isEmpty)
        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"), spaceList: spaces(in: directory))
        #expect(!relaunched.agents.contains { $0.id == atlas.id })
        #expect(!relaunched.isPinned(atlas))
    }

    @Test func anArchivedBotOrGroupLeavesTheListUntilUnarchived() async throws {
        let hub = FakeHub()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        let house = await hub.addGroup(named: "House", saying: "Dinner at eight.")
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        try await chats.setArchived(true, .bot(scout))
        #expect(await hub.bot.archivedAt != nil)
        #expect(chats.isArchived(.bot(try #require(chats.agent(scout.id)))))
        #expect(chats.listedThreads.map(\.id) == [house.id])
        #expect(chats.archivedThreads.map(\.id) == [scout.id])
        #expect(chats.composerUnavailableReason(for: .bot(try #require(chats.agent(scout.id)))) == "Scout is archived")
        #expect(chats.composerUnavailableReason(for: .group(house)) == "Every bot in this group is archived")
        #expect(chats.activeMembers(of: house).isEmpty)
        // Kept across a relaunch, before the Hub answers.
        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(relaunched.archivedThreads.map(\.id) == [scout.id])

        try await chats.setArchived(false, .bot(try #require(chats.agent(scout.id))))
        #expect(await hub.bot.archivedAt == nil)
        #expect(Set(chats.listedThreads.map(\.id)) == [scout.id, house.id])

        try await chats.setArchived(true, .group(house))
        #expect(chats.listedThreads.map(\.id) == [scout.id])
        #expect(chats.composerUnavailableReason(for: .group(try #require(chats.groups.first))) == "This group is archived")
        try await chats.reload()
        #expect(chats.archivedThreads.map(\.id) == [house.id])
        try await chats.setArchived(false, .group(try #require(chats.groups.first)))
        #expect(chats.archivedThreads.isEmpty)
    }

    @Test func sentFilesReachTheHubWithTheMessage() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        // Bigger than one piece, so it travels in several.
        let data = Data((0..<(LinkProtocol.chunkSize + 1000)).map { UInt8($0 % 251) })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try data.write(to: file)

        try await chats.send("Look", files: [OutgoingFile(url: file, filename: "photo.png", mediaType: "image/png")], to: scout)

        let sent = try #require(chats.messages(of: scout).first { $0.body == "Look" })
        let attachment = try #require(sent.attachments.first)
        #expect(attachment.filename == "photo.png")
        #expect(await hub.data(of: attachment.id) == data)
        // The phone keeps what it sent, so it never downloads it back.
        #expect(try Data(contentsOf: try await chats.file(for: attachment, in: scout)) == data)
        #expect(await hub.downloads == 0)
    }

    /// Forward… sends a bot's file on to a group as one message of yours, with the comment as its words. The file
    /// goes up again under an ID of its own, since the Hub keeps each conversation's files apart.
    @Test func aForwardedFileReachesTheGroupWithTheComment() async throws {
        let hub = FakeHub()
        let data = Data((0..<(LinkProtocol.chunkSize + 1000)).map { UInt8($0 % 251) })
        let original = await hub.botSends(data, named: "report.pdf", mediaType: "application/pdf")
        let crew = await hub.addGroup(named: "Crew", saying: "Morning")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let group = try #require(chats.groups.first)

        let id = try await chats.forward(original, from: chats, in: .bot(scout), saying: "  For the review \n", to: .group(group))

        // Shown in the group at once, before the Hub has it.
        let shown = try #require(chats.messages(of: group).last)
        #expect(shown.id == id)
        #expect(shown.author == .you)
        #expect(shown.body == "For the review")
        #expect(shown.attachments.map(\.filename) == ["report.pdf"])
        #expect(shown.attachments.map(\.mediaType) == ["application/pdf"])
        let copy = try #require(shown.attachments.first)
        #expect(copy.id != original.id)
        #expect(await hub.downloads == 1)

        await chats.deliver(id)
        #expect(!chats.isUnsent(shown))
        let onHub = await hub.messages
        let sent = try #require(onHub.first { $0.id == id })
        #expect(sent.conversationID == crew.id)
        #expect(sent.body == "For the review")
        #expect(sent.attachments.map(\.id) == [copy.id])
        #expect(await hub.data(of: copy.id) == data)
        // Scout's conversation is as it was.
        #expect(onHub.filter { $0.conversationID == scout.conversationID }.count == 2)

        // Without a comment, it says what was sent, as a file sent alone does. The file is on the phone by now.
        let bare = try await chats.forward(original, from: chats, in: .bot(scout), saying: " ", to: .group(group))
        await chats.deliver(bare)
        let bareOnHub = await hub.messages.first { $0.id == bare }
        #expect(bareOnHub?.body == "Sent 1 attachment")
        #expect(await hub.downloads == 1)
    }

    /// Forward… offers the bots and groups the list shows, but the file's own conversation and those that take no
    /// messages, and search finds them by name. Recordings, comments and links are not offered for forwarding.
    @Test func forwardOffersOtherBotsAndGroupsThatTakeMessages() async throws {
        let hub = FakeHub()
        let crew = await hub.addGroup(named: "Crew", saying: "Morning")
        let house = await hub.addGroup(named: "House", saying: "Hi all")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        func names(leaving source: UUID, search: String = "") -> [String] {
            AttachmentForwarding.targets(in: [chats], leaving: source, search: search).map { $0.1.name }
        }

        #expect(Set(names(leaving: scout.conversationID)) == ["Crew", "House"])
        #expect(Set(names(leaving: crew.id)) == ["Scout", "House"])
        #expect(names(leaving: scout.conversationID, search: " cre ") == ["Crew"])
        #expect(names(leaving: scout.conversationID, search: "Nobody").isEmpty)
        try await chats.setArchived(true, .group(try #require(chats.groups.first { $0.id == house.id })))
        #expect(names(leaving: scout.conversationID) == ["Crew"])

        let file = LinkAttachment(id: UUID(), filename: "notes.txt", mediaType: "text/plain", byteCount: 5)
        #expect(AttachmentForwarding.canForward(file))
        var voice = file
        voice.voice = LinkVoice(transcript: "Hi", duration: 1, waveform: [0.5], localeIdentifier: "en-GB")
        #expect(!AttachmentForwarding.canForward(voice))
        var link = file
        link.url = URL(string: "https://example.com")
        #expect(!AttachmentForwarding.canForward(link))
    }

    /// The share sheet offers what the list shows, without asking the Hub: archived bots and groups stay out.
    @Test func theShareSheetOffersWhatTheListShows() async throws {
        let hub = FakeHub()
        let house = await hub.addGroup(named: "House", saying: "Hi all")
        let hubs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: hubs.appendingPathComponent(UUID().uuidString))
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        let offered = ShareTargets.all(in: hubs)
        #expect(Set(offered.map(\.name)) == ["Scout", "House"])
        #expect(offered.allSatisfy { $0.key.hub == chats.pairing.directory.lastPathComponent && $0.hubName == "Studio" })
        let group = try #require(offered.first { $0.isGroup })
        #expect(group.key.conversation == house.id)
        #expect(group.faces.map(\.name) == ["Scout"])
        #expect(offered.first { !$0.isGroup }?.key.conversation == scout.conversationID)

        try await chats.setArchived(true, .group(house))
        #expect(ShareTargets.all(in: hubs).map(\.name) == ["Scout"])
    }

    /// What the share sheet sends goes straight to the Hub, files first, and shows in the app like any message.
    @Test func whatTheShareSheetSendsReachesTheHub() async throws {
        let hub = FakeHub()
        let hubs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: hubs.appendingPathComponent(UUID().uuidString))
        defer { server.stop() }
        try await chats.reload()
        let target = try #require(ShareTargets.all(in: hubs).first)
        let data = Data((0..<(LinkProtocol.chunkSize + 1000)).map { UInt8($0 % 251) })
        let file = try PickedFiles.store(data, named: "Screenshot.png", type: .png)

        try await SharedSend.send("Look at this", files: [file], to: target, hubs: hubs)

        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let sent = try #require(chats.messages(of: scout).first { $0.body == "Look at this" })
        #expect(sent.attachments.map(\.filename) == ["Screenshot.png"])
        let attachment = try #require(sent.attachments.first)
        #expect(await hub.data(of: attachment.id) == data)
        // A picture alone says what was sent, as the app's own composer does.
        try await SharedSend.send("", files: [try PickedFiles.store(data, named: "Again.png", type: .png)], to: target, hubs: hubs)
        #expect(await hub.bodies(saying: "Sent 1 attachment") == 1)
    }

    /// Shortcuts offer the bots and groups the share sheet does. Open Chat opens either, and Send to Agent sends
    /// straight to the Hub, files alone saying what was sent.
    @Test func shortcutsOpenAndSendToBotsAndGroups() async throws {
        let hub = FakeHub()
        let house = await hub.addGroup(named: "House", saying: "Hi all")
        let hubs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: hubs.appendingPathComponent(UUID().uuidString))
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let key = CurrentHub.space(of: chats.pairing)

        let offered = await ShortcutConversations.all(in: hubs)
        #expect(Set(offered.map(\.name)) == ["Scout", "House"])
        #expect(await ShortcutConversations.all(in: hubs, matching: " hou ").map(\.name) == ["House"])
        // A bot keeps the ID its widgets and Call Agent know it by.
        let bot = try #require(offered.first { !$0.isGroup })
        #expect(bot.id == WidgetBot.id(hub: key, conversationID: scout.conversationID))
        let group = try #require(offered.first { $0.isGroup })
        let route = CurrentHub.route(to: try ShortcutConversations.link(to: group.id, in: hubs), in: [chats.pairing])
        #expect(route == NotificationRoute(topic: PushTopic.topic(for: chats.pairing), conversation: house.id))
        #expect(throws: ConversationGone.self) { try ShortcutConversations.link(to: "gone", in: hubs) }

        try await ShortcutConversations.send("", files: [IntentFile(data: Data("notes".utf8), filename: "notes.txt", type: .plainText)],
                                             to: group.id, in: hubs)
        #expect(await hub.bodies(saying: "Sent 1 attachment") == 1)
        try await ShortcutConversations.send("Look at this", files: [], to: bot.id, in: hubs)
        try await chats.reload()
        #expect(chats.messages(of: scout).contains { $0.body == "Look at this" && $0.attachments.isEmpty })
    }

    @Test func aBotsFileIsDownloadedOnceAndKept() async throws {
        let hub = FakeHub()
        let attachment = await hub.botSends(Data("report".utf8), named: "report.txt", mediaType: "text/plain")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        #expect(chats.messages(of: scout).last?.attachments == [attachment])

        let first = try await chats.file(for: attachment, in: scout)
        let second = try await chats.file(for: attachment, in: scout)

        #expect(try Data(contentsOf: first) == Data("report".utf8))
        #expect(first.lastPathComponent == "report.txt")
        #expect(first == second)
        #expect(await hub.downloads == 1)
    }

    /// A picture shown in two places at once, as in its bubble and the Shared list, comes down once.
    @Test func aFileAskedForTwiceAtOnceIsDownloadedOnce() async throws {
        let hub = FakeHub()
        let attachment = await hub.botSends(Data(repeating: 7, count: LinkProtocol.chunkSize * 3), named: "photo.png", mediaType: "image/png")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        async let first = chats.file(for: attachment, in: scout)
        async let second = chats.file(for: attachment, in: scout)
        #expect(try await first == second)
        #expect(await hub.downloads == 1)
    }

    /// Downloaded files are copies the Hub still has: left out of backups, and the least recently
    /// shown dropped past the limit. Files of messages not yet sent are never dropped.
    @Test func downloadedFilesStayOutOfBackupsAndTheOldestGoPastTheLimit() async throws {
        let hub = FakeHub()
        let older = await hub.botSends(Data(repeating: 1, count: 1000), named: "a.png", mediaType: "image/png")
        let old = await hub.botSends(Data(repeating: 2, count: 1000), named: "b.png", mediaType: "image/png")
        let recent = await hub.botSends(Data(repeating: 3, count: 1000), named: "c.png", mediaType: "image/png")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        for attachment in [older, old, recent] { _ = try await chats.file(for: attachment, in: scout) }
        // Shown again, so it is the most recently used.
        let kept = try await chats.file(for: older, in: scout)
        chats.retryPauses = [.zero]
        await hub.failSends(10)
        let draft = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try Data(repeating: 4, count: 1000).write(to: draft)
        try? await chats.send("Look", files: [OutgoingFile(url: draft, filename: "d.png", mediaType: "image/png")], to: scout)
        let unsent = try #require(chats.messages(of: scout).first { $0.body == "Look" }?.attachments.first)

        // The Hub has the downloads; a message not yet sent is the only copy of its files.
        #expect(Self.isBackedUp(kept) == false)
        #expect(Self.isBackedUp(try #require(chats.downloadedFile(for: unsent, in: scout))) == true)

        await chats.dropOldFiles(over: 2500).value
        #expect(chats.downloadedFile(for: older, in: scout) != nil)
        #expect(chats.downloadedFile(for: unsent, in: scout) != nil)
        #expect(chats.downloadedFile(for: old, in: scout) == nil)
        #expect(chats.downloadedFile(for: recent, in: scout) == nil)
    }

    /// Files an earlier version kept without leaving them out of backups are left out at the next launch.
    @Test func filesKeptBeforeAreLeftOutOfBackupsAtLaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let old = directory.appendingPathComponent("Files/\(UUID().uuidString)/photo.png")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100).write(to: old)
        #expect(Self.isBackedUp(old) == true)

        await HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone")).dropOldFiles().value
        #expect(Self.isBackedUp(old) == false)
    }

    @Test(arguments: [0, 10_000]) func cleanupProtectsFilesQueuedAfterItWasScheduled(limit: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        let room = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Owner", provider: "codex"), createdAt: Date())
        let picked = directory.appendingPathComponent("report.txt")
        let bytes = Data([1, 2, 3])
        try bytes.write(to: picked)
        // The composer queues the file on the main actor before the scheduled cleanup runs.
        let cleanup = chats.dropOldFiles(over: limit)
        let id = try chats.queue("Send later", files: [.init(url: picked, filename: "report.txt", mediaType: "text/plain")], to: room)
        let message = try #require(chats.messages(of: room).first { $0.id == id })
        let file = try #require(message.attachments.first)
        let copy = try #require(chats.downloadedFile(for: file, in: room))
        try FileManager.default.removeItem(at: picked)
        await cleanup.value
        #expect(chats.isUnsent(message))
        #expect(Self.isBackedUp(copy) == true)
        #expect(try Data(contentsOf: copy) == bytes)
    }

    @Test func cleanupByAnotherChatModelPreservesTheCurrentOutbox() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pairing = HubPairing(directory: directory, deviceName: "iPhone")
        let first = HubChats(pairing: pairing), composer = HubChats(pairing: pairing)
        let room = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Owner", provider: "codex"), createdAt: Date())
        let picked = directory.appendingPathComponent("notes.txt")
        try Data([4]).write(to: picked)
        _ = try composer.queue("Notes", files: [.init(url: picked, filename: "notes.txt", mediaType: "text/plain")], to: room)
        let file = try #require(composer.messages(of: room).last?.attachments.first)
        var folder = try #require(composer.downloadedFile(for: file, in: room)).deletingLastPathComponent()
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        await first.dropOldFiles(over: 0).value
        let kept = try #require(composer.downloadedFile(for: file, in: room))
        #expect(Self.isBackedUp(kept) == true)
        #expect(try Data(contentsOf: kept) == Data([4]))
    }

    @Test func cleanupCountsOnlyMeasuredFoldersThatAreStillThere() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        let folders = try ["older", "newer"].map { name in
            let folder = directory.appendingPathComponent("Files/\(name)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1, 2]).write(to: folder.appendingPathComponent("file"))
            return (url: folder, size: Int64(2))
        }
        // Another cleanup has finished since this one measured the very same two folders.
        try FileManager.default.removeItem(at: folders[0].url)
        chats.trimMeasuredFolders(folders, over: 2)
        #expect(try Data(contentsOf: folders[1].url.appendingPathComponent("file")) == Data([1, 2]))
    }

    @Test func cleanupPreservesPossibleOutgoingFilesWhenTheOutboxCannotBeRead() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outgoing = directory.appendingPathComponent("Files/\(UUID().uuidString)/notes.txt")
        try FileManager.default.createDirectory(at: outgoing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([5]).write(to: outgoing)
        try Data("{".utf8).write(to: directory.appendingPathComponent("unsent.json"))
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        let cached = directory.appendingPathComponent("Files/\(UUID().uuidString)-\(UUID().uuidString)/content/report.txt")
        try FileManager.default.createDirectory(at: cached.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([6]).write(to: cached)
        await chats.dropOldFiles(over: 0).value
        #expect(!FileManager.default.fileExists(atPath: cached.path))
        #expect(Self.isBackedUp(outgoing) == true)
        #expect(try Data(contentsOf: outgoing) == Data([5]))
    }

    /// Whether the folder a file is kept in goes into the phone's backups.
    private static func isBackedUp(_ file: URL) -> Bool? {
        let folder = URL(fileURLWithPath: file.deletingLastPathComponent().path)
        return (try? folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup).map { !$0 }
    }

    /// A picture's bubble drawn again, as when scrolled back into view, shows the picture before any
    /// task has run, rather than a placeholder.
    @Test func aPictureSeenBeforeShowsAtOnceWhenItsBubbleIsDrawnAgain() async throws {
        let red = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let hub = FakeHub()
        let attachment = await hub.botSends(red, named: "red.png", mediaType: "image/png")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        // As the first time its bubble showed: downloaded and decoded.
        _ = DecodedImages.downsampled(try await chats.file(for: attachment, in: scout), to: 720)

        let renderer = ImageRenderer(content: AttachmentView(chats: chats, thread: .bot(scout), attachment: attachment))
        renderer.scale = 1
        let pixel = try Self.centre(of: try #require(renderer.cgImage))
        #expect(pixel[0] > 200 && pixel[1] < 60 && pixel[2] < 60, "The bubble showed \(pixel), not the picture")
    }

    /// A picture a bot sends shows from the small copy the Hub makes, kept on the phone across launches;
    /// the file itself comes down only when opened.
    @Test func aPictureShowsFromTheHubsPreviewWithoutDownloadingIt() async throws {
        let hub = FakeHub()
        let attachment = await hub.botSends(Data(repeating: 1, count: 50_000), named: "photo.jpg", mediaType: "image/jpeg")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        let preview = try #require(try await chats.preview(of: attachment, in: scout))
        #expect(try Data(contentsOf: preview) == FakeHub.preview)
        #expect(try await chats.preview(of: attachment, in: scout) == preview)
        #expect(await hub.previewFetches == 1)
        #expect(await hub.downloads == 0)
        #expect(chats.downloadedFile(for: attachment, in: scout) == nil)
        #expect(Self.isBackedUp(preview) == false)

        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(relaunched.keptPreview(for: attachment, in: scout) == preview)
    }

    @Test func deletingAQueuedFileKeepsAnotherConversationsPreview() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        chats.retryPauses = []
        let owner = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Owner", provider: "codex"), createdAt: Date())
        let other = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Other", provider: "codex"), createdAt: Date())
        let picked = directory.appendingPathComponent("draft.txt")
        try Data([1]).write(to: picked)
        try await chats.send("Draft", files: [OutgoingFile(url: picked, filename: "draft.txt", mediaType: "text/plain")], to: owner)
        let queued = try #require(chats.messages(of: owner).first)
        let file = try #require(queued.attachments.first)
        let preview = chats.previewURL(for: file, in: other)
        try FileManager.default.createDirectory(at: preview.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([2]).write(to: preview)

        let reopened = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(try Data(contentsOf: try await reopened.file(for: file, in: owner)) == Data([1]))
        #expect(reopened.downloadedFile(for: file, in: other) == nil)
        try reopened.delete(queued, in: owner)
        #expect(reopened.downloadedFile(for: file, in: owner) == nil)
        let stillKept = try #require(reopened.keptPreview(for: file, in: other))
        #expect(try Data(contentsOf: stillKept) == Data([2]))
    }

    @Test func removingOneQueuedMessageKeepsAFileAnotherMessageStillNeeds() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        chats.retryPauses = []
        let room = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Owner", provider: "codex"), createdAt: Date())
        let picked = directory.appendingPathComponent("notes.txt")
        try Data([5]).write(to: picked)
        let file = OutgoingFile(url: picked, filename: "notes.txt", mediaType: "text/plain")
        for text in ["First", "Second"] { try await chats.send(text, files: [file], to: room) }
        let messages = chats.messages(of: room)
        let first = try #require(messages.first), second = try #require(messages.last)
        try chats.delete(first, in: room)
        let editing = try chats.takeBack(second, in: room)
        let editedFile = try #require(editing.files.first).url
        defer { try? FileManager.default.removeItem(at: editedFile.deletingLastPathComponent().deletingLastPathComponent()) }
        #expect(try Data(contentsOf: editedFile) == Data([5]))
    }

    @Test func twoChatModelsCanQueueAndRemoveMessagesWithoutLosingEachOthersFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pairing = HubPairing(directory: directory, deviceName: "iPhone")
        let first = HubChats(pairing: pairing), second = HubChats(pairing: pairing)
        let room = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Owner", provider: "codex"), createdAt: Date())
        let picked = directory.appendingPathComponent("notes.txt")
        try Data([7]).write(to: picked)
        let file = OutgoingFile(url: picked, filename: "notes.txt", mediaType: "text/plain")
        _ = try first.queue("First", files: [file], to: room)
        let one = try #require(first.messages(of: room).last)
        _ = try second.queue("Second", files: [file], to: room)
        let two = try #require(second.messages(of: room).last)
        let afterSending = HubChats(pairing: pairing)
        #expect(afterSending.isUnsent(one))
        #expect(afterSending.isUnsent(two))
        #expect(afterSending.messages(of: room) == [one, two])

        try first.delete(one, in: room)
        let afterDeleting = HubChats(pairing: pairing)
        #expect(!afterDeleting.isUnsent(one))
        #expect(afterDeleting.isUnsent(two))
        #expect(afterDeleting.messages(of: room) == [two])
        let attachment = try #require(two.attachments.first)
        let remaining = try #require(afterDeleting.downloadedFile(for: attachment, in: room))
        #expect(try Data(contentsOf: remaining) == Data([7]))
    }

    @Test func deletingFromAnotherWindowDuringUploadPreventsTheMessageFromBeingSent() async throws {
        let hub = FakeHub()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (sender, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        let room = await hub.bot
        let file = directory.appendingPathComponent("note.txt"), bytes = Data("note".utf8)
        try bytes.write(to: file)
        let id = try sender.queue("Withdraw this", files: [.init(url: file, filename: "note.txt", mediaType: "text/plain")], to: room)
        let message = try #require(sender.messages(of: room).first { $0.id == id })
        let attachment = try #require(message.attachments.first)
        let other = HubChats(pairing: sender.pairing)
        await hub.afterNextUpload {
            try sender.delete(message, in: room)
            #expect(sender.isUnsent(message), "The sending window keeps an active send")
            try other.delete(message, in: room)
            #expect(!other.isUnsent(message))
        }
        await sender.deliver(id)
        #expect(await hub.data(of: attachment.id) == bytes)
        #expect(await hub.bodies(saying: message.body) == 0)
        #expect(!sender.messages(of: room).contains { $0.id == id })
        let reopened = HubChats(pairing: sender.pairing)
        #expect(!reopened.isUnsent(message))
        #expect(!reopened.messages(of: room).contains { $0.id == id })
    }

    @Test func aDeliveryConfirmedInAnotherWindowDuringUploadStaysVisible() async throws {
        let hub = FakeHub()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (sender, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        let room = await hub.bot
        let file = directory.appendingPathComponent("note.txt")
        try Data("note".utf8).write(to: file)
        let id = try sender.queue("Keep this", files: [.init(url: file, filename: "note.txt", mediaType: "text/plain")], to: room)
        let message = try #require(sender.messages(of: room).first { $0.id == id })
        let other = HubChats(pairing: sender.pairing)
        await hub.afterNextUpload {
            let outgoing = LinkOutgoingMessage(conversationID: room.conversationID, id: id, body: message.body,
                                               attachmentIDs: message.attachments.map(\.id))
            guard case .message(let confirmed) = await hub.reply(to: try LinkProtocol.encode(.send(outgoing))) else {
                Issue.record("The test Hub did not accept the message")
                return
            }
            try await other.apply(.messageChanged(confirmed))
        }
        await sender.deliver(id)
        #expect(await hub.acceptedSendRequests == 1)
        for model in [sender, HubChats(pairing: sender.pairing)] {
            let matching = model.messages(of: room).filter { $0.id == id }
            #expect(matching.count == 1)
            #expect(matching.first?.delivered == true)
            #expect(!model.isUnsent(message))
        }
    }

    @Test func retryFromAnOlderChatModelCannotResurrectADeletedMessage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pairing = HubPairing(directory: directory, deviceName: "iPhone")
        let author = HubChats(pairing: pairing)
        let room = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Owner", provider: "codex"), createdAt: Date())
        _ = try author.queue("Cancelled", files: [], to: room)
        let message = try #require(author.messages(of: room).first)
        let other = HubChats(pairing: pairing)
        try other.delete(message, in: room)
        await author.tryAgain(message)
        #expect(!author.isUnsent(message))
        #expect(!HubChats(pairing: pairing).isUnsent(message))
    }

    @Test func aColdStartRestoresUnsentMessagesBeforeTheChatCacheWasSaved() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        let room = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Owner", provider: "codex"), createdAt: Date())
        let task = LinkTaskReference(id: UUID(), botID: room.id, title: "Review")
        _ = try writer.queue("First", files: [], to: room, task: task)
        _ = try writer.queue("Second", files: [], to: room)
        let queued = writer.messages(of: room)
        // A new process has only the files already written. The delayed conversation-cache save hasn't run.
        let cold = directory.appendingPathComponent("cold")
        try FileManager.default.createDirectory(at: cold, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: directory.appendingPathComponent("unsent.json"), to: cold.appendingPathComponent("unsent.json"))
        let reopened = HubChats(pairing: HubPairing(directory: cold, deviceName: "iPhone"))
        #expect(reopened.messages(of: room) == queued)
        #expect(reopened.messages(of: room).filter(reopened.canTryAgain).map(\.body) == ["Second"])
    }

    @Test func anExistingOutboxStillUsesItsCachedMessage() throws {
        struct SavedEntry: Encodable {
            let outgoing: LinkOutgoingMessage
            let attachments: [LinkAttachment]
            let typed: String
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pairing = HubPairing(directory: directory, deviceName: "iPhone")
        let writer = HubChats(pairing: pairing)
        let room = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Owner", provider: "codex"), createdAt: Date())
        let id = try writer.queue("Pending", files: [], to: room)
        let message = try #require(writer.messages(of: room).first)
        let entry = SavedEntry(outgoing: .init(conversationID: room.conversationID, id: id, body: "Pending"),
                               attachments: [], typed: "Pending")
        let journal = directory.appendingPathComponent("unsent.json")
        let bytes = try JSONEncoder().encode([id: entry])
        try bytes.write(to: journal, options: .atomic)
        let reopened = HubChats(pairing: pairing)
        #expect(reopened.messages(of: room) == [message])
        #expect(reopened.canTryAgain(message))
        #expect(try Data(contentsOf: journal) == bytes)
    }

    @Test func aNewSendPreservesAnUnreadableOutboxAndCanRetryAfterItIsRestored() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        let room = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Owner", provider: "codex"), createdAt: Date())
        _ = try chats.queue("First", files: [], to: room)
        let journal = directory.appendingPathComponent("unsent.json")
        let original = try Data(contentsOf: journal)
        let damaged = Data(original.dropLast())
        try damaged.write(to: journal, options: .atomic)
        #expect(throws: (any Error).self) { try chats.queue("Second", files: [], to: room) }
        #expect(try Data(contentsOf: journal) == damaged)
        #expect(chats.messages(of: room).map(\.body) == ["First"])
        try original.write(to: journal, options: .atomic)
        _ = try chats.queue("Second", files: [], to: room)
        let reopened = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(chats.messages(of: room).count == 2)
        #expect(chats.messages(of: room).allSatisfy(reopened.isUnsent))
    }

    @Test func aFailedOutboxDeletionKeepsTheDraftAndItsOnlyFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        chats.retryPauses = []
        let room = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Owner", provider: "codex"), createdAt: Date())
        let picked = directory.appendingPathComponent("notes.txt")
        try Data([1]).write(to: picked)
        try await chats.send("Notes", files: [.init(url: picked, filename: "notes.txt", mediaType: "text/plain")], to: room)
        let message = try #require(chats.messages(of: room).first)
        let attachment = try #require(message.attachments.first)
        let copy = try #require(chats.downloadedFile(for: attachment, in: room))
        let journal = directory.appendingPathComponent("unsent.json")
        let persisted = try Data(contentsOf: journal)
        try FileManager.default.removeItem(at: journal)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try chats.delete(message, in: room) }
        #expect(chats.isUnsent(message))
        #expect(chats.messages(of: room).contains(message))
        #expect(try Data(contentsOf: copy) == Data([1]))
        try FileManager.default.removeItem(at: journal)
        try persisted.write(to: journal)
        try chats.delete(message, in: room)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        let reopened = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(!reopened.isUnsent(message))
    }

    @Test func aMessageWhoseOutboxWriteFailsCanBeQueuedAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = directory.appendingPathComponent("unsent.json")
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        chats.retryPauses = []
        let room = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Owner", provider: "codex"), createdAt: Date())
        let picked = directory.appendingPathComponent("notes.txt")
        try Data([3]).write(to: picked)
        let file = OutgoingFile(url: picked, filename: "notes.txt", mediaType: "text/plain")
        await #expect(throws: (any Error).self) { try await chats.send("Save me", files: [file], to: room) }
        #expect(chats.messages(of: room).isEmpty)
        // The person can correct the file before trying again.
        try Data([4]).write(to: picked)
        try FileManager.default.removeItem(at: journal)
        try await chats.send("Save me", files: [file], to: room)
        let messages = chats.messages(of: room)
        #expect(messages.count == 1)
        let queued = try #require(messages.last)
        let attachment = try #require(queued.attachments.first)
        let reopened = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(reopened.isUnsent(queued))
        #expect(try Data(contentsOf: try await reopened.file(for: attachment, in: room)) == Data([4]))
    }

    @Test func originalFilesBelongToTheirConversationAfterRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        let file = LinkAttachment(id: UUID(), filename: "report.txt", mediaType: "text/plain", byteCount: 1)
        let rooms = ["A", "B"].map { LinkBot(id: UUID(), conversationID: UUID(),
            draft: LinkBotDraft(name: $0, provider: "codex"), createdAt: Date(timeIntervalSince1970: 0)) }
        let unscoped = directory.appendingPathComponent("Files/\(file.id.uuidString)/report.txt")
        try FileManager.default.createDirectory(at: unscoped.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0]).write(to: unscoped)
        for room in rooms {
            #expect(chats.downloadedFile(for: file, in: room) == nil)
            let url = chats.cachedFileURL(for: file, in: room.conversationID)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(room.name.utf8).write(to: url)
        }
        let reopened = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        for room in rooms {
            let url = try await reopened.file(for: file, in: room)
            #expect(url == reopened.downloadedFile(for: file, in: room))
            #expect(try Data(contentsOf: url) == Data(room.name.utf8))
        }
    }

    @Test func sameIDSharedCardsKeepTheirOwnTitlesAndImages() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        let rooms = ["A", "B"].map { LinkBot(id: UUID(), conversationID: UUID(),
            draft: LinkBotDraft(name: $0, provider: "codex"), createdAt: Date(timeIntervalSince1970: 0)) }
        var file = LinkAttachment(id: UUID(), filename: "Card", mediaType: "text/plain", byteCount: 0)
        for room in rooms {
            file.card = LinkCardInfo(title: room.name, image: Data(room.name.utf8))
            let shown = await chats.sharedAttachment(file, in: room)
            #expect(shown.card == file.card)
        }
        let reopened = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        for room in rooms {
            #expect(reopened.keptCard(for: file, in: room) == LinkCardInfo(title: room.name, image: Data(room.name.utf8)))
        }
    }

    @Test func storedThumbnailsBelongToTheirConversationAfterRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        let attachment = LinkAttachment(id: UUID(), filename: "chart.png", mediaType: "image/png", byteCount: 10)
        let rooms = ["First", "Second"].map { LinkBot(id: UUID(), conversationID: UUID(),
            draft: LinkBotDraft(name: $0, provider: "codex"), createdAt: Date(timeIntervalSince1970: 0)) }
        for room in rooms {
            let url = chats.previewURL(for: attachment, in: room)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(room.draft.name.utf8).write(to: url)
        }
        let reopened = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        for room in rooms {
            let url = try #require(try await reopened.preview(of: attachment, in: room))
            #expect(try Data(contentsOf: url) == Data(room.draft.name.utf8))
        }
    }

    /// A bubble drawn again shows the Hub's preview at once, as it does a downloaded picture.
    @Test func aPreviewSeenBeforeShowsAtOnceWhenItsBubbleIsDrawnAgain() async throws {
        let hub = FakeHub()
        let attachment = await hub.botSends(Data(repeating: 1, count: 50_000), named: "photo.jpg", mediaType: "image/jpeg")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        _ = DecodedImages.downsampled(try #require(try await chats.preview(of: attachment, in: scout)), to: 720)

        // As in a conversation, which opens the picture from its preview. Without that the bubble is disabled and pale.
        let renderer = ImageRenderer(content: AttachmentView(chats: chats, thread: .bot(scout), attachment: attachment)
            .environment(\.downloadAttachment) { _ in })
        renderer.scale = 1
        let pixel = try Self.centre(of: try #require(renderer.cgImage))
        #expect(pixel[0] > 200 && pixel[1] < 60 && pixel[2] < 60, "The bubble showed \(pixel), not the preview")
        #expect(await hub.downloads == 0)
    }

    private static func centre(of image: CGImage) throws -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
        return pixel
    }

    /// A shared noodlet's card shows at once after a relaunch, from what this phone kept of it.
    @Test func sharedCardsAreKeptAcrossLaunches() async throws {
        let hub = FakeHub()
        let racer = await hub.botSharesNoodlet("Racer")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let card = try #require(await chats.sharedAttachment(racer, in: scout).card)
        #expect(card.image == Data("racer picture".utf8))

        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(relaunched.keptCard(for: racer, in: scout) == card)
        #expect(await hub.cardFetches == 1)
    }

    @Test func onlyPublicWebLinksGetAPreview() {
        #expect(LinkPreview.firstURL(in: "See https://example.com/page and https://apple.com")?.absoluteString == "https://example.com/page")
        #expect(LinkPreview.firstURL(in: "[docs](https://swift.org/documentation)")?.host() == "swift.org")
        for text in ["http://localhost:8080", "http://192.168.1.4/admin", "http://router/", "http://127.1/", "mailto:a@b.com", "ftp://example.com", "no links"] {
            #expect(LinkPreview.firstURL(in: text) == nil, "\(text)")
        }
    }

    @Test func conversationsAlreadyThereAreNotUnread() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }

        try await chats.reload()

        #expect(!chats.isUnread(try #require(chats.agents.first)))
    }

    /// A phone joining a Hub starts from what the person has read on their other devices: a conversation with a
    /// reply after the Hub's read mark is unread here too, from the first sync.
    @Test func aNewPhoneShowsWhatIsUnreadOnTheOtherDevices() async throws {
        let hub = FakeHub()
        await hub.botSays("Read on the Mac")
        let read = try #require(await hub.messages.last)
        let conversationID = await hub.bot.conversationID
        _ = await hub.reply(to: try LinkProtocol.encode(.markRead(LinkReadMark(conversationID: conversationID, messageID: read.id))))
        await hub.botSays("Not read yet")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }

        try await chats.reload()

        #expect(chats.isUnread(try #require(chats.agents.first)))
    }

    /// The line under a name is what was last said; the Hub's own notices are left out, as on the Mac.
    @Test func theLatestMessageSkipsTheHubsOwnNotices() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        await hub.botSays("The report is ready")
        await hub.notice("Back on Claude Code")
        try await chats.reload()
        let scout = HubThread.bot(try #require(chats.agents.first))

        for detail in ConversationRowDetail.allCases {
            #expect(chats.line(for: scout, showing: detail) == "The report is ready", "\(detail)")
        }
    }

    @Test func compactConversationLinesSimplifyMarkdownWithoutChangingMessages() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let body = "**Done:** the test script for [Noodle](https://usenoodle.app) is `ready`."
        await hub.botSays(body)
        try await chats.reload()
        let thread = HubThread.bot(try #require(chats.agents.first))
        for detail in ConversationRowDetail.allCases {
            #expect(chats.line(for: thread, showing: detail) == "Done: the test script for Noodle is ready.")
        }
        #expect(chats.latestMessage(of: thread)?.body == body)
    }

    /// A call needs the bot running now, unlike a message it can pick up later: not stopped, starting or failed,
    /// not paused, and its Hub in reach.
    @Test func onlyABotThatIsRunningCanBeCalled() async throws {
        let hub = FakeHub()
        await hub.takesCalls()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        for (phase, callable) in [(LinkBotPhase.ready, true), (.working, true), (.offline, false), (.starting, false), (.failed, false)] {
            try await chats.apply(.botPhase(botID: scout.id, phase: phase))
            #expect(chats.canCallNow(try #require(chats.agent(scout.id))) == callable, "\(phase)")
        }
    }

    /// A pinned circle's bubble shows the start of an unread reply, or else the bot's status.
    @Test func aPinnedBubbleShowsAnUnreadReplyBeforeTheStatus() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        func note() throws -> PinnedNote? { chats.note(for: .bot(try #require(chats.agents.first))) }
        try await chats.reload()
        #expect(try note() == nil)

        await hub.setStatus("**Reviewing** `PR 42`")
        try await chats.reload()
        #expect(try note() == .status("Reviewing PR 42"))

        await hub.botSays("**Done,**\n  [all green](https://example.com)")
        try await chats.reload()
        #expect(try note() == .unread("Done, all green"))

        chats.markRead(try #require(chats.agents.first))
        #expect(try note() == .status("Reviewing PR 42"))
    }

    @Test func aReplyIsUnreadUntilTheConversationIsOpened() async throws {
        let hub = FakeHub()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        await hub.botSays("Done")
        try await chats.reload()
        #expect(chats.isUnread(scout))
        #expect(HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone")).isUnread(scout))

        chats.markRead(scout)

        #expect(!chats.isUnread(scout))
        #expect(!HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone")).isUnread(scout))
    }

    @Test func aLaterReplyIsUnreadAgain() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        chats.markRead(scout)

        await hub.botSays("Hello again")
        try await chats.reload()

        #expect(chats.isUnread(scout))
    }

    /// Reading here tells the Hub, so the person's other devices show it read.
    @Test func readingHereIsKeptOnTheHub() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        await hub.botSays("Done")
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        chats.markRead(scout)

        let latest = try #require(await hub.messages.last?.createdAt)
        for _ in 0..<50 where await hub.bot.readUpTo != latest { try await Task.sleep(for: .milliseconds(100)) }
        #expect(await hub.bot.readUpTo == latest)
    }

    /// A conversation read on another device is read here too, whether heard at once or on the next sync.
    @Test func aConversationReadElsewhereIsReadHere() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        await hub.botSays("Done")
        try await chats.reload()
        #expect(chats.isUnread(scout))
        try await chats.apply(.readChanged(conversationID: scout.conversationID, upTo: try #require(chats.messages(of: scout).last?.createdAt)))
        #expect(!chats.isUnread(scout))

        await hub.botSays("Anything else?")
        try await chats.reload()
        #expect(chats.isUnread(scout))
        let latest = try #require(await hub.messages.last)
        _ = await hub.reply(to: try LinkProtocol.encode(.markRead(LinkReadMark(conversationID: scout.conversationID, messageID: latest.id))))
        try await chats.reload()
        #expect(!chats.isUnread(scout))
    }

    /// Each Hub gets its own topic, the same every time, once the phone listens on it; turned off, both stop.
    @Test func eachHubHearsWhereToLeaveWordOfUnreadReplies() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let subscriptions = RecordedSubscriptions()
        let notifications = HubNotifications(subscriptions: subscriptions, defaults: UserDefaults(suiteName: UUID().uuidString)!)

        await notifications.register([chats.pairing], allowed: true)
        let topic = PushTopic.topic(for: chats.pairing)
        #expect(await subscriptions.topics == [topic])
        #expect(await hub.pushTopics == [topic])
        #expect(PushTopic.topic(for: HubPairing(directory: chats.pairing.directory, deviceName: "iPhone")) == topic)
        #expect(PushTopic.topic(for: HubPairing(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString), deviceName: "iPhone")) != topic)

        await notifications.register([chats.pairing], allowed: false)
        #expect(await subscriptions.topics.isEmpty)
        #expect(await hub.pushTopics.last == .some(nil))
    }

    /// A Hub the phone left stops notifying it, though its folder, and the topic in it, are gone.
    @Test func aHubLeftStopsNotifying() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let subscriptions = RecordedSubscriptions()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        await HubNotifications(subscriptions: subscriptions, defaults: defaults).register([chats.pairing], allowed: true)
        #expect(await subscriptions.topics.count == 1)

        try FileManager.default.removeItem(at: chats.pairing.directory)
        await HubNotifications(subscriptions: subscriptions, defaults: defaults).register([], allowed: true)
        #expect(await subscriptions.topics.isEmpty)
    }

    /// Without iCloud nothing could arrive, so the Hub is not asked to leave word.
    @Test func aHubIsGivenNoTopicNobodyListensOn() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let subscriptions = RecordedSubscriptions()
        await subscriptions.fail()

        await HubNotifications(subscriptions: subscriptions, defaults: UserDefaults(suiteName: UUID().uuidString)!)
            .register([chats.pairing], allowed: true)
        #expect(await hub.pushTopics == [nil])
    }

    /// The phone hears of its own topic only, as a notification it can change before showing, one per conversation.
    @Test func theSubscriptionListensOnTheTopic() {
        let subscription = CloudKitSubscriptions.subscription(topic: "abc")
        #expect(subscription.recordType == LinkPush.recordType)
        #expect(subscription.predicate == NSPredicate(format: "%K == %@", LinkPush.topicField, "abc"))
        #expect(subscription.querySubscriptionOptions == [.firesOnRecordCreation, .firesOnRecordUpdate])
        let info = subscription.notificationInfo
        #expect(Set(info?.desiredKeys ?? []) == [LinkPush.topicField, LinkPush.conversationField, LinkPush.unreadField])
        #expect(info?.collapseIDKey == LinkPush.conversationField)
        #expect(info?.shouldSendMutableContent == true)
        #expect(info?.alertBody?.isEmpty == false)
        #expect(CloudKitSubscriptions.subscription(topic: "xyz").subscriptionID != subscription.subscriptionID)
    }

    /// The phone hears in silence when the Hub takes its word back, under a subscription that names the topic.
    @Test func theWithdrawalsSubscriptionListensInSilence() {
        let withdrawals = CloudKitSubscriptions.withdrawals(topic: "abc")
        #expect(withdrawals.recordType == LinkPush.recordType)
        #expect(withdrawals.predicate == NSPredicate(format: "%K == %@", LinkPush.topicField, "abc"))
        #expect(withdrawals.querySubscriptionOptions == [.firesOnRecordDeletion])
        #expect(withdrawals.notificationInfo?.shouldSendContentAvailable == true)
        #expect(withdrawals.notificationInfo?.alertBody == nil)
        #expect(withdrawals.notificationInfo?.soundName == nil)
        #expect(withdrawals.subscriptionID != CloudKitSubscriptions.subscription(topic: "abc").subscriptionID)
        #expect(PushTopic.withdrawal(subscriptionID: withdrawals.subscriptionID, recordName: "name")
            == PushWithdrawal(topic: "abc", recordName: "name"))
        #expect(PushTopic.withdrawal(subscriptionID: CloudKitSubscriptions.subscriptionID("abc"), recordName: "name") == nil)
        #expect(PushTopic.withdrawal(subscriptionID: nil, recordName: "name") == nil)
    }

    /// The icon counts the listed conversations with a reply not read yet, once the live stream is
    /// open; read here, a conversation leaves the count at once.
    @Test func theIconCountsUnreadConversations() async throws {
        let hub = FakeHub()
        let hubs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: hubs.appendingPathComponent(UUID().uuidString))
        defer { server.stop() }
        try await chats.reload()
        let house = await hub.addGroup(named: "House", saying: "Dinner at eight.")
        await hub.botSays("Done")
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        // What this phone kept may miss replies until the Hub is heard.
        #expect(chats.badgedConversations == nil)

        let following = Task { await chats.follow() }
        defer { following.cancel() }
        for _ in 0..<100 where !chats.isConnected { try await Task.sleep(for: .milliseconds(100)) }
        #expect(chats.badgedConversations == [scout.conversationID, house.id])
        AppBadge.publish([chats])
        #expect(AppBadge.unread(in: chats.pairing.directory) == [scout.conversationID, house.id])
        #expect(AppBadge.count(hubs: hubs) == 2)

        chats.markRead(scout)
        #expect(AppBadge.unread(in: chats.pairing.directory) == [house.id])
        #expect(chats.badgedConversations == [house.id])

        try await chats.setArchived(true, .group(house))
        #expect(chats.badgedConversations == [])
    }

    /// A group muted on any device leaves the icon's count, though its row still shows the reply unread.
    @Test func aMutedGroupIsNotCountedOnTheIcon() async throws {
        let hub = FakeHub()
        let hubs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: hubs.appendingPathComponent(UUID().uuidString))
        defer { server.stop() }
        try await chats.reload()
        let house = await hub.addGroup(named: "House", saying: "Dinner at eight.")
        await hub.botSays("Done")
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        for _ in 0..<100 where !chats.isConnected { try await Task.sleep(for: .milliseconds(100)) }
        #expect(chats.badgedConversations == [scout.conversationID, house.id])

        try await chats.apply(.notificationsChanged(conversationID: house.id, notifications: .muted))
        #expect(chats.isMuted(HubThread.group(house)))
        #expect(chats.isUnread(HubThread.group(house)))
        #expect(!chats.countsAsUnread(HubThread.group(house)))
        #expect(chats.badgedConversations == [scout.conversationID])
        // Bots' own conversations always notify.
        try await chats.apply(.notificationsChanged(conversationID: scout.conversationID, notifications: .muted))
        #expect(!chats.isMuted(scout))

        try await chats.apply(.notificationsChanged(conversationID: house.id, notifications: .all))
        #expect(chats.badgedConversations == [scout.conversationID, house.id])
    }

    /// A group in Mentions only, set on its own or for all groups, counts on the icon only once a reply names the user,
    /// though its other replies still show unread. Muted is silent even for a mention.
    @Test func aGroupInMentionsOnlyCountsOnlyItsMentions() async throws {
        let hub = FakeHub()
        let hubs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: hubs.appendingPathComponent(UUID().uuidString))
        defer { server.stop() }
        try await chats.reload()
        let house = await hub.addGroup(named: "House", saying: "Dinner at eight. Petkov cooks.")
        let thread = HubThread.group(house)
        await hub.botSays("Done")
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        for _ in 0..<100 where !chats.isConnected { try await Task.sleep(for: .milliseconds(100)) }
        #expect(chats.badgedConversations == [scout.conversationID, house.id])

        try await chats.apply(.groupNotificationsChanged(notifications: .mentions))
        #expect(chats.groupNotifications == .mentions)
        #expect(chats.notifications(of: thread) == .mentions)
        #expect(chats.notifications(of: scout) == .all)
        #expect(chats.countsAsUnread(thread), "Its replies still show unread")
        #expect(chats.badgedConversations == [scout.conversationID])

        await hub.botSays("petko, the table is set.", in: house.id)
        try await chats.reload()
        #expect(chats.hasUnreadMention(thread))
        #expect(chats.badgedConversations == [scout.conversationID, house.id])

        try await chats.apply(.notificationsChanged(conversationID: house.id, notifications: .muted))
        #expect(chats.badgedConversations == [scout.conversationID], "Muted is silent even for a mention")
        try await chats.apply(.notificationsChanged(conversationID: house.id, notifications: .default))
        #expect(chats.chosenNotifications(of: thread) == nil)
        #expect(chats.badgedConversations == [scout.conversationID, house.id])
        chats.markRead(thread)
        #expect(chats.badgedConversations == [scout.conversationID])
    }

    @Test func aNotificationLeadsToItsConversation() {
        let conversation = UUID()
        let route = PushTopic.route(fields: [LinkPush.topicField: "abc", LinkPush.conversationField: conversation.uuidString])
        #expect(route == NotificationRoute(topic: "abc", conversation: conversation))
        #expect(PushTopic.route(fields: [LinkPush.topicField: "abc"]) == nil)
    }

    /// A notification names the bot and shows its latest reply, fetched from the Hub whose topic it came under.
    @Test func aNotificationShowsTheBotAndItsReply() async throws {
        let hub = FakeHub()
        await hub.botSays("All done.")
        let hubs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: hubs.appendingPathComponent(UUID().uuidString))
        defer { server.stop() }
        let conversation = await hub.bot.conversationID

        let route = NotificationRoute(topic: PushTopic.topic(for: chats.pairing), conversation: conversation)
        let reply = try #require(await ReplyNotification.content(for: route, hubs: hubs))
        #expect((reply.title, reply.body) == ("Scout", "All done."))
        // The bot who said it, so iOS shows its picture and suggests the conversation when sharing.
        #expect(reply.sender?.name == "Scout")
        #expect(reply.target.key == ShareTarget.Key(hub: chats.pairing.directory.lastPathComponent, conversation: conversation))
        #expect(await ReplyNotification.content(for: NotificationRoute(topic: "unknown", conversation: conversation), hubs: hubs) == nil)
    }

    /// A group's notification is the group's, with the bot that wrote last.
    @Test func aGroupsNotificationShowsTheGroupAndWhoReplied() async throws {
        let hub = FakeHub()
        let house = await hub.addGroup(named: "House", saying: "Lunch is ready")
        let hubs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: hubs.appendingPathComponent(UUID().uuidString))
        defer { server.stop() }

        let route = NotificationRoute(topic: PushTopic.topic(for: chats.pairing), conversation: house.id)
        let reply = try #require(await ReplyNotification.content(for: route, hubs: hubs))
        #expect((reply.title, reply.body) == ("House", "Scout: Lunch is ready"))
        #expect(reply.sender?.name == "Scout")
        #expect(reply.target.isGroup)
    }

    /// Tables stay in the conversation; the notification and the pinned bubble show the text around them.
    @Test func notificationsAndPinnedBubblesLeaveTablesOut() async throws {
        let hub = FakeHub()
        let hubs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: hubs.appendingPathComponent(UUID().uuidString))
        defer { server.stop() }
        try await chats.reload()
        await hub.botSays("Numbers:\n\n| Day | Messages |\n|---|---|\n| Sep 1 | 4 |\n\nAll quiet.")
        let conversation = await hub.bot.conversationID
        let route = NotificationRoute(topic: PushTopic.topic(for: chats.pairing), conversation: conversation)
        // Notifications take plain text only, one line per paragraph.
        #expect(await ReplyNotification.content(for: route, hubs: hubs)?.body == "Numbers:\nAll quiet.")
        try await chats.reload()
        #expect(chats.note(for: .bot(try #require(chats.agents.first))) == .unread("Numbers: All quiet."))

        await hub.botSays("| A |\n|---|\n| 1 |")
        #expect(await ReplyNotification.content(for: route, hubs: hubs)?.body == "Sent a table")
    }

    @Test func unsentTextIsKeptPerConversation() async throws {
        let hub = FakeHub()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        chats.setDraft("Half a thought", for: scout)

        #expect(HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone")).draft(for: scout) == "Half a thought")
        chats.setDraft("", for: scout)
        #expect(HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone")).draft(for: scout) == "")
    }

    @Test func longMessagesFoldAtTheMacsLimits() {
        #expect(!MessageFolding.isLong("A short reply."))
        #expect(!MessageFolding.isLong(Array(repeating: "line", count: 12).joined(separator: "\n")))
        #expect(MessageFolding.isLong(Array(repeating: "line", count: 13).joined(separator: "\n")))
        #expect(MessageFolding.isLong(String(repeating: "a", count: 1201)))
    }

    @Test func liveReactionDuringComparisonStillRepairsAnOfflineChange() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let bot = await hub.bot
        let seed = LinkReactionCursor(sequence: 0, changeID: nil)
        let newer = LinkMessage(id: UUID(), conversationID: bot.conversationID, author: .bot(bot.id), body: "Later",
                                createdAt: Date(timeIntervalSince1970: 20), delivered: true)
        await hub.appendForComparison(newer)
        await hub.setReactions([], at: seed)
        try await chats.reload()
        let offline = LinkReaction(author: .you, emoji: "👍")
        let live = LinkReaction(author: .you, emoji: "🎉")
        await hub.setReactions([offline], at: .init(sequence: 1, changeID: UUID()))
        await hub.afterNextComparison {
            var changed = newer
            changed.reactions = [live]
            await hub.setReactions([live], at: .init(sequence: 2, changeID: UUID()), index: 1)
            try await chats.apply(.messageChanged(changed))
        }
        try await chats.reload()
        #expect(chats.messages(of: bot).map(\.reactions) == [[offline], [live]])
        let query = LinkReactionSync(conversationID: bot.conversationID, after: seed)
        #expect(await hub.comparisons == [query, query])
    }

    @Test func reopeningKeepsTheAppliedReactionPositionWithItsMessages() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        let first = LinkReactionCursor(sequence: 1, changeID: UUID())
        await hub.setReactions([.init(author: .you, emoji: "👍")], at: first)
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        chats.flushCache()
        let reopened = HubChats(pairing: chats.pairing)
        #expect(reopened.messages(of: scout).first?.reactions.count == 1)
        await hub.setReactions([], at: .init(sequence: 2, changeID: UUID()))
        try await reopened.reload()
        #expect(reopened.messages(of: scout).first?.reactions == [])
        reopened.flushCache()
        try await HubChats(pairing: chats.pairing).reload()
        #expect(await hub.comparisons == [.init(conversationID: scout.conversationID, after: first)])
    }

    @Test func myReactionReachesTheHubAndComesBack() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let hello = try #require(chats.messages(of: scout).first)

        try await chats.toggleReaction("👍", on: hello, in: scout)
        #expect(chats.messages(of: scout).first?.reactions == [LinkReaction(author: .you, emoji: "👍")])

        try await chats.toggleReaction("👍", on: try #require(chats.messages(of: scout).first), in: scout)
        #expect(chats.messages(of: scout).first?.reactions == [])
    }

    @Test func sameEmojiOnRepeatedQuestionsSurvivesTargetedRemoval() async throws {
        let hub = FakeHub()
        await hub.botSays("Ready?\n\nReady?")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let first = ReactionPart(text: "Ready?"), second = ReactionPart(text: "Ready?", occurrence: 2)
        for part in [first, second, first] {
            let latest = try #require(chats.messages(of: scout).last)
            try await chats.toggleReaction("👍", on: latest, in: scout, part: part)
        }
        #expect(chats.messages(of: scout).last?.reactions == [LinkReaction(author: .you, emoji: "👍", part: second)])
    }

    @Test func pushedChangesUpdateMessagesAndStatus() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        var hello = try #require(chats.messages(of: scout).first)
        hello.reactions = [LinkReaction(author: .bot(scout.id), emoji: "🎉")]

        try await chats.apply(.messageChanged(hello))
        try await chats.apply(.botPhase(botID: scout.id, phase: .working))

        #expect(chats.messages(of: scout).first?.reactions == hello.reactions)
        #expect(chats.agent(scout.id)?.phase == .working)
    }

    /// Coming back to the app syncs everything again; when nothing changed on the Hub, nothing on screen is drawn again.
    @Test func aSyncThatBringsNothingNewRedrawsNothing() async throws {
        let hub = FakeHub()
        let crew = await hub.addGroup(named: "Crew", saying: "Morning")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        let redrawn = try await redraws {
            _ = chats.messages(of: scout)
            _ = chats.messages(of: crew)
            _ = chats.listedThreads
            _ = chats.hasEarlier(scout)
            _ = chats.phase(of: scout)
        } after: {
            try await chats.reload()
        }
        #expect(!redrawn)
    }

    /// As on the Mac, an open conversation is drawn again for its own messages and its own bot or group alone.
    @Test func aChangeInOneConversationDoesNotRedrawAnother() async throws {
        let hub = FakeHub()
        let crew = await hub.addGroup(named: "Crew", saying: "Morning")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        await hub.botSays("Anything else?")
        let redrawn = try await redraws {
            _ = chats.messages(of: crew)
            _ = chats.thread(crew.id)
        } after: {
            try await chats.apply(.conversationChanged(conversationID: scout.conversationID, count: 3))
            try await chats.apply(.botPhase(botID: scout.id, phase: .working))
        }
        #expect(!redrawn)
        #expect(chats.messages(of: scout).last?.body == "Anything else?")
        #expect(chats.agent(scout.id)?.phase == .working)

        // Its own still are.
        await hub.botSays("Crew, report", in: crew.id)
        #expect(try await redraws { _ = chats.messages(of: crew) } after: {
            try await chats.apply(.conversationChanged(conversationID: crew.id, count: 2))
        })
    }

    @Test func libraryDoesNotWaitForTwoHundredConversationsOrRefetchForPlay() async throws {
        let hub = FakeHub(), bot = await hub.bot
        for index in 1..<200 { _ = await hub.addGroup(named: "Group \(index)", saying: "Hello") }
        let id = await hub.keepNoodlet(#"{"title":"Morning","category":"games","controls":{}}"#, by: bot.id)
        await hub.slowPages(.milliseconds(5))
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        #expect(chats.loadingLibrary)
        try await chats.reload()
        let console = Console()
        await console.show([chats])
        await chats.ensureLibrary()
        let requests = await hub.pagesWhenListed
        #expect(requests.count == 1 && (requests.first ?? 200) < 200)
        #expect(await hub.pageRequests == 200)
        #expect(console.selected?.id == .own(.noodlet(id)))
        #expect(!chats.loadingLibrary)
    }

    /// Everything syncs again as the app comes back: the conversation on screen first, then the rest a few at a time
    /// rather than one after another.
    @Test func aSyncLoadsTheConversationOnScreenFirstAndTheRestTogether() async throws {
        let hub = FakeHub()
        var crews: [LinkGroup] = []
        for index in 0..<8 { crews.append(await hub.addGroup(named: "Crew \(index)", saying: "Morning")) }
        let scout = await hub.bot
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        for crew in crews { await hub.botSays("Report", in: crew.id) }

        chats.shownConversation = crews[5].id
        await hub.slowPages(.milliseconds(100))
        try await chats.reload()

        let order = await hub.pageOrder
        #expect(order.first == crews[5].id)
        #expect(Set(order) == Set(crews.map(\.id) + [scout.conversationID]))
        #expect(await hub.mostPagesInFlight > 1)
        #expect(await hub.mostPagesInFlight <= HubChats.loadingWidth)
        for crew in crews { #expect(chats.messages(of: crew).map(\.body) == ["Morning", "Report"]) }
        #expect(chats.error == nil)
    }

    /// An admin's Users screen follows the Hub's users, as the Hub pushes that they changed.
    @Test func theHubSayingUsersChangedIsCounted() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        #expect(chats.usersChanges == 0)
        try await chats.apply(.usersChanged)
        try await chats.apply(.usersChanged)
        #expect(chats.usersChanges == 2)
    }

    @Test func aVoiceMessageTravelsWithItsTranscript() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        try Data([1, 2, 3]).write(to: audio)
        let voice = LinkVoice(transcript: "Book a table", duration: 2, waveform: [0.2, 0.8], localeIdentifier: "en_GB")

        await chats.deliver(try chats.queueVoice(audio, voice: voice, to: scout))

        let sent = try #require(chats.messages(of: scout).first { $0.attachments.first?.voice != nil })
        #expect(sent.body == "Voice message")
        #expect(sent.attachments.first?.voice == voice)
        #expect(sent.attachments.first?.mediaType == "audio/x-caf")
    }

    /// A recording sent from this phone shows at once, from the queue, and moves to the downloaded files
    /// once the Hub has it. Its bubble finds it there to play it, rather than where it was when it showed.
    @Test func aVoiceMessageSentFromThisPhoneStillPlaysOnceTheHubHasIt() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        try Data([1, 2, 3]).write(to: audio)
        let voice = LinkVoice(transcript: "Book a table", duration: 2, waveform: [0.2, 0.8], localeIdentifier: "en_GB")
        let file = OutgoingFile(url: audio, filename: "Voice message.caf", mediaType: "audio/x-caf", voice: voice)
        let id = try chats.queue("", files: [file], to: scout)
        let attachment = try #require(chats.messages(of: scout).first { $0.id == id }?.attachments.first)
        let recording = VoiceRecordingFile { try await chats.file(for: attachment, in: scout) }
        await recording.load()
        let queued = try #require(recording.url)

        await chats.deliver(id)

        #expect(!FileManager.default.fileExists(atPath: queued.path), "The queue's copy moved to the downloaded files")
        let played = try await recording.current()
        #expect(played != queued)
        #expect(try Data(contentsOf: played) == Data([1, 2, 3]))
        #expect(await hub.downloads == 0)
    }

    @Test func typingAtOffersBotsByNameAsOnTheMac() {
        let scout = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Scout", provider: "codex"), createdAt: Date())
        let atlas = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Atlas", provider: "codex"), createdAt: Date())
        let sam = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Sam", provider: "codex"), createdAt: Date())

        let text = "Ask @s"
        let request = try? #require(MentionCompletion.request(in: text, caret: text.utf16.count))
        #expect(request?.query == "s")
        // This conversation's bot first, then by name.
        #expect(request?.matches([atlas, sam, scout], preferred: scout.id).map(\.draft.name) == ["Scout", "Atlas", "Sam"])
        #expect(request?.replacing(with: "Scout", in: text) == "Ask Scout ")

        #expect(MentionCompletion.request(in: "mail@home", caret: 9) == nil)
        #expect(MentionCompletion.request(in: "Hi", caret: 2) == nil)
    }

    /// Backgrounds are the Hub's: the phone shows what is there, fetching a small copy once, and
    /// what it sets goes to the Hub for every device.
    @Test func backgroundsAreKeptOnTheHub() async throws {
        let hub = FakeHub()
        let movie = Data("a small movie".utf8)
        await hub.setBackground(LinkBackground(media: "\(UUID()).mov", mediaKind: "video"), compact: movie)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        #expect(chats.background(for: scout).mediaKind == .video)
        let video = try #require(chats.backgroundImageURL(for: scout))
        #expect(video.pathExtension == "mp4")
        #expect(try Data(contentsOf: video) == movie)
        try await chats.reload()
        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(relaunched.backgroundImageURL(for: scout) == video)
        #expect(await hub.backgroundFetches == 1)

        try await chats.setBackground(ConversationBackground(preset: .ocean), for: scout)
        #expect(await hub.bot.background == LinkBackground(preset: "ocean"))
        #expect(chats.background(for: scout).preset == .ocean)
        #expect(chats.backgroundImageURL(for: scout) == nil)
        #expect(!FileManager.default.fileExists(atPath: video.path))

        let photo = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }.pngData()!
        try await chats.setBackground(photo: photo, for: scout)
        let image = try #require(chats.backgroundImageURL(for: scout))
        #expect(chats.background(for: scout).mediaKind == .image)
        #expect(UIImage(contentsOfFile: image.path) != nil)
        #expect(await hub.backgroundUpload == (try Data(contentsOf: image)))
        #expect(await hub.backgroundFetches == 1)

        // Another device takes it away.
        await hub.setBackground(LinkBackground())
        try await chats.apply(.backgroundChanged(conversationID: scout.conversationID, background: LinkBackground()))
        #expect(chats.background(for: scout).isDefault)
        #expect(!FileManager.default.fileExists(atPath: image.path))
    }

    /// Use as Background's Choose Conversations…: a picture a bot sent becomes the background of each conversation
    /// chosen, on the Hub for every device, as if set in each one's Background settings. Its own keeps its own.
    @Test func aPictureBecomesTheBackgroundOfEachConversationChosen() async throws {
        let hub = FakeHub()
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }.pngData()!
        let picture = await hub.botSends(photo, named: "sunset.png", mediaType: "image/png")
        _ = await hub.addGroup(named: "Crew", saying: "Morning")
        _ = await hub.addGroup(named: "House", saying: "Hi all")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        #expect(chats.groups.count == 2)

        try await chats.useAsBackground(picture, in: .bot(scout), for: chats.groups.map { (chats, HubThread.group($0)) })

        for group in chats.groups {
            #expect(chats.background(for: group).mediaKind == .image)
            let image = try #require(chats.backgroundImageURL(for: group))
            #expect(UIImage(contentsOfFile: image.path) != nil)
        }
        let onHub = await hub.groups
        #expect(onHub.allSatisfy { $0.background?.mediaKind == "image" && $0.background?.media != nil })
        #expect(Set(onHub.compactMap { $0.background?.media }).count == 2)
        #expect(chats.background(for: scout).isDefault)
        #expect(await hub.bot.background == nil)
    }

    /// Groups made on another device are listed with the bots, with what was said in them.
    @Test func groupsListWithTheirConversations() async throws {
        let hub = FakeHub()
        let group = await hub.addGroup(named: "Crew", saying: "Morning")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }

        try await chats.reload()

        #expect(chats.groups.map(\.draft.name) == ["Crew"])
        #expect(chats.sortedThreads.map(\.id) == [group.id, await hub.bot.id])
        #expect(chats.latestMessage(of: group)?.body == "Morning")
        #expect(chats.members(of: group).map(\.draft.name) == ["Scout"])
    }

    @Test func groupArchiveChoicesSendOnlyChanges() {
        var choice = GroupArchiveChoice()
        #expect(choice.schedule == nil)
        choice.kind = .day
        #expect(choice.schedule == .oneDay)
        choice.kind = .week
        #expect(choice.schedule == .oneWeek)
        let deadline = Date(timeIntervalSince1970: 2_000_000_000)
        choice = GroupArchiveChoice(deadline)
        #expect(choice.schedule == nil)
        choice.date.addTimeInterval(60)
        #expect(choice.schedule == .at(deadline.addingTimeInterval(60)))
        choice.kind = .never
        #expect(choice.schedule == .never)
    }

    @Test func onlyTheCurrentWarningCanExtendAGroup() async throws {
        let hub = FakeHub()
        let group = await hub.addGroup(named: "Crew", saying: "Morning")
        // Even if the phone thinks the date passed, only the Hub knows whether the group is done.
        let deadline = Date(timeIntervalSince1970: 1_000_000)
        let old = await hub.warnAboutArchive(of: group.id, at: deadline)
        let current = await hub.warnAboutArchive(of: group.id, at: deadline)
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        #expect(chats.canScheduleArchive(nil))
        #expect(chats.archiveReminder(old) == nil)
        #expect(chats.archiveReminder(current)?.archiveAt == deadline)
        try await chats.keepLonger(old, schedule: .never)
        try await chats.keepLonger(current, schedule: .oneWeek)
        try await chats.keepLonger(current, schedule: .oneDay)
        #expect(await hub.archiveCommands == [.oneWeek])
        #expect(chats.archiveReminder(current) == nil)
        #expect(chats.thread(group.id)?.group?.archiveAt == Date(timeIntervalSince1970: 4_000_000_000))
    }

    @Test func keepLongerUsesTheHubsCurrentMembersAndWarning() async throws {
        let hub = FakeHub()
        let group = await hub.addGroup(named: "Crew", saying: "Morning")
        let deadline = Date(timeIntervalSince1970: 2_000_000_000)
        let first = await hub.warnAboutArchive(of: group.id, at: deadline)
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()

        let replacement = await hub.warnAboutArchive(of: group.id, at: deadline)
        #expect(chats.archiveReminder(first) != nil)
        await #expect(throws: LinkError.self) { try await chats.keepLonger(first, schedule: .never) }
        #expect(await hub.archiveCommands.isEmpty)
        #expect(chats.archiveReminder(replacement) != nil)

        var edited = group.draft
        edited.name = "Night Crew"
        edited.botIDs.append(UUID())
        edited.leadID = edited.botIDs.last
        await hub.editGroup(group.id, draft: edited)
        try await chats.keepLonger(replacement, schedule: .oneDay)
        #expect(await hub.archiveCommands == [.oneDay])
        #expect(await hub.groups.first?.draft == edited)
        #expect(chats.thread(group.id)?.group?.draft == edited)
    }

    @Test func returningFromAMemberRestoresTheUnsavedArchiveChoice() throws {
        let deadline = Date(timeIntervalSince1970: 2_000_000_000)
        let link = ChatLink(hub: "Home", thread: UUID())
        let choices: [LinkGroupArchiveSchedule] = [.oneDay, .oneWeek, .never, .at(deadline.addingTimeInterval(600))]
        for choice in choices {
            let pending = LinkGroupDraft(name: "Crew", botIDs: [UUID()], archiveSchedule: choice)
            let source = ProfileSource.members(link, pending)
            guard case .members(_, let draft) = source else { Issue.record("Expected a group draft"); return }
            let restored = GroupArchiveChoice(deadline, restoring: try #require(draft).archiveSchedule)
            #expect(restored.schedule == choice)
        }
    }

    @Test func olderHubsDoNotOfferGroupSchedules() async throws {
        let hub = FakeHub()
        let group = await hub.addGroup(named: "Crew", saying: "Morning")
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        #expect(!chats.canScheduleArchive(nil))
        #expect(!chats.canScheduleArchive(group))
        var draft = group.draft
        draft.archiveSchedule = .oneDay
        await #expect(throws: LinkError.self) { try await chats.createGroup(draft) }
        #expect(await hub.groups.count == 1)
    }

    /// A group made, renamed and deleted from the phone reaches the Hub, and leaves no pin or saved copy behind.
    @Test func aGroupIsMadeEditedAndDeletedOnTheHub() async throws {
        let hub = FakeHub()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let scout = await hub.bot

        var group = try await chats.createGroup(LinkGroupDraft(name: "Crew", botIDs: [scout.id]))
        #expect(await hub.groups.map(\.draft.name) == ["Crew"])
        group.draft.name = "Night Crew"
        try await chats.updateGroup(group)
        #expect(chats.groups.map(\.draft.name) == ["Night Crew"])
        #expect(HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone")).groups.map(\.draft.name) == ["Night Crew"])
        try chats.togglePin(group)

        try await chats.deleteGroup(group)

        #expect(chats.groups.isEmpty)
        #expect(await hub.groups.isEmpty)
        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"), spaceList: spaces(in: directory))
        #expect(relaunched.groups.isEmpty)
        #expect(!relaunched.isPinned(group))
    }

    /// A group made on another device shows once the Hub says groups changed.
    @Test func aGroupMadeElsewhereShowsWhenTheHubSaysSo() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let group = await hub.addGroup(named: "Crew", saying: "Morning")

        try await chats.apply(.groupsChanged)

        #expect(chats.groups.map(\.id) == [group.id])
        #expect(chats.latestMessage(of: group)?.body == "Morning")
    }

    /// In a group, a bot's name heads each run of its messages, as in Messages.
    @Test func groupMessagesNameTheirBotAtTheStartOfEachRun() {
        let (scout, atlas, conversation) = (UUID(), UUID(), UUID())
        let messages = [(LinkMessage.Author.bot(scout), 1), (.bot(scout), 2), (.you, 3), (.bot(scout), 4), (.bot(atlas), 5), (.system, 6)]
            .map { LinkMessage(id: UUID(), conversationID: conversation, author: $0.0, body: "\($0.1)",
                               createdAt: Date(timeIntervalSince1970: TimeInterval($0.1)), delivered: true) }
        let names = [scout: "Scout", atlas: "Atlas"]

        let labels = HubChats.authorLabels(in: messages) { names[$0] }

        #expect(messages.compactMap { labels[$0.id] } == ["Scout", "Scout", "Atlas"])
        #expect(labels[messages[1].id] == nil)
    }

    /// In a group, a bot's picture sits beside the last of each run of its messages, as in Messages.
    @Test func groupMessagesShowTheirBotAtTheEndOfEachRun() {
        let (scout, atlas, conversation) = (UUID(), UUID(), UUID())
        let messages = [(LinkMessage.Author.bot(scout), 1), (.bot(scout), 2), (.you, 3), (.bot(scout), 4), (.bot(atlas), 5), (.system, 6)]
            .map { LinkMessage(id: UUID(), conversationID: conversation, author: $0.0, body: "\($0.1)",
                               createdAt: Date(timeIntervalSince1970: TimeInterval($0.1)), delivered: true) }

        let avatars = HubChats.authorAvatars(in: messages)

        #expect(messages.compactMap { avatars[$0.id] } == [scout, scout, atlas])
        #expect(avatars[messages[0].id] == nil)
        #expect(avatars[messages[1].id] == scout)
    }

    /// A group keeps a bot's messages after the bot leaves the Hub, deleted or moved to another. They had no name over
    /// them and no picture beside them, and their preview named the group as their author.
    @Test func aBotNoLongerOnTheHubShowsAsADeletedBot() {
        let (scout, gone, conversation) = (UUID(), UUID(), UUID())
        let messages = [LinkMessage.Author.bot(scout), .bot(gone), .bot(gone)].enumerated()
            .map { LinkMessage(id: UUID(), conversationID: conversation, author: $0.element, body: "\($0.offset)",
                               createdAt: Date(timeIntervalSince1970: TimeInterval($0.offset)), delivered: true) }
        let bot = LinkBot(id: scout, conversationID: UUID(), draft: LinkBotDraft(name: "Scout", provider: "claude"), createdAt: Date())
        let bots = [scout: bot]

        let labels = HubChats.authorLabels(in: messages) { bots[$0]?.draft.name }
        #expect(messages.compactMap { labels[$0.id] } == ["Scout", "Deleted bot"])

        #expect(HubChats.authorAvatar(scout, bot: { bots[$0] }) == .bot(bot))
        #expect(HubChats.authorAvatar(gone, bot: { bots[$0] }) == .departed)
        #expect(HubChats.authorAvatar(nil, bot: { bots[$0] }) == nil)
    }

    @Test func aProfileOnlyShowsThisHubsCurrentGroupsInMessageOrder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bot = LinkBot(id: UUID(), conversationID: UUID(), draft: .init(name: "Scout", provider: "claude"),
                          createdAt: .distantPast, owner: "Ada")
        func group(_ name: String, _ id: UUID) -> LinkGroup {
            LinkGroup(id: UUID(), draft: .init(name: name, botIDs: [id]), createdAt: .distantPast)
        }
        let old = group("Old", bot.id), latest = group("Latest", bot.id), unrelated = group("Other", UUID())
        var archived = group("Archived", bot.id)
        archived.archivedAt = Date()
        let message = LinkMessage(id: UUID(), conversationID: latest.id, author: .bot(bot.id),
                                  body: "Hi", createdAt: Date(), delivered: true)
        let cache = ChatsCache(agents: [bot], groups: [old, archived, unrelated, latest],
                               conversations: [latest.id: [message]], read: [:])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        ChatsCacheFile.at(directory.appendingPathComponent("chats.json")).save(cache)
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPad"))
        #expect(chats.groups(for: bot.id).map(\.id) == [latest.id, old.id])
        #expect(chats.groups(for: UUID()).isEmpty)
        // Both Hubs can use the same bot and group IDs for unrelated records.
        let second = directory.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let separate = LinkGroup(id: latest.id, draft: .init(name: "Private", botIDs: [bot.id]), createdAt: .distantPast)
        let otherCache = ChatsCache(agents: [bot], groups: [separate], conversations: [:], read: [:])
        ChatsCacheFile.at(second.appendingPathComponent("chats.json")).save(otherCache)
        let other = HubChats(pairing: HubPairing(directory: second, deviceName: "iPad"))
        #expect(other.groups(for: bot.id).map(\.name) == ["Private"])
        #expect(chats.groups(for: bot.id).map(\.name) == ["Latest", "Old"])
    }

    @Test func cardArrowsFollowGroupIdentityAndStopAtEitherEnd() {
        let ids = [UUID(), UUID(), UUID(), UUID()]
        #expect(AgentProfile.moved(nil, by: 1, in: ids) == ids.first)
        #expect(AgentProfile.moved(nil, by: -1, in: ids) == ids.last)
        #expect(AgentProfile.moved(ids[2], by: -1, in: ids) == ids[1])
        #expect(AgentProfile.moved(ids[3], by: 1, in: ids) == ids.last)
        #expect(AgentProfile.moved(ids[2], by: 1, in: []) == nil)
    }

    /// A bot's picture in a group offers what the Mac's profile does: reply, its own conversation, a call, editing.
    @Test func groupBotProfileOffersTheMacsActions() {
        let draft = LinkBotDraft(name: "Scout", provider: "claude")
        let own = LinkBot(id: UUID(), conversationID: UUID(), draft: draft, createdAt: Date(), canCall: true)
        let shared = LinkBot(id: UUID(), conversationID: UUID(), draft: draft, createdAt: Date(), owner: "Ada")

        #expect(AgentProfile.actions(for: own, canOpen: true, inCall: false, canCallNow: true) == [.reply, .message, .call, .edit])
        // A bot someone shared is only talked with; one already on a call is not called again.
        #expect(AgentProfile.actions(for: shared, canOpen: true, inCall: false, canCallNow: true) == [.reply, .message])
        #expect(AgentProfile.actions(for: own, canOpen: false, inCall: true, canCallNow: true) == [.reply, .edit])
        // Nor is one that is not running now.
        #expect(AgentProfile.actions(for: own, canOpen: true, inCall: false, canCallNow: false) == [.reply, .message, .edit])
        #expect(AgentProfile.replying(to: "Scout", draft: "what do you think?") == "Scout, what do you think?")
    }

    /// Show Activity is in the profile of the person's own bots alone, on a Hub that shows activity.
    @Test func groupBotProfileOffersActivityForYourOwnBots() {
        let draft = LinkBotDraft(name: "Scout", provider: "claude")
        let own = LinkBot(id: UUID(), conversationID: UUID(), draft: draft, createdAt: Date())
        let shared = LinkBot(id: UUID(), conversationID: UUID(), draft: draft, createdAt: Date(), owner: "Ada")

        #expect(AgentProfile.actions(for: own, canOpen: true, inCall: false, canCallNow: false, showsActivity: true)
            == [.reply, .message, .edit, .activity])
        #expect(AgentProfile.actions(for: own, canOpen: true, inCall: false, canCallNow: false, showsActivity: false)
            == [.reply, .message, .edit])
        #expect(AgentProfile.actions(for: shared, canOpen: true, inCall: false, canCallNow: false, showsActivity: true) == [.reply, .message])
    }

    /// Opening a bot's conversation from a group goes on top of it, or back to it when it is already open beneath.
    @Test func openingAConversationFromAGroupStacksOrGoesBack() {
        let (direct, group) = (ChatLink(hub: "Home", thread: UUID()), ChatLink(hub: "Home", thread: UUID()))

        #expect(ChatLink.path([group], opening: direct) == [group, direct])
        #expect(ChatLink.path([direct, group], opening: direct) == [direct])
    }

    @Test func botPicturesAreShrunkAndStoredAsTheMacStoresThem() throws {
        let big = UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 1200), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }()).image { context in
            UIColor.purple.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
        }.pngData()!

        let stored = try BotPicture.prepare(big)

        let image = try #require(UIImage(data: stored)?.cgImage)
        #expect(max(image.width, image.height) == 512)
        #expect(stored.starts(with: [0xFF, 0xD8]))
    }

    /// A send that fails is tried again by itself while nothing newer has come, and arrives once.
    @Test func aFailedSendIsTriedAgainWhileItIsTheNewest() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = await hub.bot
        chats.retryPauses = [.zero, .zero, .zero]
        await hub.failSends(2)

        try await chats.send("Hi", to: scout)

        let sent = try #require(chats.messages(of: scout).first { $0.body == "Hi" })
        #expect(chats.delivery(of: sent) == "Delivered")
        #expect(await hub.bodies(saying: "Hi") == 1)
    }

    /// When it keeps failing, the message itself says so, rather than an error under the conversation,
    /// and still does after the app is opened again.
    @Test func aSendThatKeepsFailingIsMarkedOnTheMessage() async throws {
        let hub = FakeHub()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (chats, server) = try await paired(to: hub, directory: directory)
        defer { server.stop() }
        try await chats.reload()
        let scout = await hub.bot
        chats.retryPauses = [.zero, .zero]
        await hub.failSends(10)

        try await chats.send("Hi", to: scout)

        let sent = try #require(chats.messages(of: scout).last)
        #expect(sent.body == "Hi")
        #expect(chats.delivery(of: sent) == "Not delivered")
        #expect(chats.unsentReason(of: sent) == "The Hub did not answer in time.")
        let relaunched = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPhone"))
        #expect(relaunched.messages(of: scout).last?.id == sent.id)
        #expect(relaunched.delivery(of: sent) == "Not delivered")
    }

    /// Once the conversation has moved on, a failed message is never sent by itself: out of its place it
    /// may no longer make sense. Still the newest, it goes when the Hub answers again.
    @Test func aFailedMessageIsSentAgainOnlyWhileItIsTheNewest() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = await hub.bot
        chats.retryPauses = [.zero]
        await hub.failSends(10)
        try await chats.send("First", to: scout)
        try await chats.send("Second", to: scout)
        await hub.failSends(0)

        try await chats.reload()

        let messages = chats.messages(of: scout)
        let first = try #require(messages.first { $0.body == "First" })
        let second = try #require(messages.first { $0.body == "Second" })
        #expect(await hub.bodies(saying: "First") == 0)
        #expect(chats.delivery(of: first) == "Not delivered")
        #expect(!chats.canTryAgain(first))
        #expect(await hub.bodies(saying: "Second") == 1)
        #expect(chats.delivery(of: second) == "Delivered")
    }

    /// The Hub may have taken a message whose answer was lost; its copy settles it, with no second one.
    @Test func aMessageTheHubGotDespiteTheFailureIsNotSentTwice() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = await hub.bot
        chats.retryPauses = [.zero]
        await hub.failSends(1, keeping: true)
        try await chats.send("Hi", to: scout)

        try await chats.reload()

        let sent = try #require(chats.messages(of: scout).first { $0.body == "Hi" })
        #expect(chats.delivery(of: sent) == "Delivered")
        #expect(chats.unsentReason(of: sent) == nil)
        #expect(await hub.bodies(saying: "Hi") == 1)
    }

    /// A recording of `pieces` pieces, waiting to be sent.
    private func recording(pieces: Int, to bot: LinkBot, in chats: HubChats) throws -> (id: UUID, attachment: LinkAttachment) {
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        try Data(repeating: 1, count: (pieces - 1) * LinkProtocol.chunkSize + 1).write(to: audio)
        let voice = LinkVoice(transcript: "Book a table", duration: 2, waveform: [0.2, 0.8], localeIdentifier: "en_GB")
        let id = try chats.queueVoice(audio, voice: voice, to: bot)
        return (id, try #require(chats.messages(of: bot).first { $0.id == id }?.attachments.first))
    }

    enum VoiceEnding: CaseIterable { case arrives, arrivesAtTheSecondTry, fails, stopped }

    /// Two texts written while a voice message uploads wait for it and keep their order, however it ends.
    @Test(arguments: VoiceEnding.allCases) func whatIsWrittenDuringAVoiceUploadArrivesInItsOrder(_ ending: VoiceEnding) async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = await hub.bot
        chats.retryPauses = [.zero, .milliseconds(50)]
        let (id, attachment) = try recording(pieces: 3, to: scout, in: chats)
        var texts: [Task<Void, Never>] = []
        await hub.afterNextUpload {
            for text in ["For two", "At eight"] {
                let written = try chats.queue(text, files: [], to: scout)
                texts.append(Task { await chats.deliver(written) })
            }
            switch ending {
            case .arrives: break
            case .arrivesAtTheSecondTry: await hub.failUploads(1)
            case .fails: await hub.failUploads(100)
            case .stopped:
                let upload = try #require(chats.voiceUpload(of: attachment))
                let stop = try #require(upload.stop)
                stop()
            }
        }

        await chats.deliver(id)
        for text in texts { await text.value }

        let arrives = ending == .arrives || ending == .arrivesAtTheSecondTry
        let arrived = await hub.messages.filter { $0.author == .you }.map(\.body)
        #expect(arrived == (arrives ? ["Voice message"] : []) + ["For two", "At eight"])
        let left = chats.messages(of: scout).filter { chats.hasFailed($0) }.map(\.id)
        #expect(left == (arrives ? [] : [id]), "Only a voice message that did not go through is left")
    }

    /// Progress is what the Hub has received, and starting over does not take it back.
    @Test func aVoiceUploadOnlyFillsForward() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = await hub.bot
        chats.retryPauses = [.zero]
        let (id, attachment) = try recording(pieces: 2, to: scout, in: chats)
        #expect(chats.voiceUpload(of: attachment)?.progress == 0)
        await hub.afterNextUpload { await hub.failUploads(1) }

        await chats.deliver(id)

        let failed = try #require(chats.voiceUpload(of: attachment))
        #expect(failed.progress > 0.9 && failed.progress < 1)
        #expect(failed.stop == nil, "Nothing is uploading")
        var during: Double?
        await hub.afterNextUpload { during = chats.voiceUpload(of: attachment)?.progress }
        await chats.tryAgain(try #require(chats.messages(of: scout).first { $0.id == id }))
        #expect(during == failed.progress)
        #expect(await hub.bodies(saying: "Voice message") == 1)
    }

    /// Stopped, it stays as not sent, also when the Hub answers again, until the person tries again; the bot gets it once.
    @Test func aStoppedVoiceUploadWaitsForThePerson() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = await hub.bot
        let (id, attachment) = try recording(pieces: 3, to: scout, in: chats)
        await hub.afterNextUpload {
            let upload = try #require(chats.voiceUpload(of: attachment))
            let stop = try #require(upload.stop)
            stop()
        }

        await chats.deliver(id)

        let stopped = try #require(chats.messages(of: scout).first { $0.id == id })
        #expect(chats.delivery(of: stopped) == "Not delivered")
        #expect(chats.unsentReason(of: stopped) == "You stopped the upload.")
        #expect(chats.voiceUpload(of: attachment)?.stop == nil)
        try await chats.reload()
        #expect(await hub.bodies(saying: "Voice message") == 0)

        await chats.tryAgain(stopped)
        #expect(await hub.bodies(saying: "Voice message") == 1)
        #expect(await hub.bytesKept(of: attachment.id) == attachment.byteCount)
    }

    /// On an iPad, another window still remembers the message as waiting when the upload is stopped.
    @Test func aVoiceUploadStoppedInOneWindowIsNotSentByAnother() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = await hub.bot
        let (id, attachment) = try recording(pieces: 3, to: scout, in: chats)
        let other = HubChats(pairing: chats.pairing)
        await hub.afterNextUpload { chats.voiceUpload(of: attachment)?.stop?() }
        await chats.deliver(id)

        await other.deliver(id)
        try await other.reload()
        #expect(await hub.bodies(saying: "Voice message") == 0)
        let stopped = try #require(other.messages(of: scout).first { $0.id == id })
        #expect(other.unsentReason(of: stopped) == "You stopped the upload.")

        await other.tryAgain(stopped)
        #expect(await hub.bodies(saying: "Voice message") == 1)
    }

    /// Stopped while trying again a message the Hub already took, it is sent.
    @Test func stoppingAVoiceMessageTheHubAlreadyHasLeavesItSent() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = await hub.bot
        chats.retryPauses = [.zero, .zero]
        let (id, attachment) = try recording(pieces: 1, to: scout, in: chats)
        await hub.failSends(1, keeping: true)
        await hub.afterNextUpload {
            await hub.afterNextUpload { chats.voiceUpload(of: attachment)?.stop?() }
        }

        await chats.deliver(id)
        for _ in 0..<100 where chats.voiceUpload(of: attachment) != nil { try await Task.sleep(for: .milliseconds(20)) }

        let sent = try #require(chats.messages(of: scout).first { $0.id == id })
        #expect(chats.delivery(of: sent) == "Delivered")
        #expect(await hub.bodies(saying: "Voice message") == 1)
    }

    /// Edit and Send puts a failed message's text and files back to send anew; Delete drops it.
    @Test func aFailedMessageCanBeTakenBackOrDeleted() async throws {
        let hub = FakeHub()
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = await hub.bot
        chats.retryPauses = [.zero]
        await hub.failSends(10)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("notes".utf8).write(to: file)
        try await chats.send("Look", files: [OutgoingFile(url: file, filename: "notes.txt", mediaType: "text/plain")], to: scout)
        try await chats.send("Hi", to: scout)
        let look = try #require(chats.messages(of: scout).first { $0.body == "Look" })
        let hi = try #require(chats.messages(of: scout).first { $0.body == "Hi" })

        let (text, files) = try chats.takeBack(look, in: scout)
        try chats.delete(hi, in: scout)

        #expect(text == "Look")
        #expect(files.map(\.filename) == ["notes.txt"])
        #expect(try Data(contentsOf: try #require(files.first).url) == Data("notes".utf8))
        #expect(!chats.messages(of: scout).contains { $0.id == look.id || $0.id == hi.id })
    }

    /// A longer message grows the field over the conversation, as in Messages; the conversation keeps
    /// its place and its gap at the end.
    @Test func typingMoreLinesLeavesTheConversationWhereItIs() async throws {
        let hub = FakeHub()
        for index in 1..<40 { await hub.botSays(String(repeating: "Message \(index) says something. ", count: 1 + index % 4)) }
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack { ChatView(chats: chats, threadID: scout.id) })
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))

        let conversation = try #require(Self.view(UIScrollView.self, in: window) { !($0 is UITextView) && $0.contentSize.height > window.bounds.height })
        let field = try #require(Self.view(PastingTextView.self, in: window) { _ in true })
        field.becomeFirstResponder()
        field.insertText("Hello")
        try await Task.sleep(for: .milliseconds(300))
        let (offset, gap, height) = (conversation.contentOffset.y, conversation.adjustedContentInset.bottom, field.bounds.height)

        field.insertText("\n\n\n")
        try await Task.sleep(for: .milliseconds(300))

        #expect(field.bounds.height > height)
        #expect(conversation.adjustedContentInset.bottom == gap)
        #expect(conversation.contentOffset.y == offset)
    }

    /// Sending and dictating bring the keyboard up and down; the conversation stays at its end, with no gap after it.
    @Test func theKeyboardComingAndGoingKeepsTheConversationAtItsEnd() async throws {
        let hub = FakeHub()
        for index in 1..<40 { await hub.botSays(String(repeating: "Message \(index) says something. ", count: 1 + index % 4)) }
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack { ChatView(chats: chats, threadID: scout.id) })
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        let conversation = try #require(Self.view(UIScrollView.self, in: window) { !($0 is UITextView) && $0.contentSize.height > window.bounds.height })
        let field = try #require(Self.view(PastingTextView.self, in: window) { _ in true })
        func pastEnd() -> CGFloat {
            conversation.contentOffset.y - (conversation.contentSize.height + conversation.adjustedContentInset.bottom - conversation.bounds.height)
        }
        var steps: [(String, CGFloat)] = [("opened", pastEnd())]

        field.becomeFirstResponder()
        try await Task.sleep(for: .seconds(1))
        steps.append(("keyboard up", pastEnd()))
        try await chats.send("Hi there", to: scout)
        try await Task.sleep(for: .seconds(1))
        steps.append(("sent", pastEnd()))
        field.resignFirstResponder()
        try await Task.sleep(for: .seconds(1))
        steps.append(("keyboard down", pastEnd()))

        for (step, past) in steps { #expect(abs(past) < 1, "\(step): \(past) points past the end") }
    }

    /// The first message sent after opening a long conversation from the list, with the keyboard up, ends
    /// just above the composer, as later ones do, rather than leaving the screen blank until it is scrolled.
    /// Long replies make the rows the conversation has not laid out yet a poor guess of their height.
    @Test(arguments: [false, true]) func theFirstMessageSentWithTheKeyboardUpEndsAboveTheComposer(longReplies: Bool) async throws {
        let hub = FakeHub()
        // More than a page, so earlier messages wait on the Hub as in a conversation used for a while.
        for index in 1..<120 {
            if longReplies, index.isMultiple(of: 3) {
                let points = (1...(2 + index % 14)).map { "• Point \($0) of reply \(index), which runs long enough to wrap over more than one line." }
                await hub.botSays("Reply \(index):\n\n" + points.joined(separator: "\n"))
            } else {
                await hub.botSays(String(repeating: "Message \(index) says something. ", count: 1 + index % 4))
            }
        }
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let path = OpenChats()
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: ReopenedChat(chats: chats, path: path))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(500))
        path.threads = [scout.id]
        try await Task.sleep(for: .seconds(1))
        let conversation = try #require(Self.view(UIScrollView.self, in: window) { !($0 is UITextView) && $0.contentSize.height > window.bounds.height })
        let field = try #require(Self.view(PastingTextView.self, in: window) { _ in true })
        func pastEnd() -> CGFloat {
            conversation.contentOffset.y - (conversation.contentSize.height + conversation.adjustedContentInset.bottom - conversation.bounds.height)
        }
        func state() -> String {
            "offset \(conversation.contentOffset.y), content \(conversation.contentSize.height), " +
                "inset \(conversation.adjustedContentInset.bottom), height \(conversation.bounds.height), messages \(chats.messages(of: scout).count)"
        }
        var steps: [(String, CGFloat, String)] = [("opened", pastEnd(), state())]

        // The simulator shows no keyboard, so its room is made as a phone's keyboard makes it: the safe
        // area's bottom rises, animated, with the notice the composer moves on.
        field.becomeFirstResponder()
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        UIView.animate(withDuration: 0.35) {
            host.additionalSafeAreaInsets.bottom = 300
            host.view.layoutIfNeeded()
        }
        try await Task.sleep(for: .seconds(1))
        steps.append(("keyboard up", pastEnd(), state()))
        for send in ["first", "second"] {
            try await chats.send("Hi there, the \(send) time", to: scout)
            try await Task.sleep(for: .seconds(1))
            steps.append(("\(send) sent", pastEnd(), state()))
        }

        for (step, past, state) in steps { #expect(abs(past) < 1, "\(step): \(past) points past the end (\(state))") }
    }

    /// A scroll that stops beyond the end leaves nothing above the composer, as a phone showed after the
    /// first message sent with the keyboard up. The conversation goes back to its end by itself rather
    /// than staying blank until it is scrolled by hand.
    @Test func aConversationLeftPastItsEndGoesBackToIt() async throws {
        let hub = FakeHub()
        for index in 1..<40 { await hub.botSays(String(repeating: "Message \(index) says something. ", count: 1 + index % 4)) }
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)

        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack { ChatView(chats: chats, threadID: scout.id) })
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        let conversation = try #require(Self.view(UIScrollView.self, in: window) { !($0 is UITextView) && $0.contentSize.height > window.bounds.height })
        func end() -> CGFloat { conversation.contentSize.height + conversation.adjustedContentInset.bottom - conversation.bounds.height }
        try await chats.send("Hi there", to: scout)
        try await Task.sleep(for: .seconds(1))

        // Set from code, as SwiftUI sets it, a scroll view's offset is not held to its content.
        conversation.setContentOffset(CGPoint(x: conversation.contentOffset.x, y: end() + conversation.bounds.height), animated: false)
        try await Task.sleep(for: .seconds(1))

        #expect(abs(conversation.contentOffset.y - end()) < 1, "\(conversation.contentOffset.y - end()) points past the end")
    }

    /// The message field sits as low as the bots list's search field, and the conversation still ends
    /// 16 points above it.
    @Test func theComposerSitsAsLowAsSearch() async throws {
        let hub = FakeHub()
        for index in 1..<40 { await hub.botSays(String(repeating: "Message \(index) says something. ", count: 1 + index % 4)) }
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)

        let list = UIWindow(windowScene: scene)
        list.rootViewController = UIHostingController(rootView: NavigationStack {
            List { Text("Bot") }.listStyle(.plain).searchable(text: .constant(""), prompt: "Search")
        })
        list.isHidden = false
        try await Task.sleep(for: .seconds(1))
        let search = try #require(Self.view(UISearchTextField.self, in: list) { _ in true })
        let capsule = try #require(sequence(first: search as UIView, next: \.superview).first { $0.bounds.height > search.bounds.height })
        let searchBottom = capsule.convert(capsule.bounds, to: list).maxY
        list.isHidden = true

        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack { ChatView(chats: chats, threadID: scout.id) })
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        let conversation = try #require(Self.view(UIScrollView.self, in: window) { !($0 is UITextView) && $0.contentSize.height > window.bounds.height })
        let field = try #require(Self.view(PastingTextView.self, in: window) { _ in true })
        // The editor includes the padding inside the glass around its text.
        let fieldBottom = field.convert(field.bounds, to: window).maxY
        let end = conversation.convert(conversation.bounds, to: window).maxY - conversation.adjustedContentInset.bottom

        let bottom = window.bounds.maxY - ChatView.composerGap(homeBar: window.safeAreaInsets.bottom)
        #expect(abs(fieldBottom - bottom) < 1, "The field ends at \(fieldBottom), its bottom margin puts it at \(bottom)")
        // In a wide window UIKit puts search in the navigation bar. Only a bottom search field measures the same edge.
        if searchBottom > list.bounds.midY {
            #expect(abs(fieldBottom - searchBottom) < 1, "The field ends at \(fieldBottom), search at \(searchBottom)")
        }
        #expect(abs(fieldBottom - ChatView.controlHeight - end - 16) < 1, "The field ends at \(fieldBottom), the conversation at \(end)")
    }

    /// Left at its end and opened again, a conversation shows its end again.
    @Test func aConversationLeftAtItsEndReopensThere() async throws {
        let hub = FakeHub()
        for index in 1..<30 {
            let points = (1...(2 + index % 14)).map { "• Point \($0) of reply \(index), which runs long enough to wrap over more than one line." }
            await hub.botSays("Reply \(index):\n\n" + points.joined(separator: "\n"))
            await hub.botSays(String(repeating: "Message \(index) says something. ", count: 1 + index % 4))
        }
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)

        let path = OpenChats()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ReopenedChat(chats: chats, path: path))
        window.isHidden = false
        defer { window.isHidden = true }
        func conversation() throws -> UIScrollView {
            try #require(Self.view(UIScrollView.self, in: window) { !($0 is UITextView) && $0.contentSize.height > window.bounds.height })
        }
        func end(of view: UIScrollView) -> CGFloat { view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height }

        path.threads = [scout.id]
        try await Task.sleep(for: .seconds(1))
        // Scrolled up and back down to the end, as a person reading does.
        let opened = try conversation()
        opened.setContentOffset(CGPoint(x: opened.contentOffset.x, y: opened.contentOffset.y - 2000), animated: false)
        try await Task.sleep(for: .milliseconds(300))
        for _ in 0..<5 {
            opened.setContentOffset(CGPoint(x: opened.contentOffset.x, y: end(of: opened)), animated: false)
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(abs(opened.contentOffset.y - end(of: opened)) <= 1)

        path.threads = []
        try await Task.sleep(for: .seconds(1))
        path.threads = [scout.id]
        try await Task.sleep(for: .seconds(1))

        let reopened = try conversation()
        #expect(abs(reopened.contentOffset.y - end(of: reopened)) <= 1)
    }

    /// With the keyboard up, the message field keeps 8 points clear of it, and the conversation still
    /// ends 16 points above the field.
    @Test func theComposerSitsClearOfTheKeyboard() async throws {
        let hub = FakeHub()
        for index in 1..<40 { await hub.botSays(String(repeating: "Message \(index) says something. ", count: 1 + index % 4)) }
        let (chats, server) = try await paired(to: hub)
        defer { server.stop() }
        try await chats.reload()
        let scout = try #require(chats.agents.first)
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)

        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack { ChatView(chats: chats, threadID: scout.id) })
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        let field = try #require(Self.view(PastingTextView.self, in: window) { _ in true })
        // The simulator shows no keyboard, and SwiftUI does not make room for a posted notice of one,
        // so the field is measured from the edge the keyboard would take: the safe area's.
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        try await Task.sleep(for: .milliseconds(500))

        let keyboardTop = window.bounds.maxY - window.safeAreaInsets.bottom
        let conversation = try #require(Self.view(UIScrollView.self, in: window) { !($0 is UITextView) && $0.contentSize.height > window.bounds.height })
        // The editor includes the padding inside the glass around its text.
        let fieldBottom = field.convert(field.bounds, to: window).maxY
        let end = conversation.convert(conversation.bounds, to: window).maxY - conversation.adjustedContentInset.bottom

        #expect(abs(keyboardTop - fieldBottom - 8) < 1)
        #expect(abs(fieldBottom - ChatView.controlHeight - end - 16) < 1)
    }

    private static func view<V: UIView>(_ type: V.Type, in view: UIView, where test: (V) -> Bool) -> V? {
        if let match = view as? V, test(match) { return match }
        for subview in view.subviews { if let match = self.view(type, in: subview, where: test) { return match } }
        return nil
    }
}

@MainActor @Observable final class OpenChats {
    var threads: [UUID] = []
}

/// A list a conversation is opened from and left for, as the bots list does.
private struct ReopenedChat: View {
    let chats: HubChats
    @Bindable var path: OpenChats

    var body: some View {
        NavigationStack(path: $path.threads) {
            List { Text("Bots") }
                .navigationDestination(for: UUID.self) { ChatView(chats: chats, threadID: $0) }
        }
    }
}
