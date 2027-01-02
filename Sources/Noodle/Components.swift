// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleCore
import NoodleRuntime
import NoodleRuntimeSettings
import HubLink
import NoodleHubClient
import NoodleWallpaper

struct ConversationAvatar: View {
    let participants: [AgentRecord]
    let isGroup: Bool
    let size: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if isGroup {
            groupAvatar
        } else if let agent = participants.first {
            BotAvatar(agent: agent, size: size)
        } else {
            Image(systemName: "questionmark.circle.fill")
                .resizable()
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }

    private var groupAvatar: some View {
        let members = Array(participants.prefix(3))
        let frames = Self.memberFrames(count: members.count, size: size, scale: displayScale)
        return ZStack(alignment: .topLeading) {
            Circle().fill(.quaternary).frame(width: size, height: size)
            ForEach(Array(zip(members, frames)), id: \.0.id) { agent, frame in
                member(agent, in: frame)
            }
        }
        .frame(width: size, height: size)
        // Dim the assembled picture together so the front portrait still covers the ones behind it.
        .compositingGroup()
    }

    private func member(_ agent: AgentRecord, in frame: CGRect) -> some View {
        BotAvatar(agent: agent, size: frame.width, showsShadow: false)
            // Gray but opaque: the faces overlap, and a group nobody can answer in is dimmed as a whole.
            .grayscale(agent.isSuspended() ? 1 : 0)
            // Thinner on a small picture, where a fixed border would cover much of each face.
            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: max(1, size * 0.04)))
            .offset(x: frame.minX, y: frame.minY)
    }

    /// Where each member picture sits inside the group picture, from its top-left corner.
    /// On whole pixels, or the pictures get resampled and look soft.
    static func memberFrames(count: Int, size: CGFloat, scale: CGFloat) -> [CGRect] {
        let snap = { snapped($0, scale: scale) }
        if count <= 2 {
            // Diagonally across the middle, as large as the circle holds them. One alone takes the first place,
            // off the middle, so the picture reads as a group rather than as that bot's own.
            let side = snap(size * 0.6)
            let centre = (size - side) / 2
            return [CGPoint(x: -0.14, y: -0.14), CGPoint(x: 0.14, y: 0.14)].prefix(count).map {
                CGRect(x: snap(centre + size * $0.x), y: snap(centre + size * $0.y), width: side, height: side)
            }
        }
        let side = snap(size * 0.62)
        let centre = (size - side) / 2
        let offsets = [CGPoint(x: -0.18, y: -0.14), CGPoint(x: 0.18, y: -0.14), CGPoint(x: 0, y: 0.19)]
        return offsets.prefix(count).map {
            CGRect(x: snap(centre + size * $0.x), y: snap(centre + size * $0.y), width: side, height: side)
        }
    }

    private static func snapped(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        (value * scale).rounded() / scale
    }
}

/// One status for a whole conversation: a working bot wins, then a failed one, then any that can answer.
enum ConversationRuntimeStatus: Equatable {
    case working, failed, ready, idle

    init(phases: [AgentRuntimePhase]) {
        if phases.contains(.working) { self = .working }
        else if phases.contains(.failed) { self = .failed }
        else if phases.contains(.ready) { self = .ready }
        else { self = .idle }
    }

    /// Only a bot waiting for Kick marks the picture with a dot; the other states change the picture itself.
    var hasMark: Bool { self == .failed }
}

/// The red dot of a bot that waits for Kick.
struct RuntimeStatusMark: View {
    let status: ConversationRuntimeStatus
    let size: CGFloat

    var body: some View {
        if status == .failed { Circle().fill(.red).frame(width: size, height: size) }
    }
}

extension View {
    /// A ready bot's picture is shown as it is; a working one is circled, and an idle one, stopped or starting, greyed out.
    /// The ring scales with the picture's `size`, sitting just outside its edge.
    func runtimeLook(_ status: ConversationRuntimeStatus, size: CGFloat) -> some View {
        let ringWidth = max(1, size * 0.045)
        return background {
            if status == .idle {
                // Fill the badge behind translucent artwork and the group's tinted backdrop.
                Circle().fill(Color(nsColor: .windowBackgroundColor))
            }
        }
            .grayscale(status == .idle ? 1 : 0)
            .brightness(status == .idle ? -0.15 : 0)
            .overlay {
                if status == .working {
                    WorkingRing(lineWidth: ringWidth).padding(-(ringWidth / 2 + max(1, size * 0.04)))
                }
            }
    }
}

extension NoodleStore {
    func runtimeStatus(for conversation: BotConversation) -> ConversationRuntimeStatus {
        ConversationRuntimeStatus(phases: shownParticipants(for: conversation).map { agent in
            // A bot on a Noodle Hub runs there; here it shows what the Hub last said, while it is reachable.
            if let mirror = hubMirror(forAgent: agent.id) { return mirror.isConnected ? mirror.phase(ofAgent: agent.id) ?? .ready : .offline }
            return runtime.snapshot(for: agent.id).phase
        })
    }

    func runtimeHelp(for conversation: BotConversation) -> String {
        shownParticipants(for: conversation).map { agent in
            if let mirror = hubMirror(forAgent: agent.id) {
                let hub = mirror.pairing.hub?.name ?? "Noodle Hub"
                let working = mirror.isConnected && mirror.phase(ofAgent: agent.id) == .working
                return "\(agent.displayName): " + (working ? "Working on \(hub)" : "Runs on \(hub)") + (mirror.isConnected ? "" : " (not connected)")
            }
            return "\(agent.displayName): \(runtime.snapshot(for: agent.id).detail)"
        }.joined(separator: "\n")
    }
}

extension NoodleStore {
    /// The conversation's bots that run on this Mac and wait for Kick.
    func agentsWaitingForKick(in conversation: BotConversation) -> [AgentRecord] {
        shownParticipants(for: conversation).filter { runsHere($0.id) && runtime.snapshot(for: $0.id).phase == .failed }
    }

    /// Why a bot on a Noodle Hub does not answer for now, such as its plan's token limit, as the Hub last
    /// said while it is reachable.
    func hubPause(ofAgent id: UUID) -> LinkBotPause? {
        guard let mirror = hubMirror(forAgent: id), mirror.isConnected else { return nil }
        return mirror.pause(ofAgent: id)
    }

    /// The bot of a direct conversation that could not be loaded, such as one made by an older version.
    private func setAsideAgent(of conversation: BotConversation) -> SetAsideAgent? {
        guard conversation.kind == .direct, let id = conversation.participantIDs.first else { return nil }
        return setAsideAgents.first { $0.id == id }
    }

    /// A bot's own conversation says why it waits; a group names the bots that wait.
    func pauseSummary(for conversation: BotConversation) -> String? {
        if let setAside = setAsideAgent(of: conversation) { return setAside.summary }
        return pause(of: conversation)?.summary
    }

    /// What a conversation's row says. Suspending a bot was deliberate, so only its own row mentions it, not a group's.
    func sidebarPause(for conversation: BotConversation) -> (summary: String, tone: PauseTone)? {
        if let setAside = setAsideAgent(of: conversation) { return (setAside.summary, .attention) }
        return pause(of: conversation, namingSuspended: false).map { ($0.summary, $0.tone) }
    }

    /// The full message behind the pause shown over a conversation.
    func pauseDetail(for conversation: BotConversation) -> String? {
        if let setAside = setAsideAgent(of: conversation) { return setAside.message }
        return pause(of: conversation)?.detail
    }

    /// Why the conversation's bots don't answer, as every app works it out, with a Hub's own limits for bots it keeps.
    func pause(of conversation: BotConversation, namingSuspended: Bool = true) -> ConversationPause? {
        ConversationPause.of(conversation, participants: shownParticipants(for: conversation), runtime: runtime,
                             waitsForKick: { self.runsHere($0.id) }, canUnsuspend: { self.canSuspend($0.id) },
                             heldElsewhere: { agent in self.hubPause(ofAgent: agent.id).map { ($0.shown(), $0.detail) } },
                             namingSuspended: namingSuspended)
    }
}

/// Over a conversation while one of its bots waits for Kick or a Hub's limit holds it: why, in a few words,
/// and Kick for one on this Mac. In a group, Kick starts the first bot that waits; the next one shows once it is back.
/// A bot waiting for sign-in gets Sign In instead, since only signing in brings it back.
/// It sits in the toolbar, so its window presents the Kick alert: see `AgentKickConfirmation`.
struct ConversationPauseControl: View {
    @Environment(NoodleStore.self) private var store
    let conversation: BotConversation
    @Binding var kickRequest: AgentKickRequest?

    var body: some View {
        if store.setAsideAgents.contains(where: { conversation.kind == .direct && $0.id == conversation.participantIDs.first }),
           let summary = store.pauseSummary(for: conversation) {
            Text(summary).foregroundStyle(.red).lineLimit(1).help(store.pauseDetail(for: conversation) ?? summary).padding(.horizontal, 6)
        } else if let pause = store.pause(of: conversation) {
            ConversationPauseBar(pause: pause, runtime: store.runtime,
                                 signIn: { kickRequest = store.runtime.signInRequest(agent: $0) },
                                 unsuspend: { store.setSuspended(until: nil, agentID: $0.id) },
                                 kick: { kickRequest = store.runtime.kick(agent: $0, repository: store.repository) })
        }
    }
}

/// A conversation picture with its runtime dot. The ring is cut out of the picture,
/// so it reads the same over a wallpaper, a vibrant panel or a list row.
struct ConversationStatusAvatar: View {
    @Environment(NoodleStore.self) private var store
    let conversation: BotConversation
    let size: CGFloat
    let dotSize: CGFloat
    var ringWidth: CGFloat = 2

    var body: some View {
        let status = store.runtimeStatus(for: conversation)
        ZStack(alignment: .bottomTrailing) {
            ConversationAvatar(participants: store.shownParticipants(for: conversation),
                isGroup: conversation.kind == .group, size: size)
                .runtimeLook(status, size: size)
            // Opaque, or the cut leaves a ghost of the picture behind.
            if status.hasMark {
                Circle().fill(.black)
                    .frame(width: dotSize + ringWidth * 2, height: dotSize + ringWidth * 2)
                    .offset(x: ringWidth, y: ringWidth)
                    .blendMode(.destinationOut)
            }
        }
        .compositingGroup()
        .overlay(alignment: .bottomTrailing) {
            RuntimeStatusMark(status: status, size: dotSize)
        }
        .help(store.runtimeHelp(for: conversation))
    }
}

/// Who wrote a message, as the picture beside it shows. Deleting a bot keeps its messages in groups but nothing
/// else of it, not even its name, so a bot gone from this Mac, deleted or no longer on its Hub, shows as a deleted bot.
enum MessageAuthorPicture: Equatable {
    case agent(AgentRecord)
    case departed

    static let departedName = "Deleted bot"

    /// Beside a bot's message, the bot or its stand-in; nothing beside a person's or Noodle's.
    static func beside(_ author: MessageAuthor, agents: [AgentRecord]) -> MessageAuthorPicture? {
        guard case .agent(let id) = author else { return nil }
        return agents.first { $0.id == id }.map(Self.agent) ?? .departed
    }

    static func name(of author: MessageAuthor, agents: [AgentRecord]) -> String {
        switch author {
        case .user: "You"
        case .agent(let id): agents.first { $0.id == id }?.displayName ?? departedName
        case .system: "Noodle"
        }
    }
}

struct MessageBubble: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.forwardAttachment) private var forwardAttachment
    @Environment(\.isNarrowTranscript) private var isNarrowTranscript
    @Environment(\.transcriptOverMotion) private var overMotion
    @AppStorage(ChatAttachmentLayout.defaultsKey) private var attachmentLayout = ChatAttachmentLayout.defaultValue.rawValue
    @AppStorage(MessageTextLayout.defaultsKey) private var textLayout = MessageTextLayout.defaultValue.rawValue
    @State private var isVisible = false
    /// The voice message whose transcript is open.
    @State private var transcriptAttachmentID: UUID?
    let message: ChatMessage
    let hasConversationBackground: Bool
    @Binding var selectedAttachmentID: UUID?
    /// Opens an attachment together with the others in its message.
    let previewAttachment: (ConversationAttachment, [ConversationAttachment]) -> Void
    let showAgentProfile: ((AgentRecord) -> Void)?
    /// What was said on a call after this message and before the next.
    var spokenBlock: VoiceCallBlock?

    private var isUser: Bool {
        if case .user = message.author { return true }
        return false
    }

    private var isSystem: Bool {
        if case .system = message.author { return true }
        return false
    }

    /// How far a reaction badge hangs above the top of what it marks.
    private static let reactionOverhang: CGFloat = 12
    /// The gap between a bubble and the rows below it inside one message.
    private static let contentSpacing: CGFloat = 3

    var body: some View {
        let _ = TranscriptRenderProbe.bubbleBody()
        // Keep this one plain container. A lazy stack builds every row up front, loading the
        // whole conversation at once, when a row's body is a bare if/else (to count its views)
        // or carries a transition (to read it). The transcript applies `insertion` instead.
        VStack(spacing: 0) {
            row
            if let spokenBlock {
                VoiceCallBlockView(store: store, block: spokenBlock).padding(.top, 8)
            }
        }
            // Every row keeps the badge's clearance, reactions or not, so reacting never moves
            // a message. The transcript's row gap covers all but these few points of it.
            .padding(.top, Self.reactionOverhang - TranscriptMetrics.rowSpacing)
    }

    static func insertion(for message: ChatMessage) -> AnyTransition {
        if case .system = message.author { return .opacity }
        return .move(edge: .bottom).combined(with: .opacity)
    }

    /// The room kept on the far side of a bubble. A narrow transcript keeps little, or its text would wrap at half its width.
    private var sideGap: CGFloat { isNarrowTranscript ? 32 : 120 }

    @ViewBuilder private var row: some View {
        let attachments = store.attachments(for: message)
        if let call = message.call {
            VoiceCallCard(store: store, message: message, record: call)
        } else if isSystem {
            // Groups announce member changes; a bot's own conversation, only a change of harness.
            VStack(spacing: 4) {
                ConversationNoticeView(text: message.body,
                                       isDirect: store.conversation(withID: message.conversationID)?.kind == .direct)
                if store.archiveReminder(message) != nil {
                    Menu("Keep Longer") {
                        Button("After 1 Day") { store.keepLonger(message, schedule: .oneDay) }
                        Button("After 1 Week") { store.keepLonger(message, schedule: .oneWeek) }
                        Button("Never Archive Automatically") { store.keepLonger(message, schedule: .never) }
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }
        } else {
        HStack(alignment: .bottom, spacing: 8) {
            if isUser { Spacer(minLength: sideGap) }

            switch MessageAuthorPicture.beside(message.author, agents: store.agents) {
            case .agent(let agent):
                if let showAgentProfile {
                    Button { showAgentProfile(agent) } label: {
                        BotAvatar(agent: agent, size: 27)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(agent.displayName)
                    .accessibilityLabel("Show \(agent.displayName)'s profile")
                    .contextMenu {
                        if store.canShowActivity(agent.id) { Button("Show Activity") { store.showActivity(for: agent) } }
                    }
                } else {
                    BotAvatar(agent: agent, size: 27)
                        .contextMenu {
                            if store.canShowActivity(agent.id) { Button("Show Activity") { store.showActivity(for: agent) } }
                        }
                }
            case .departed:
                DepartedAuthorAvatar(size: 27)
                    .help(MessageAuthorPicture.departedName)
            case nil:
                EmptyView()
            }

            let layout = MessageTextLayout(rawValue: textLayout) ?? .defaultValue
            let segments = showsTextBubble(attachments: attachments)
                ? MessageMarkdownCache.shared.segments(message, layout: layout) : []
            let bubbles = ReactionBubbles(body: message.body, layout: layout, segmentCount: segments.count,
                                          attachments: attachments.map(\.id))
            let badges = Dictionary(grouping: message.reactionGroups) { bubbles.position(for: $0.part) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: Self.contentSpacing) {
                // Written from a task in the sidebar.
                if let task = message.task { MessageTaskLabel(task: task) }
                ForEach(segments.indices, id: \.self) { index in
                    segmentBubble(segments[index], part: bubbles.target(at: .segment(index)))
                        .overlay(alignment: .topTrailing) { cornerReactions(badges[.segment(index)]) }
                        .padding(.top, index == 0 ? 0 : Self.reactionOverhang - Self.contentSpacing)
                }

                if let request = message.toolRequest {
                    ToolRequestCard(request: request)
                }

                if message.share != nil {
                    PrivateShareCard(desk: store.privateShares, agent: store.conversation(withID: message.conversationID).flatMap(store.privateSharePartner), message: message)
                }

                if let linkPreviewURL = MessageLinkPreviews.url(for: message, attachments: attachments) {
                    MessageLinkPreview(url: linkPreviewURL, shouldLoad: isVisible)
                }

                if !attachments.isEmpty {
                    let mode = ChatAttachmentLayout(rawValue: attachmentLayout) ?? .defaultValue
                    let marked = attachments.contains { badges[.attachment($0.id)] != nil }
                    AttachmentGroup(attachments: attachments,
                                    mode: mode == .stack && marked ? .wrap : mode,
                                    alignment: isUser ? .trailing : .leading) { attachment in
                        attachmentPreview(attachment, part: bubbles.target(at: .attachment(attachment.id)))
                            .overlay(alignment: .topTrailing) { cornerReactions(badges[.attachment(attachment.id)]) }
                            .padding(.top, segments.isEmpty && attachments.count == 1 ? 0 : Self.reactionOverhang - Self.contentSpacing)
                    }
                    // A whole-message badge can coexist with one on the top file.
                    .padding(.top, marked && badges[.files] != nil ? 28 : 0)
                    .overlay(alignment: .topTrailing) { cornerReactions(badges[.files]) }
                }

                if isUser {
                    MessageDeliveryLabel(delivery: message.delivery)
                }
            }

            if !isUser { Spacer(minLength: sideGap) }
        }
        // A fixed-width card can make the row wider than a narrow window. Keep the avatar side
        // in place and let the overflow eat into the spacer's side, rather than centring.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            isVisible = visible
            TranscriptRenderProbe.shows(message.id, visible)
        }
        .onDisappear { TranscriptRenderProbe.shows(message.id, false) }
        }
    }

    @ViewBuilder private func segmentBubble(_ segment: MessageMarkdownCache.Segment, part: ReactionPart?) -> some View {
        switch segment {
        case .text(let text, let source):
            // Links on the accent bubble are white and underlined; the link blue is unreadable on it.
            MessageText(message: message, text: isUser ? Self.underliningLinks(text) : text, source: source,
                        restyle: isUser ? Self.underliningLinks : { $0 })
                .foregroundStyle(isUser ? .white : .primary)
                .tint(isUser ? .white : nil)
                .environment(\.mentionColour, isUser ? .white : .markInk)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background { messageBackground }
                .overlay {
                    reactionContextMenu(part: part, attachment: nil)
                }
        case .table(let table):
            MessageTableView(message: message, table: table) { shown in reactionContextMenu(part: part, attachment: nil, table: shown) }
                .foregroundStyle(isUser ? .white : .primary)
                .background { messageBackground }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private static func underliningLinks(_ text: AttributedString) -> AttributedString {
        var text = text
        // In the bubble's white, not the accent links take elsewhere, which would vanish on the accent bubble.
        for run in text.runs where run.link != nil {
            text[run.range].underlineStyle = .single
            text[run.range].foregroundColor = nil
        }
        return text
    }

    private func attachmentPreview(_ attachment: ConversationAttachment, part: ReactionPart?) -> some View {
        let hub = store.hubKeeping(attachment)
        return AttachmentInlinePreview(
            attachment: attachment,
            fileURL: store.attachmentFileURL(attachment),
            hubPreview: hub.map { hub in { try await hub.preview(of: attachment) } },
            shouldLoad: isVisible,
            isSelected: selectedAttachmentID == attachment.id,
            select: { selectedAttachmentID = attachment.id },
            preview: { previewAttachment(attachment, store.attachments(for: message)) },
            showsTranscript: attachment.voice == nil ? nil : .showsTranscript(of: attachment.id, in: $transcriptAttachmentID)
        )
        .environment(\.hubNoodletCard, attachment.isNoodletLink ? store.hubMirror(forConversation: attachment.conversationID).map {
            HubNoodletCard(pairing: $0.pairing, library: $0.library, conversation: $0.remoteConversation(local: attachment.conversationID),
                           attachment: attachment.id)
        } : nil)
        .onDrag { store.attachmentDragProvider(attachment) }
        .overlay { reactionContextMenu(part: part, attachment: attachment) }
    }

    @ViewBuilder private var messageBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        if overMotion {
            if isUser { shape.fill(Color.accentColor) } else { TranscriptGlass(shape: shape) }
        } else if hasConversationBackground {
            shape
                .fill(.ultraThinMaterial)
                .overlay {
                    shape.fill(isUser ? Color.accentColor.opacity(0.28) : Color.black.opacity(0.22))
                }
        } else {
            shape.fill(isUser ? Color.accentColor : Color(nsColor: .incomingBubble))
        }
    }

    /// A voice message with nothing but its recordings shows no bubble of its own.
    private func showsTextBubble(attachments: [ConversationAttachment]) -> Bool {
        // What the person shared shows as its card; a bot's request says why in its own words above one.
        message.toolRequest == nil && !(message.share != nil && isUser) && VoiceMessage.showsText(message.body, with: attachments)
    }

    @ViewBuilder private func cornerReactions(_ groups: [ReactionGroup]?) -> some View {
        if let groups {
            MessageReactionBadges(groups: groups, name: { MessageAuthorPicture.name(of: $0, agents: store.agents) },
                                  change: { store.changeReaction($0.emoji, to: $1, on: message, part: $0.part) },
                                  remove: { store.removeReaction($0.emoji, on: message, part: $0.part) })
                .fixedSize(horizontal: true, vertical: false)
                .offset(x: 5, y: -Self.reactionOverhang)
        }
    }

    private func reactionContextMenu(part: ReactionPart?, attachment: ConversationAttachment?, table: MessageTable? = nil) -> MessageContextMenu {
        let conversation = store.conversations.first { $0.id == message.conversationID }
        let iconAgent = conversation.flatMap { conversation in
            conversation.kind == .direct && conversation.participantIDs.count == 1
                ? store.agents.first { $0.id == conversation.participantIDs.first } : nil
        }
        return MessageContextMenu(
            selected: Set((message.reactions ?? []).filter { $0.author == .user && $0.part == part }.map(\.emoji)),
            react: { store.toggleReaction($0, on: message, part: part) },
            copy: {
                // A link copies as its address.
                if let attachment { store.copyAttachment(attachment) }
                else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.body, forType: .string)
                }
            },
            preview: attachment.map { item in { previewAttachment(item, store.attachments(for: message)) } },
            reveal: attachment.map { item in { store.revealAttachment(item) } },
            save: attachment.flatMap { item in item.isSavable ? { store.saveAttachment(item) } : nil },
            // A picture only its Hub has is told by the Hub's picture of it, and comes down when used.
            backgroundImageURL: attachment.flatMap { item -> URL? in
                guard let hub = store.hubKeeping(item) else { return store.attachmentFileURL(item) }
                return item.mediaType.hasPrefix("image/") ? hub.keptPreview(of: item) : nil
            },
            useAsBackground: attachment.map { item in
                { Task { await store.useAttachmentAsBackground(item) } }
            },
            useAsBackgroundElsewhere: attachment.flatMap { item -> (() -> Void)? in
                forwardAttachment.map { open in { open(AttachmentForwardRequest(attachment: item, purpose: .useAsBackground)) } }
            },
            backgroundIsShader: attachment.map { ShaderSourceFile.isShader(URL(fileURLWithPath: $0.originalFilename)) } ?? false,
            backgroundTargetName: conversation?.displayName ?? "this conversation",
            iconTargetName: iconAgent?.displayName,
            useAsIcon: attachment.flatMap { item in
                iconAgent.map { _ in { () -> Void in Task { await store.useAttachmentAsIcon(item) } } }
            },
            showTranscript: attachment.flatMap { item in
                item.voice == nil ? nil : { transcriptAttachmentID = item.id }
            },
            openOnThisMac: attachment.flatMap { item in
                store.isHubNoodlet(item) ? { Task { try? await store.openCompanion(item, at: .device) } } : nil
            },
            openOnHub: attachment.flatMap { item in
                store.runsOnHub(item) ? { Task { try? await store.openCompanion(item, at: .hub) } } : nil
            },
            shareNoodlet: attachment.flatMap { store.sharingMenu(for: $0) },
            copyTable: table.map { table in { MessageTableActions.copy(table) } },
            saveTable: table.map { table in { store.saveTable(table) } },
            forward: attachment.flatMap { item -> (() -> Void)? in
                guard item.isForwardable, let forwardAttachment else { return nil }
                return { forwardAttachment(AttachmentForwardRequest(attachment: item)) }
            }
        )
    }
}

private extension NSColor {
    static let incomingBubble = NSColor(name: nil) {
        NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.20 : 0.90, alpha: 1)
    }
}

extension NoodleStore {
    /// Whether this Mac may suspend the bot: one of its own, or one its Hub can suspend, not one shared with it.
    func canSuspend(_ id: UUID) -> Bool {
        guard !isShared(id) else { return false }
        guard let mirror = hubMirror(forAgent: id) else { return runsHere(id) }
        return mirror.suspendsBots
    }

    /// The group's bots this Mac may suspend, archived ones included; a direct conversation has none.
    private func suspendableBots(in conversation: BotConversation) -> [AgentRecord] {
        guard conversation.kind == .group else { return [] }
        return participants(for: conversation).filter { canSuspend($0.id) }
    }

    /// Whether the group offers Suspend All Bots in Group: it has a bot this Mac may suspend.
    func canSuspendBots(in conversation: BotConversation) -> Bool {
        suspendableBots(in: conversation).contains { $0.archivedAt == nil }
    }

    /// Whether every bot in the group this Mac may suspend is suspended, so it offers Unsuspend All Bots in Group.
    func allBotsSuspended(in conversation: BotConversation) -> Bool {
        AgentRecord.isGroupSuspended(suspendableBots(in: conversation))
    }

    /// Suspend All Bots in Group until then, or Unsuspend All Bots in Group when nil, each bot as Suspend Bot does:
    /// it also pauses in its direct conversation and other groups, and the group stays.
    func setSuspended(until: Date?, allBotsIn conversation: BotConversation) {
        for agent in AgentRecord.groupSuspension(of: suspendableBots(in: conversation), until: until) {
            setSuspended(until: until, agentID: agent.id)
        }
    }

    /// Whether this Mac may stop the bot now: one of its own that is working, here or on a Hub that can stop
    /// bots; never one shared with it.
    func canStop(_ id: UUID) -> Bool {
        guard !isShared(id) else { return false }
        guard let mirror = hubMirror(forAgent: id) else { return runsHere(id) && runtime.canStopTurn(id) }
        return mirror.stopsBots && mirror.isConnected && mirror.phase(ofAgent: id) == .working
    }

    /// The bot Stop in the Conversation menu ends: that of a direct conversation, while it can be stopped.
    func stoppableAgent(in conversationID: UUID?) -> AgentRecord? {
        guard let conversation = conversations.first(where: { $0.id == conversationID }), conversation.kind == .direct,
              let agent = participants(for: conversation).first, canStop(agent.id) else { return nil }
        return agent
    }
}

/// Suspend Bot's choices of how long, or Unsuspend Bot for one already suspended.
struct SuspendBotMenu: View {
    @Environment(NoodleStore.self) private var store
    let agent: AgentRecord

    var body: some View {
        SuspendMenu(isSuspended: agent.isSuspended(), noun: "Bot") { store.setSuspended(until: $0, agentID: agent.id) }
    }
}

/// Suspend All Bots in Group's choices of how long, or Unsuspend All Bots in Group once each of its bots is suspended.
struct SuspendGroupBotsMenu: View {
    @Environment(NoodleStore.self) private var store
    let conversation: BotConversation

    var body: some View {
        SuspendMenu(isSuspended: store.allBotsSuspended(in: conversation), noun: "All Bots in Group",
                    note: "Each bot also pauses in its direct chat and other groups") {
            store.setSuspended(until: $0, allBotsIn: conversation)
        }
    }
}

private extension SetAsideAgent {
    var summary: String { helpURL == nil ? "Can't start" : "Needs an upgrade" }
}
