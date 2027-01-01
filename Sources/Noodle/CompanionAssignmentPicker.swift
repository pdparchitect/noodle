// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import NoodleCore
import SwiftUI
import NoodleRuntimeSettings
import NoodleSettingsUI

/// Map a Hub's IDs to the pictures on this Mac. A missing mirror entry still counts as an assignment.
struct CompanionBots: View {
    let users: CompanionUsers
    private let pictures: [UUID: AgentRecord]

    init(ids: [UUID], agents: [AgentRecord], editing: UUID? = nil, local: (UUID) -> UUID? = { $0 }) {
        var known: [UUID: AgentRecord] = [:]
        for id in ids {
            if let key = local(id) { known[id] = agents.first { $0.id == key } }
        }
        let first = editing.flatMap { key in ids.first { known[$0]?.id == key } }
        users = CompanionUsers(botIDs: ids, editing: first) { known[$0]?.displayName }
        pictures = known
    }

    init(item: UUID, assignments: [String: Set<UUID>], agents: [AgentRecord], editing: UUID?) {
        let ids = assignments.compactMap { $0.value.contains(item) ? UUID(uuidString: $0.key) : nil }
        self.init(ids: ids.sorted { $0.uuidString < $1.uuidString }, agents: agents, editing: editing)
    }

    var body: some View {
        CompanionPictures(users, size: 22) { id, size in
            if let agent = pictures[id] { BotAvatar(agent: agent, size: size, showsShadow: false) }
        }
    }
}

struct CompanionAssignmentItem: Identifiable {
    let id: UUID
    let name: String
    let state: String
    let symbol: String
    let colour: Int
    var icon: Data?
    var detail: String?
    var bots: CompanionBots?
    var tooltip: String { ["\(name) · \(state)", detail, bots?.users.usage].compactMap { $0 }.joined(separator: "\n") }
}

/// A new computer or browser is named for its bot, as in "Chloe’s Computer".
func companionName(_ noun: String, for bot: String) -> String {
    let bot = bot.trimmingCharacters(in: .whitespacesAndNewlines)
    return bot.isEmpty ? noun : "\(bot)’s \(noun)"
}

/// The same assignment controls for Computer and Browser in the bot editor, and for a Mission's computers in Rook.
struct CompanionAssignmentPicker<Prompt: View, LibraryButton: View, Notice: View>: View {
    let title: String
    let noun: String
    let symbol: String
    let items: [CompanionAssignmentItem]
    @Binding var selectedIDs: Set<UUID>
    let createPrompt: Prompt
    let openLibraryButton: LibraryButton
    let notice: Notice
    var footer: String?
    var failure: String?
    /// Makes a new one without leaving Noodle, where the companion supports it.
    var onNew: (() -> Void)?
    /// Deletes one in the companion, after the person confirms.
    var onDelete: ((CompanionAssignmentItem) -> Void)?
    /// What they are given to, as in "Add computers to this bot".
    var owner = "bot"
    /// Several kinds to make, offered under New in place of `onNew`, such as a container and an SSH connection.
    var newKinds: [String] = []
    var onNewKind: ((String) -> Void)?
    /// Draws an item's picture in place of the bot-style avatar.
    var avatar: ((CompanionAssignmentItem, CGFloat) -> AnyView)?
    @State private var showingAdd = false
    @State private var search = ""
    @State private var removing: CompanionAssignmentItem?
    /// What New was chosen for, made once the popover has closed: "" for `onNew`, otherwise one of `newKinds`.
    @State private var wantsNew: String?
    @State private var deleting: CompanionAssignmentItem?

    private var selected: [CompanionAssignmentItem] {
        let known = items.filter { selectedIDs.contains($0.id) }
        let missing = selectedIDs.subtracting(items.map(\.id))
            .sorted { $0.uuidString < $1.uuidString }
            .map { CompanionAssignmentItem(id: $0, name: "Unavailable \(noun)", state: "Unavailable", symbol: "questionmark", colour: 0) }
        return known + missing
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.caption.weight(.semibold))
                Spacer()
                Button { search = ""; showingAdd = true } label: {
                    Label("Add \(title)", systemImage: "plus")
                }
                .popover(isPresented: $showingAdd, arrowEdge: .bottom) {
                    CompanionAssignmentChooser(title: title, items: items, selectedIDs: $selectedIDs,
                        search: $search, createPrompt: createPrompt, openLibraryButton: openLibraryButton,
                        newTitle: onNew == nil && newKinds.isEmpty ? nil : "New \(noun.capitalized)",
                        onNew: { wantsNew = ""; showingAdd = false },
                        newKinds: newKinds, onNewKind: { wantsNew = $0; showingAdd = false },
                        deleteTitle: onDelete == nil ? nil : "Delete \(noun.capitalized)",
                        onDelete: { deleting = $0; showingAdd = false }, owner: owner, avatar: avatar)
                        .onDisappear {
                            // Wait for the popover to close before presenting a sheet on the bot editor.
                            guard let kind = wantsNew else { return }
                            wantsNew = nil
                            if kind.isEmpty { onNew?() } else { onNewKind?(kind) }
                        }
                }
            }
            notice
            ScrollView {
                if selected.isEmpty {
                    Button { search = ""; showingAdd = true } label: {
                        VStack(spacing: 10) {
                            Image(systemName: symbol).font(.largeTitle)
                            Text("Add \(title.lowercased()) to this \(owner)")
                        }.foregroundStyle(.secondary).frame(maxWidth: .infinity)
                            .padding(.vertical, 32).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Add \(title.lowercased()) to this \(owner)")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 12)], spacing: 16) {
                        ForEach(selected) { item in
                            VStack(spacing: 8) {
                                CompanionAssignmentAvatar(item: item, size: 48, custom: avatar)
                                    .overlay(alignment: .topTrailing) {
                                        Button { removing = item } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 17)).symbolRenderingMode(.palette)
                                                .foregroundStyle(.white, Color(nsColor: .darkGray))
                                                .padding(4).contentShape(Circle())
                                        }.buttonStyle(.plain).offset(x: 10, y: -8)
                                            .help("Remove \(item.name) from \(owner)")
                                            .accessibilityLabel("Remove \(item.name) from \(owner)")
                                    }
                                Text(item.name).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                                item.bots
                            }.frame(maxWidth: .infinity, alignment: .top)
                                .help(item.tooltip)
                                .contextMenu {
                                    if onDelete != nil { Button("Delete \(noun.capitalized)", role: .destructive) { deleting = item } }
                                }
                        }
                    }.padding(12)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 140, maxHeight: 280)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
            if let footer {
                Text(footer).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog("Remove “\(removing?.name ?? "")”?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("Remove \(noun.capitalized)", role: .destructive) { selectedIDs.remove(item.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This \(owner) loses access to it when you save. The \(noun) itself is not deleted.")
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { item in
            Button("Delete \(noun.capitalized)", role: .destructive) { selectedIDs.remove(item.id); onDelete?(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            // A computer can be put back from the Trash; a browser's website data cannot.
            if let usage = item.bots?.users.usage {
                Text("\(usage). " + (noun == "browser" ? "Its sign-ins and history are erased for good." : "It moves to the Trash."))
            } else {
                Text(noun == "browser" ? "Its sign-ins and history are erased for good, and every bot using it loses it."
                     : "It moves to the Trash, and every \(owner) using it loses it.")
            }
        }
    }
}

struct CompanionAssignmentChooser<Prompt: View, LibraryButton: View>: View {
    let title: String
    let items: [CompanionAssignmentItem]
    @Binding var selectedIDs: Set<UUID>
    @Binding var search: String
    let createPrompt: Prompt
    let openLibraryButton: LibraryButton
    var newTitle: String?
    var onNew: () -> Void = {}
    var newKinds: [String] = []
    var onNewKind: (String) -> Void = { _ in }
    var deleteTitle: String?
    var onDelete: (CompanionAssignmentItem) -> Void = { _ in }
    var owner = "bot"
    var avatar: ((CompanionAssignmentItem, CGFloat) -> AnyView)?
    var available: [CompanionAssignmentItem] {
        items.filter { !selectedIDs.contains($0.id) && SearchQuery.matches(search, [$0.name, $0.detail]) }
    }
    var body: some View {
        VStack(spacing: 12) {
            SearchField("Search \(title.lowercased())", text: $search)
            if items.isEmpty {
                createPrompt.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if available.isEmpty {
                Text(search.isEmpty ? "All \(title.lowercased()) added" : "No matching \(title.lowercased())")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(available) { item in
                            Button { selectedIDs.insert(item.id) } label: {
                                HStack(spacing: 12) {
                                    CompanionAssignmentAvatar(item: item, size: 32, custom: avatar)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).foregroundStyle(Color.primary)
                                        Text(item.state).font(.caption).foregroundStyle(Color.secondary)
                                    }
                                    Spacer()
                                    item.bots
                                    Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor)
                                }.padding(8).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(item.tooltip).accessibilityLabel("Add \(item.name) to \(owner)")
                            .accessibilityValue(item.bots?.users.usage ?? "")
                            .contextMenu {
                                if let deleteTitle { Button(deleteTitle, role: .destructive) { onDelete(item) } }
                            }
                        }
                    }
                }
            }
            HStack {
                if !newKinds.isEmpty {
                    Menu { ForEach(newKinds, id: \.self) { kind in Button(kind) { onNewKind(kind) } } } label: { Label("New", systemImage: "plus") }
                        .fixedSize().help(newTitle ?? "").accessibilityLabel(newTitle ?? "New")
                } else if let newTitle {
                    Button(action: onNew) { Label("New", systemImage: "plus") }.help(newTitle).accessibilityLabel(newTitle)
                }
                openLibraryButton
                Spacer()
            }
        }.padding(16).frame(width: 300, height: 280)
    }
}

struct CompanionAssignmentAvatar: View {
    let item: CompanionAssignmentItem
    let size: CGFloat
    var custom: ((CompanionAssignmentItem, CGFloat) -> AnyView)?
    var body: some View {
        if let custom { custom(item, size) } else { avatar }
    }

    private var avatar: some View {
        var agent = AgentRecord(displayName: item.name, accentSeed: 0)
        agent.avatarSymbolName = item.symbol
        agent.avatarColorIndex = abs(item.colour % BotAvatarPalette.gradients.count)
        agent.avatarImageData = item.icon
        return BotAvatar(agent: agent, size: size)
    }
}
