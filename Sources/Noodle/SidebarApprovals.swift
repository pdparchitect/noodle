// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import NoodleCore
import NoodleRuntime
import SwiftUI

/// What the Approvals section needs from the app whose bots' tool calls are held for the person.
@MainActor protocol AgentApprovalHost: AnyObject {
    var approvals: AgentApprovalDesk { get }
    /// The bot's picture, 22 points across.
    func taskAvatar(_ agent: AgentRecord) -> AnyView
    func openConversation(for approval: AgentApproval, of agentID: UUID)
}

/// The sidebar's Approvals section: the calls in the shown space a bot is waiting on the person to approve. It cannot be
/// hidden or collapsed, as a held call expires unless someone decides it, and it shows only while one waits: those outside
/// the space are counted on a last line, which shows them all. One bot's calls to one tool sit together, and past the
/// first few the rest fold under Show More.
struct SidebarApprovals: View {
    let store: any AgentApprovalHost
    let agents: [AgentRecord]
    /// In a list, a section; in the icon grid, plain rows under a title.
    let inList: Bool
    /// Whether the shown space holds a bot's call; an app without spaces shows every one.
    var holds: (AgentApproval, UUID) -> Bool = { _, _ in true }
    /// Leaves the space for All, where every call shows.
    var showAllSpaces: () -> Void = {}
    @State private var showsAll = false
    private static let shown = AgentApprovalDesk.collapsedCount

    var body: some View {
        let (groups, elsewhere) = store.approvals.groups(agents, holds: holds)
        if !groups.isEmpty || elsewhere > 0 {
            if inList {
                Section {
                    rows(groups, elsewhere: elsewhere)
                } header: {
                    Text("Approvals")
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Approvals")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                    rows(groups, elsewhere: elsewhere)
                }
            }
        }
    }

    @ViewBuilder
    private func rows(_ groups: [AgentApprovalGroup], elsewhere: Int) -> some View {
        let all = groups.flatMap { group in group.approvals.map { (agent: group.agent, approval: $0) } }
        let entries = groups.flatMap { group in group.approvals.map { (group: group, approval: $0) } }
        ForEach(showsAll ? entries : Array(entries.prefix(Self.shown)), id: \.approval.id) { entry in
            ApprovalRow(store: store, group: entry.group, approval: entry.approval, all: all)
                .selectionDisabled()
                .listRowInsets(EdgeInsets(top: 2, leading: 14, bottom: 2, trailing: 10))
        }
        if entries.count > Self.shown {
            Button(showsAll ? "Show Less" : "Show \(entries.count - Self.shown) More") { showsAll.toggle() }
                .buttonStyle(.accentLink)
                .selectionDisabled()
                .listRowInsets(EdgeInsets(top: 2, leading: 14, bottom: 2, trailing: 10))
        }
        if elsewhere > 0 {
            Button(LinkApproval.elsewhere(elsewhere), action: showAllSpaces)
                .buttonStyle(.accentLink)
                .selectionDisabled()
                .listRowInsets(EdgeInsets(top: 2, leading: 14, bottom: 2, trailing: 10))
        }
    }
}

private struct ApprovalRow: View {
    let store: any AgentApprovalHost
    /// The bot's calls to this tool that wait, this one among them.
    let group: AgentApprovalGroup
    let approval: AgentApproval
    /// Every call the section lists.
    let all: [(agent: AgentRecord, approval: AgentApproval)]
    @State private var isPresented = false

    private var agent: AgentRecord { group.agent }

    var body: some View {
        HStack(spacing: 8) {
            store.taskAvatar(agent)
            VStack(alignment: .leading, spacing: 1) {
                // The tool, then what it is given, dimmed, so a script never reads as the call's name.
                // A short call is there in full, on a second line if need be, as several can then be approved at once.
                let whole = approval.wholeRow
                Text("\(approval.tool)\(Text((whole ?? ApprovalText.argument(approval)).map { " \($0)" } ?? "").foregroundStyle(.secondary))")
                    .lineLimit(whole == nil ? 1 : nil)
                Text("\(agent.displayName) · \(approval.providerTitle)")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(whole == nil ? 1 : nil)
            }
            Spacer(minLength: 4)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { isPresented = true }
        .help("\(MarkdownPlainText.convert(approval.reason, lines: true)) (\(SidebarTimestamp.text(for: approval.createdAt)))")
        .accessibilityAddTraits(.isButton)
        .contextMenu {
            // The row shows the start of the call at most: a click shows all of it, with Approve.
            Button("Decline") { store.approvals.decide(approval, of: agent, approve: false) }
            Divider()
            Button("Open Conversation") { store.openConversation(for: approval, of: agent.id) }
        }
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            ApprovalPopover(store: store, group: group, approval: approval, all: all, isPresented: $isPresented)
        }
    }
}

/// The popover's ⋯ menu, for deciding more than this call: the bot's calls to this tool, every waiting call, or the
/// bot's calls to this tool for a while, and stopping that again. `done` closes the popover once something is chosen.
/// It shows only when it has something to offer.
private struct ApprovalMoreMenu: View {
    let desk: AgentApprovalDesk
    let group: AgentApprovalGroup
    let all: [(agent: AgentRecord, approval: AgentApproval)]
    let done: () -> Void

    var body: some View {
        // A Hub's bot with only this call waiting has nothing more to decide here.
        if group.approvals.count > 1 || all.count > 1 || desk.canGrant(group.agent.id) {
            // Each minute, so a running grant's time left stays current.
            TimelineView(.everyMinute) { context in
                Menu {
                    items(now: context.date)
                } label: {
                    // A text label keeps the button as tall as Decline and Approve; a symbol makes it shorter.
                    Text("⋯")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Decide several calls")
            }
        }
    }

    @ViewBuilder private func items(now: Date) -> some View {
        let ofGroup = group.approvals.map { (agent: group.agent, approval: $0) }
        if group.approvals.count > 1, ApprovalText.canApproveTogether(group.approvals, of: all.count) {
            Section {
                Button("Approve All \(group.approvals.count) from \(ApprovalText.scope(group))") { desk.decideAll(ofGroup, approve: true); done() }
            }
        }
        if desk.canGrant(group.agent.id) {
            Section {
                if let grant = desk.grant(of: group.agent.id, provider: group.provider, tool: group.tool) {
                    let left = max(1, Int((grant.until.timeIntervalSince(now) / 60).rounded(.up)))
                    Button("Stop Auto-Approving \(ApprovalText.scope(group)) (\(left) min left)") { desk.revoke(grant); done() }
                } else {
                    ForEach(AgentApprovalGrantLength.allCases, id: \.self) { length in
                        Button(ApprovalText.title(length)) { desk.startAllowing(group, for: length); done() }
                    }
                }
            }
        }
        if all.count > 1, ApprovalText.canApproveTogether(all.map(\.approval), of: all.count) {
            Section {
                Button("Approve All \(all.count)") { desk.decideAll(all, approve: true); done() }
            }
        }
        if group.approvals.count > 1 {
            Section {
                Button("Decline All \(group.approvals.count) from \(ApprovalText.scope(group))") { desk.decideAll(ofGroup, approve: false); done() }
            }
        }
        if all.count > 1 {
            Section {
                Button("Decline All \(all.count)") { desk.decideAll(all, approve: false); done() }
            }
        }
    }
}

/// One held call in full: exactly what will run, from the call itself, and the bot's reason, marked as its own words.
struct ApprovalPopover: View {
    let store: any AgentApprovalHost
    /// The bot's calls to this tool that wait, this one among them.
    let group: AgentApprovalGroup
    let approval: AgentApproval
    /// Every call the section lists.
    let all: [(agent: AgentRecord, approval: AgentApproval)]
    @Binding var isPresented: Bool

    private var agent: AgentRecord { group.agent }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(CallText.visible(approval.tool))
                    .font(.body.monospaced().weight(.semibold))
                Spacer(minLength: 8)
                Text(CallText.visible(approval.providerTitle))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            // A server's tool can come with a whole manual and take a whole script, so the call scrolls and the
            // buttons stay on screen.
            CappedHeight(limit: 360) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !approval.toolDescription.isEmpty {
                            Text(MarkdownPlainText.convert(approval.toolDescription, lines: true))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        let lines = approval.inputLines
                        if !lines.isEmpty {
                            if let count = CallText.count(of: lines.count) {
                                Text(count)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 4) {
                                // By place, as two names may look the same once what is hidden in them shows.
                                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                                    GridRow {
                                        // Written as a key in the call, so it reads as the value's name.
                                        Text("\(line.name):")
                                            .font(.callout.monospaced())
                                            .foregroundStyle(.secondary)
                                        ApprovalValue(value: line.value.isEmpty ? "(empty)" : line.value)
                                            .alignmentGuide(.firstTextBaseline) { $0[.top] + ApprovalValue.font.ascender }
                                    }
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(agent.displayName) says")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Text(MarkdownPlainText.convert(approval.reason, lines: true))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            HStack {
                Button("Open Conversation") {
                    store.openConversation(for: approval, of: agent.id)
                    isPresented = false
                }
                .buttonStyle(.accentLink)
                .fixedSize()
                Spacer()
                ApprovalMoreMenu(desk: store.approvals, group: group, all: all, done: { isPresented = false })
                Button("Decline") {
                    store.approvals.decide(approval, of: agent, approve: false)
                    isPresented = false
                }
                Button("Approve") {
                    store.approvals.decide(approval, of: agent, approve: true)
                    isPresented = false
                }
                // No key approves: a Return meant for something else must never run a call.
                .buttonStyle(.borderedProminent)
            }
            .disabled(store.approvals.deciding.contains(approval.id))
        }
        .padding(14)
        .frame(width: 340)
    }
}

/// Its one view as tall as it would be, up to `limit`.
private struct CappedHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? size.width, height: min(size.height, limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// One value of a held call, all of it, as Approve is below. Its lines are wrapped at the edge, at any character: nothing
/// goes on out of sight, and no hyphen appears that is not there, as it would read as part of what will run.
private struct ApprovalValue: NSViewRepresentable {
    let value: String
    static let font = NSFont.monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: "")
        field.isSelectable = true
        // Without it, selecting loses the font and how lines wrap.
        field.allowsEditingTextAttributes = true
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        guard field.stringValue != value else { return }
        let wrapping = NSMutableParagraphStyle()
        wrapping.lineBreakMode = .byCharWrapping
        field.attributedStringValue = NSAttributedString(string: value, attributes: [.font: Self.font, .foregroundColor: NSColor.labelColor,
                                                                                     .paragraphStyle: wrapping])
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTextField, context: Context) -> CGSize? {
        let width = min(max(proposal.width ?? 10_000, 40), 10_000)
        return field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1_000_000))
    }
}

extension ApprovalText {
    /// Whether the sidebar, which lists `count` calls, shows each of these in full, none cut or folded under Show More. Only
    /// then are they approved together.
    static func canApproveTogether(_ calls: [AgentApproval], of count: Int) -> Bool {
        count <= AgentApprovalDesk.collapsedCount && calls.allSatisfy { $0.wholeRow != nil }
    }

    /// The first value the call is given, such as who, as plain text on one line: what the row shows after the tool.
    /// A bot may write Markdown; the popover shows each value as it will be sent.
    static func argument(_ approval: AgentApproval) -> String? {
        guard let first = approval.inputLines.first else { return nil }
        let text = MarkdownPlainText.convert(first.value)
        return text.isEmpty ? nil : text
    }
}
