// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AuthenticationServices
import AVKit
import HubLink
import SwiftUI
import Surface

/// Where a tool connection's sign-in comes back to this phone.
private let signInScheme = "noodle-mobile"

extension HubChats {
    /// Each list loads whether or not the others do, so a Hub that cannot say one still shows the rest. Throws the first
    /// failure, once all were tried.
    func loadTools() async throws {
        try await LibrarySync.together([loadConnections, loadComputers, loadBrowsers])
    }

    func loadConnections() async throws {
        guard case .connections(let listed) = try await pairing.request(.connections) else { throw LinkError("The Hub sent an unexpected answer.") }
        if connections != listed { connections = listed }
        toolCards.updated(listed)
    }

    func loadComputers() async throws {
        guard case .computers(let listed) = try await pairing.request(.computers) else { throw LinkError("The Hub sent an unexpected answer.") }
        let kept = pairing.keptPictures(listed)
        if computers != kept { computers = kept; saveCache() }
        keptComputers.listed(listed.map(\.id))
        // Their icons come after them, each fetched once.
        Task { await pairing.fetchPictures(listed); if computers.map(\.id) == listed.map(\.id) { computers = pairing.keptPictures(computers) } }
    }

    func loadBrowsers() async throws {
        guard case .browsers(let listed) = try await pairing.request(.browsers) else { throw LinkError("The Hub sent an unexpected answer.") }
        let kept = pairing.keptPictures(listed)
        if browsers != kept { browsers = kept; saveCache() }
        keptBrowsers.listed(listed.map(\.id))
        Task { await pairing.fetchPictures(listed); if browsers.map(\.id) == listed.map(\.id) { browsers = pairing.keptPictures(browsers) } }
    }

    /// What was shared in a conversation and can still be opened, newest first: a computer or browser leaves when it is
    /// deleted, and a computer, browser or noodlet while the Hub leaves them out, as on the Mac.
    func shared(in messages: [LinkMessage]) -> [LinkAttachment] {
        LinkAttachment.shared(newestFirst: messages.reversed().flatMap(\.attachments)).filter { attachment in
            guard let id = attachment.url?.host.flatMap({ UUID(uuidString: $0) }) else { return true }
            return switch attachment.liveKind {
            case .computer: offersComputers && keptComputers.mayHave(id)
            case .browser: offersBrowsers && keptBrowsers.mayHave(id)
            case .noodlet: offersNoodlets
            case nil: true
            }
        }
    }

    // MARK: Connections

    func newConnection(_ preset: LinkToolPreset, id: UUID) -> LinkConnectionDraft {
        LinkConnectionDraft(id: id, name: availableName(preset.name, retrying: id), endpoint: preset.endpoint,
                            description: preset.summary, instructions: preset.instructions)
    }

    /// Every addition is its own account, so a second Notion is "Notion 2".
    private func availableName(_ name: String, retrying id: UUID) -> String {
        if let saved = connections.first(where: { $0.id == id }) { return saved.draft.name }
        let taken = connections.map(\.draft.name)
        var candidate = name, suffix = 2
        while taken.contains(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame }) {
            candidate = "\(name) \(suffix)"
            suffix += 1
        }
        return candidate
    }

    @discardableResult func saveConnection(_ draft: LinkConnectionDraft) async throws -> LinkConnection {
        guard case .connection(let saved) = try await pairing.request(.saveConnection(draft)) else { throw LinkError("The Hub sent an unexpected answer.") }
        try await loadConnections()
        return saved
    }

    func deleteConnection(_ connection: LinkConnection) async throws {
        guard case .done = try await pairing.request(.deleteConnection(id: connection.id)) else {
            throw LinkError("The Hub did not confirm the deletion.")
        }
        try await loadConnections()
    }

    /// Asks the Hub to sign a connection in; it sends back the page to open, which `signIn(_:page:)` shows.
    func startSignIn(_ connection: LinkConnection) async throws {
        toolCards.starting(connection.id)
        try await pairing.signIn(connectionID: connection.id, redirect: URL(string: "\(signInScheme)://mcp/oauth/callback")!)
    }

    /// Shows the sign-in page in the phone's browser and hands the Hub the address it came back to.
    func signIn(_ id: UUID, page: URL) async {
        do {
            guard pairing.takeSignInPage(for: id, url: page) else {
                throw LinkError("Noodle did not open a sign-in page it had not asked for.")
            }
            guard !toolCards.cancelledBeforeOpening(id) else { return }
            let callback = try await SignInBrowser.open(page, scheme: signInScheme, connection: id)
            _ = try await pairing.request(.finishSignIn(connectionID: id, callback: callback))
        } catch {
            let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            if toolCards.browserFailed(id, error: cancelled ? CancellationError() : error) { return }
            self.error = error.localizedDescription
        }
    }

    /// The services the Hub offers ready to connect.
    func toolCatalog() async throws -> [LinkToolPreset] {
        guard case .toolCatalog(let presets) = try await pairing.request(.toolCatalog) else { throw LinkError("The Hub sent an unexpected answer.") }
        return presets
    }

    // MARK: Computers and browsers

    func computerTemplates() async throws -> [LinkComputerTemplate] {
        guard case .computerTemplates(let templates) = try await pairing.request(.computerTemplates) else {
            throw LinkError("The Hub sent an unexpected answer.")
        }
        return templates
    }

    /// Makes a computer, which may first download its image; the Hub says when it is ready.
    func createComputer(_ draft: LinkComputerDraft) async throws -> LinkComputer {
        let id = UUID()
        let made = try await withCheckedThrowingContinuation { continuation in
            making[id] = continuation
            Task {
                do { _ = try await pairing.request(.createComputer(requestID: id, draft)) }
                catch { making.removeValue(forKey: id)?.resume(throwing: error) }
            }
        }
        try await loadComputers()
        return made
    }

    /// Renames and describes a computer; an empty description clears it.
    func updateComputer(_ computer: LinkComputer, name: String, description: String) async throws {
        _ = try await pairing.request(.updateComputer(id: computer.id, LinkComputerDraft(name: name, description: description)))
        try await loadComputers()
    }

    func deleteComputer(_ computer: LinkComputer) async throws {
        _ = try await pairing.request(.deleteComputer(id: computer.id))
        try await loadComputers()
    }

    func createBrowser(named name: String) async throws {
        _ = try await pairing.request(.createBrowser(LinkBrowserDraft(name: name)))
        try await loadBrowsers()
    }

    /// Renames and describes a browser; an empty description clears it.
    func updateBrowser(_ browser: LinkBrowser, name: String, description: String) async throws {
        _ = try await pairing.request(.updateBrowser(id: browser.id, LinkBrowserDraft(name: name, description: description)))
        try await loadBrowsers()
    }

    func deleteBrowser(_ browser: LinkBrowser) async throws {
        _ = try await pairing.request(.deleteBrowser(id: browser.id))
        try await loadBrowsers()
    }

    func users(of ids: [UUID], editing: UUID? = nil) -> CompanionUsers {
        CompanionUsers(botIDs: ids, editing: editing) { agent($0)?.name }
    }

    /// What deleting one of this user's connections, computers or browsers does, naming the bots that lose it.
    func deletionSummary(_ kind: HubTool, _ id: UUID) -> String {
        func bots(_ ids: [UUID]?) -> [String] { users(of: ids ?? []).names }
        return switch kind {
        case .connection: LinkConnection.deletionSummary(bots: bots(connections.first { $0.id == id }?.botIDs))
        case .computer: LinkComputer.deletionSummary(bots: bots(computers.first { $0.id == id }?.botIDs))
        case .browser: LinkBrowser.deletionSummary(bots: bots(browsers.first { $0.id == id }?.botIDs))
        }
    }

    // MARK: Assignments

    /// Gives a bot one of this user's connections, computers or browsers, or takes it away.
    func toggle(_ kind: HubTool, _ id: UUID, for agent: LinkBot) async throws {
        switch kind {
        case .connection:
            var ids = Set(connections.filter { $0.botIDs.contains(agent.id) }.map(\.id))
            if ids.remove(id) == nil { ids.insert(id) }
            _ = try await pairing.request(.assignConnections(botID: agent.id, connectionIDs: Array(ids)))
            try await loadConnections()
        case .computer:
            var ids = Set(computers.filter { $0.botIDs.contains(agent.id) }.map(\.id))
            if ids.remove(id) == nil { ids.insert(id) }
            _ = try await pairing.request(.assignComputers(botID: agent.id, computerIDs: Array(ids)))
            try await loadComputers()
        case .browser:
            var ids = Set(browsers.filter { $0.botIDs.contains(agent.id) }.map(\.id))
            if ids.remove(id) == nil { ids.insert(id) }
            _ = try await pairing.request(.assignBrowsers(botID: agent.id, browserIDs: Array(ids)))
            try await loadBrowsers()
        }
    }

    /// Lets a bot make images with the Hub's image model, or stops it, on the bot as the Hub has it.
    func setImageGeneration(_ on: Bool, for agent: LinkBot) async throws {
        guard var bot = self.agent(agent.id) else { throw LinkError("The bot is no longer on the Hub.") }
        bot.draft.imageGeneration = on
        try await update(bot)
    }

    /// Shared links use the same metadata as their cards, without starting their live views.
    func sharedAttachment(_ attachment: LinkAttachment, in conversation: some HubConversation) async -> LinkAttachment {
        if attachment.streamsOnly(in: library) {
            var live = attachment
            live.card?.image = nil
            live.card?.icon = nil
            live.card?.previewRevision = nil
            live.card?.streamOnly = true
            return live
        }
        if let known = knownCards.object(forKey: cardURL(for: attachment, in: conversation) as NSURL), known.isFresh {
            var resolved = attachment
            resolved.card = known.card
            return resolved
        }
        let pairing = pairing
        var resolved = await attachment.resolvingCard(in: conversation.conversationID) { try await pairing.request($0) }
        if resolved.streamsOnly(in: library) {
            resolved.card?.image = nil
            resolved.card?.icon = nil
            resolved.card?.previewRevision = nil
            if let card = resolved.card { keep(card, for: resolved, in: conversation) }
            return resolved
        }
        if resolved.card?.image == nil, let image = try? await picture(for: attachment, in: conversation) {
            if resolved.card == nil { resolved.card = LinkCardInfo(title: attachment.liveTitle) }
            resolved.card?.previewRevision = nil
            resolved.card?.image = image
        }
        if let card = resolved.card {
            remember(KnownCard(card, isFresh: true), for: attachment, in: conversation)
            keep(card, for: attachment, in: conversation)
        }
        return resolved
    }

    /// The card as this phone last had it, kept across launches, so its picture shows at once while it
    /// is asked for again.
    func keptCard(for attachment: LinkAttachment, in conversation: some HubConversation) -> LinkCardInfo? {
        guard !attachment.streamsOnly(in: library) else { return nil }
        if let known = knownCards.object(forKey: cardURL(for: attachment, in: conversation) as NSURL) { return known.card }
        let card = (try? Data(contentsOf: cardURL(for: attachment, in: conversation))).flatMap { try? JSONDecoder().decode(LinkCardInfo.self, from: $0) }
        remember(KnownCard(card, isFresh: false), for: attachment, in: conversation)
        return card
    }

    private func remember(_ known: KnownCard, for attachment: LinkAttachment, in conversation: some HubConversation) {
        knownCards.setObject(known, forKey: cardURL(for: attachment, in: conversation) as NSURL, cost: (known.card?.image?.count ?? 0) + (known.card?.icon?.count ?? 0))
    }

    /// Where this Hub's noodlets are kept on this phone.
    var noodletCache: URL { DownloadedNoodlet.root.appendingPathComponent(pairing.directory.lastPathComponent) }

    /// The latest picture of what a link points at, for a card that carries none, as a noodlet's.
    func picture(for attachment: LinkAttachment, in conversation: some HubConversation) async throws -> Data? {
        guard case .picture(let data) = try await pairing.request(.linkPreview(conversationID: conversation.conversationID, attachmentID: attachment.id))
        else { throw LinkError("The Hub sent an unexpected answer.") }
        return data
    }
}

/// A shared card as this phone knows it: asked of the Hub this launch, or read back from what was kept.
final class KnownCard {
    let card: LinkCardInfo?
    let isFresh: Bool

    init(_ card: LinkCardInfo?, isFresh: Bool) {
        self.card = card
        self.isFresh = isFresh
    }
}

enum HubTool { case connection, computer, browser }

/// The system sign-in sheet, which keeps the browser's own sign-ins and returns on the callback scheme.
@MainActor enum SignInBrowser {
    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }

    /// The sheet showing now, kept until it finishes.
    private static var showing: (session: ASWebAuthenticationSession, anchor: Anchor, connection: UUID)?

    static func cancel(_ id: UUID) {
        if showing?.connection == id { showing?.session.cancel() }
    }

    static func open(_ page: URL, scheme: String, connection: UUID) async throws -> URL {
        guard showing == nil else { throw LinkError("Finish the other sign-in first.") }
        let anchor = Anchor()
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: page, callback: .customScheme(scheme)) { url, error in
                Task { @MainActor in showing = nil }
                if let url { continuation.resume(returning: url) }
                else { continuation.resume(throwing: error ?? LinkError("Sign-in was cancelled.")) }
            }
            session.presentationContextProvider = anchor
            showing = (session, anchor, connection)
            if !session.start() {
                showing = nil
                continuation.resume(throwing: LinkError("The sign-in page could not open."))
            }
        }
    }
}

// MARK: - Screens

/// A bot's tool connections, computers or browsers: yours on the Hub, ticked when the bot may use them.
struct HubToolsScreen: View {
    let chats: HubChats
    let agent: LinkBot
    let kind: HubTool
    /// Among the tools, as on the Mac: kept in the bot editor's copy too, so its Save does not undo it.
    var imageGeneration: Binding<Bool>? = nil
    @State private var adding = false
    @State private var busy: UUID?
    @State private var settingImageGeneration = false
    @State private var problem: String?
    /// The row whose Delete waits for confirmation.
    @State private var deleting: UUID?

    private var title: String {
        switch kind {
        case .connection: "Tools"
        case .computer: "Computers"
        case .browser: "Browsers"
        }
    }

    private var rows: [(id: UUID, name: String, detail: String?, botIDs: [UUID], needsSignIn: Bool)] {
        switch kind {
        case .connection:
            chats.connections.map { ($0.id, $0.draft.name, $0.problem, $0.botIDs, !$0.signedIn) }
        case .computer:
            chats.computers.map { ($0.id, $0.name, $0.state, $0.botIDs, false) }
        case .browser:
            chats.browsers.map { ($0.id, $0.name, $0.paused ? "Paused" : nil, $0.botIDs, false) }
        }
    }

    var body: some View {
        List {
            if let imageGeneration {
                imageGenerationRow(imageGeneration)
            } else if rows.isEmpty {
                Text("None on this Hub yet").foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.id) { row in
                HStack {
                    Button {
                        run(row.id) { try await chats.toggle(kind, row.id, for: agent) }
                    } label: {
                        HStack {
                            HubToolLabel(chats: chats, name: row.name, detail: row.detail,
                                         botIDs: kind == .connection ? [] : row.botIDs, editing: agent.id)
                            if busy == row.id { ProgressView() }
                            else if row.botIDs.contains(agent.id) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                    if row.needsSignIn, let connection = chats.connections.first(where: { $0.id == row.id }) {
                        Button("Sign In") { run(row.id) { try await chats.startSignIn(connection) } }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
                .swipeActions {
                    Button("Delete", role: .destructive) { deleting = row.id }
                }
            }
            if let problem {
                Text(problem).foregroundStyle(.red)
            }
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add", systemImage: "plus") { adding = true }
            }
        }
        .sheet(isPresented: $adding) {
            NewHubToolSheet(chats: chats, agent: agent, kind: kind).formSheetSizing()
        }
        .confirmationDialog("Delete “\(rows.first(where: { $0.id == deleting })?.name ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { id in
            Button("Delete", role: .destructive) { run(id) { try await delete(id) } }
        } message: { id in
            Text(chats.deletionSummary(kind, id))
        }
        .wordmarkRefreshable { try? await chats.loadTools() }
    }

    private func imageGenerationRow(_ on: Binding<Bool>) -> some View {
        Button {
            settingImageGeneration = true
            problem = nil
            Task {
                defer { settingImageGeneration = false }
                do {
                    try await chats.setImageGeneration(!on.wrappedValue, for: agent)
                    on.wrappedValue.toggle()
                } catch { problem = error.localizedDescription }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Image Generation").foregroundStyle(.primary)
                    Text(chats.pairing.status?.imageModel ?? "No model on the Hub yet").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if settingImageGeneration { ProgressView() }
                else if on.wrappedValue { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
        .disabled(settingImageGeneration)
    }

    private func delete(_ id: UUID) async throws {
        switch kind {
        case .connection: if let item = chats.connections.first(where: { $0.id == id }) { try await chats.deleteConnection(item) }
        case .computer: if let item = chats.computers.first(where: { $0.id == id }) { try await chats.deleteComputer(item) }
        case .browser: if let item = chats.browsers.first(where: { $0.id == id }) { try await chats.deleteBrowser(item) }
        }
    }

    private func run(_ id: UUID, _ action: @escaping () async throws -> Void) {
        busy = id
        problem = nil
        Task {
            defer { busy = nil }
            do { try await action() } catch { problem = error.localizedDescription }
        }
    }
}

private struct HubToolLabel: View {
    let chats: HubChats
    let name: String
    let detail: String?
    let botIDs: [UUID]
    var editing: UUID?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let users = chats.users(of: botIDs, editing: editing)
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout())
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundStyle(.primary)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(editing == nil ? 2 : nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            CompanionPictures(users) { id, size in
                if let bot = chats.agent(id) { AgentAvatar(face: BotFace(bot), size: size) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One of this user's computers or browsers on the Hub, as its list and editor show it.
struct HubCompanion: Identifiable, Hashable {
    let id: UUID
    let name: String
    let description: String?
    let botIDs: [UUID]
    /// Under its name: its description, or else what it is doing.
    let detail: String?

    init(_ computer: LinkComputer) {
        id = computer.id
        name = computer.name
        botIDs = computer.botIDs
        description = computer.description
        detail = computer.description ?? computer.state
    }

    init(_ browser: LinkBrowser) {
        id = browser.id
        name = browser.name
        botIDs = browser.botIDs
        description = browser.description
        detail = browser.description ?? (browser.paused ? "Paused" : nil)
    }
}

/// All of this user's computers or browsers on the Hub, whichever bots have them: tap one to rename
/// or describe it, swipe to delete it. A computer's menu opens it, on a Hub that can.
struct HubCompanionsScreen: View {
    let chats: HubChats
    let kind: HubTool
    @State private var editing: HubCompanion?
    @State private var deleting: HubCompanion?
    @Environment(\.floatingPlayer) private var player
    @State private var opening: HubCompanion?
    @State private var busy: UUID?
    @State private var problem: String?

    private func canOpen(_ item: HubCompanion) -> Bool {
        kind == .computer && !HubComputerPart.offered(card: false, kept: chats.computers.first { $0.id == item.id }, status: chats.pairing.status).isEmpty
    }

    private var items: [HubCompanion] {
        kind == .computer ? chats.computers.map { HubCompanion($0) } : chats.browsers.map { HubCompanion($0) }
    }

    var body: some View {
        List {
            if items.isEmpty {
                Text("None on this Hub yet").foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                HStack {
                    Button { editing = item } label: {
                        HubToolLabel(chats: chats, name: item.name, detail: item.detail, botIDs: item.botIDs)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if busy == item.id { ProgressView() } else if canOpen(item) { menu(for: item) }
                }
                .disabled(busy == item.id)
                .swipeActions {
                    Button("Delete", role: .destructive) { deleting = item }
                }
            }
            if let problem {
                Text(problem).foregroundStyle(.red)
            }
        }
        .navigationTitle(kind == .computer ? "Computers" : "Browsers")
        .sheet(item: $editing) { HubCompanionEditor(chats: chats, kind: kind, item: $0).formSheetSizing() }
        .onChange(of: opening?.id) {
            guard let computer = opening else { return }
            opening = nil
            let item = LiveItem(source: .own(.computer(computer.id)), kind: .computer, title: computer.name, symbol: "desktopcomputer")
            player?.open(chats, item) { ComputerScreen(chats: chats, id: computer.id, name: computer.name) }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { item in
            Button("Delete", role: .destructive) { delete(item) }
        } message: { item in
            Text(chats.deletionSummary(kind, item.id))
        }
        .wordmarkRefreshable { try? await load() }
    }

    private func menu(for item: HubCompanion) -> some View {
        Menu {
            Button("Open", systemImage: "desktopcomputer") { opening = item }
            Divider()
            Button("Edit…", systemImage: "pencil") { editing = item }
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = item }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("\(item.name) Actions")
    }

    private func load() async throws {
        if kind == .computer { try await chats.loadComputers() } else { try await chats.loadBrowsers() }
    }

    private func delete(_ item: HubCompanion) {
        busy = item.id
        problem = nil
        Task {
            defer { busy = nil }
            do {
                if kind == .computer, let computer = chats.computers.first(where: { $0.id == item.id }) {
                    try await chats.deleteComputer(computer)
                } else if let browser = chats.browsers.first(where: { $0.id == item.id }) {
                    try await chats.deleteBrowser(browser)
                }
            } catch { problem = error.localizedDescription }
        }
    }
}

/// A computer's or browser's name and description, saved on the Hub.
private struct HubCompanionEditor: View {
    let chats: HubChats
    let kind: HubTool
    let item: HubCompanion
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var description: String
    @State private var saving = false
    @State private var problem: String?

    init(chats: HubChats, kind: HubTool, item: HubCompanion) {
        self.chats = chats
        self.kind = kind
        self.item = item
        _name = State(initialValue: item.name)
        _description = State(initialValue: item.description ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                TextField("Description", text: $description, axis: .vertical)
                    .lineLimit(2...6)
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .editingForm()
            .navigationTitle(kind == .computer ? "Edit Computer" : "Edit Browser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        saving = true
        problem = nil
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { saving = false }
            do {
                if kind == .computer {
                    guard let computer = chats.computers.first(where: { $0.id == item.id }) else { throw LinkError("The computer is no longer on the Hub.") }
                    try await chats.updateComputer(computer, name: name, description: description)
                } else {
                    guard let browser = chats.browsers.first(where: { $0.id == item.id }) else { throw LinkError("The browser is no longer on the Hub.") }
                    try await chats.updateBrowser(browser, name: name, description: description)
                }
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}

/// The other people on the Hub, each tapped to share one of this user's bots with them or stop. It
/// applies at once, on the Hub. With `hub`, a bot on the owner's own Mac and the people on that Hub the Mac joined.
struct BotSharingScreen: View {
    let chats: HubChats
    let agent: LinkBot
    var hub: String? = nil
    @State private var people: [LinkPerson]?
    @State private var shared: LinkHubSharing?
    @State private var busy: UUID?
    @State private var problem: String?

    private var sharedWith: [UUID] { hub == nil ? chats.agent(agent.id)?.sharedWith ?? agent.sharedWith : shared?.sharedWith ?? [] }

    var body: some View {
        List {
            if let people, people.isEmpty {
                Text("Nobody else is on this Hub").foregroundStyle(.secondary)
            } else if let people {
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 14) {
                        ForEach(people) { person($0) }
                    }
                    .padding(.vertical, 8)
                } footer: {
                    Text(LinkPerson.sharingSummary(bot: chats.agent(agent.id)?.name ?? agent.name,
                                                   people: people.filter { sharedWith.contains($0.id) }.map(\.name)))
                        .contentTransition(.opacity)
                }
            } else if problem == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let problem {
                Text(problem).foregroundStyle(.red)
            }
        }
        .navigationTitle(shared?.name ?? "Sharing")
        .sensoryFeedback(.selection, trigger: sharedWith)
        .task {
            guard let hub else {
                do { people = try await chats.people() } catch { problem = error.localizedDescription }
                return
            }
            shared = await chats.hubSharing(agent).first { $0.id == hub }
            if let shared, shared.unavailable != true {
                people = shared.people
            } else {
                problem = "Your Mac cannot reach this Hub right now."
            }
        }
    }

    private func person(_ person: LinkPerson) -> some View {
        let selected = sharedWith.contains(person.id)
        return Button {
            busy = person.id
            problem = nil
            Task {
                defer { busy = nil }
                do {
                    if let hub, let current = shared {
                        shared = try await chats.toggleSharing(agent, with: person.id, on: current).first { $0.id == hub }
                    } else {
                        try await chats.toggleSharing(agent, with: person.id)
                    }
                } catch { problem = error.localizedDescription }
            }
        } label: {
            VStack(spacing: 6) {
                PersonAvatar(name: person.name, avatar: person.avatar, id: person.id, size: 56)
                    .padding(3)
                    .overlay { Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5) }
                    .overlay(alignment: .bottomTrailing) {
                        if busy == person.id {
                            ProgressView().controlSize(.small)
                                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                        } else if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .font(.system(size: 20))
                                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .opacity(selected ? 1 : 0.55)
                Text(person.name)
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .animation(.snappy(duration: 0.2), value: selected)
        }
        .buttonStyle(.plain)
        .disabled(busy != nil)
        .accessibilityLabel(person.name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// A new computer or browser is named for its bot, as in "Chloe’s Computer".
func companionName(_ noun: String, for bot: String) -> String {
    let bot = bot.trimmingCharacters(in: .whitespacesAndNewlines)
    return bot.isEmpty ? noun : "\(bot)’s \(noun)"
}

/// Adds a tool, computer or browser on the Hub and gives it to the bot.
private struct NewHubToolSheet: View {
    let chats: HubChats
    let agent: LinkBot
    let kind: HubTool

    var body: some View {
        if kind == .connection { NewToolSheet(chats: chats, agent: agent) }
        else { NewMachineSheet(chats: chats, agent: agent, kind: kind) }
    }
}

private struct NewMachineSheet: View {
    let chats: HubChats
    let agent: LinkBot
    let kind: HubTool
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var templates: [LinkComputerTemplate] = []
    @State private var template = ""
    @State private var working = false
    @State private var problem: String?
    /// The Hub keeps no computers or browsers, so there is nothing to fill in.
    @State private var unavailable = false

    init(chats: HubChats, agent: LinkBot, kind: HubTool) {
        self.chats = chats
        self.agent = agent
        self.kind = kind
        _name = State(initialValue: companionName(kind == .computer ? "Computer" : "Browser", for: agent.name))
    }

    var body: some View {
        NavigationStack {
            Form {
                if kind == .computer {
                    Picker("Kind", selection: $template) {
                        ForEach(templates) { Text($0.name).tag($0.id) }
                    }
                }
                TextField("Name", text: $name)
                if working, kind == .computer { ProgressView("Creating…") }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .editingForm()
            .disabled(unavailable)
            .navigationTitle(kind == .computer ? "New Computer" : "New Browser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create", action: create).disabled(working || unavailable || !canCreate)
                }
            }
            .task {
                do {
                    if kind == .computer {
                        templates = try await chats.computerTemplates()
                        if let first = templates.first { template = first.id }
                    } else {
                        try await chats.loadBrowsers()
                    }
                } catch {
                    problem = error.localizedDescription
                    unavailable = true
                }
            }
        }
    }

    private var canCreate: Bool {
        let named = !name.trimmingCharacters(in: .whitespaces).isEmpty
        return kind == .computer ? named && !template.isEmpty : named
    }

    private func create() {
        working = true
        problem = nil
        let name = name.trimmingCharacters(in: .whitespaces)
        Task {
            defer { working = false }
            do {
                if kind == .computer {
                    let made = try await chats.createComputer(LinkComputerDraft(template: template, name: name))
                    try await chats.toggle(.computer, made.id, for: agent)
                } else {
                    try await chats.createBrowser(named: name)
                    if let made = chats.browsers.last(where: { $0.name == name && !$0.botIDs.contains(agent.id) }) {
                        try await chats.toggle(.browser, made.id, for: agent)
                    }
                }
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// The services the Hub offers, to add one and sign in; your own MCP server comes last.
private struct NewToolSheet: View {
    let chats: HubChats
    let agent: LinkBot
    @Environment(\.dismiss) private var dismiss
    @State private var presets: [LinkToolPreset] = []
    @State private var loading = true
    @State private var search = ""
    @State private var adding: String?
    /// A retried service keeps the connection its first try saved, as on the Mac.
    @State private var attempts: [String: UUID] = [:]
    @State private var problem: String?

    private var shown: [LinkToolPreset] {
        let terms = search.split(whereSeparator: \.isWhitespace)
        return presets.filter { preset in
            let text = [preset.name, preset.summary, preset.badge ?? ""].joined(separator: " ")
            return terms.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let problem { Text(problem).foregroundStyle(.red) }
                if loading { ProgressView().frame(maxWidth: .infinity) }
                ForEach(shown) { preset in
                    Button { add(preset) } label: { ToolPresetRow(preset: preset, adding: adding == preset.id) }
                }
                Section {
                    NavigationLink("Custom MCP Server") { CustomToolForm(onAdd: connect) }
                }
            }
            .disabled(adding != nil)
            .searchField(text: $search, prompt: "Search tools")
            .navigationTitle("New Tool")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
            .task {
                defer { loading = false }
                // A Hub from before the catalogue refuses the request; custom servers still work there.
                presets = (try? await chats.toolCatalog()) ?? []
            }
        }
    }

    private func add(_ preset: LinkToolPreset) {
        let id = attempts[preset.id] ?? UUID()
        attempts[preset.id] = id
        adding = preset.id
        problem = nil
        Task {
            defer { adding = nil }
            do {
                try await connect(chats.newConnection(preset, id: id))
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    /// Saves the connection, gives it to the bot and starts signing it in.
    private func connect(_ draft: LinkConnectionDraft) async throws {
        let saved = try await chats.saveConnection(draft)
        if chats.connections.first(where: { $0.id == saved.id })?.botIDs.contains(agent.id) != true {
            try await chats.toggle(.connection, saved.id, for: agent)
        }
        if let connection = chats.connections.first(where: { $0.id == saved.id }) { try await chats.startSignIn(connection) }
        dismiss()
    }
}

private struct ToolPresetRow: View {
    let preset: LinkToolPreset
    let adding: Bool

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: 32, height: 32).clipShape(RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(preset.name).foregroundStyle(.primary)
                    if let badge = preset.badge {
                        Text(badge).font(.caption2).foregroundStyle(.orange)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.orange.opacity(0.12), in: Capsule())
                    }
                }
                Text(preset.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if adding { ProgressView() }
        }
    }

    @ViewBuilder private var icon: some View {
        if let data = preset.icon, let image = DecodedImages.picture(data) {
            Image(uiImage: image).resizable().scaledToFit()
        } else {
            Text(String(preset.name.prefix(1))).font(.system(size: 18, weight: .semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
        }
    }
}

/// Your own MCP server, by name and address.
private struct CustomToolForm: View {
    let onAdd: (LinkConnectionDraft) async throws -> Void
    @State private var name = ""
    @State private var address = ""
    /// A retry changes the connection the first try saved.
    @State private var id = UUID()
    @State private var working = false
    @State private var problem: String?

    private var endpoint: URL? {
        URL(string: address.trimmingCharacters(in: .whitespaces)).flatMap { $0.scheme == "https" ? $0 : nil }
    }

    var body: some View {
        Form {
            TextField("Name", text: $name)
            TextField("MCP Server URL", text: $address)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .editingForm()
        .navigationTitle("Custom MCP Server")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Add", action: add)
                    .disabled(working || name.trimmingCharacters(in: .whitespaces).isEmpty || endpoint == nil)
            }
        }
    }

    private func add() {
        guard let endpoint else { return }
        working = true
        problem = nil
        let draft = LinkConnectionDraft(id: id, name: name.trimmingCharacters(in: .whitespaces), endpoint: endpoint)
        Task {
            defer { working = false }
            do { try await onAdd(draft) } catch { problem = error.localizedDescription }
        }
    }
}

/// What Mark Up froze of a live view: the whole surface, which the comment is sent with, and the part on screen, which
/// shows to drag a box on.
struct LiveStill {
    let whole: CGImage
    let part: CGRect
    let shown: UIImage

    /// `part` counts from the top-left corner, from 0 to 1.
    init?(_ whole: CGImage, part: CGRect) {
        let size = CGSize(width: whole.width, height: whole.height)
        let pixels = CGRect(x: part.minX * size.width, y: part.minY * size.height, width: part.width * size.width, height: part.height * size.height)
            .integral.intersection(CGRect(origin: .zero, size: size))
        guard !pixels.isEmpty, let cut = whole.cropping(to: pixels) else { return nil }
        self.whole = whole
        self.part = CGRect(x: pixels.minX / size.width, y: pixels.minY / size.height, width: pixels.width / size.width, height: pixels.height / size.height)
        shown = UIImage(cgImage: cut)
    }
}

/// A browser tab, computer or noodlet to open: from a card a bot shared, or as the person's own.
struct LiveItem: Identifiable, Equatable {
    let source: LinkSource
    let kind: LinkAttachment.LiveKind
    var title: String
    var symbol: String
    var image: Data?
    /// The card URL can suggest a local folder to look in while its attachment is authorised.
    var cardNoodletID: UUID?
    var streamOnly = false
    // liveTitle can fall back to an attachment filename. Keep the original card title separate.
    var cardTitle: String?
    var performanceTitle: String {
        guard kind == .noodlet else { return "" }
        if case .own(.noodlet) = source { return title }
        return cardTitle ?? ""
    }

    static let needsPion = "Connect to Pion on your Mac to open this applet."

    @MainActor func streamsOnly(in library: HubLibrary) -> Bool {
        kind == .noodlet && (streamOnly || library.streamsOnly(cacheHint))
    }

    var cacheHint: UUID? {
        if case .own(.noodlet(let id)) = source { return id }
        return cardNoodletID
    }

    var id: LinkSource { source }
}

extension LinkAttachment {
    var cardNoodletID: UUID? { liveKind == .noodlet ? url?.host.flatMap(UUID.init(uuidString:)) : nil }

    @MainActor func streamsOnly(in library: HubLibrary) -> Bool {
        liveKind == .noodlet && (card?.streamOnly == true || library.streamsOnly(cardNoodletID))
    }

    /// Both the Hub and older cached cards can supply the attachment filename as a title.
    var performanceCardTitle: String? {
        guard liveKind == .noodlet, let title = card?.title else { return nil }
        let file = URL(fileURLWithPath: filename)
        guard title != filename, title != file.lastPathComponent,
              title != file.deletingPathExtension().lastPathComponent else { return nil }
        return title
    }

    /// What its card opens; nil for what is not live.
    func live(in conversation: some HubConversation) -> LiveItem? {
        liveKind.map {
            LiveItem(source: .card(conversationID: conversation.conversationID, attachmentID: id), kind: $0,
                     title: liveTitle, symbol: liveSymbol, image: card?.streamOnly == true ? nil : card?.image,
                     cardNoodletID: cardNoodletID, streamOnly: card?.streamOnly == true, cardTitle: performanceCardTitle)
        }
    }
}

/// A browser tab, computer or noodlet, shown live and usable from the phone.
struct LiveSurfaceScreen: View {
    let chats: HubChats
    let item: LiveItem
    /// How a comment on what shows is kept. Nil offers no Mark Up.
    var annotating: Annotating?
    /// For a noodlet this phone can run itself, switches to running it here.
    var runHere: (() -> Void)?
    var gameManifest: Bool?
    var showsControls: Binding<Bool> = .constant(true)
    /// In place of the title, the switch to the computer's other parts.
    var partSwitch: ComputerPartSwitch?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closeNoodlet) private var closeNoodlet
    @AppStorage(ScreenControlHaptics.key) private var haptics = false
    @Environment(\.floatingPlayer) private var player
    @Environment(\.floatingSession) private var owner
    private var small: Bool { player?.small == true }
    @State private var pip = StreamPicture()
    @Environment(\.scenePhase) private var scenePhase
    @State private var streamID: UUID?
    @State private var performanceFrames = NoodletFrames()
    @State private var feed = SurfaceFeed()
    @State private var channel: LinkChannel?
    @State private var showing = false
    @State private var hinted = false
    @State private var viewport = PionViewport()
    @State private var wide = false
    @State private var viewSize: CGSize = .zero
    private var streamOnly: Bool { item.streamsOnly(in: chats.library) }

    private func layoutApplet() {
        guard streamOnly, let channel, !small,
              let request = viewport.request(size: viewSize, wide: wide || onTV, streamOnly: streamOnly) else { return }
        feed.fitToView()
        hinted = false
        channel.send(LinkSurface.control(request))
    }

    private func send(_ control: SurfaceControl) {
        guard viewport.allows(control, streamOnly: streamOnly) else { return }
        channel?.send(LinkSurface.control(control))
    }

    @State private var failure: String?
    /// The keys a game declared: shown as a controller in place of the keyboard.
    @State private var controls: Gamepad?
    @State private var notice: SurfaceNotice?
    @State private var hardware = HardwareGamepad()
    /// A game brought back from the TV to the phone.
    @State private var onPhone = false
    @State private var tvAvailable = false
    @State private var connectingTV = false
    @State private var gameMenu = GameMenu()
    /// The sign-in fields of the page shown, while the sheet for them is open.
    @State private var signInForm: LinkSignInForm?
    @State private var findingSignIn = false
    @State private var signInProblem: String?
    /// What is being marked, while Mark Up is on.
    @State private var still: LiveStill?
    @State private var freezing = false
    @State private var cannotFreeze = false
    @State private var selection: CGRect?
    @State private var commenting: AnnotationRequest?
    /// Whether the comment last open was saved, which ends Mark Up.
    @State private var commented = false
    @Environment(\.noodletMenu) private var noodletMenu
    @Environment(\.verticalSizeClass) private var verticalSize

    /// Sideways, the picture gets the whole screen and the buttons float over its corners.
    private var fullScreen: Bool { !small && (verticalSize == .compact || onTV) }

    private var placement = NoodletButtonPreferences()
    @State private var barHeight: CGFloat = 44
    private var noodletBar: Bool { item.kind == .noodlet && !small && still == nil }
    private var strip: Bool { streamedPage && still == nil && !onTV }
    private var abovePage: Bool { noodletBar && !strip && placement.above }
    /// A Hub without a manifest sends only the controls, like an uncategorised title.
    private var isGame: Bool { gameManifest ?? Gamepad.isGame(category: nil, hasControls: controls != nil) }
    private var streamedPage: Bool { item.kind == .noodlet && !isGame }
    @State private var streamBackground = Color.black
    @State private var sampledAt: ContinuousClock.Instant?
    @State private var sampling = false

    /// A Hub stream has no document theme. Read only the incoming key frames,
    /// off the main actor, without requesting more video or storing any pictures.
    private func updateBackground(_ packets: [SurfacePacket], session: UUID) {
        guard strip, !small, !sampling, scenePhase == .active,
              let packet = packets.last(where: { $0.keyFrame }) else { return }
        let now = ContinuousClock.now
        if let sampledAt, now - sampledAt < .seconds(1) { return }
        sampledAt = now
        sampling = true
        Task {
            let color = await Task.detached(priority: .utility) {
                guard let picture = SurfaceSamples.picture(packet) else { return nil as Color? }
                return NoodletStreamTint.top(of: picture)
            }.value
            sampling = false
            if streamID == session, strip, let color { streamBackground = color }
        }
    }


    private var playingGame: Bool {
        showing && channel != nil && failure == nil && notice == nil && scenePhase == .active && gameMenu.selected == nil &&
            !connectingTV && player?.call != true && player?.systemPicture != true && !pip.failed && feed.paste.problem == nil
    }

    /// A game plays on a connected TV, and the phone is its controller.
    private var onTV: Bool { !small && ExternalScreen.plays(controls, available: tvAvailable, onPhone: onPhone) }

    private var screenControls: Gamepad? {
        controls?.touchControls(visible: showsControls.wrappedValue, isGame: isGame, onTV: onTV, controller: hardware.controller)
    }

    /// Back to where it was opened from: the conversation, or the console's shelves.
    private func close() { if let closeNoodlet { closeNoodlet() } else { dismiss() } }

    private func hold(_ change: GamepadKeyChange) {
        channel?.send(LinkSurface.control(.input(.hold(key: change.key, pressed: change.pressed))))
    }

    private func noodletOptions() -> [NoodletOption] {
        var options = NoodletOption.play(hasControls: controls != nil, controller: hardware.hasController,
                                      controls: showsControls, onTV: onTV, available: tvAvailable,
                                      onPhone: $onPhone, connecting: $connectingTV)
        if !onTV { options.insert(NoodletOption("Keyboard", "keyboard") { feed.toggleKeyboard() }, at: 0) }
        if let runHere { options.append(NoodletOption("Run on \(UIDevice.current.model)", ThisDevice.symbol(), action: runHere)) }
        if !onTV, showing {
            if streamOnly, channel != nil {
                options.append(NoodletOption(wide ? "Phone View" : "Wide View", wide ? "iphone" : "rectangle.expand.diagonal") {
                    wide.toggle()
                    layoutApplet()
                })
            }
            if channel != nil && feed.paste.available && !feed.paste.pending {
                options.append(NoodletOption("Paste", "doc.on.clipboard", action: paste))
            }
            if annotating != nil, case .card(_, let card) = item.source, !freezing {
                options.append(NoodletOption("Mark Up", "pencil.tip.crop.circle", action: toggleMarkUp))
                options.append(NoodletOption("Comment…", "text.bubble") { comment(on: card) })
            }
            if pip.available && player?.call != true {
                options.append(NoodletOption("Picture in Picture", "pip.enter") { pip.start() })
            }
        }
        return options
    }

    /// A game shows its controller from the start; the keyboard stays beside it for typing a name or a word.
    @ViewBuilder private var inputButtons: some View {
        if controls != nil {
            TVButton(onTV: onTV, available: tvAvailable, onPhone: $onPhone, connecting: $connectingTV)
        }
        if !onTV {
            if streamOnly {
                Button(wide ? "Phone View" : "Wide View", systemImage: wide ? "iphone" : "rectangle.expand.diagonal") {
                    wide.toggle()
                    layoutApplet()
                }
                .disabled(channel == nil)
            }
            if controls != nil {
                Button("Controls", systemImage: showsControls.wrappedValue ? "gamecontroller.fill" : "gamecontroller") { showsControls.wrappedValue.toggle() }
            }
            Button("Paste", systemImage: "doc.on.clipboard", action: paste)
                .disabled(!showing || channel == nil || feed.paste.pending)
            Button("Keyboard", systemImage: "keyboard") { feed.toggleKeyboard() }
        }
        if item.kind == .browser, chats.signsInToBrowsers, showing {
            Button("Sign In…", systemImage: "key", action: findSignIn).disabled(findingSignIn)
        }
        if let runHere { Button("Run on \(UIDevice.current.model)", systemImage: ThisDevice.symbol(), action: runHere) }
    }

    private func paste() {
        feed.paste.paste(focused: {
            scenePhase == .active && showing && channel != nil && !small && !onTV && still == nil && signInForm == nil
        }, read: { UIPasteboard.general.string }, send: { text in
            channel?.send(LinkSurface.control(.input(.paste(text))))
        })
    }

    private func comment(on card: UUID) {
        still = nil
        commented = false
        commenting = AnnotationRequest(sourceAttachmentID: card, sourceFilename: item.title)
    }

    /// As in a file's preview: it freezes what shows to drag a box on, and its menu comments on the whole.
    @ViewBuilder private var markUp: some View {
        if annotating != nil, case .card(_, let card) = item.source, showing, !onTV {
            MarkUpMenu(isOn: still != nil) {
                comment(on: card)
            } toggle: {
                toggleMarkUp()
            }
            .disabled(freezing)
        }
    }

    /// Nothing but Mark Up while something is being marked.
    @ViewBuilder private var buttons: some View {
        if still == nil {
            inputButtons
            if !onTV && !small && showing && pip.available && player?.call != true {
                Button("Picture in Picture", systemImage: "pip.enter") { pip.start() }
            }
        }
        markUp
    }

    private func toggleMarkUp() {
        guard still == nil else {
            still = nil
            selection = nil
            return
        }
        freezing = true
        let part = feed.visiblePart
        Task {
            let picture = await feed.still()
            freezing = false
            still = picture.flatMap { LiveStill($0, part: part) }
            cannotFreeze = still == nil
        }
    }

    /// The bot gets the whole surface with the box on it, also when only a part showed.
    private func comment(on region: LinkAnnotation.Region, of still: LiveStill) {
        let region = AnnotationNotes.region(region, onPart: still.part)
        guard case .card(_, let card) = item.source else { return }
        commented = false
        commenting = AnnotationRequest(sourceAttachmentID: card, sourceFilename: item.title, region: region,
                                       markedPNG: AnnotationNotes.markedPNG(still.whole, region: region))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if onTV {
                    Color.black.ignoresSafeArea()
                    if screenControls == nil, showing, gameMenu.selected == nil { ConnectedControllersView() }
                } else {
                    SurfaceView(feed: feed, send: send)
                        .allowsHitTesting(!streamOnly || viewport.ready)
                        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                            guard streamOnly, !small else { return }
                            viewSize = size
                            layoutApplet()
                        }
                        .ignoresSafeArea(edges: !abovePage && !streamedPage && (fullScreen || noodletBar) ? .all : .bottom)
                }
                if showing, !small {
                    PlayerControls(controls: screenControls, menu: gameMenu, onTV: onTV, haptics: haptics, send: hold)
                }
                if !onTV { GameMenuOverlay(gameMenu: gameMenu, onTV: false).ignoresSafeArea() }
                if !hinted, showing, streamOnly, viewport.wide, !small, !onTV, verticalSize == .regular {
                    VStack {
                        Text(wide ? "Pinch to zoom or turn your phone sideways." : "This applet needs a wide view. Pinch to zoom or turn your phone sideways.")
                            .font(.footnote).foregroundStyle(.white).padding(10)
                            .background(.black.opacity(0.7), in: Capsule())
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .task {
                        try? await Task.sleep(for: .seconds(5))
                        if !Task.isCancelled { hinted = true }
                    }
                }
                if !showing {
                    if let failure { Text(failure).foregroundStyle(.secondary).padding() }
                    else { ProgressView().tint(.white) }
                }
                if let still {
                    RegionMarkingCanvas(snapshot: still.shown, selection: $selection) { comment(on: $0, of: still) }
                        .ignoresSafeArea(edges: fullScreen ? .all : .bottom)
                }
            }
            .background(.black)
            // Under the buttons that float over the top corners of a full-screen view.
            .overlay(alignment: .topTrailing) { SurfaceNoticeView(showing && !onTV ? notice : nil).padding(.top, strip || abovePage ? 0 : (noodletBar ? barHeight : (fullScreen ? 44 : 0))) }
            .overlay(alignment: .top) {
                if fullScreen {
                    if let partSwitch, still == nil {
                        ComputerBar(selection: partSwitch) { buttons }
                    } else if !noodletBar {
                        PlayerBar(close: close) { buttons }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if !fullScreen, let partSwitch, still == nil {
                    ComputerBar(selection: partSwitch) { buttons }.background(.bar)
                }
            }
            .modifier(NoodletButtonsOverlay(mode: strip ? placement.stripSelection : placement.selection, visible: noodletBar, playing: playingGame,
                                         onTV: onTV, controller: hardware.hasController, title: item.title,
                                         height: $barHeight, close: close, options: noodletOptions, strip: strip))
            .noodletStripColor(web: nil, fallback: streamBackground)
            .onChange(of: strip, initial: true) { _, active in
                if player?.owns(owner) == true { player?.usesNoodletStrip = active }
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(!abovePage && (fullScreen || noodletBar || (partSwitch != nil && still == nil)) ? .hidden : .visible, for: .navigationBar)
            .statusBarHidden(!abovePage && (fullScreen || noodletBar))
            .toolbar {
                if abovePage {
                    NoodletToolbar(mode: placement.selection, close: close, options: noodletOptions())
                } else if !noodletBar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done", action: close).modifier(PlayerActions()) }
                    ToolbarItemGroup(placement: .primaryAction) { buttons }
                }
            }
        }
        .toolbar(small ? .hidden : .automatic, for: .navigationBar)
        .alert("Picture in Picture Unavailable", isPresented: $pip.failed) {
            Button("OK") {}
        }
        // The TV's view tells the Hub its size, so the game is drawn for the TV.
        .externalScreen(enabled: Binding(get: { controls != nil && !onPhone && !small }, set: { onPhone = !$0 }), available: $tvAvailable) {
            SurfaceView(feed: feed, send: send)
            GameMenuOverlay(gameMenu: gameMenu, onTV: true)
        }
        .tvConnectionAlert(isPresented: $connectingTV)
        .sheet(isPresented: Binding(get: { signInForm != nil }, set: { if !$0 { signInForm = nil } })) {
            if let form = signInForm {
                BrowserSignInSheet(form: form) { try await chats.pairing.fillSignIn($0, form: form, for: item.source) }
            }
        }
        .alert("Can't Sign In", isPresented: Binding(get: { signInProblem != nil }, set: { if !$0 { signInProblem = nil } })) {
            Button("OK") {}
        } message: { Text(signInProblem ?? "") }
        .sheet(item: $commenting, onDismiss: {
            if commented { still = nil }
            selection = nil
        }) { request in
            AnnotationCommentSheet(request: request) { words in
                try annotating?.save(request, words)
                commented = true
            }
        }
        .alert("Can't Mark Up", isPresented: $cannotFreeze) {
            Button("OK") {}
        } message: { Text("The picture didn't arrive in time. Try again.") }
        .alert("Can’t Paste", isPresented: Binding(get: { feed.paste.problem != nil }, set: { if !$0 { feed.paste.problem = nil } })) {
            Button("OK") {}
        } message: { Text(feed.paste.problem ?? "") }
        .onChange(of: PerformanceReport.shared.enabled, initial: true) { _, enabled in
            guard item.kind == .noodlet else { return }
            if enabled { performanceFrames.open(title: item.performanceTitle, streamed: true) }
            else { performanceFrames.close() }
            if channel != nil { observePictures() }
        }
        .onChange(of: PerformanceReport.shared.generation) {
            performanceFrames.close()
            if channel != nil { observePictures() }
        }
        .onChange(of: scenePhase, initial: true) { performanceFrames.setActive(scenePhase == .active) }
        .task { await follow() }
        // The phone turns sideways as a controller does.
        .onChange(of: small) {
            if small { hardware.detach() }
            else if item.kind == .noodlet {
                hardware.attach(controls ?? Gamepad(), onKey: hold)
                layoutApplet()
            }
        }
        .onChange(of: onTV, initial: true) {
            layoutApplet()
            player?.onTV = onTV
            ScreenOrientation.hold(onTV ? .landscape : nil)
        }
        .onChange(of: !small && NoodletPlayer.keepsAwake(onTV: onTV, controllerConnected: hardware.hasController), initial: true) { _, awake in
            KeepAwake.set(awake)
        }
        .onDisappear {
            performanceFrames.close()
            streamID = nil
            feed.paste.disconnect()
            pip.stop()
            feed.onFirstPicture = nil
            feed.onDisplayed = nil
            hardware.detach()
            channel?.cancel()
            guard player?.owns(owner) != false else { return }
            player?.picture = nil
            player?.onTV = false
            ScreenOrientation.hold(nil)
            KeepAwake.set(false)
        }
    }

    /// Asks the Hub, once, for the sign-in fields of the page shown.
    private func findSignIn() {
        findingSignIn = true
        Task {
            defer { findingSignIn = false }
            do { signInForm = try await chats.pairing.signInForm(item.source) }
            catch { signInProblem = error.localizedDescription }
        }
    }

    private func observePictures() {
        let tracking = performanceFrames.recording ? performanceFrames : nil
        let usesViewport = streamOnly
        guard usesViewport || tracking != nil else { feed.onDisplayed = nil; return }
        feed.onDisplayed = { packet in
            tracking?.displayed(packet.sequence)
            guard usesViewport, !viewport.ready else { return }
            viewport.display(sequence: packet.sequence, size: packet.size)
        }
    }

    private func follow() async {
        let id = UUID()
        streamID = id
        feed.paste.disconnect()
        showing = false
        defer {
            if streamID == id {
                feed.paste.disconnect()
                channel = nil
                if !Task.isCancelled {
                    showing = false
                    pip.stop()
                }
            }
        }
        sampledAt = nil
        streamBackground = .black
        feed.resetPicture()
        feed.onFirstPicture = { [weak feed] in
            guard let feed else { return }
            showing = true
            if let layer = feed.displayLayer { pip.prepare(layer, player: player) }
        }
        do {
            let channel = try await chats.pairing.open(item.source)
            defer { channel.cancel() }
            guard !Task.isCancelled, streamID == id else { return }
            // A noodlet with no keys still gets the View button's menu.
            if item.kind == .noodlet {
                if !small { hardware.attach(Gamepad(), onKey: hold) }
                gameMenu.follow(hardware: hardware, menu: noodletMenu, close: close)
            }
            self.channel = channel
            if streamOnly { viewport = PionViewport() }
            observePictures()
            if streamOnly { layoutApplet() }
            for try await frame in channel.frames {
                guard !Task.isCancelled, streamID == id else { return }
                if streamOnly, frame.first != SurfacePacket.formatByte, let reply = SurfaceViewportApplied(frame) {
                    viewport.acknowledge(reply)
                    continue
                }
                switch LinkSurface.message(frame) {
                case .paste(let reply)?: feed.paste.receive(reply)
                case .packets(let packets)?:
                    let previous = feed.size
                    feed.receive(packets)
                    updateBackground(packets, session: id)
                    if previous != feed.size && player?.owns(owner) == true { player?.picture = feed.size }
                case .failed(let reason)?: failure = reason; showing = false; return
                case .controls(let gamepad)?:
                    controls = gamepad
                    if !small { hardware.attach(gamepad, onKey: hold) }
                case .notice(let next)?: notice = next
                default: break
                }
            }
            guard streamID == id else { return }
            failure = LinkSurface.ending(reason: failure, showing: showing) ?? (streamOnly ? LiveItem.needsPion : "The live view ended.")
        } catch {
            guard streamID == id else { return }
            failure = item.streamsOnly(in: chats.library) && (error as? LinkError)?.isUnreachable == true
                ? LiveItem.needsPion : error.localizedDescription
        }
    }
}

extension LinkAttachment {
    enum LiveKind { case browser, computer, noodlet }

    /// What a link to something live a bot shared points at: a browser, a computer or a noodlet.
    var liveKind: LiveKind? {
        if card?.streamOnly == true { return .noodlet }
        guard let scheme = url?.scheme?.lowercased() else { return nil }
        let kinds: [(String, LiveKind)] = [("noodlebrowser", .browser), ("noodlecomputer", .computer), ("noodlet", .noodlet)]
        return kinds.first { scheme == $0.0 || scheme.hasPrefix($0.0 + "-") }?.1
    }

    var isLive: Bool { liveKind != nil }

    /// The computer a link points at.
    var computerID: UUID? { liveKind == .computer ? url?.host.flatMap { UUID(uuidString: $0) } : nil }

    /// A web page a bot shared, shown as the card a link in a message gets rather than as its bookmark file.
    var webLink: URL? { url.flatMap { LinkPreview.isPublicWeb($0) ? $0 : nil } }

    /// What a live link points at, as on the Mac: a computer whichever view, a browser by its tab, a noodlet.
    private var liveKey: String? {
        guard let liveKind, let url, let id = url.host?.lowercased() else { return nil }
        let tab = liveKind == .browser ? URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "tab" }?.value?.lowercased() : nil
        return "\(liveKind):\(id):\(tab ?? "")"
    }

    /// One entry per computer, browser tab or noodlet, keeping its most recent share.
    static func shared(newestFirst attachments: [LinkAttachment]) -> [LinkAttachment] {
        var seen = Set<String>()
        return attachments.filter { $0.liveKey.map { seen.insert($0).inserted } ?? false }
    }

    /// Resolves metadata for a live link whose share did not include its card.
    func resolvingCard(in conversationID: UUID, request: @Sendable (LinkRequest) async throws -> LinkResponse) async -> LinkAttachment {
        guard isLive, card == nil || liveKind == .noodlet && card?.image == nil else { return self }
        guard case .linkCard(let card?) = try? await request(.linkCard(conversationID: conversationID, attachmentID: id)) else { return self }
        var resolved = self
        resolved.card = card
        return resolved
    }

    /// A picture, video or PDF, which the Hub shows a small picture of, so it need not come down to be seen.
    var hasHubPreview: Bool {
        voice == nil && (mediaType.hasPrefix("image/") || mediaType.hasPrefix("video/") || mediaType == "application/pdf")
    }

    var liveTitle: String { card?.title ?? URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent }

    var liveKindName: String {
        switch liveKind {
        case .browser: "Browser"
        case .computer: "Computer"
        case .noodlet, nil: "Noodlet"
        }
    }

    var liveSymbol: String {
        switch liveKind {
        case .noodlet: "square.grid.2x2"
        case .browser: card?.symbol ?? "globe"
        case .computer, nil: card?.symbol ?? "desktopcomputer"
        }
    }

    /// Links and voice messages open on their own; other files swipe together.
    var joinsPreviewGallery: Bool { url == nil && voice == nil }

    /// The files of a message you swipe through once one of them opens.
    static func previewGallery(opening attachment: LinkAttachment, among group: [LinkAttachment]) -> [LinkAttachment] {
        attachment.joinsPreviewGallery ? group.filter(\.joinsPreviewGallery) : [attachment]
    }

    /// A message's attachments that sit on their own, and the files laid out together as one gallery.
    static func arranged(_ attachments: [LinkAttachment]) -> (alone: [LinkAttachment], together: [LinkAttachment]) {
        (attachments.filter { !$0.joinsPreviewGallery }, attachments.filter(\.joinsPreviewGallery))
    }
}

/// The system's watch-only player consumes the stream's existing video layer. There is no recording or seekable timeline.
@MainActor @Observable final class StreamPicture: NSObject, @MainActor AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    private weak var player: FloatingPlayer?
    private var owner: UUID?
    private var controller: AVPictureInPictureController?
    var failed = false
    var available: Bool { controller != nil }

    func prepare(_ layer: AVSampleBufferDisplayLayer, player: FloatingPlayer?) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        self.player = player
        owner = player?.active?.id
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.requiresLinearPlayback = true
        controller.delegate = self
        self.controller = controller
    }

    func start() {
        NoodletSound.start()
        guard let controller, controller.isPictureInPicturePossible else {
            NoodletSound.stop()
            failed = true
            return
        }
        controller.startPictureInPicture()
    }

    func stop() {
        if player?.owns(owner) != false && (controller?.isPictureInPictureActive == true || player?.stopSystemPicture != nil) {
            player?.stopSystemPicture = nil
            controller?.stopPictureInPicture()
            NoodletSound.stop()
        }
        controller?.delegate = nil
        controller = nil
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        guard player?.active?.id == owner else { controller.stopPictureInPicture(); return }
        player?.minimize()
        player?.stopSystemPicture = { [weak controller] in controller?.stopPictureInPicture() }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        NoodletSound.stop()
        failed = true
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        NoodletSound.stop()
        if player?.active?.id == owner { player?.stopSystemPicture = nil }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler complete: @escaping (Bool) -> Void) {
        guard player?.active?.id == owner else { complete(false); return }
        player?.restore()
        complete(true)
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { false }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {}
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval interval: CMTime, completion: @escaping () -> Void) { completion() }
}
