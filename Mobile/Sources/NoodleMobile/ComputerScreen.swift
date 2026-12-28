// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import SwiftUI

/// What a computer's screen shows, one at a time.
enum ComputerPart: Hashable {
    case desktop, files, terminal

    /// The parts a computer offers. `computer` is the person's own, nil for one only a card points at, as a shared bot's
    /// may at someone else's. A card always opens live, whatever the computer has.
    static func offered(_ computer: LinkComputer?, on status: LinkStatus?, fromCard: Bool) -> [ComputerPart] {
        var parts: [ComputerPart] = []
        if fromCard || (computer != nil && computer?.hasDesktop != false && status?.opensComputerSurfaces == true) { parts.append(.desktop) }
        if computer != nil, status?.browsesComputerFiles == true { parts.append(.files) }
        if computer != nil, status?.opensComputerTerminals == true { parts.append(.terminal) }
        return parts
    }

    /// A card of a computer without a desktop shows the bot's terminal, so there the first part is only live.
    func title(hasDesktop: Bool?) -> String {
        switch self {
        case .desktop: hasDesktop == false ? "Live" : "Desktop"
        case .files: "Files"
        case .terminal: "Terminal"
        }
    }
}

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
    /// The card it opened from, which it shows live as the conversation does.
    struct Card {
        let thread: HubThread
        let attachment: LinkAttachment
        let annotating: Annotating?
    }

    let chats: HubChats
    let id: UUID
    let card: Card?
    @Environment(\.dismiss) private var dismiss
    @State private var open: OpenComputer
    @State private var chosen: ComputerPart?

    init(chats: HubChats, id: UUID, name: String, card: Card? = nil) {
        self.chats = chats
        self.id = id
        self.card = card
        _open = State(initialValue: OpenComputer(name: name, id: id, on: chats.pairing))
    }

    private var computer: LinkComputer? { chats.computers.first { $0.id == id } }
    private var parts: [ComputerPart] { ComputerPart.offered(computer, on: chats.pairing.status, fromCard: card != nil) }
    private var shown: ComputerPart { chosen ?? parts.first ?? .files }

    private var partSwitch: ComputerPartSwitch? {
        guard parts.count > 1 else { return nil }
        return ComputerPartSwitch(parts: parts, hasDesktop: computer?.hasDesktop, shown: Binding(get: { shown }, set: { chosen = $0 }))
    }

    var body: some View {
        ZStack {
            switch shown {
            case .desktop:
                // Gone while another part shows, which closes its stream: bots wait while someone watches.
                LiveSurfaceScreen(chats: chats, thread: card?.thread, attachment: card?.attachment, annotating: card?.annotating,
                                  computer: card == nil ? computer : nil, partSwitch: partSwitch)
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
    let parts: [ComputerPart]
    let hasDesktop: Bool?
    @Binding var shown: ComputerPart

    var body: some View {
        Picker("Show", selection: $shown) {
            ForEach(parts, id: \.self) { Text($0.title(hasDesktop: hasDesktop)).tag($0) }
        }
        .pickerStyle(.segmented)
        .fixedSize()
    }
}
