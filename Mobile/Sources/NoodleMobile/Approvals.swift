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
}

extension HubChats {
    /// The person's decision on a call one of their bots holds; the Hub runs an approved one, then the list follows.
    func decide(_ approval: LinkApproval, of bot: LinkBot, approve: Bool) async throws {
        _ = try await pairing.request(.decideApproval(LinkApprovalDecision(botID: bot.id, approvalID: approval.id, approve: approve)))
        try await reload()
    }
}

/// A notification for each call a bot holds for the person, with Approve and Decline, which decide it without opening
/// the app. Posted as the app hears of the call from the Hub, unless its ping already showed it, and taken back once it
/// is decided on any device.
enum ApprovalNotifications {
    private static let log = ProductLog(.mobile, .access)

    /// Either button needs the phone unlocked.
    static func register() {
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: HeldCallNotification.category, actions: [
            UNNotificationAction(identifier: HeldCallNotification.approveAction, title: "Approve", options: [.authenticationRequired]),
            UNNotificationAction(identifier: HeldCallNotification.declineAction, title: "Decline", options: [.authenticationRequired, .destructive]),
        ], intentIdentifiers: [])])
    }

    /// Announces the Hub's new held calls, takes back those decided, and keeps the icon's number, from the list just
    /// heard. Only the person's own bots hold calls for them.
    @MainActor static func sync(_ chats: HubChats) {
        let directory = chats.pairing.directory
        let entries = ApprovalEntry.listed(in: [chats])
        let changes = LinkApproval.changes(listed: entries.map(\.approval), known: AppBadge.pendingApprovals(in: directory))
        let topic = PushTopic.topic(for: chats.pairing)
        for approval in changes.new {
            guard let entry = entries.first(where: { $0.id == approval.id }) else { continue }
            let content = HeldCallNotification.content(approval, botID: entry.bot.id, botName: entry.bot.draft.name, topic: topic)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: approval.notificationIdentifier, content: content, trigger: nil))
        }
        Task { await HeldCallNotification.remove(changes.gone) }
        guard changes.pending != AppBadge.pendingApprovals(in: directory) else { return }
        AppBadge.setPendingApprovals(changes.pending, in: directory)
        let hubs = directory.deletingLastPathComponent()
        Task { await AppBadge.show(AppBadge.count(hubs: hubs)) }
    }

    /// The call a notification is about, with the decision when one of its buttons was chosen.
    static func decision(in response: UNNotificationResponse) -> (topic: String, decision: LinkApprovalDecision?, route: NotificationRoute)? {
        let info = response.notification.request.content.userInfo
        guard response.notification.request.content.categoryIdentifier == HeldCallNotification.category,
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

struct ApprovalListRow: View {
    let entry: ApprovalEntry

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(face: BotFace(entry.bot), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.action)
                    .lineLimit(1)
                Text("\(entry.bot.draft.name) · \(entry.approval.providerTitle)")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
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
/// Approve and Decline stay at the bottom, however much there is to read.
struct ApprovalSheet: View {
    let entry: ApprovalEntry
    let openConversation: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var deciding = false
    @State private var error: String?
    @State private var detent: PresentationDetent

    init(entry: ApprovalEntry, openConversation: @escaping () -> Void) {
        self.entry = entry
        self.openConversation = openConversation
        _detent = State(initialValue: ApprovalSheetLayout.opensAtFullHeight(entry.approval) ? .large : .medium)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !entry.approval.toolDescription.isEmpty {
                        ToolDescription(text: MarkdownPlainText.convert(entry.approval.toolDescription, lines: true))
                    }
                    ForEach(entry.approval.inputLines, id: \.name) { line in
                        LabeledContent(line.name) {
                            Text(line.value)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                } header: {
                    Text(entry.approval.providerTitle)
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

    private func decide(_ approve: Bool) {
        deciding = true
        Task {
            do {
                try await entry.chats.decide(entry.approval, of: entry.bot, approve: approve)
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
