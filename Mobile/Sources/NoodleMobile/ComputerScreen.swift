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
        return ComputerPartSwitch(parts: parts, shown: Binding(get: { shown }, set: { chosen = $0 }))
    }

    var body: some View {
        ZStack {
            switch shown {
            case .live:
                // Gone while another part shows, which closes its stream: bots cannot stop it while someone watches.
                LiveSurfaceScreen(chats: chats, item: card ?? LiveItem(source: .own(.computer(id)), kind: .computer, title: open.name, symbol: "desktopcomputer"),
                                  annotating: annotating, partSwitch: partSwitch)
            case .files:
                part { ComputerFilesScreen(open: open) }
            case .terminal:
                part { ComputerTerminalScreen(open: open) }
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
                .toolbar {
                    // No shortcut: Escape is the shell's.
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    if let partSwitch { ToolbarItem(placement: .principal) { partSwitch } }
                }
        }
    }
}

/// The switch between a computer's parts.
struct ComputerPartSwitch: View {
    let parts: [HubComputerPart]
    @Binding var shown: HubComputerPart

    var body: some View {
        Picker("Show", selection: $shown) {
            ForEach(parts, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .fixedSize()
    }
}
