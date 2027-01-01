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
