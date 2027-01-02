// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubCore
import HubLink
import HubMac
import NoodleCore
import NoodleHubClient
import NoodleRuntimeSettings
import NoodleSettingsUI
import SwiftUI
import UniformTypeIdentifiers
import NoodleWallpaper

/// Settings > Hub: this Mac serving its owner's devices, and the Noodle Hubs it joined.
struct HubSettingsView: View {
    @Environment(NoodleStore.self) private var store

    var body: some View {
        Form {
            ThisMacHubSections(thisMac: store.thisMac, member: "bot",
                               conversations: store.conversations.filter { $0.archivedAt == nil },
                               look: SharedConversationLook(title: store.title(for:), detail: { conversation in
                                   // A group without a description is known by its bots.
                                   let about = store.publicDescription(for: conversation)
                                   guard about.isEmpty, conversation.kind == .group else { return about }
                                   return store.shownParticipants(for: conversation).map(\.displayName).joined(separator: ", ")
                               }) { conversation in
                                   AnyView(ConversationAvatar(participants: store.shownParticipants(for: conversation),
                                                              isGroup: conversation.kind == .group, size: 28))
                               })
            Section("Noodle Hubs") { JoinedHubRows() }
        }
        .formStyle(.grouped)
    }
}

/// Each Noodle Hub this Mac joined, then a row to join another.
private struct JoinedHubRows: View {
    @Environment(NoodleStore.self) private var store
    @State private var joining = false

    var body: some View {
        Group {
            ForEach(store.hubs.hubs) { pairing in
                HubRow(pairing: pairing)
            }
            joinRow
        }
        .onAppear { if store.pendingHubInvitation != nil { joining = true } }
        .onChange(of: store.pendingHubInvitation) { _, invitation in if invitation != nil { joining = true } }
        .sheet(isPresented: $joining) { HubJoinSheet().environment(store) }
    }

    private var joinRow: some View {
        HStack(alignment: .top, spacing: 12) {
            HubIcon()
            VStack(alignment: .leading, spacing: 6) {
                Text("Noodle Hub").fontWeight(.semibold)
                HStack(alignment: .firstTextBaseline) {
                    Text(OrganisationStatus.shared.allows(.hubConnections)
                         ? "Use the harnesses a Noodle Hub lends you, such as a friend’s or one of your own Macs."
                         : Organisation.managedText)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Join") {
                        store.hubs.clearJoinError()
                        joining = true
                    }
                    .buttonStyle(.accentLink)
                    .help("Join a Noodle Hub with an invitation")
                    .disabled(!OrganisationStatus.shared.allows(.hubConnections))
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct HubIcon: View {
    var body: some View {
        Image(systemName: "server.rack")
            .font(.system(size: 24))
            .foregroundStyle(.secondary)
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)
    }
}

/// One joined Hub: whether it answers, and what it lends.
private struct HubRow: View {
    @Environment(NoodleStore.self) private var store
    let pairing: HubPairing
    @State private var confirmingLeave = false
    @State private var showingArchived = false
    @State private var showingShares = false
    @State private var showingUsers = false
    @State private var showingCompanions = false
    @State private var editingPicture = false
    @State private var pictureProblem: String?

    private var mirror: HubMirror? { store.hubMirrors.first { $0.pairing === pairing } }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            HubIcon()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(pairing.hub?.name ?? "Noodle Hub").fontWeight(.semibold)
                    Spacer()
                    status
                }
                Text("Noodle Hub · \(pairing.status?.userName ?? pairing.hub?.userName ?? "")"
                     + (pairing.status.map { " · \($0.planName) plan" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let key = pairing.hub?.key {
                    Text("Hub key \(key.fingerprint)")
                        .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack(alignment: .firstTextBaseline) {
                    details
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    // A Hub from before pictures of people cannot keep one.
                    if pairing.status?.userID != nil {
                        Button("Your Picture…") { editingPicture = true }
                            .buttonStyle(.accentLink)
                    }
                    if pairing.status?.isAdmin == true {
                        if pairing.status?.acceptsNoodlets != nil {
                            Button("Shared Noodlets…") { showingShares = true }.buttonStyle(.accentLink)
                        }
                        Button("Users") { showingUsers = true }
                            .buttonStyle(.accentLink)
                    }
                    if let mirror, case let archived = store.archivedConversations(on: mirror), !archived.isEmpty {
                        Button("Archived (\(archived.count))") { showingArchived = true }
                            .buttonStyle(.accentLink)
                    }
                    if mirror != nil {
                        Button("Computers & Browsers…") { showingCompanions = true }
                            .buttonStyle(.accentLink)
                    }
                    Button("Leave") { confirmingLeave = true }
                        .buttonStyle(.accentLink)
                }
                if let hosting = mirror?.hosting, pairing.status?.takesHostedQuestions == true || hosting.passesQuestions {
                    Toggle(isOn: Binding(get: { hosting.passesQuestions }, set: { passes in
                        do { try hosting.setPassesQuestions(passes) } catch { store.errorMessage = error.localizedDescription }
                    })) {
                        Text("Answer permission questions through this Hub")
                        Text("Only for a Hub you trust. Whoever runs it could answer for you.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 4)
        .sheet(isPresented: $showingArchived) {
            if let mirror { HubArchivedSheet(hubName: pairing.hub?.name ?? "Noodle Hub", mirror: mirror).environment(store) }
        }
        .sheet(isPresented: $showingShares) {
            NavigationStack {
                SharedNoodletAdministration(hub: NoodletDestination(pairing) { try? await mirror?.library.refresh() })
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingShares = false } } }
            }.frame(width: 480, height: 420)
        }
        .sheet(isPresented: $showingUsers) {
            HubUsersSheet(hubName: pairing.hub?.name ?? "Noodle Hub", pairing: pairing, mirror: mirror)
        }
        .sheet(isPresented: $showingCompanions) {
            if let mirror { HubCompanionsSheet(hubName: pairing.hub?.name ?? "Noodle Hub", mirror: mirror).environment(store) }
        }
        .sheet(isPresented: $editingPicture) {
            HubPictureEditor(pairing: pairing) { pictureProblem = $0 }
                .noodleSheetSizing()
        }
        .alert("Your Picture Was Not Changed", isPresented: Binding(get: { pictureProblem != nil }, set: { if !$0 { pictureProblem = nil } })) {
            Button("OK") {}
        } message: {
            Text(pictureProblem ?? "")
        }
        .task(id: pairing.hub?.key) { await pairing.refresh() }
        .alert("Leave \(pairing.hub?.name ?? "Hub")?", isPresented: $confirmingLeave) {
            Button("Leave", role: .destructive) { store.leaveHub(pairing) }
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: {
            Text("Its bots stay on the Hub for your other devices. Joining again needs a new invitation.")
        }
    }

    @ViewBuilder private var status: some View {
        if pairing.isWorking {
            SettingsStatusLabel(title: "Connecting…", systemImage: "circle.dotted", color: .secondary)
        } else if pairing.error != nil {
            SettingsStatusLabel(title: "Not connected", systemImage: "exclamationmark.circle.fill", color: .orange)
        } else {
            SettingsStatusLabel(title: "Connected", systemImage: "checkmark.circle.fill", color: .green)
                .help(pairing.endpoint.map { "Connected via \($0.description)" } ?? "")
        }
    }

    @ViewBuilder private var details: some View {
        if let error = pairing.error {
            Text(error).foregroundStyle(.orange).textSelection(.enabled)
        } else if let status = pairing.status {
            Text(status.harnesses.isEmpty ? "Your plan lends no harnesses"
                 : "Lends " + status.harnesses.map { harness in
                     harness.profileName.map { "\(harness.providerName) (\($0))" } ?? harness.providerName
                 }.joined(separator: ", "))
        }
    }
}

/// Someone's picture on a Hub, or their initials on a colour while they have chosen none.
struct PersonBadge: View {
    let name: String
    let avatar: LinkAvatar?
    let id: UUID
    let size: CGFloat

    var body: some View {
        let avatar = avatar ?? .standard(for: id)
        IconBadge(appearance: IconAppearance(symbol: avatar.symbol, colour: avatar.colour, image: avatar.image),
                  symbol: "person.fill", size: size, showsShadow: false, initials: LinkAvatar.initials(of: name))
    }
}

/// This Mac's user's picture on a Hub, as everyone there sees it, as Noodle Mobile edits it.
private struct HubPictureEditor: View {
    let pairing: HubPairing
    let failed: (String) -> Void

    var body: some View {
        let current = pairing.avatar ?? .standard(for: pairing.status?.userID)
        IconEditorSheet(
            title: "Your Picture",
            icon: Binding(
                get: { IconAppearance(symbol: current.symbol, colour: current.colour, image: current.image) },
                set: { icon in
                    // The digest of the photo the Hub has, so it is not sent again.
                    let kept = icon.iconImage != nil && icon.iconImage == current.image
                    let avatar = LinkAvatar(symbol: icon.iconSymbol, colour: icon.iconColour, image: icon.iconImage,
                                            imageDigest: kept ? current.imageDigest : nil)
                    guard avatar != current else { return }
                    Task {
                        do { try await pairing.setAvatar(avatar) } catch { failed(error.localizedDescription) }
                    }
                }
            ),
            symbol: "person.fill",
            symbols: ["person.fill", "face.smiling", "star.fill", "heart.fill", "leaf.fill", "pawprint.fill",
                      "music.note", "gamecontroller.fill", "book.fill", "cup.and.saucer.fill", "sun.max.fill"],
            encoding: .jpeg(quality: 0.86),
            initials: LinkAvatar.initials(of: pairing.status?.userName ?? pairing.hub?.userName ?? ""),
            takesPhotos: true
        )
    }
}

/// One joined Hub's archived bots and groups, each with Unarchive, as in Noodle Mobile.
private struct HubArchivedSheet: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let hubName: String
    let mirror: HubMirror

    var body: some View {
        let archived = store.archivedConversations(on: mirror)
        VStack(spacing: 0) {
            HStack {
                Text("Archived on \(hubName)").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.sheetHeader).keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            Form {
                if archived.isEmpty {
                    Text("Nothing archived").foregroundStyle(.secondary)
                }
                ForEach(archived) { conversation in
                    HStack(spacing: 12) {
                        ConversationAvatar(participants: store.shownParticipants(for: conversation),
                                           isGroup: conversation.kind == .group, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.title(for: conversation))
                            Text(conversation.kind == .group ? "Group" : "Bot").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Unarchive") { store.unarchive(conversation) }
                            .buttonStyle(.accentLink)
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 420, height: 360)
        .noodleSheetSizing()
    }
}

/// This Mac's user's computers and browsers on a Hub, whichever bots have them, as in Noodle Mobile:
/// each renamed and described, or deleted.
private struct HubCompanionsSheet: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let hubName: String
    let mirror: HubMirror
    @State private var kind = Kind.computers
    /// The lists the Hub gave: one that keeps no computers or browsers, or cannot list them now, shows none.
    @State private var listed: [Kind] = []
    @State private var loading = true
    @State private var problem: String?
    @State private var editing: Item?
    @State private var deleting: Item?

    enum Kind { case computers, browsers }

    struct Item: Identifiable {
        let id: UUID
        let kind: Kind
        let name: String
        let description: String?
        /// Under its name: its description, or else what it is doing.
        let detail: String?
        let avatar: CompanionAssignmentItem
        let botIDs: [UUID]
    }

    private var items: [Item] {
        switch kind {
        case .computers:
            mirror.computers.map {
                Item(id: $0.id, kind: .computers, name: $0.name, description: $0.description, detail: $0.description ?? $0.state,
                     avatar: CompanionAssignmentItem(id: $0.id, name: $0.name, state: $0.state, symbol: $0.symbol, colour: $0.colour, icon: $0.icon),
                     botIDs: $0.botIDs)
            }
        case .browsers:
            mirror.browsers.map {
                Item(id: $0.id, kind: .browsers, name: $0.name, description: $0.description,
                     detail: $0.description ?? ($0.paused ? "Paused" : nil),
                     avatar: CompanionAssignmentItem(id: $0.id, name: $0.name, state: "", symbol: $0.symbol, colour: $0.colour, icon: $0.icon),
                     botIDs: $0.botIDs)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Computers & Browsers on \(hubName)").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.sheetHeader).keyboardShortcut(.defaultAction)
            }
            .padding(16)
            if listed.count > 1 {
                Picker("Show", selection: $kind) {
                    Text("Computers").tag(Kind.computers)
                    Text("Browsers").tag(Kind.browsers)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.bottom, 12)
            }
            Divider()
            Form {
                if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if listed.contains(kind), items.isEmpty {
                    Text(kind == .computers ? "No computers on this Hub" : "No browsers on this Hub").foregroundStyle(.secondary)
                }
                if listed.contains(kind) {
                    ForEach(items) { row($0) }
                }
                if let problem {
                    Text(problem).foregroundStyle(.orange).textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 460, height: 420)
        .noodleSheetSizing()
        .task { await load() }
        .sheet(item: $editing) { item in
            HubCompanionEditor(title: item.kind == .computers ? "Edit Computer" : "Edit Browser", name: item.name,
                               description: item.description ?? "") { name, description in
                switch item.kind {
                case .computers: _ = try await mirror.updateComputer(item.id, with: LinkComputerDraft(name: name, description: description))
                case .browsers: _ = try await mirror.updateBrowser(item.id, with: LinkBrowserDraft(name: name, description: description))
                }
            }
        }
        .alert("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { item in
            Button("Delete", role: .destructive) { delete(item) }
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { item in
            Text(deletionSummary(item))
        }
    }

    private func row(_ item: Item) -> some View {
        HStack(spacing: 10) {
            CompanionAssignmentAvatar(item: item.avatar, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                if let detail = item.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            bots(for: item)
            Menu {
                if item.kind == .computers, !HubComputerPart.offered(card: false, kept: mirror.computers.first { $0.id == item.id },
                                                                    status: mirror.pairing.status).isEmpty {
                    Button("Open") { store.surfacePanels.open(computer: item.id, on: mirror, title: item.name, store: store) }
                    Divider()
                }
                Button("Edit…") { editing = item }
                Divider()
                Button("Delete", role: .destructive) { deleting = item }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("\(item.name) Actions")
        }
    }

    /// Lists both again; a Hub that keeps neither says why.
    private func load() async {
        defer { loading = false }
        var listed: [Kind] = [], failure: Error?
        if mirror.offersComputers {
            do { try await mirror.refreshComputers(); listed.append(.computers) } catch { failure = error }
        }
        if mirror.offersBrowsers {
            do { try await mirror.refreshBrowsers(); listed.append(.browsers) } catch { failure = failure ?? error }
        }
        self.listed = listed
        if let first = listed.first, !listed.contains(kind) { kind = first }
        problem = listed.isEmpty ? failure?.localizedDescription : nil
    }

    private func bots(for item: Item) -> CompanionBots {
        CompanionBots(ids: item.botIDs, agents: store.agents, local: mirror.localAgentID(remote:))
    }

    private func deletionSummary(_ item: Item) -> String {
        let bots = bots(for: item).users.names
        return item.kind == .computers ? LinkComputer.deletionSummary(bots: bots) : LinkBrowser.deletionSummary(bots: bots)
    }

    private func delete(_ item: Item) {
        problem = nil
        Task {
            do {
                switch item.kind {
                case .computers: try await mirror.deleteComputer(item.id)
                case .browsers: try await mirror.deleteBrowser(item.id)
                }
            } catch { problem = error.localizedDescription }
        }
    }
}

/// A computer's or browser's name and description, saved on the Hub; an empty description clears it.
private struct HubCompanionEditor: View {
    let title: String
    let save: (_ name: String, _ description: String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var description: String
    @State private var saving = false
    @State private var failure: String?

    init(title: String, name: String, description: String, save: @escaping (_ name: String, _ description: String) async throws -> Void) {
        self.title = title
        self.save = save
        _name = State(initialValue: name)
        _description = State(initialValue: description)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.sheetHeader).keyboardShortcut(.cancelAction).disabled(saving)
                Spacer()
                Text(title).font(.headline)
                Spacer()
                Button("Save", action: submit).buttonStyle(.sheetHeader).keyboardShortcut(.defaultAction)
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(16)
            Divider()
            Form {
                TextField("Name", text: $name)
                TextField("Description", text: $description, prompt: Text("Optional"), axis: .vertical).lineLimit(2...4)
                if let failure { Text(failure).font(.caption).foregroundStyle(.red) }
            }.formStyle(.grouped).disabled(saving)
        }
        .frame(width: 420)
        .noodleSheetSizing()
    }

    private func submit() {
        saving = true
        failure = nil
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            defer { saving = false }
            do {
                try await save(name, description)
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}

/// A Hub's users, for an admin there: those who are not admins can be changed as on the Hub itself.
private struct HubUsersSheet: View {
    @Environment(\.dismiss) private var dismiss
    let hubName: String
    let mirror: HubMirror?
    @State private var users: HubUsers
    @State private var naming: Naming?
    @State private var name = ""
    @State private var removing: LinkUser?
    @State private var removingDevice: LinkUserDevice?
    @State private var inviting: LinkInvitation?

    /// Adding someone, or renaming them.
    private enum Naming {
        case add
        case rename(LinkUser)
    }

    init(hubName: String, pairing: HubPairing, mirror: HubMirror?) {
        self.hubName = hubName
        self.mirror = mirror
        _users = State(initialValue: HubUsers(pairing: pairing))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Users on \(hubName)").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.sheetHeader).keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            Form {
                if !users.isLoaded {
                    ProgressView().frame(maxWidth: .infinity)
                }
                ForEach(users.users) { user in
                    userRow(user)
                    ForEach(user.devices) { device in deviceRow(device, of: user) }
                }
                if let error = users.error {
                    Text(error).foregroundStyle(.orange).textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Add User…") {
                    name = ""
                    naming = .add
                }
                .disabled(!users.isLoaded)
            }
            .padding(16)
        }
        .frame(width: 460, height: 420)
        .noodleSheetSizing()
        // Loads when opened, and again whenever the Hub says its users changed.
        .task(id: mirror?.usersChanges) { await users.load() }
        .alert(namingTitle, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button(namingButton) { save(naming) }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Remove \(removing?.name ?? "User")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { user in
            Button("Remove", role: .destructive) { Task { await users.remove(user) } }
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { user in
            Text("“\(user.name)”, their devices and their bots are removed from \(hubName).")
        }
        .alert("Remove \(removingDevice?.name ?? "Device")?", isPresented: Binding(get: { removingDevice != nil }, set: { if !$0 { removingDevice = nil } }),
               presenting: removingDevice) { device in
            Button("Remove", role: .destructive) { Task { await users.remove(device) } }
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { device in
            Text("“\(device.name)” can no longer reach \(hubName) until it joins again.")
        }
        .sheet(isPresented: Binding(get: { inviting != nil }, set: { if !$0 { inviting = nil } })) {
            if let inviting { HubInvitationSheet(access: nil, user: nil, invitation: inviting) }
        }
    }

    private var namingTitle: String {
        if case .rename = naming { "Rename User" } else { "New User" }
    }

    private var namingButton: String {
        if case .rename = naming { "Rename" } else { "Add" }
    }

    private func save(_ naming: Naming?) {
        let name = name
        Task {
            switch naming {
            case .add: _ = await users.add(named: name)
            case .rename(let user): await users.rename(user, to: name)
            case nil: break
            }
        }
    }

    private func userRow(_ user: LinkUser) -> some View {
        HStack(spacing: 10) {
            PersonBadge(name: user.name, avatar: user.avatar, id: user.id, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(user.name).lineLimit(1)
                    ForEach(user.tags) { UserTag(tag: $0) }
                }
                Text(users.planName(of: user) ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            // Admins are managed on the Hub itself, so their rows only show them.
            if !user.isAdmin {
                Button("Invite") { Task { inviting = await users.invite(user) } }
                    .buttonStyle(.accentLink)
                Menu {
                    Picker("Plan", selection: Binding(
                        get: { user.plan },
                        set: { plan in Task { await users.move(user, to: plan) } }
                    )) {
                        ForEach(users.plans) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                    Divider()
                    Toggle("Can Pair Devices", isOn: Binding(
                        get: { user.canPairDevices },
                        set: { on in Task { await users.setCanPairDevices(on, for: user) } }
                    ))
                    Divider()
                    Button("Rename…") {
                        name = user.name
                        naming = .rename(user)
                    }
                    Button("Remove", role: .destructive) { removing = user }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("User Actions")
            }
        }
    }

    private func deviceRow(_ device: LinkUserDevice, of user: LinkUser) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "laptopcomputer").foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).lineLimit(1)
                Group {
                    if device.isConnected {
                        Text("Connected")
                    } else if let lastSeen = device.lastSeen {
                        Text("Last seen \(lastSeen, format: .relative(presentation: .named))")
                    } else {
                        Text("Paired \(device.paired, format: .relative(presentation: .named))")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !user.isAdmin {
                Button("Remove") { removingDevice = device }
                    .buttonStyle(.accentLink)
            }
        }
        .padding(.leading, 32)
    }
}

/// Takes an invitation typed or pasted as a link, or read from a picture or the camera.
struct HubJoinSheet: View {
    @Environment(NoodleStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var invitation = ""
    @State private var scanning = false
    @State private var problem: String?
    @State private var dropTargeted = false

    private var hubs: HubMemberships { store.hubs }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Join Noodle Hub").font(.title2.bold())
                TextField("Invitation", text: $invitation, prompt: Text("noodle://join-hub?…"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(join)
                if let parsed = try? LinkInvitation(text: invitation) {
                    Text("Hub key \(parsed.hubKey.fingerprint)")
                        .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack {
                    Button("Paste", action: paste)
                    Button("Choose Image…", action: chooseImage)
                    Button(scanning ? "Stop Camera" : "Scan with Camera") { scanning.toggle() }
                    Spacer()
                }
                if scanning {
                    QRCameraView { code in
                        scanning = false
                        invitation = code
                        join()
                    } failed: { message in
                        scanning = false
                        problem = message
                    }
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                if let message = problem ?? hubs.joinError {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(24)
            Divider()
            HStack {
                if hubs.isJoining { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Join", action: join)
                    .keyboardShortcut(.defaultAction)
                    .disabled(hubs.isJoining || invitation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        .frame(width: 460)
        .noodleSheetSizing()
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3).padding(4)
            }
        }
        .onDrop(of: [.image, .fileURL], isTargeted: $dropTargeted, perform: drop)
        .onAppear {
            if let pending = store.pendingHubInvitation {
                store.pendingHubInvitation = nil
                invitation = pending
            }
        }
    }

    private func join() {
        let text = invitation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !hubs.isJoining else { return }
        problem = nil
        Task {
            await store.joinHub(text)
            if hubs.joinError == nil { dismiss() }
        }
    }

    /// A copied link, or a copied picture of the QR code.
    private func paste() {
        let pasteboard = NSPasteboard.general
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            invitation = text
            join()
        } else if let image = NSImage(pasteboard: pasteboard) {
            read(image)
        } else {
            problem = "The clipboard holds no invitation."
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
        read(image)
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.canLoadObject(ofClass: NSImage.self) {
            _ = provider.loadObject(ofClass: NSImage.self) { image, _ in
                guard let image = image as? NSImage else { return }
                Task { @MainActor in read(image) }
            }
            return true
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url, let image = NSImage(contentsOf: url) else { return }
            Task { @MainActor in read(image) }
        }
        return true
    }

    private func read(_ image: NSImage) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            problem = "The picture could not be read."
            return
        }
        do {
            invitation = try LinkInvitation(image: cgImage).url().absoluteString
            join()
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// The Mac's camera, reporting the first QR code it sees.
private struct QRCameraView: View {
    let found: @MainActor (String) -> Void
    let failed: @MainActor (String) -> Void

    var body: some View {
        let found = found
        // Mac cameras offer no QR metadata, so frames are read like a chosen picture.
        CameraView(unreadable: "The camera cannot read QR codes.") { frame in
            guard let invitation = try? LinkInvitation(frame: frame) else { return true }
            let text = invitation.url().absoluteString
            DispatchQueue.main.async { MainActor.assumeIsolated { found(text) } }
            return false
        } failed: { failed($0) }
    }
}

/// Admin in the accent colour or Suspended in orange, beside a person's name in Users, as on the Hub.
private struct UserTag: View {
    let tag: LinkUserTag

    var body: some View {
        Text(tag.title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(tag == .admin ? Color.accentColor : Color.orange, in: Capsule())
            .fixedSize()
    }
}
