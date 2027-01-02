// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import NoodleCore
import NoodleRuntimeSettings
import SwiftUI

/// One action along the bottom of a profile: a button, Suspend with its choice of how long, or a view of the app's own
/// drawn with `ProfileActionLabel`.
struct ProfileCardAction: Identifiable {
    enum Kind {
        case button(title: String, systemImage: String, help: String, disabled: Bool, action: () -> Void)
        /// Unsuspend for one suspended; otherwise Suspend, offering how long. Nil lifts a suspension.
        case suspend(isSuspended: Bool, noun: String, set: (Date?) -> Void)
        /// Delete, which asks first, saying `message`; `noun` is what is deleted, such as "Bot".
        case delete(noun: String, message: String, delete: () -> Void)
        case custom(AnyView)
    }

    let id: String
    let kind: Kind

    static func button(_ title: String, systemImage: String, help: String, disabled: Bool = false,
                       action: @escaping () -> Void) -> Self {
        Self(id: title, kind: .button(title: title, systemImage: systemImage, help: help, disabled: disabled, action: action))
    }

    static func suspend(isSuspended: Bool, noun: String, set: @escaping (Date?) -> Void) -> Self {
        Self(id: "suspend", kind: .suspend(isSuspended: isSuspended, noun: noun, set: set))
    }

    static func custom(_ id: String, _ view: some View) -> Self { Self(id: id, kind: .custom(AnyView(view))) }
}

extension ProfileCardAction {
    // A bot's profile lists them in this order: Reply, Message, Call, the app's own such as Computer, Edit, Usage,
    // then Suspend.

    static func reply(_ action: @escaping () -> Void) -> Self {
        .button("Reply", systemImage: "arrowshape.turn.up.left", help: "Reply in Group", action: action)
    }

    /// Dimmed when there is no conversation to open.
    static func message(canOpen: Bool = true, _ action: @escaping () -> Void) -> Self {
        .button("Message", systemImage: "bubble.left", help: "Direct Message", disabled: !canOpen, action: action)
    }

    static func call(_ name: String, _ action: @escaping () -> Void) -> Self {
        .button("Call", systemImage: "phone", help: "Call \(name)", action: action)
    }

    /// `noun` is what the app calls a bot.
    static func edit(_ noun: String, _ action: @escaping () -> Void) -> Self {
        .button("Edit", systemImage: "pencil", help: "Edit \(noun)", action: action)
    }

    static func usage(_ action: @escaping () -> Void) -> Self {
        .button("Usage", systemImage: "chart.bar", help: "Show Usage", action: action)
    }

    /// An archived bot's or group's profile: nothing else applies until it is brought back, so it offers that, or
    /// deleting it, which asks first. `noun` is what the app calls it, such as "Bot".
    static func archived(_ noun: String, deletionMessage: String, unarchive: @escaping () -> Void,
                         delete: @escaping () -> Void) -> [Self] {
        [.button("Unarchive", systemImage: "archivebox", help: "Unarchive \(noun)", action: unarchive),
         Self(id: "Delete", kind: .delete(noun: noun, message: deletionMessage, delete: delete))]
    }
}

/// A bot's, agent's or group's profile, the same in every app: its picture and name, a status, what it is for, and
/// its actions, up to four a row. The app gives the picture, the status and the actions.
struct ProfileCard: View {
    let picture: AnyView
    let name: String
    /// Under the name, such as Archived or what the agent is doing; nil shows nothing there.
    var status: AnyView?
    let description: String
    var detail: String?
    var groups: AnyView?
    let actions: [ProfileCardAction]
    let closeLabel: String
    let close: () -> Void
    @State private var confirmsDeletion = false

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(closeLabel)
            }
            picture
            Text(name)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if let status { status }
            ScrollView {
                VStack(spacing: 8) {
                    Text(description).foregroundStyle(.secondary)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: 120)
            if let groups { groups }
            VStack(spacing: 8) {
                ForEach(ProfileActionRows.split(actions.map(\.id)), id: \.self) { row in
                    HStack(spacing: 8) {
                        ForEach(row, id: \.self) { id in
                            if id != row.first { Divider().frame(height: 32).accessibilityHidden(true) }
                            if let action = actions.first(where: { $0.id == id }) { view(for: action) }
                        }
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .frame(width: 320)
        .background(ProfileOutsideClickDismissal(dismiss: close))
    }

    @ViewBuilder private func view(for action: ProfileCardAction) -> some View {
        switch action.kind {
        case let .button(title, systemImage, help, disabled, perform):
            Button(action: perform) { ProfileActionLabel(title: title, systemImage: systemImage) }
                .disabled(disabled)
                .help(help)
                .accessibilityLabel(help)
        case let .suspend(isSuspended, noun, set):
            if isSuspended {
                Button { set(nil) } label: { ProfileActionLabel(title: "Unsuspend", systemImage: "play.circle") }
                    .help("Unsuspend \(noun)")
                    .accessibilityLabel("Unsuspend \(noun)")
            } else {
                // Looks like the buttons beside it; a click offers how long.
                Menu {
                    ForEach(LinkSuspensionChoice.allCases, id: \.self) { choice in
                        Button(choice.title) { set(choice.until()) }
                    }
                } label: {
                    ProfileActionLabel(title: "Suspend", systemImage: "pause.circle")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .help("Suspend \(noun)")
                .accessibilityLabel("Suspend \(noun)")
            }
        case let .delete(noun, message, delete):
            Button { confirmsDeletion = true } label: { ProfileActionLabel(title: "Delete", systemImage: "trash") }
                .help("Delete \(noun)")
                .accessibilityLabel("Delete \(noun)")
                .confirmationDialog("Delete \(noun)?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
                    Button("Delete \(noun)", role: .destructive) {
                        close()
                        delete()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(message)
                }
        case let .custom(view):
            view
        }
    }

    /// The text a profile shows for what it is for, or that nothing was written yet.
    static func description(_ text: String?) -> String {
        let value = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? "No description yet." : value
    }
}

/// Suspend, in a conversation's menu in every app: how long, or Unsuspend for one suspended. Nil lifts a suspension.
struct SuspendMenu: View {
    let isSuspended: Bool
    /// What is suspended, such as "Bot".
    let noun: String
    /// Over the choices of how long, such as what else suspending changes.
    var note: String?
    let set: (Date?) -> Void

    var body: some View {
        if isSuspended {
            Button("Unsuspend \(noun)") { set(nil) }
        } else {
            Menu("Suspend \(noun)") {
                if let note {
                    Section(note) { choices }
                } else {
                    choices
                }
            }
        }
    }

    private var choices: some View {
        ForEach(LinkSuspensionChoice.allCases, id: \.self) { choice in
            Button(choice.title) { set(choice.until()) }
        }
    }
}

/// The capsule under a profile's name: Archived, a status, or what an agent is doing.
struct ProfileStatusBadge: View {
    let text: String
    var dot: Color?
    var faded = false
    var isProblem = false
    /// When the status was set, said under it.
    var setAt: Date?

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
                Text(text).lineLimit(2)
            }
            .font(.callout)
            .foregroundStyle(isProblem ? Color.red : faded ? Color.secondary : Color.primary)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.quaternary, in: Capsule())
            if let setAt {
                Text(setAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension ProfileStatusBadge {
    /// Archived, or the status the bot set itself, faded once older than a heartbeat, since the bot has had its
    /// chance to update it and it may no longer hold; nil when it set none.
    static func bot(_ agent: AgentRecord, heartbeat: TimeInterval) -> Self? {
        if agent.archivedAt != nil { return Self(text: "Archived", faded: true) }
        guard let status = agent.status else { return nil }
        return Self(text: status, faded: agent.isStatusStale(after: heartbeat), setAt: agent.statusSetAt)
    }
}

/// One of the actions along the bottom of a bot's or group's profile.
struct ProfileActionLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 18))
                .frame(height: 20)
            // Its whole title, such as Unsuspend: the actions share a row equally, and a longer title takes room
            // from the others rather than being cut short.
            Text(title)
                .font(.caption)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// Informational profiles can be dismissed without a decision. Keep this local
/// to the profile: clicking outside an editor must not discard unsaved changes.
struct ProfileOutsideClickDismissal: NSViewRepresentable {
    let dismiss: () -> Void

    func makeNSView(context: Context) -> DismissalView { DismissalView() }

    func updateNSView(_ view: DismissalView, context: Context) {
        view.dismiss = dismiss
    }

    static func dismantleNSView(_ view: DismissalView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class DismissalView: NSView {
        var dismiss: (() -> Void)?
        private var mouseMonitor: Any?
        private var deactivationObserver: NSObjectProtocol?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                let outside = MainActor.assumeIsolated {
                    guard let self, let sheet = self.window, let parent = sheet.sheetParent,
                          event.window === parent else { return false }
                    let point = parent.convertPoint(toScreen: event.locationInWindow)
                    guard !sheet.frame.contains(point) else { return false }
                    self.dismiss?()
                    return true
                }
                // Dismiss only; don't activate whatever was behind the sheet.
                return outside ? nil : event
            }
            deactivationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss?() }
            }
        }

        func stopMonitoring() {
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
            if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver) }
            mouseMonitor = nil
            deactivationObserver = nil
        }
    }
}

/// Opens the bot's one computer or browser, or offers a choice when it has several.
struct CompanionOpenButton: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let systemImage: String
    let items: [CompanionAssignmentItem]
    var avatar: ((CompanionAssignmentItem, CGFloat) -> AnyView)?
    let reportError: (String) -> Void
    let open: (UUID) async throws -> Void
    @State private var choosing = false

    var body: some View {
        Button {
            if items.count == 1 { launch(items[0].id) } else { choosing.toggle() }
        } label: { ProfileActionLabel(title: title, systemImage: systemImage) }
        .help(items.count == 1 ? "Open \(items[0].name)" : "Open \(title)")
        .accessibilityLabel(items.count == 1 ? "Open \(items[0].name)" : "Open \(title)")
        .popover(isPresented: $choosing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(items) { item in
                    Button { launch(item.id) } label: {
                        HStack(spacing: 8) {
                            CompanionAssignmentAvatar(item: item, size: 22, custom: avatar)
                            Text(item.name).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(item.tooltip)
                    .accessibilityLabel("Open \(item.name)")
                }
            }
            .padding(6)
            .frame(minWidth: 200, maxWidth: 280)
        }
    }

    private func launch(_ id: UUID) {
        choosing = false
        Task {
            do { try await open(id); dismiss() }
            catch { reportError(error.localizedDescription) }
        }
    }
}
