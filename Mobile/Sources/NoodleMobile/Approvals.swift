// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import ProductIdentity
import SwiftUI
import UIKit
import UserNotifications

/// A call one of the person's bots holds for their approval, from whichever Hub runs it.
struct ApprovalEntry: Identifiable {
    let chats: HubChats
    let bot: LinkBot
    let approval: LinkApproval
    var id: UUID { approval.id }

    /// Every held call of the person's own bots, on every Hub, oldest first.
    @MainActor static func listed(in hubs: [HubChats]) -> [ApprovalEntry] {
        hubs.flatMap { chats in
            chats.agents.filter { $0.owner == nil && $0.archivedAt == nil }.flatMap { bot in
                bot.approvals.map { ApprovalEntry(chats: chats, bot: bot, approval: $0) }
            }
        }.sorted { $0.approval.createdAt < $1.approval.createdAt }
    }

    /// The calls the shown space lists, of all those held, and how many wait outside it. As a task, a call is in the space
    /// when its conversation is among `threads`: its own, or else the person's direct one with its bot. Nil is All, which
    /// lists every one. Those outside are counted, as a held call expires unless the person decides it.
    @MainActor static func shown(_ held: [ApprovalEntry], in threads: [(chats: HubChats, thread: HubThread)]?) -> (listed: [ApprovalEntry], elsewhere: Int) {
        guard let threads else { return (held, 0) }
        let listed = held.filter { entry in
            let conversationID = entry.thread?.conversationID ?? entry.bot.conversationID
            return threads.contains { $0.chats === entry.chats && $0.thread.conversationID == conversationID }
        }
        return (listed, held.count - listed.count)
    }

    /// The call in a few words, from the call itself: the tool and the first value it is given, such as who.
    var action: String {
        guard let first = approval.inputLines.first?.value, !first.isEmpty else { return approval.tool }
        return "\(approval.tool) \(first)"
    }

    @MainActor var thread: HubThread? { chats.threads.first { $0.conversationID == approval.conversationID } }

    /// Whether it still waits, as its Hub last listed it: another device may have decided it.
    @MainActor var isWaiting: Bool { chats.agent(bot.id)?.approvals.contains { $0.id == id } == true }

    /// The bot and tool a decision on several calls, or for a while, covers, as the Mac's menus name them.
    var scope: String { "\(bot.draft.name) · \(approval.tool)" }

    /// Whether both are one bot's calls to one tool.
    func isSameTool(as other: ApprovalEntry) -> Bool {
        chats === other.chats && bot.id == other.bot.id && approval.tool == other.approval.tool
            && approval.providerTitle == other.approval.providerTitle
    }

    /// One bot's calls to one tool together, in the order of the first of each, as the Mac groups them.
    static func groups(_ entries: [ApprovalEntry]) -> [[ApprovalEntry]] {
        entries.reduce(into: []) { groups, entry in
            if let index = groups.firstIndex(where: { $0[0].isSameTool(as: entry) }) { groups[index].append(entry) } else { groups.append([entry]) }
        }
    }

    /// Decides several, oldest first and one at a time, each as it would be on its own. Returns what to tell the person
    /// when some could not be decided.
    @MainActor static func decideAll(_ entries: [ApprovalEntry], approve: Bool) async -> String? {
        let problem = await decideAll(entries, approve: approve, isWaiting: { $0.isWaiting }, decide: { entry in
            _ = try await entry.chats.pairing.request(.decideApproval(LinkApprovalDecision(botID: entry.bot.id, approvalID: entry.approval.id,
                                                                                          approve: approve)))
        }, listAgain: { entry in
            do { try await entry.chats.reload(); return true } catch { return false }
        })
        var hubs: [HubChats] = []
        for entry in entries where !hubs.contains(where: { $0 === entry.chats }) { hubs.append(entry.chats) }
        for chats in hubs { try? await chats.reload() }
        return problem
    }

    /// One decided meanwhile is skipped. `listAgain` hears from a call's Hub what still waits after one failed, and says
    /// whether it answered: once a Hub is out of reach, the rest of its calls are not tried.
    @MainActor static func decideAll(_ entries: [ApprovalEntry], approve: Bool, isWaiting: @MainActor (ApprovalEntry) -> Bool,
                                     decide: @MainActor (ApprovalEntry) async throws -> Void,
                                     listAgain: @MainActor (ApprovalEntry) async -> Bool) async -> String? {
        var decided = 0, failed = 0, reason: String?, away: [HubChats] = []
        for entry in entries.sorted(by: { $0.approval.createdAt < $1.approval.createdAt }) where isWaiting(entry) {
            if away.contains(where: { $0 === entry.chats }) {
                decided += 1
                failed += 1
                continue
            }
            do {
                try await decide(entry)
                decided += 1
            } catch {
                let answered = await listAgain(entry)
                if answered, !isWaiting(entry) { continue }
                if !answered { away.append(entry.chats) }
                decided += 1
                failed += 1
                reason = reason ?? error.localizedDescription
            }
        }
        guard let reason else { return nil }
        return "\(failed) of \(decided) could not be \(approve ? "approved" : "declined"): \(reason)"
    }
}

/// A permission question a noodlet has open on the person's Mac, which reached this phone through a Hub the bot is shared on.
/// There is no conversation with that bot here to show it in.
struct HostedQuestionEntry: Identifiable {
    let chats: HubChats
    let member: LinkHostedMember
    let question: LinkNoodletPermission
    var id: UUID { question.id }

    /// Each question once: one the Mac itself sent shows in its bot's conversation, and several Hubs may pass on the same.
    @MainActor static func listed(in hubs: [HubChats]) -> [HostedQuestionEntry] {
        var seen = Set(hubs.filter(\.isConnected).flatMap(\.agents).flatMap { $0.permissionQuestions ?? [] }.map(\.id))
        return hubs.filter(\.isConnected).flatMap { chats in
            chats.hostedMembers.flatMap { member in
                (member.permissionQuestions ?? []).filter { seen.insert($0.id).inserted }
                    .map { HostedQuestionEntry(chats: chats, member: member, question: $0) }
            }
        }
    }
}

struct HostedQuestionRow: View {
    let entry: HostedQuestionEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(entry.member.draft.name) on your Mac").font(.subheadline.weight(.semibold))
            NoodletPermissionCard(chats: entry.chats, botID: entry.member.id, question: entry.question)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What a tap on a held call opens: the call, and those the list showed with it, which its sheet can decide together. One
/// opened from a notification comes alone, as the person has not seen the others.
struct ApprovalChoice: Identifiable {
    let entry: ApprovalEntry
    let listed: [ApprovalEntry]
    var id: UUID { entry.id }
}

/// A tool whose calls by one of the person's bots they approved for a while, still running.
struct ApprovalGrantEntry: Identifiable {
    let chats: HubChats
    let bot: LinkBot
    let grant: LinkApprovalGrant
    var id: UUID { grant.id }

    /// Those of the shown space, the first to end first: of bots whose own conversation or one of whose groups is among
    /// `threads`. Nil is All, which lists every one.
    @MainActor static func running(in hubs: [HubChats], threads: [(chats: HubChats, thread: HubThread)]?, now: Date = Date()) -> [ApprovalGrantEntry] {
        var running: [ApprovalGrantEntry] = []
        for chats in hubs {
            for bot in chats.agents where bot.owner == nil && bot.archivedAt == nil && isShown(bot, on: chats, in: threads) {
                for grant in bot.approvalGrants ?? [] where grant.until > now {
                    running.append(ApprovalGrantEntry(chats: chats, bot: bot, grant: grant))
                }
            }
        }
        return running.sorted { $0.grant.until < $1.grant.until }
    }

    @MainActor private static func isShown(_ bot: LinkBot, on chats: HubChats, in threads: [(chats: HubChats, thread: HubThread)]?) -> Bool {
        guard let threads else { return true }
        for shown in threads where shown.chats === chats {
            if shown.thread.conversationID == bot.conversationID { return true }
            if let group = shown.thread.group, group.draft.botIDs.contains(bot.id) { return true }
        }
        return false
    }
}

extension HubChats {
    /// The person's decision on a call one of their bots holds; the Hub runs an approved one, then the list follows.
    func decide(_ approval: LinkApproval, of bot: LinkBot, approve: Bool) async throws {
        _ = try await pairing.request(.decideApproval(LinkApprovalDecision(botID: bot.id, approvalID: approval.id, approve: approve)))
        try await reload()
    }

    /// Approves the bot's calls to this one's tool for a while: those waiting now, and new ones as it makes them.
    func allow(_ approval: LinkApproval, of bot: LinkBot, for length: LinkApprovalLength) async throws {
        try await changeGrants(.allowApprovals(LinkApprovalAllowance(botID: bot.id, approvalID: approval.id, seconds: length.seconds())))
    }

    /// Stops that before its time: the bot's next call to the tool waits for the person again.
    func stopAllowing(_ grant: LinkApprovalGrant, of bot: LinkBot) async throws {
        try await changeGrants(.stopApprovals(LinkApprovalStop(botID: bot.id, grantID: grant.id)))
    }

    /// The list follows a refusal too, as some of the waiting calls may have been approved before one failed.
    private func changeGrants(_ request: LinkRequest) async throws {
        do { _ = try await pairing.request(request) } catch {
            try? await reload()
            throw error
        }
        try await reload()
    }
}

/// A notification for each call a bot holds for the person, with Decline, and with Approve where it shows the whole call,
/// which decide it without opening the app. Posted as the app hears of the call from the Hub, unless its ping already
/// showed it, and taken back once it is decided on any device.
enum ApprovalNotifications {
    private static let log = ProductLog(.mobile, .access)

    /// Either button needs the phone unlocked.
    static func register() {
        let decline = UNNotificationAction(identifier: HeldCallNotification.declineAction, title: "Decline", options: [.authenticationRequired, .destructive])
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: HeldCallNotification.category, actions: [
            UNNotificationAction(identifier: HeldCallNotification.approveAction, title: "Approve", options: [.authenticationRequired]), decline,
        ], intentIdentifiers: []), UNNotificationCategory(identifier: HeldCallNotification.longCategory, actions: [decline], intentIdentifiers: [])])
    }

    /// Announces the Hub's new held calls, takes back those decided, and keeps the icon's number, from the list just
    /// heard. Only the person's own bots hold calls for them.
    @MainActor static func sync(_ chats: HubChats) {
        let directory = chats.pairing.directory
        let entries = ApprovalEntry.listed(in: [chats])
        let known = AppBadge.pendingApprovals(in: directory)
        let questions = chats.agents.filter { $0.owner == nil && $0.archivedAt == nil }.flatMap { bot in
            (bot.permissionQuestions ?? []).map { (bot, $0) }
        }
        let hosted = chats.hostedMembers.flatMap { member in (member.permissionQuestions ?? []).map { (member, $0) } }
        let changes = LinkApproval.changes(listed: entries.map(\.approval), known: known, questions: questions.map { $0.1 } + hosted.map { $0.1 })
        let topic = PushTopic.topic(for: chats.pairing)
        // The Mac and a Hub can both tell of one question: it is announced once, and stays while either still has it.
        let elsewhere = AppBadge.pendingApprovals(besides: directory)
        for (member, question) in hosted where !question.macOnly && !known.contains(question.id) && !elsewhere.contains(question.id) {
            let content = HeldCallNotification.permission(question, member: member, topic: topic)
            let identifier = LinkApproval.notificationIdentifier(question.id)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
        for (bot, question) in questions where !question.macOnly && !known.contains(question.id) && !elsewhere.contains(question.id) {
            let content = HeldCallNotification.permission(question, bot: bot, topic: topic)
            let identifier = LinkApproval.notificationIdentifier(question.id)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
        for approval in changes.new {
            guard let entry = entries.first(where: { $0.id == approval.id }) else { continue }
            let content = HeldCallNotification.content(approval, botID: entry.bot.id, botName: entry.bot.draft.name, topic: topic)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: approval.notificationIdentifier, content: content, trigger: nil))
        }
        Task { await HeldCallNotification.remove(changes.gone.subtracting(elsewhere)) }
        guard changes.pending != AppBadge.pendingApprovals(in: directory) else { return }
        AppBadge.setPendingApprovals(changes.pending, in: directory)
        let hubs = directory.deletingLastPathComponent()
        Task { await AppBadge.show(AppBadge.count(hubs: hubs)) }
    }

    /// The call a notification is about, with the decision when one of its buttons was chosen.
    static func decision(in response: UNNotificationResponse) -> (topic: String, decision: LinkApprovalDecision?, route: NotificationRoute)? {
        let info = response.notification.request.content.userInfo
        guard [HeldCallNotification.category, HeldCallNotification.longCategory].contains(response.notification.request.content.categoryIdentifier),
              let topic = info[LinkPush.topicField] as? String,
              let conversation = (info[LinkPush.conversationField] as? String).flatMap(UUID.init(uuidString:)),
              let approval = (info[HeldCallNotification.approvalKey] as? String).flatMap(UUID.init(uuidString:)),
              let bot = (info[HeldCallNotification.botKey] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        let approve: Bool? = switch response.actionIdentifier {
        case HeldCallNotification.approveAction: true
        case HeldCallNotification.declineAction: false
        default: nil
        }
        return (topic, approve.map { LinkApprovalDecision(botID: bot, approvalID: approval, approve: $0) },
                NotificationRoute(topic: topic, conversation: conversation, approval: approval))
    }

    /// Sends a button's decision to the Hub the call is on, with the app in the background. If the Hub cannot be
    /// reached, a notification says so, as the call still waits.
    @MainActor static func decide(_ decision: LinkApprovalDecision, topic: String) async {
        guard let hubs = AppGroup.hubs, let directory = PushTopic.directory(of: topic, in: hubs) else { return }
        do {
            _ = try await HubPairing(directory: directory, deviceName: UIDevice.current.name).request(.decideApproval(decision))
            AppBadge.setPendingApprovals(AppBadge.pendingApprovals(in: directory).subtracting([decision.approvalID]), in: directory)
            await AppBadge.show(AppBadge.count(hubs: hubs))
        } catch {
            log.error("A decision could not reach the Hub: \(error.localizedDescription)")
            let content = UNMutableNotificationContent()
            content.title = "Not decided"
            content.body = "\(error.localizedDescription) The call still waits for you in Noodle."
            content.sound = .default
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}

/// The Approvals section's title, with a menu to decide several of the calls it lists at once.
struct ApprovalsHeader: View {
    let listed: [ApprovalEntry]
    let isDeciding: Bool
    let decide: @MainActor ([ApprovalEntry], Bool) -> Void

    var body: some View {
        HStack {
            Text("Approvals")
            Spacer()
            if listed.count > 1 {
                Menu {
                    let groups = ApprovalEntry.groups(listed).filter { $0.count > 1 }
                    ApprovalSeveralItems(groups: groups, all: listed, approve: true, decide: decide)
                    ApprovalSeveralItems(groups: groups, all: listed, approve: false, decide: decide)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .imageScale(.large)
                }
                .disabled(isDeciding)
                .accessibilityLabel("Decide Several Calls")
            }
        }
    }
}

/// The menu's choices to approve, or to decline, one bot's calls to a tool or every listed call, each saying how many.
struct ApprovalSeveralItems: View {
    let groups: [[ApprovalEntry]]
    let all: [ApprovalEntry]
    let approve: Bool
    let decide: @MainActor ([ApprovalEntry], Bool) -> Void

    /// As the Mac's ⋯ menu says it. The scope names the bot and tool, and is left out for every listed call.
    static func title(approve: Bool, count: Int, scope: String?) -> String {
        "\(approve ? "Approve" : "Decline") All \(count)" + (scope.map { " from \($0)" } ?? "")
    }

    /// Approving needs each call read, so it is offered only for those whose row shows all of them.
    static func offers(_ calls: [ApprovalEntry], approve: Bool) -> Bool { !approve || calls.allSatisfy { $0.approval.wholeRow != nil } }

    var body: some View {
        Section {
            ForEach(groups.filter { Self.offers($0, approve: approve) }, id: \.first?.id) { group in
                Button(Self.title(approve: approve, count: group.count, scope: group.first?.scope), role: approve ? nil : .destructive) {
                    decide(group, approve)
                }
            }
            // Left out when it would only repeat the one group.
            if all.count > 1, groups.first?.count != all.count, Self.offers(all, approve: approve) {
                Button(Self.title(approve: approve, count: all.count, scope: nil), role: approve ? nil : .destructive) { decide(all, approve) }
            }
        }
    }
}

/// A tool whose calls run without asking, until when, and a button to stop that. It shows whether or not a call waits.
struct ApprovalGrantRow: View {
    let entry: ApprovalGrantEntry
    let failed: @MainActor (String) -> Void
    @State private var stopping = false

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(face: BotFace(entry.bot), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("Auto-Approving \(entry.grant.tool)")
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("Stop") { stop() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(stopping)
                .accessibilityLabel("Stop Auto-Approving \(entry.bot.draft.name) · \(entry.grant.tool)")
        }
    }

    private var detail: String {
        ([entry.bot.draft.name, entry.grant.providerTitle].filter { !$0.isEmpty }
            + ["until \(entry.grant.until.formatted(date: .omitted, time: .shortened))"]).joined(separator: " · ")
    }

    private func stop() {
        stopping = true
        Task {
            do { try await entry.chats.stopAllowing(entry.grant, of: entry.bot) } catch { failed(error.localizedDescription) }
            stopping = false
        }
    }
}

extension View {
    /// Says why some of several calls could not be decided, or auto-approving not stopped.
    func approvalProblem(_ problem: Binding<String?>) -> some View {
        alert("Approvals", isPresented: Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem.wrappedValue ?? "")
        }
    }
}

struct ApprovalListRow: View {
    let entry: ApprovalEntry

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(face: BotFace(entry.bot), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                // A short call is there in full, on a second line if need be, as several can then be approved at once.
                let whole = entry.approval.wholeRow
                Text(whole.map { "\(entry.approval.tool) \($0)" } ?? entry.action)
                    .lineLimit(whole == nil ? 1 : nil)
                Text("\(entry.bot.draft.name) · \(entry.approval.providerTitle)")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(whole == nil ? 1 : nil)
            }
            Spacer(minLength: 4)
            Text(entry.approval.createdAt, style: .relative)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .contentShape(.rect)
    }
}

/// How the approval sheet keeps the call and the decision in view: a tool can come with a whole manual, which folds to
/// a few lines, and the sheet opens at full height when the call itself has more to read than half the screen shows.
enum ApprovalSheetLayout {
    /// Lines of a tool's description shown until the person asks for the rest.
    static let foldedDescriptionLines = 3
    /// About how many characters of body text a line of the sheet holds on a phone.
    static let lineLength = 36
    /// Lines of the call and its reason that the half-height sheet shows under the folded description, above its buttons.
    static let halfHeightLines = 4

    static func estimatedLines(_ text: String) -> Int {
        text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, ($1.count + lineLength - 1) / lineLength) }
    }

    /// The tool's description does not count, as it folds; each value is read with its name, as its row shows it.
    static func opensAtFullHeight(_ approval: LinkApproval) -> Bool {
        let call = approval.inputLines.reduce(0) { $0 + estimatedLines("\($1.name) \($1.value)") }
        return call + estimatedLines(MarkdownPlainText.convert(approval.reason, lines: true)) > halfHeightLines
    }
}

/// One held call in full: exactly what will run, from the call itself, and the bot's reason, marked as its own words.
/// Approve and Decline stay at the bottom, however much there is to read, beside a menu to decide more than this call.
struct ApprovalSheet: View {
    let entry: ApprovalEntry
    /// The calls the list showed with this one.
    let listed: [ApprovalEntry]
    let openConversation: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var deciding = false
    @State private var error: String?
    @State private var detent: PresentationDetent

    init(choice: ApprovalChoice, openConversation: @escaping () -> Void) {
        entry = choice.entry
        listed = choice.listed
        self.openConversation = openConversation
        _detent = State(initialValue: ApprovalSheetLayout.opensAtFullHeight(choice.entry.approval) ? .large : .medium)
    }

    var body: some View {
        let lines = entry.approval.inputLines
        NavigationStack {
            Form {
                Section {
                    if !entry.approval.toolDescription.isEmpty {
                        ToolDescription(text: MarkdownPlainText.convert(entry.approval.toolDescription, lines: true))
                    }
                    // By place, as two names may look the same once what is hidden in them shows.
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        LabeledContent(line.name) {
                            Text(line.value.isEmpty ? "(empty)" : line.value)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                } header: {
                    // The whole name of the tool, which the title may cut, and how much there is to read.
                    Text([entry.approval.tool, entry.approval.providerTitle, CallText.count(of: lines.count)].compactMap(\.self)
                        .map(CallText.visible).joined(separator: " · "))
                }
                Section {
                    Text(MarkdownPlainText.convert(entry.approval.reason, lines: true))
                } header: {
                    Text("\(entry.bot.draft.name) says")
                }
                if entry.thread != nil {
                    Section {
                        Button("Open Conversation") {
                            dismiss()
                            openConversation()
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { decision }
            .navigationTitle(entry.approval.tool)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
    }

    private var decision: some View {
        VStack(spacing: 8) {
            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 12) {
                more
                Button(role: .destructive) { decide(false) } label: { Text("Decline").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                Button { decide(true) } label: { Text("Approve").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            .disabled(deciding)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    /// As the Mac's ⋯ menu: the bot's calls to this tool, every listed call, or the bot's calls to this tool for a while,
    /// where the Hub can do that. It shows only when it has something to offer.
    @ViewBuilder private var more: some View {
        let waiting = listed.filter { $0.isWaiting }
        let group = waiting.filter { $0.isSameTool(as: entry) }
        let grants = entry.chats.agent(entry.bot.id)?.approvalGrants
        if waiting.count > 1 || grants != nil {
            Menu {
                let groups = group.count > 1 ? [group] : []
                ApprovalSeveralItems(groups: groups, all: waiting, approve: true, decide: decideAll)
                if let grants {
                    Section {
                        if let grant = grants.first(where: { $0.tool == entry.approval.tool && $0.providerTitle == entry.approval.providerTitle
                            && $0.until > Date() }) {
                            Button("Stop Auto-Approving \(entry.scope) (\(grant.minutesLeft()) min left)") {
                                run { try await entry.chats.stopAllowing(grant, of: entry.bot) }
                            }
                        } else {
                            ForEach(LinkApprovalLength.allCases, id: \.self) { length in
                                Button(length.title) { run { try await entry.chats.allow(entry.approval, of: entry.bot, for: length) } }
                            }
                        }
                    }
                }
                ApprovalSeveralItems(groups: groups, all: waiting, approve: false, decide: decideAll)
            } label: {
                // A text label keeps the button as tall as Decline and Approve; a symbol makes it shorter.
                Text("⋯")
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .fixedSize()
            .accessibilityLabel("More Ways to Decide")
        }
    }

    private func decide(_ approve: Bool) {
        run { try await entry.chats.decide(entry.approval, of: entry.bot, approve: approve) }
    }

    private func decideAll(_ entries: [ApprovalEntry], _ approve: Bool) {
        run { if let problem = await ApprovalEntry.decideAll(entries, approve: approve) { throw LinkError(problem) } }
    }

    /// Closes the sheet once done, or says here why it was not.
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        deciding = true
        error = nil
        Task {
            do {
                try await action()
                dismiss()
            } catch {
                self.error = error.localizedDescription
                deciding = false
            }
        }
    }
}

/// A tool's own description, folded to a few lines until the person asks for the rest, so a whole manual does not push
/// the call off screen. Show More appears only when the lines shown leave some out.
private struct ToolDescription: View {
    let text: String
    @State private var expanded = false
    @State private var foldedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : ApprovalSheetLayout.foldedDescriptionLines)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !expanded { foldedHeight = $0 } }
                .background(alignment: .top) {
                    Text(text)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
            if expanded || fullHeight > foldedHeight + 1 {
                Button(expanded ? "Show Less" : "Show More") { withAnimation { expanded.toggle() } }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
    }
}
