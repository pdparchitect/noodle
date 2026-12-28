// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubCore
import HubLink
import HubMac
import NoodleCore
import NoodleSettingsUI
import SwiftUI

/// Settings › Hub › This Mac, the same in every app that serves its owner's devices: whether they can
/// reach this Mac, which have joined, and which bots and groups they see. Sections of a grouped form.
public struct ThisMacHubSections: View {
    let thisMac: ThisMacHub
    /// What the app calls its bots, such as "bot" or "agent".
    let member: String
    let conversations: [BotConversation]
    let look: SharedConversationLook

    /// `conversations` are the app's own groups and its bots' own conversations, unarchived, in the order it lists
    /// them; `look` shows each as the app does.
    public init(thisMac: ThisMacHub, member: String, conversations: [BotConversation], look: SharedConversationLook) {
        self.thisMac = thisMac
        self.member = member
        self.conversations = conversations
        self.look = look
    }

    public var body: some View {
        Section("This Mac") {
            ThisMacRows(thisMac: thisMac, member: member, conversations: conversations.filter { conversation in
                conversation.guest == nil && !thisMac.isKeptOff(conversation.id)
                    && !conversation.participantIDs.isEmpty && conversation.participantIDs.allSatisfy { !thisMac.isHidden($0) }
            }, look: look)
        }
    }
}

/// How an app shows one of its conversations among what to share: its name, a line saying what it is, and its picture.
public struct SharedConversationLook {
    let title: (BotConversation) -> String
    let detail: (BotConversation) -> String
    let picture: (BotConversation) -> AnyView

    public init(title: @escaping (BotConversation) -> String, detail: @escaping (BotConversation) -> String,
                picture: @escaping (BotConversation) -> AnyView) {
        self.title = title
        self.detail = detail
        self.picture = picture
    }
}

/// Whether the owner's phone and other Macs can reach this Mac, which have joined, and what they see.
private struct ThisMacRows: View {
    let thisMac: ThisMacHub
    let member: String
    let conversations: [BotConversation]
    let look: SharedConversationLook
    @State private var inviting: LinkInvitation?
    @State private var removing: HubDevice?
    @State private var choosing = false

    var body: some View {
        Toggle(isOn: Binding(get: { thisMac.isOn }, set: { on in Task { await thisMac.setOn(on) } })) {
            Text("Let My Devices Reach This Mac")
            Text(OrganisationStatus.shared.allows(.hubHosting)
                 ? "Your phone and other Macs talk to the \(member)s here as they would a Noodle Hub’s. The Mac stays awake while this is on."
                 : Organisation.managedText)
        }
        .disabled(!OrganisationStatus.shared.allows(.hubHosting))
        if let hub = thisMac.hub {
            HubLinkRows(link: hub.link)
            Picker("Share", selection: Binding(get: { hub.access.sharing.onlyChosen }, set: { onlyChosen in
                var sharing = hub.access.sharing
                sharing.onlyChosen = onlyChosen
                hub.setSharing(sharing)
            })) {
                Text("Everything").tag(false)
                Text("Only What I Choose").tag(true)
            }
            if hub.access.sharing.onlyChosen {
                LabeledContent("Shared") {
                    HStack(spacing: 10) {
                        Text(sharedCount(hub))
                        Button("Choose…") { choosing = true }
                    }
                }
                .sheet(isPresented: $choosing) {
                    ShareChoiceSheet(hub: hub, member: member, conversations: conversations, look: look)
                }
            }
            ForEach(hub.access.devices) { device in deviceRow(device, hub: hub) }
            HStack {
                Spacer()
                Button("Add Device…") { inviting = try? hub.link.invite(hub.owner) }
                    .disabled((try? hub.link.key) == nil || hub.link.state == .stopped || hub.link.state == .starting)
            }
            .sheet(isPresented: Binding(get: { inviting != nil }, set: { if !$0 { inviting = nil } })) {
                if let inviting { HubInvitationSheet(access: hub.access, user: hub.owner, invitation: inviting, title: "Add a Device") }
            }
            .alert("Remove \(removing?.name ?? "Device")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                   presenting: removing) { device in
                Button("Remove", role: .destructive) { hub.access.remove(device) }
                Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: { device in
                Text("“\(device.name)” can no longer reach this Mac until it joins again.")
            }
        }
    }

    /// How many of the groups and bots devices see, a chosen group's bots counted with it.
    private func sharedCount(_ hub: PersonalHub) -> String {
        let sharing = hub.access.sharing
        return "\(conversations.filter { sharing.shows($0, among: conversations) }.count) of \(conversations.count)"
    }

    private func deviceRow(_ device: HubDevice, hub: PersonalHub) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone").foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).lineLimit(1)
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    if hub.link.isConnected(device) {
                        Text("Connected")
                    } else if let lastSeen = device.lastSeen {
                        Text("Last seen \(lastSeen, format: .relative(presentation: .named))")
                    } else {
                        Text("Joined \(device.paired, format: .relative(presentation: .named))")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Remove") { removing = device }
        }
    }
}

/// The groups, then the bots, each with a switch. A chosen group's bots are shared with it.
private struct ShareChoiceSheet: View {
    let hub: PersonalHub
    let member: String
    let conversations: [BotConversation]
    let look: SharedConversationLook
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let groups = conversations.filter { $0.kind == .group }, bots = conversations.filter { $0.kind == .direct }
        VStack(spacing: 0) {
            Form {
                if !groups.isEmpty {
                    Section("Groups") { ForEach(groups) { row($0) } }
                }
                if !bots.isEmpty {
                    Section(member.prefix(1).uppercased() + member.dropFirst() + "s") { ForEach(bots) { row($0) } }
                }
            }
            .formStyle(.grouped)
            .frame(height: 420)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        .frame(width: 480)
        .noodleSheetSizing()
    }

    @ViewBuilder private func row(_ conversation: BotConversation) -> some View {
        let id = conversation.kind == .group ? conversation.id : conversation.participantIDs[0]
        let sharing = hub.access.sharing
        let withGroup = conversation.kind == .direct && !sharing.chosen.contains(id) && sharing.shows(conversation, among: conversations)
        Toggle(isOn: withGroup ? .constant(true) : Binding(get: { hub.access.sharing.chosen.contains(id) }, set: { on in
            var sharing = hub.access.sharing
            if on { sharing.chosen.insert(id) } else { sharing.chosen.remove(id) }
            hub.setSharing(sharing)
        })) {
            HStack(spacing: 10) {
                look.picture(conversation).frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(look.title(conversation)).lineLimit(1)
                    let detail = look.detail(conversation)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
            }
        }
        .disabled(withGroup)
        .help(withGroup ? "Shared with its group" : "")
    }
}

/// A conversation menu's checkmark while the owner shares only what they choose with their devices. A bot shared
/// with its group stays checked.
public struct ShareWithDevicesToggle: View {
    let thisMac: ThisMacHub
    let conversation: BotConversation
    /// The app's conversations, whose groups decide which bots are shared with them.
    let conversations: [BotConversation]

    public init(thisMac: ThisMacHub, conversation: BotConversation, conversations: [BotConversation]) {
        self.thisMac = thisMac
        self.conversation = conversation
        self.conversations = conversations
    }

    public var body: some View {
        if let hub = thisMac.hub, hub.access.sharing.onlyChosen, conversation.guest == nil, !thisMac.isKeptOff(conversation.id),
           let id = conversation.kind == .group ? conversation.id : conversation.participantIDs.first,
           conversation.participantIDs.allSatisfy({ !hub.bots.isHidden($0) }) {
            let sharing = hub.access.sharing
            let shown = sharing.shows(conversation, among: conversations)
            Toggle("Share With My Devices", isOn: Binding(get: { shown }, set: { on in
                var sharing = hub.access.sharing
                if on { sharing.chosen.insert(id) } else { sharing.chosen.remove(id) }
                hub.setSharing(sharing)
            }))
            .disabled(shown && !sharing.chosen.contains(id))
        }
    }
}
