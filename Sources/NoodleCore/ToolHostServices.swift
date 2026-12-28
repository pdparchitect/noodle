// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import BrowserBridge
import ComputerBridge
import Foundation

extension ToolHostServices {
    /// The app's services, backed by its own stores. `assignments` is the same live picture
    /// the broker enforces, so a card can only describe a browser the bot may use.
    /// `approvalsChanged` hears of each call held for the person, or run under one of `grants`, with the bot's ID.
    public static func repository(_ repository: WorkspaceRepository, revoked: @escaping @Sendable (String, String, UUID) -> Void = { _, _, _ in },
                                  approvalsChanged: @escaping @Sendable (UUID) -> Void = { _ in },
                                  grants: AgentApprovalGrants? = nil,
                                  assignments: @escaping @Sendable (UUID) -> ToolAssignments) -> ToolHostServices {
        ToolHostServices(isMember: { agent, conversation in
            (try? repository.participantRoster(for: agent, conversationID: conversation)) != nil
        }, post: { post, agent, conversation in
            _ = try repository.participantRoster(for: agent, conversationID: conversation)
            let attachment: ConversationAttachment
            // A browser or computer the bot shares becomes a link to it, labelled with what the tool captured.
            if post.mediaType == BrowserReference.mediaType {
                let reference = try BrowserReference.decode(post.data)
                guard assignments(agent).assigned(reference.browser.id.uuidString, kind: "browser") != nil,
                      reference.browser.description == nil else { throw ToolProviderError("This browser is not assigned to you.") }
                attachment = try repository.importLinkAttachment(BrowserLink.url(browser: reference.browser.id, tab: reference.tabID),
                                                                 into: conversation, card: LinkCard(reference))
            } else if post.mediaType == ComputerCard.mediaType {
                let reference = try JSONDecoder().decode(ComputerReference.self, from: post.data)
                guard reference.version == 1, assignments(agent).assigned(reference.computer.id.uuidString, kind: "computer") != nil else {
                    throw ToolProviderError("This computer is not assigned to you.")
                }
                attachment = try repository.importLinkAttachment(
                    ComputerLink.url(computer: reference.computer.id, terminal: reference.terminalID, view: reference.view),
                    into: conversation, card: LinkCard(reference))
            } else if post.mediaType == NoodletLink.mediaType {
                // Anyone in the conversation could attach the same link themselves; Noodle Applet decides what it opens.
                guard let url = URL(string: String(decoding: post.data, as: UTF8.self)), let link = NoodletLink.canonical(url) else {
                    throw ToolProviderError("The tool returned an invalid \(AppletFormat.noun) link.")
                }
                attachment = try repository.importLinkAttachment(link, into: conversation)
            } else if post.mediaType.lowercased().hasPrefix("application/vnd.noodle.") {
                // Noodle's own card types carry authority in chat; a tool cannot mint them.
                throw ToolProviderError("Tools cannot post this kind of attachment.")
            } else {
                attachment = try repository.importAttachment(data: post.data, originalFilename: post.filename, into: conversation,
                                                             mediaType: post.mediaType)
            }
            do {
                _ = try repository.sendAgentMessage(agentID: agent, conversationID: conversation,
                                                    body: post.message ?? post.filename, attachmentIDs: [attachment.id])
            } catch { try? repository.removeAttachment(attachment); throw error }
            return attachment.id
        }, revoked: revoked, isPosted: { link, agent, conversation in
            guard (try? repository.participantRoster(for: agent, conversationID: conversation)) != nil,
                  let messages = try? repository.loadMessages(conversationID: conversation),
                  let attachments = try? repository.loadAttachments(conversationID: conversation) else { return false }
            // Sent, not a draft someone has yet to send.
            let sent = Set(messages.flatMap(\.attachments)), wanted = link.absoluteString.lowercased()
            return attachments.contains { sent.contains($0.id) && $0.url?.absoluteString.lowercased() == wanted }
        }, hold: { request in
            let approval = try repository.addApproval(request)
            approvalsChanged(request.agentID)
            return approval
        }, granted: { agent, provider, tool in
            grants?.matching(agent: agent, provider: provider, tool: tool)
        }, finish: { agent, id, succeeded, result in
            _ = try repository.finishApproval(agentID: agent, id: id, succeeded: succeeded, result: result)
            approvalsChanged(agent)
        })
    }
}

extension LinkCard {
    public init(_ reference: BrowserReference) {
        self.init(title: reference.title.isEmpty ? reference.browser.name : reference.title, detail: reference.url,
                  image: reference.previewImage, symbol: reference.browser.symbol, colour: reference.browser.colour,
                  icon: reference.browser.icon, capturedAt: reference.capturedAt)
    }

    public init(_ reference: ComputerReference) {
        self.init(title: reference.computer.name, detail: reference.terminalPreview.isEmpty ? nil : reference.terminalPreview,
                  image: reference.previewImage, symbol: reference.computer.symbol, colour: reference.computer.colour,
                  icon: reference.computer.icon, capturedAt: reference.capturedAt)
    }
}
