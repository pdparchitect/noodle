// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(SwiftUI)
import SwiftUI

extension Color {
    static func awaitingAnswer(in scheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        if scheme == .dark {
            return .purple.mix(with: .indigo, by: 0.55).mix(with: .white, by: contrast == .increased ? 0.54 : 0.36)
        }
        return .purple.mix(with: .black, by: contrast == .increased ? 0.42 : 0.25)
    }
}

public struct PrivateShareMessage: View {
    private let share: LinkShare?
    private let ending: Bool
    private let problem: String?
    private let answer: (LinkShare) -> Void
    private let end: (LinkShare) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    public init(share: LinkShare?, ending: Bool = false, problem: String? = nil,
                answer: @escaping (LinkShare) -> Void, end: @escaping (LinkShare) -> Void) {
        self.share = share
        self.ending = ending
        self.problem = problem
        self.answer = answer
        self.end = end
    }

    #if os(macOS)
    private let font = Font.callout
    #else
    private let font = Font.subheadline
    #endif

    public var body: some View {
        let waiting = share?.needsAnswer == true
        let detail = Color.primary.opacity(contrast == .increased ? 1 : 0.78)
        let ink = Color.awaitingAnswer(in: scheme, contrast: contrast)
        VStack(alignment: .leading, spacing: 8) {
            Label(share?.title ?? LinkShare.endedTitle, systemImage: waiting || share?.state == .shared ? "lock.fill" : "lock.slash")
                .font(font.weight(waiting ? .semibold : .medium))
                .foregroundStyle(waiting ? ink : Color.primary)
            if let share {
                ForEach(share.items.indices, id: \.self) { index in
                    let item = share.items[index]
                    Label(item.name, systemImage: item.kind == .file ? "doc" : "key")
                        .font(font).lineLimit(2).foregroundStyle(detail)
                }
                if let expiry = share.expiryText { Text(expiry).font(.caption).foregroundStyle(detail) }
                if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
                if waiting {
                    DecisionButtons(accept: "Share…", decline: "Decline") { accepted in
                        if accepted { answer(share) } else { end(share) }
                    }
                    .disabled(ending)
                } else if share.state == .shared || share.isOpen {
                    Button("Remove") { end(share) }.buttonStyle(.bordered).disabled(ending)
                }
            }
        }
        .modifier(DecisionCard(waiting: waiting))
    }
}

public struct NoodletPermissionMessage: View {
    private let question: LinkNoodletPermission
    private let deciding: Bool
    private let problem: String?
    private let answer: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    public init(question: LinkNoodletPermission, deciding: Bool = false, problem: String? = nil,
                answer: @escaping (Bool) -> Void) {
        self.question = question
        self.deciding = deciding
        self.problem = problem
        self.answer = answer
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(question.macOnly ? "Answer on the Mac" : "Noodlet permission", systemImage: "hand.raised.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.awaitingAnswer(in: scheme, contrast: contrast))
            Text(verbatim: question.macOnly ? "“" + question.title + "” · " + question.text : question.text)
            Text(question.macOnly ? "Respond to the macOS prompt on the Mac." : "This controls access on the Mac. If macOS asks too, answer there.")
                .font(.caption).foregroundStyle(.secondary)
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            if !question.macOnly {
                DecisionButtons(accept: "Allow", decline: "Don’t Allow", decide: answer)
                    .disabled(deciding)
            }
        }
        .modifier(DecisionCard(waiting: true))
    }
}

/// Only the owner can act on a request or see a connection name.
public struct ToolRequestMessage<Icon: View>: View {
    private let request: LinkToolRequest
    private let isOwner: Bool
    private let ownerName: String?
    private let connectionName: String?
    private let busy: Bool
    private let problem: String?
    private let icon: Icon
    private let decide: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    public init(request: LinkToolRequest, isOwner: Bool, ownerName: String? = nil,
                connectionName: String? = nil, busy: Bool = false, problem: String? = nil,
                @ViewBuilder icon: () -> Icon, decide: @escaping (Bool) -> Void) {
        self.request = request
        self.isOwner = isOwner
        self.ownerName = ownerName
        self.connectionName = isOwner ? connectionName : nil
        self.busy = busy
        self.problem = problem
        self.icon = icon()
        self.decide = decide
    }

    #if os(macOS)
    private let font = Font.callout
    private let size: CGFloat = 18
    #else
    private let font = Font.subheadline
    private let size: CGFloat = 22
    #endif

    public var body: some View {
        if request.state == .waiting {
            TimelineView(.explicit([Date.now, request.expiresAt])) { context in
                card(waiting: context.date < request.expiresAt)
            }
        } else {
            card(waiting: false)
        }
    }

    private func card(waiting: Bool) -> some View {
        let actionable = waiting && isOwner
        let ink = Color.awaitingAnswer(in: scheme, contrast: contrast)
        let connected = request.state == .connected
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                icon.scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
                Text(verbatim: actionable ? "Wants to Use \(request.name)" : request.name)
                    .font(font.weight(actionable ? .semibold : .medium))
                    .foregroundStyle(actionable ? ink : Color.primary)
            }
            if actionable {
                Text(verbatim: request.reason).font(font)
                Text(verbatim: request.summary).font(font).foregroundStyle(.secondary)
                if let problem { Text(verbatim: problem).font(.caption).foregroundStyle(.red) }
                DecisionButtons(accept: "Connect", decline: "Not Now", decide: decide)
                    .disabled(busy)
            } else {
                HStack(spacing: 5) {
                    Image(systemName: waiting ? "clock" : connected ? "checkmark.circle" : "minus.circle")
                        .accessibilityHidden(true)
                    Text(verbatim: status(waiting: waiting, connected: connected))
                }
                .font(font).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .modifier(DecisionCard(waiting: actionable))
    }

    private func status(waiting: Bool, connected: Bool) -> String {
        if waiting {
            if let ownerName, !ownerName.isEmpty { return "Waiting for \(ownerName)" }
            return "Waiting for the owner"
        }
        guard connected else { return "Not connected" }
        if let connectionName, !connectionName.isEmpty { return "Connected with \(connectionName)" }
        return "Connected"
    }
}

private struct DecisionButtons: View {
    let accept: String
    let decline: String
    let decide: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { buttons }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) { buttons }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button { decide(true) } label: {
            Text(accept).font(.body.weight(.medium))
                .foregroundStyle(scheme == .dark ? Color.black : Color.white)
        }
        .buttonStyle(.borderedProminent)
        .tint(Color.awaitingAnswer(in: scheme, contrast: contrast))
        Button { decide(false) } label: {
            Text(decline).font(.body)
                #if os(iOS)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                #endif
        }
        .buttonStyle(.plain)
    }
}

private struct DecisionCard: ViewModifier {
    let waiting: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    #if os(macOS)
    private let shape = RoundedRectangle(cornerRadius: 13)
    private let surface = Color(nsColor: .windowBackgroundColor).mix(with: .primary, by: 0.06)
    #else
    private let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
    private let surface = Color(uiColor: .secondarySystemBackground)
    #endif

    func body(content: Content) -> some View {
        let ink = Color.awaitingAnswer(in: scheme, contrast: contrast)
        content
        .padding(12)
        .frame(idealWidth: 280, maxWidth: 280, alignment: .leading)
        .background(surface, in: shape)
        .overlay {
            if waiting { shape.strokeBorder(ink, lineWidth: contrast == .increased ? 2 : 1) }
        }
        .accessibilityElement(children: .contain)
    }
}
#endif
