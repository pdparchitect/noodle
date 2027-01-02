// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import SwiftUI
import UIKit

/// What one of the person's own bots does on its Hub, as the Mac's Show Activity window shows it: the lines the Hub
/// keeps, newest at the bottom, kept to the end as they come while the end shows. It follows the Hub only while it is
/// on screen and the app is not in the background; it goes on from where it was when it comes back.
struct BotActivityScreen: View {
    let chats: HubChats
    let bot: LinkBot
    @State private var activity = HubBotActivity()
    @State private var following = ConversationScroll.Following()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(activity.lines, id: \.id) { BotActivityRow(line: $0) }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(following.atBottom ? .bottom : .top, for: .sizeChanges)
            .onScrollPhaseChange { _, phase in following.phaseChanged(phase) }
            .onScrollGeometryChange(for: Bool.self) { ConversationScroll.isAtBottom($0) } action: { _, bottom in
                following.bottomChanged(bottom)
            }
            .overlay {
                if activity.lines.isEmpty { ContentUnavailableView("No Activity", systemImage: "list.bullet.rectangle") }
            }
            .navigationTitle(bot.draft.name)
            .navigationSubtitle(activity.activityTitle ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Copy All", systemImage: "doc.on.doc") { UIPasteboard.general.string = activity.text }
                        Button("Clear", systemImage: "clear") { activity.clear() }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More")
                    .disabled(activity.lines.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
        // The channel closes when the screen goes or the app goes to the background, and opens again from the last
        // revision, so only what changed meanwhile comes.
        .task(id: scenePhase == .background) {
            guard scenePhase != .background else { return }
            await chats.pairing.followActivity(of: bot.id, after: activity.revision) { activity.take($0) }
        }
    }
}

/// The way to the activity from the bot's own page, where its Hub shows it. It opens over the page, so changes there
/// that aren't saved yet stay.
struct BotActivityLink: View {
    let chats: HubChats
    let bot: LinkBot
    @State private var open = false

    var body: some View {
        let bot = chats.agent(bot.id) ?? bot
        if chats.showsActivity(of: bot) {
            Button { open = true } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        if chats.phase(of: bot) == .working { Text("Working") }
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                } label: {
                    Text("Activity").foregroundStyle(.primary)
                }
            }
            .tint(.primary)
            .sheet(isPresented: $open) { BotActivityScreen(chats: chats, bot: bot).formSheetSizing() }
        }
    }
}

/// A line of a bot's activity: what happened and when, and any output under it.
private struct BotActivityRow: View {
    let line: HubActivityLine

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(line.title).font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Text(line.date, format: .dateTime.hour().minute().second())
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            let output = line.detail.trimmingCharacters(in: .newlines)
            if !output.isEmpty {
                Text(output).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = line.text }
        }
    }
}
