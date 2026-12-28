// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleCore

/// What the picker calls the bots and the group they join.
struct GroupMemberWords {
    var bot = "bot"
    var bots = "bots"
    var group = "group"
}

/// The same add/remove interface is used when creating and editing a group, in every app.
struct GroupMemberPicker: View {
    let agents: [AgentRecord]
    @Binding var selectedIDs: Set<UUID>
    /// The group's lead, made from a member's context menu; nil where a group can have no lead.
    var lead: Binding<UUID?>? = nil
    var words = GroupMemberWords()
    /// Where a bot runs, while the bots to choose from run in more than one place; nil otherwise.
    var place: (AgentRecord) -> String? = { _ in nil }
    /// A member in the grid, 48 points across, opening its profile.
    let member: (AgentRecord) -> AnyView
    /// A bot in the list to add from, 32 points across.
    let chooserPicture: (AgentRecord) -> AnyView
    @State private var showingAdd = false
    @State private var search = ""
    @State private var memberPendingRemoval: AgentRecord?

    /// The lead first; the rest keep their order.
    private var selected: [AgentRecord] {
        let members = agents.filter { selectedIDs.contains($0.id) }
        return members.filter { $0.id == lead?.wrappedValue } + members.filter { $0.id != lead?.wrappedValue }
    }
    /// Archived bots stay members until removed, but are never added.
    private var addable: [AgentRecord] { agents.filter { $0.archivedAt == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Members").font(.caption.weight(.semibold))
                Spacer()
                Button { search = ""; showingAdd = true } label: {
                    Label("Add \(words.bots.capitalized)", systemImage: "plus")
                }
                .disabled(addable.allSatisfy { selectedIDs.contains($0.id) })
                .popover(isPresented: $showingAdd, arrowEdge: .bottom) {
                    GroupMemberChooser(agents: addable, selectedIDs: $selectedIDs, search: $search, words: words, picture: chooserPicture,
                                       place: place)
                }
            }
            ScrollView {
                if selected.isEmpty {
                    Button { search = ""; showingAdd = true } label: {
                        VStack(spacing: 10) {
                            Image(systemName: "person.crop.circle.badge.plus").font(.largeTitle)
                            Text("Add \(words.bots) to this \(words.group)")
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(addable.isEmpty)
                    .help("Add \(words.bots.capitalized)")
                    .accessibilityLabel("Add \(words.bots) to this \(words.group)")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 12)], spacing: 16) {
                        ForEach(selected) { agent in
                            GroupMemberCell(agent: agent, isLead: lead?.wrappedValue == agent.id, words: words, member: member) {
                                memberPendingRemoval = agent
                            }
                            .frame(maxWidth: .infinity, alignment: .top)
                            .contextMenu {
                                if let lead {
                                    if lead.wrappedValue == agent.id {
                                        Button("Remove as Lead") { lead.wrappedValue = nil }
                                    } else {
                                        Button("Make Lead") { lead.wrappedValue = agent.id }
                                    }
                                }
                            }
                        }
                    }
                    .padding(12)
                }
            }
            // Grow with a few rows, then scroll rather than pushing the sheet's
            // header and action buttons outside the available window.
            .frame(minHeight: 140, maxHeight: 280)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        }
        .confirmationDialog(
            "Remove \(memberPendingRemoval?.displayName ?? words.bot) from \(words.group)?",
            isPresented: Binding(
                get: { memberPendingRemoval != nil },
                set: { if !$0 { memberPendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: memberPendingRemoval
        ) { agent in
            Button("Remove from \(words.group.capitalized)", role: .destructive) {
                selectedIDs.remove(agent.id)
                if lead?.wrappedValue == agent.id { lead?.wrappedValue = nil }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// One member in the grid: its picture with a button to remove it, and its name. The lead wears a star on its
/// picture, which takes no room, so marking one moves nothing around it.
struct GroupMemberCell: View {
    let agent: AgentRecord
    let isLead: Bool
    var words = GroupMemberWords()
    let member: (AgentRecord) -> AnyView
    let remove: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            member(agent)
                .grayscale(agent.archivedAt == nil ? 0 : 1)
                .accessibilityValue([isLead ? "Lead" : nil, agent.archivedAt == nil ? nil : "Archived"].compactMap { $0 }.joined(separator: ", "))
                .overlay(alignment: .bottomTrailing) {
                    if isLead {
                        Image(systemName: "star.circle.fill")
                            .font(.system(size: 17))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .padding(4)
                            .offset(x: 10, y: 8)
                            .help("Lead: hears your messages first")
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Button(action: remove) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 17))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color(nsColor: .darkGray))
                            .padding(4)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: 10, y: -8)
                    .help("Remove \(agent.displayName) from \(words.group)")
                    .accessibilityLabel("Remove \(agent.displayName) from \(words.group)")
                }
            Text(agent.displayName)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
    }
}

struct GroupMemberChooser: View {
    let agents: [AgentRecord]
    @Binding var selectedIDs: Set<UUID>
    @Binding var search: String
    var words = GroupMemberWords()
    let picture: (AgentRecord) -> AnyView
    /// Where a bot runs, while the bots to choose from run in more than one place; nil otherwise.
    var place: (AgentRecord) -> String? = { _ in nil }

    private var selected: [AgentRecord] { agents.filter { selectedIDs.contains($0.id) } }
    /// The bots not chosen yet, found by name or by the description under it.
    var available: [AgentRecord] {
        agents.filter { !selectedIDs.contains($0.id) && SearchQuery.matches(search, [$0.displayName, description(for: $0)]) }
    }

    private func description(for agent: AgentRecord) -> String? {
        let text = agent.publicDescription?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    var body: some View {
        VStack(spacing: 12) {
            TextField("Search \(words.bots)", text: $search)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(available) { agent in
                        Button {
                            selectedIDs.insert(agent.id)
                        } label: {
                            HStack(spacing: 12) {
                                picture(agent)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(agent.displayName)
                                            .foregroundStyle(Color.primary)
                                            .lineLimit(1)
                                            .layoutPriority(1)
                                        if let origin = place(agent) {
                                            Text(origin).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    if let description = description(for: agent) {
                                        Text(description).font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                }
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor)
                            }
                            .padding(8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add \(agent.displayName) to \(words.group)")
                        .accessibilityValue([place(agent), description(for: agent)].compactMap { $0 }.joined(separator: ", "))
                    }
                }
            }
            .overlay {
                if available.isEmpty {
                    Text(agents.isEmpty ? "No \(words.bots) available" : selected.count == agents.count ? "All \(words.bots) added" : "No matching \(words.bots)")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                }
            }
        }
        .padding(16)
        .frame(width: 300, height: 280)
    }
}
