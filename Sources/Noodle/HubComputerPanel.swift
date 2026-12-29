// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import NoodleHubClient
import NoodleRuntimeSettings
import Observation
import SwiftUI

/// One of the computers a joined Hub knows, which has one panel however it is opened.
struct HubComputerPlace: Hashable {
    /// The joined Hub's folder, which names it on this Mac.
    let hub: String
    let computer: UUID

    @MainActor init(_ computer: UUID, on mirror: HubMirror) {
        hub = mirror.pairing.directory.path
        self.computer = computer
    }
}

/// A computer's panel: what it can show, what it shows, and the folder and shell it keeps while something else shows.
@MainActor @Observable final class HubComputerModel {
    typealias OpenLive = @MainActor (HubSurfaceTarget?) async throws -> HubLiveStream

    /// The card it was last opened from, whose live view it shows; nil from the person's list of computers.
    private(set) var card: HubSurfaceTarget?
    private var chosen: HubComputerPart?
    /// What was shown stays offered, so a Hub out of reach for a moment does not take it away.
    private var kept: Set<HubComputerPart> = []

    @ObservationIgnored private let computer: () -> LinkComputer?
    @ObservationIgnored private let status: () -> LinkStatus?
    @ObservationIgnored private let live: OpenLive
    @ObservationIgnored private let makeFiles: () -> HubComputerFiles
    @ObservationIgnored private let makeShell: () -> HubComputerTerminal
    @ObservationIgnored private var openedFiles: HubFilesModel?
    @ObservationIgnored private var openedTerminal: HubTerminalSession?

    init(card: HubSurfaceTarget?, computer: @escaping () -> LinkComputer?, status: @escaping () -> LinkStatus?, live: @escaping OpenLive,
         files: @escaping () -> HubComputerFiles, shell: @escaping () -> HubComputerTerminal) {
        self.card = card
        self.computer = computer
        self.status = status
        self.live = live
        makeFiles = files
        makeShell = shell
        if let first = parts.first { show(first) }
    }

    convenience init(_ id: UUID, on mirror: HubMirror, card: HubSurfaceTarget?) {
        self.init(card: card, computer: { mirror.computers.first { $0.id == id } }, status: { mirror.pairing.status },
                  live: { card in
                      if let card { return HubLiveStream(try await mirror.openSurface(attachment: card.attachmentID, in: card.conversationID)) }
                      return HubLiveStream(try await mirror.openSurface(computer: id))
                  },
                  files: { mirror.files(of: id) }, shell: { mirror.terminal(on: id) })
    }

    var parts: [HubComputerPart] {
        let offered = HubComputerPart.offered(card: card != nil, kept: computer(), status: status())
        return HubComputerPart.allCases.filter { offered.contains($0) || kept.contains($0) }
    }

    var part: HubComputerPart? { chosen ?? parts.first }

    func title(of part: HubComputerPart) -> String {
        switch part {
        // A card can show a terminal its bot opened, on a computer with no screen.
        case .live: card != nil && computer()?.hasDesktop == false ? "Live" : "Desktop"
        case .files: "Files"
        case .terminal: "Terminal"
        }
    }

    /// What the header calls the only thing there is to show; the switch names several.
    var kindLabel: String { parts.count > 1 ? "" : part.map(title) ?? "" }

    func show(_ part: HubComputerPart) {
        guard parts.contains(part) else { return }
        kept.insert(part)
        chosen = part
    }

    /// Shows the live view of a card for this computer, in place of the one it showed.
    func show(_ card: HubSurfaceTarget) {
        self.card = card
        show(.live)
    }

    func openLive() async throws -> HubLiveStream { try await live(card) }

    var files: HubFilesModel {
        if let openedFiles { return openedFiles }
        let made = HubFilesModel(files: makeFiles())
        openedFiles = made
        return made
    }

    var terminal: HubTerminalSession {
        if let openedTerminal { return openedTerminal }
        let made = HubTerminalSession(makeShell)
        openedTerminal = made
        return made
    }

    /// Ends the shell and a transfer, as the panel closes.
    func close() {
        openedFiles?.files.cancelTransfer()
        openedTerminal?.close()
    }
}

/// What a computer's panel shows. Leaving the live view ends it, so the bot need not wait while the person looks at files.
struct HubComputerView: View {
    let model: HubComputerModel

    var body: some View {
        Group {
            switch model.part {
            case .live?: HubSurfaceWindow(open: { _ in try await model.openLive() }).id(model.card)
            case .files?: HubFilesView(model: model.files)
            case .terminal?: HubTerminalPane(session: model.terminal)
            case nil: Text("This Hub can’t open this computer.").foregroundStyle(.secondary).padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Desktop | Files | Terminal, in a computer's header, when there is more than one to show.
final class HubComputerSwitch: PreviewHeaderSwitch {
    private let model: HubComputerModel

    init(model: HubComputerModel) {
        self.model = model
        super.init(labels: [], selected: -1)
        update()
    }

    required init?(coder: NSCoder) { nil }

    func update() {
        let parts = model.parts
        setLabels(parts.map { model.title(of: $0) })
        selectedSegment = model.part.flatMap { parts.firstIndex(of: $0) } ?? -1
        isHidden = parts.count < 2
    }

    override func choose(_ segment: Int) {
        let parts = model.parts
        if parts.indices.contains(segment) { model.show(parts[segment]) }
    }
}
