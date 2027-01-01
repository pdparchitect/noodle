// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import HubLink
import SwiftUI
import NoodleCore
import NoodleRuntimeSettings
import UniformTypeIdentifiers
import NoodleWallpaper

/// Marks a reply read as it arrives while its window is key.
private struct MarkReadOnArrival: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.controlActiveState) private var activeState
    let conversationID: UUID

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: store.hasUnreadMessages(inConversation: conversationID)) { _, unread in
                if unread, activeState == .key { store.markConversationRead(conversationID) }
            }
    }
}

struct ChatView: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.controlActiveState) private var activeState
    let conversation: BotConversation
    let attachmentPreview: AttachmentPreviewController
    var composerFocusRequest: UUID? = nil
    var focusSidebar: (() -> Void)? = nil
    var openDirectMessage: ((UUID) -> Void)? = nil
    var editAgent: ((AgentRecord) -> Void)? = nil
    var editGroup: ((BotConversation) -> Void)? = nil
    @State private var composerFocused = false
    @State private var pickers = AttachmentPickers()
    @State private var showingAttachmentMenu = false
    @State private var sharingPrivately = false
    @State private var selectedAttachmentID: UUID?
    @State private var attachmentOpenTask: Task<Void, Never>?
    @State private var screenCapturePreview = ScreenCapturePreviewController()
    @State private var conversationAnnotations = ConversationAnnotationController()
    @State private var bottomOverlayHeight: CGFloat = 0
    @StateObject private var nameCompletion = ComposerNameCompletion()
    @State private var profileAgent: AgentRecord?
    @State private var profileGroup: BotConversation?
    @State private var profileAction: ProfileAction?
    /// The file Forward… was chosen for. Held here, not by its message, which the transcript may unload.
    @State private var forwarding: AttachmentForwardRequest?

    private enum ProfileAction {
        case reply(name: String, conversationID: UUID)
        case directMessage(UUID)
        case openGroup(UUID, bot: UUID)
        case edit(UUID)
        case editGroup(UUID)
    }

    var body: some View {
        chatContent
            .colorScheme(over: store.background(for: conversation))
            .simultaneousGesture(TapGesture().onEnded { store.markConversationRead(conversation.id) })
            .onChange(of: activeState, initial: true) { _, state in
                if state == .key { store.markConversationRead(conversation.id) }
            }
            // In a view of its own: the unread set changes with every message in every conversation.
            .background(MarkReadOnArrival(conversationID: conversation.id))
            .onChange(of: composerFocused) { _, focused in
                if focused { store.markConversationRead(conversation.id) }
            }
            .environment(\.conversationAnnotations, conversationAnnotations)
            .environment(\.forwardAttachment) { forwarding = $0 }
            .sheet(item: $forwarding) { ForwardAttachmentSheet($0, store: store).noodleSheetSizing() }
            .background(ConversationAnnotationHost(controller: conversationAnnotations,
                conversationID: conversation.id, title: store.title(for: conversation),
                save: { note, content, source, raw in
                    try store.saveConversationAnnotation(note, content: content, source: source, sourceData: raw)
                }, focusComposer: { [focus = $composerFocused] in
                    focus.wrappedValue = true
                }).frame(width: 0, height: 0))
            .background(CaptureShortcut(capture: { showCapture(.window) }).frame(width: 0, height: 0))
            .background(Color(nsColor: .textBackgroundColor).opacity(0.28))
            .overlay {
                ConversationEffectsView(conversationID: conversation.id)
                    .id(conversation.id)
            }
            .attachmentPickers($pickers,
                importFiles: { urls, destination in urls.forEach { store.importAttachment(from: $0, into: destination) } },
                importPhoto: { data, destination in try store.importPhoto(data: data, into: destination) },
                report: { store.errorMessage = $0 })
            .sheet(item: $profileAgent, onDismiss: finishProfileAction) { agent in
                let direct = store.conversations.first {
                    $0.kind == .direct && $0.participantIDs == [agent.id]
                }
                let openGroup: (UUID) -> Void = { id in
                    profileAction = .openGroup(id, bot: agent.id)
                    profileAgent = nil
                }
                if conversation.kind == .direct {
                    AgentProfileSheet(agent: agent, edit: {
                        profileAction = .edit(agent.id)
                        profileAgent = nil
                    }, openGroup: openGroup)
                        .noodleSheetSizing()
                } else {
                    AgentProfileSheet(
                        agent: agent,
                        edit: {
                            profileAction = .edit(agent.id)
                            profileAgent = nil
                        },
                        canOpenDirectMessage: direct != nil,
                        reply: {
                            profileAction = .reply(name: agent.displayName, conversationID: conversation.id)
                            profileAgent = nil
                        },
                        directMessage: {
                            if let direct { profileAction = .directMessage(direct.id) }
                            profileAgent = nil
                        },
                        openGroup: openGroup
                    )
                    .noodleSheetSizing()
                }
            }
            .sheet(item: $profileGroup, onDismiss: finishProfileAction) { group in
                GroupProfileSheet(group: group, edit: {
                    profileAction = .editGroup(group.id)
                    profileGroup = nil
                })
                .noodleSheetSizing()
            }
            .onPasteCommand(of: AttachmentTransfer.pasteContentTypes) { providers in
                store.importAttachments(from: providers, into: conversation.id, context: .paste)
            }
            .onChange(of: conversation.id) { _, _ in
                if activeState == .key { store.markConversationRead(conversation.id) }
                attachmentOpenTask?.cancel()
                conversationAnnotations.cancel()
                selectedAttachmentID = nil
                screenCapturePreview.close()
                nameCompletion.detach()
            }
            .onDisappear { attachmentOpenTask?.cancel(); screenCapturePreview.close(); conversationAnnotations.cancel() }
            .onChange(of: composerFocusRequest) { _, request in
                guard request != nil else { return }
                // The flag can still read focused just after another view took first responder;
                // a request must move the caret back regardless.
                if composerFocused {
                    composerFocused = false
                    DispatchQueue.main.async { composerFocused = true }
                } else { composerFocused = true }
            }
    }

    @ViewBuilder private var chatContent: some View {
        topFadedTranscript
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .overlay(alignment: .bottom) {
                measuredPinnedBottomContent
            }
    }

    private var measuredPinnedBottomContent: some View {
        composerFooter
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.height
            } action: { height in
                bottomOverlayHeight = height
            }
    }

    private var topFadedTranscript: some View {
        ConversationTransition(conversationID: conversation.id) {
            transcript
                .conversationTopFade()
                .environment(\.transcriptOverMotion, store.background(for: conversation).isMoving)
        }
        // The transcript runs up behind the toolbar so the mask has content to fade there;
        // the scroll view still rests its content below the toolbar.
        .ignoresSafeArea(edges: .top)
    }

    private var composerFooter: some View {
        composer
            .padding(.horizontal, 12)
            .padding(.bottom, 11)
            .frame(maxWidth: .infinity)
    }

    private var transcript: some View {
        let id = conversation.id
        return ConversationTranscript(
            conversation: conversation,
            initialViewport: store.transcriptViewport(for: conversation),
            selectedAttachmentID: $selectedAttachmentID,
            previewAttachment: showPreview,
            bottomOverlayHeight: bottomOverlayHeight,
            showAgentProfile: { profileAgent = $0 },
            showGroupProfile: { profileGroup = conversation },
            saveViewport: { store.saveTranscriptViewport($0, for: id) },
            focusComposer: { composerFocused = true }
        )
        .id(id)
        .transaction { transaction in
            transaction.animation = nil
        }
        // A bot named with @ shows in colour, and opens its profile.
        .environment(\.mentionableAgents, store.participants(for: conversation))
        .environment(\.openURL, OpenURLAction { url in
            if let mentioned = MessageMention.agent(in: url) {
                profileAgent = store.participants(for: conversation).first { $0.id == mentioned }
                return .handled
            }
            guard let link = WebLinkPreview.previewed(url, enabled: WebLinkPreview.opensInPreview()) else { return .systemAction }
            screenCapturePreview.close()
            attachmentPreview.showLink(link, conversationID: id) { note, content, source, raw in
                try store.saveConversationAnnotation(note, content: content, source: source, sourceData: raw)
            }
            return .handled
        })
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let problem = store.assignmentProblems[conversation.id] {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(verbatim: "Couldn’t finish assigning tools. \(problem)")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Dismiss", systemImage: "xmark") { store.assignmentProblems[conversation.id] = nil }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                }
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
            PendingAttachmentStrip(conversationID: conversation.id,
                leadingInset: composerControlHeight + composerControlSpacing, preview: { showPreview($0) })

            composerControls
        }
        .onDisappear {
            nameCompletion.detach()
        }
        .sheet(isPresented: $sharingPrivately) {
            if let agent = store.privateSharePartner(in: conversation) { PrivateShareSheet(desk: store.privateShares, agent: agent).noodleSheetSizing() }
        }
    }

    @ViewBuilder private var composerControls: some View {
        GlassEffectContainer(spacing: composerControlSpacing) {
            composerControlRow
        }
    }

    private func showCapture(_ kind: ScreenCaptureKind) {
        attachmentOpenTask?.cancel()
        let destination = conversation.id
        opening.showCapture(kind) { image, title, region, comment in
            try store.importCapture(image: image, title: title, region: region, comment: comment, into: destination)
        }
    }

    private var opening: AttachmentOpening {
        AttachmentOpening(preview: attachmentPreview, capture: screenCapturePreview, windows: store.attachmentWindows)
    }

    private var composerControlRow: some View {
        HStack(alignment: .bottom, spacing: composerControlSpacing) {
            attachmentButton
                .background {
                    ComposerAttachmentMenu(isPresented: $showingAttachmentMenu,
                        attachFile: { pickers.attachFile(to: conversation.id) },
                        choosePhoto: { pickers.choosePhoto(for: conversation.id) },
                        capture: { showCapture(.window) },
                        sharePrivately: store.privateSharePartner(in: conversation) == nil ? nil : { sharingPrivately = true })
                }
            VoiceMessageComposer(
                recorder: store.voiceRecorder(for: conversation.id),
                send: { url, voice in try store.sendVoiceMessage(from: url, voice: voice, to: conversation.id) }
            ) { start in
                composerInput(microphoneAction: start)
            }
        }
        .disabled(store.composerUnavailableReason(for: conversation) != nil)
    }

    @ViewBuilder private var attachmentButton: some View {
        Button {
            showingAttachmentMenu = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: composerControlHeight, height: composerControlHeight)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .help("Add Attachment")
    }

    @ViewBuilder private func composerInput(microphoneAction: (() -> Void)? = nil) -> some View {
        composerInputContents(microphoneAction: microphoneAction)
            .glassEffect(
                .regular,
                in: RoundedRectangle(cornerRadius: composerCornerRadius, style: .continuous)
            )
            .modifier(ComposerFocusSurface(cornerRadius: composerCornerRadius,
                controlsWidth: composerSendControlWidth + 7 + (microphoneAction == nil ? 0 : 31)) { composerFocused = true })
    }

    private func composerInputContents(microphoneAction: (() -> Void)? = nil) -> some View {
        ComposerDraftInput(conversation: conversation, isFocused: $composerFocused, placeholder: composerPrompt,
            completion: nameCompletion, focusSidebar: focusSidebar, microphoneAction: microphoneAction,
            controlHeight: composerControlHeight, sendControlWidth: composerSendControlWidth)
    }

    private func showPreview(_ attachment: ConversationAttachment, among group: [ConversationAttachment] = []) {
        attachmentOpenTask?.cancel()
        selectedAttachmentID = attachment.id
        if attachment.opensInCompanion {
            attachmentPreview.close()
            screenCapturePreview.close()
            attachmentOpenTask = Task { @MainActor in
                do { try await store.openCompanion(attachment) }
                catch { if !Task.isCancelled { store.errorMessage = error.localizedDescription } }
            }
            return
        }
        // A file only its Hub has opens once it has come down.
        if store.hubKeeping(attachment) != nil {
            attachmentOpenTask = Task { @MainActor in
                guard await store.downloadedFile(attachment) != nil, !Task.isCancelled else { return }
                showPreview(attachment, among: group)
            }
            return
        }
        // Files only their Hub has stay out of the gallery; each comes down when opened.
        opening.open(attachment, among: group.filter { store.hubKeeping($0) == nil }, host: store)
    }

    private func finishProfileAction() {
        guard let action = profileAction else { return }
        profileAction = nil
        switch action {
        case .reply(let name, let conversationID):
            guard conversation.id == conversationID else { return }
            store.setDraft(ComposerReply.addressing(name, draft: store.draft(for: conversationID)), for: conversationID)
        case .openGroup(let id, let bot):
            store.openProfileGroup(id, of: bot)
            return
        case .directMessage(let id):
            if let openDirectMessage { openDirectMessage(id) }
            else { store.selectedConversationID = id }
        case .edit(let id):
            guard let agent = store.agents.first(where: { $0.id == id }) else { return }
            if let editAgent { editAgent(agent) }
            else { store.agentBeingEdited = agent }
            return
        case .editGroup(let id):
            guard let group = store.conversations.first(where: { $0.id == id }) else { return }
            if let editGroup { editGroup(group) }
            else { store.groupBeingEdited = group }
            return
        }
        // Restore keyboard focus after AppKit finishes dismissing the sheet.
        DispatchQueue.main.async { composerFocused = true }
    }

    private var composerPrompt: String {
        store.composerUnavailableReason(for: conversation) ?? "Message \(store.title(for: conversation))"
    }

    private var composerControlHeight: CGFloat { 36 }
    private var composerControlSpacing: CGFloat { 8 }
    private var composerSendControlWidth: CGFloat { 27 }
    private var composerCornerRadius: CGFloat { composerControlHeight / 2 }

}

// The draft is read in these views' own bodies, so that typing re-evaluates the
// composer alone and leaves the transcript beside it untouched.
private struct PendingAttachmentStrip: View {
    @Environment(NoodleStore.self) private var store
    let conversationID: UUID
    let leadingInset: CGFloat
    let preview: (ConversationAttachment) -> Void

    var body: some View {
        let attachments = store.pendingAttachments(for: conversationID)
        if !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(attachments) { attachment in
                        PendingAttachmentChip(
                            attachment: attachment,
                            preview: { preview(attachment) },
                            remove: { store.removePendingAttachment(attachment) },
                            copy: { store.copyAttachment(attachment) },
                            drag: { store.attachmentDragProvider(attachment) }
                        )
                    }
                }
            }
            .padding(.leading, leadingInset)
        }
    }
}

private struct ComposerDraftInput: View {
    @Environment(NoodleStore.self) private var store
    let conversation: BotConversation
    @Binding var isFocused: Bool
    let placeholder: String
    let completion: ComposerNameCompletion
    let focusSidebar: (() -> Void)?
    let microphoneAction: (() -> Void)?
    let controlHeight: CGFloat
    let sendControlWidth: CGFloat

    private var cannotSend: Bool { !store.canSendDraft(to: conversation.id) }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollableChatComposer(
                text: Binding(
                    get: { store.draft(for: conversation.id) },
                    set: { store.setDraft($0, for: conversation.id) }
                ),
                isFocused: $isFocused,
                conversationID: conversation.id,
                placeholder: placeholder,
                agents: store.activeAgents,
                preferredIDs: Set(conversation.participantIDs),
                separatesPreferredAgents: conversation.kind == .group,
                people: store.sharedPeople(in: conversation),
                completion: completion,
                submit: { store.sendDraft(to: conversation.id) },
                submitImmediately: { store.sendDraft(to: conversation.id, interrupt: true) },
                focusSidebar: focusSidebar,
                pasteAttachments: { store.importAttachmentsFromPasteboard(into: conversation.id, pasteboard: $0) },
                forcePasteAttachments: {
                    store.importAttachmentsFromPasteboard(into: conversation.id, pasteboard: $0, textAsAttachment: true)
                },
                dropFiles: { urls in
                    urls.forEach { store.importAttachment(from: $0, into: conversation.id) }
                }
            )
            .padding(.leading, 12)
            .padding(.trailing, sendControlWidth + 14 + (microphoneAction == nil ? 0 : 31))
            .padding(.vertical, 6)
            .frame(minHeight: controlHeight, alignment: .center)

            HStack(spacing: 4) {
            if let microphoneAction {
                Button(action: microphoneAction) {
                    Image(systemName: "mic")
                        .font(.system(size: 16))
                        .frame(width: 27, height: controlHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(KeyboardBindings.shared.help("Record Voice Message", for: .recordVoice))
                .accessibilityLabel("Record voice message")
            }
            ComposerSendButton(canSend: !cannotSend, width: sendControlWidth, height: controlHeight, help: "Send Message") {
                store.sendDraft(to: conversation.id)
            }
            .padding(.trailing, 7)
            }
        }
    }
}

private struct ConversationTranscript: View {
    @Environment(NoodleStore.self) private var store
    let conversation: BotConversation
    let initialViewport: TranscriptViewport
    @Binding var selectedAttachmentID: UUID?
    let previewAttachment: (ConversationAttachment, [ConversationAttachment]) -> Void
    let bottomOverlayHeight: CGFloat
    let showAgentProfile: (AgentRecord) -> Void
    let showGroupProfile: () -> Void
    let saveViewport: (TranscriptViewport) -> Void
    let focusComposer: () -> Void
    /// The oldest message shown. Until set, the newest page and the opening reading position show.
    @State private var firstShownID: UUID?

    var body: some View {
        let all = store.messages(for: conversation)
        let first = TranscriptPaging.firstShown(in: all, firstShownID: firstShownID, reading: initialViewport.messageID)
        let messages = all[first...]
        let _ = TranscriptRenderProbe.transcript(messages)
        let spoken = VoiceCallLayout.spokenLines(in: all, live: store.liveCallCardID(in: conversation.id).map {
            ($0, store.voiceCalls.call?.lines ?? [])
        })
        let highlighted = store.highlightedMessageID
        TranscriptScrollView(
            initialViewport: initialViewport,
            lastMessageID: messages.last?.id,
            lastMessageIsFromUser: messages.last?.author == .user,
            bottomOverlayHeight: bottomOverlayHeight,
            saveViewport: saveViewport,
            onInteraction: { store.markConversationRead(conversation.id) },
            containsMessage: { id in all.contains { $0.id == id } },
            onBackgroundTap: focusComposer
        ) {
            if first == 0 {
                ConversationStartView(conversation: conversation, showAgentProfile: showAgentProfile,
                                      showGroupProfile: showGroupProfile)
                    .padding(.bottom, 14)
                    .id(TranscriptScrollTarget.start)
            } else {
                TranscriptOlderPage(first: first) { firstShownID = TranscriptPaging.pageBefore(first, in: all) }
            }

            // Indices into all, so the first shown row knows the message before it even when that one is not loaded.
            ForEach(Array(zip(messages.indices, messages)), id: \.1.id) { index, message in
                // Part of the message's own row, so the reading position, kept by message, never lands between the two.
                VStack(spacing: 6) {
                    if let caption = TranscriptTimestamp.caption(for: message.createdAt,
                                                                 after: index > 0 ? all[index - 1].createdAt : nil) {
                        Text(caption)
                            .font(.system(size: 10.5, weight: .medium))
                            .modifier(TranscriptCaptionStyle(style: .secondary))
                            .frame(maxWidth: .infinity)
                            .padding(.top, 8)
                    }
                    MessageBubble(
                        message: message,
                        hasConversationBackground: !store.background(for: conversation).isDefault,
                        selectedAttachmentID: $selectedAttachmentID,
                        previewAttachment: previewAttachment,
                        showAgentProfile: showAgentProfile,
                        spokenBlock: spoken[message.id]
                    )
                    // Revealed from a task, it stands out for a moment.
                    .background {
                        if message.id == highlighted {
                            RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(TranscriptHighlight.opacity))
                        }
                    }
                }
                .transition(MessageBubble.insertion(for: message))
                .id(TranscriptScrollTarget.message(message.id))
            }
        }
        .transcriptPaging(firstShownID: $firstShownID, shown: messages, all: all, first: first)
    }
}

private struct ConversationStartView: View {
    @Environment(NoodleStore.self) private var store
    let conversation: BotConversation
    let showAgentProfile: (AgentRecord) -> Void
    let showGroupProfile: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            if conversation.kind == .direct, let agent = store.participants(for: conversation).first {
                Button { showAgentProfile(agent) } label: {
                    avatar.contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(agent.displayName)
                .accessibilityLabel("Show \(agent.displayName)'s profile")
                .contextMenu {
                    if store.canShowActivity(agent.id) { Button("Show Activity") { store.showActivity(for: agent) } }
                }
            } else {
                Button(action: showGroupProfile) {
                    avatar.contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(store.title(for: conversation))
                .accessibilityLabel("Show \(store.title(for: conversation))'s profile")
            }

            Text(store.title(for: conversation))
                .font(.system(size: 22, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)

            if conversation.kind == .group {
                if let publicDescription = conversation.publicDescription {
                    Text(publicDescription)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }

                Text(store.shownParticipants(for: conversation).map(\.displayName).joined(separator: ", "))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

        }
        .frame(maxWidth: .infinity)
    }

    private var avatar: some View {
        ConversationAvatar(
            participants: store.shownParticipants(for: conversation),
            isGroup: conversation.kind == .group,
            size: 82
        )
    }
}

