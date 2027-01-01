// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import SwiftUI

/// What stays open of a computer while its screen shows another part: the folder with its transfer, and the shell.
@MainActor @Observable final class OpenComputer {
    let name: String
    let files: HubComputerFiles
    /// A file fetched to share, in a folder of its own that goes once the share sheet closes.
    var sharing: SharedFile?
    private(set) var terminal: ComputerTerminalSession?
    @ObservationIgnored private let id: UUID
    @ObservationIgnored private let pairing: HubPairing

    init(name: String, id: UUID, on pairing: HubPairing) {
        self.name = name
        self.id = id
        self.pairing = pairing
        files = HubComputerFiles(computer: id, on: pairing)
    }

    /// Opens a shell unless one is open or ended here; `again` replaces the one that ended.
    func openTerminal(again: Bool = false) {
        if terminal == nil || again { terminal = ComputerTerminalSession(HubComputerTerminal(computer: id, on: pairing)) }
    }

    func end() {
        files.cancelTransfer()
        terminal?.shell.close()
        sharing?.delete()
        sharing = nil
    }
}

/// One of the person's computers on the whole screen: its desktop, its files and a terminal, switched where the title is.
/// It opens from a card a bot shared or from the list of computers.
struct ComputerScreen: View {
    let chats: HubChats
    let id: UUID
    /// The card it opened from, which it shows live as the conversation does.
    let card: LiveItem?
    let annotating: Annotating?
    @Environment(\.closeNoodlet) private var close
    @Environment(\.dismiss) private var dismissSheet
    private func dismiss() { if let close { close() } else { dismissSheet() } }
    @State private var open: OpenComputer
    @State private var chosen: HubComputerPart?

    init(chats: HubChats, id: UUID, name: String, card: LiveItem? = nil, annotating: Annotating? = nil) {
        self.chats = chats
        self.id = id
        self.card = card
        self.annotating = annotating
        _open = State(initialValue: OpenComputer(name: name, id: id, on: chats.pairing))
    }

    private var computer: LinkComputer? { chats.computers.first { $0.id == id } }
    private var parts: [HubComputerPart] { HubComputerPart.offered(card: card != nil, kept: computer, status: chats.pairing.status) }
    private var shown: HubComputerPart {
        // A card can open live before its computer is known to have no screen.
        if let chosen, !(chosen == .live && computer?.hasDesktop == false) { return chosen }
        return parts.first ?? .terminal
    }

    private var partSwitch: ComputerPartSwitch? {
        guard parts.count > 1 else { return nil }
        return ComputerPartSwitch(parts: parts, shown: Binding(get: { shown }, set: { chosen = $0 }), close: { dismiss() })
    }

    var body: some View {
        ZStack {
            switch shown {
            case .live:
                // Gone while another part shows, which closes its stream: bots cannot stop it while someone watches.
                LiveSurfaceScreen(chats: chats, item: card ?? LiveItem(source: .own(.computer(id)), kind: .computer, title: open.name, symbol: "desktopcomputer"),
                                  annotating: annotating, partSwitch: partSwitch)
            case .files:
                part { ComputerFilesScreen(open: open, partSwitch: partSwitch) }
            case .terminal:
                part {
                    ComputerTerminalScreen(open: open)
                        .safeAreaInset(edge: .top, spacing: 0) {
                            if let partSwitch { ComputerBar(selection: partSwitch) {}.background(.bar) }
                        }
                }
            }
        }
        // The first part stays the first shown when what the Hub offers changes.
        .onAppear { chosen = shown }
        // A card can open before this phone has listed its computers, which say what else to offer.
        .task { if computer == nil { try? await chats.loadComputers() } }
        .onDisappear { open.end() }
    }

    private func part(@ViewBuilder _ content: () -> some View) -> some View {
        NavigationStack {
            content()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(partSwitch == nil ? .visible : .hidden, for: .navigationBar)
                .toolbar {
                    // No shortcut: Escape is the shell's.
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.modifier(PlayerActions()) }
                }
        }
    }
}

/// The switch between a computer's parts.
struct ComputerPartSwitch {
    let parts: [HubComputerPart]
    @Binding var shown: HubComputerPart
    let close: () -> Void

    func symbol(for part: HubComputerPart) -> String {
        switch part {
        case .live: "display"
        case .terminal: "terminal"
        case .files: "folder"
        }
    }
}

/// Reserve the same room for Keyboard, Paste and Mark Up on every part, even when none are showing.
/// A navigation bar's principal item can otherwise run under the buttons at either end.
struct LiveBarLayout {
    let done: CGRect
    let segments: [CGRect]
    let buttons: [CGRect]
    let overflow: Bool

    init(width: CGFloat, size: DynamicTypeSize, parts: Int, actions: Int) {
        let margin: CGFloat = width >= 375 ? 12 : 3
        let words = width >= 600 && size <= .large
        let segment: CGFloat = words ? 96 : 44
        let switchWidth = segment * CGFloat(parts)
        let doneWidth: CGFloat = width >= 375 && size <= .large ? 68 : 44
        let end = width - margin
        let centered = floor((width - switchWidth) / 2)
        let start = max(margin + doneWidth + 3, min(centered, end - 3 * 44 - margin - switchWidth))
        done = CGRect(x: margin, y: 0, width: doneWidth, height: 44)
        segments = (0..<parts).map { CGRect(x: start + CGFloat($0) * segment, y: 0, width: segment, height: 44) }
        let count = min(actions, max(0, Int((end - start - switchWidth - margin) / 44)))
        buttons = (0..<count).map { CGRect(x: end - CGFloat(count - $0) * 44, y: 0, width: 44, height: 44) }
        overflow = actions > count
    }
}

struct ComputerBar<Actions: View>: View {
    let selection: ComputerPartSwitch
    @ViewBuilder let actions: Actions
    @Environment(\.dynamicTypeSize) private var size

    private struct ActionStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.5 : 1)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            Group(subviews: actions) { items in
                let bar = LiveBarLayout(width: proxy.size.width, size: size, parts: selection.parts.count, actions: items.count)
                Button(action: selection.close) {
                    Group {
                        if bar.done.width == 44 { Label("Done", systemImage: "checkmark").labelStyle(.iconOnly) }
                        else { Text("Done") }
                    }
                    .frame(width: bar.done.width, height: 44)
                    .contentShape(Rectangle())
                }
                .background(.regularMaterial, in: .capsule)
                .modifier(PlayerActions())
                .position(x: bar.done.midX, y: 22)

                HStack(spacing: 0) {
                    ForEach(selection.parts.indices, id: \.self) { index in
                        let part = selection.parts[index]
                        let selected = selection.shown == part
                        Button { selection.shown = part } label: {
                            Group {
                                if bar.segments[index].width == 44 { Image(systemName: selection.symbol(for: part)) }
                                else { Text(part.title) }
                            }
                            .frame(width: bar.segments[index].width, height: 44)
                            .background {
                                if selected { Capsule().fill(.primary.opacity(0.2)).padding(3) }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(part.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityShowsLargeContentViewer { Label(part.title, systemImage: selection.symbol(for: part)) }
                    }
                }
                .background(.regularMaterial, in: .capsule)
                .offset(x: bar.segments.first?.minX ?? 0)

                HStack(spacing: 0) {
                    let visible = bar.overflow ? max(0, bar.buttons.count - 1) : items.count
                    ForEach(items.prefix(visible)) { item in item.frame(width: 44, height: 44) }
                    if bar.overflow {
                        Menu("More", systemImage: "ellipsis") {
                            ForEach(items.dropFirst(visible)) { item in item }
                        }
                        .frame(width: 44, height: 44)
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(ActionStyle())
                .background(.regularMaterial, in: .capsule)
                .offset(x: bar.buttons.first?.minX ?? 0)
            }
            .buttonStyle(.plain)
            .font(.body)
            .dynamicTypeSize(...DynamicTypeSize.large)
        }
        .frame(height: 44)
        .modifier(PlayerBarSwipe())
    }
}
