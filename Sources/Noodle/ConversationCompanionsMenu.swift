// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import NoodleCore
import SwiftUI

/// Toolbar popover that reopens computers, browser pages and noodlets shared earlier in a conversation.
struct ConversationCompanionsMenu: View {
    @Environment(CompanionStore.self) private var store
    let conversation: BotConversation
    @State private var isPresented = false

    var body: some View {
        let companions = store.companions(in: conversation)
        if !companions.isEmpty {
            Button { isPresented.toggle() } label: {
                Label("Shared", systemImage: "square.stack")
            }
            .help("Shared Computers, Browsers and \(AppletFormat.title)s")
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                CompanionList(companions: companions) { isPresented = false }
            }
        }
    }
}

struct CompanionList: View {
    @Environment(CompanionStore.self) private var store
    let companions: [ConversationAttachment]
    let dismiss: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(companions) { attachment in
                    CompanionRow(attachment: attachment) {
                        dismiss()
                        Task { @MainActor in
                            do { try await store.openCompanion(attachment) }
                            catch { store.errorMessage = error.localizedDescription }
                        }
                    }
                }
            }
            .padding(6)
        }
        // Keep the scrollbar clear of the popover's rounded corners.
        .contentMargins(.vertical, 16, for: .scrollIndicators)
        .frame(width: 340, height: min(CGFloat(companions.count) * CompanionRow.height + 12, 460))
    }
}

private struct CompanionRow: View {
    static let height: CGFloat = 70
    @Environment(\.embeddedCompanions) private var embedded
    @Environment(CompanionStore.self) private var store
    let attachment: ConversationAttachment
    let open: () -> Void
    @State private var noodletPreview: NSImage?
    @State private var cardPicture: NSImage?
    @State private var noodletTitle: String?
    @State private var noodletUnavailable = false
    @State private var isHovered = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                preview
                    .frame(width: 84, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .lineLimit(2)
                        .truncationMode(.tail)
                    Text(noodletUnavailable ? "\(AppletFormat.title) unavailable" : attachment.companionKind)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: Self.height - 2)
            .contentShape(Rectangle())
            .background(isHovered ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(title)
        .task {
            // Noodlet previews live with the applet and are resolved on demand; other cards keep theirs on disk.
            if attachment.card != nil {
                let attachment = attachment, repository = store.repository
                cardPicture = await Task.detached(priority: .utility) {
                    repository.cardImage(of: attachment).flatMap(NSImage.init(data:))
                }.value
            }
            guard let url = attachment.url, NoodletLink.id(in: url) != nil else { return }
            if let shown = NoodletAttachmentCard.shown(url) {
                noodletTitle = shown.title
                noodletPreview = shown.image
                return
            }
            do {
                let preview = try await NoodletAttachmentCard.load(url, from: store.applets, policy: embedded ? .embedded : .conversation)
                noodletTitle = preview.title
                noodletPreview = preview.image
            } catch { noodletUnavailable = true }
        }
    }

    private var title: String { noodletTitle ?? attachment.companionTitle }

    @ViewBuilder private var preview: some View {
        if let image = cardPicture ?? noodletPreview {
            Image(nsImage: image).resizable().scaledToFill()
        } else if attachment.isComputerLink, let terminal = attachment.card?.detail {
            // A computer shared as its terminal shows its latest lines, as its card does.
            Text(terminal).font(.system(size: 4, design: .monospaced)).foregroundStyle(.white.opacity(0.8))
                .lineLimit(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(4)
                .background(.black)
        } else {
            Image(systemName: noodletUnavailable ? "questionmark.square.dashed" : attachment.companionSymbolName)
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.5))
        }
    }
}
