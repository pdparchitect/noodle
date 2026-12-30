// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import ComputerEngine
import HubLink
import NoodleCore
import NoodleRuntimeSettings
import SwiftUI

/// The shared creation forms opened by the File and sidebar menus.
struct PionNewComputerView: View {
    @ObservedObject var store: ComputerStore
    let kind: WindowState.ComputerCreation
    var created: (UUID) -> Void = { _ in }
    var body: some View {
        switch kind {
        case .linux: NewComputerView(store: store, created: created)
        case .ssh: NewSSHComputerView(store: store, created: created)
        }
    }
}

struct PionSelectedComputer: View {
    @ObservedObject var store: ComputerStore
    let id: UUID
    let removed: () -> Void

    var body: some View {
        let session = store.sessions.first { $0.id == id }
        Group {
            if let session { ComputerDetailView(store: store, session: session).id(id) }
        }
        .onChange(of: session?.id, initial: true) { _, id in if id == nil { removed() } }
    }
}

func pionComputerAvatar(_ item: CompanionAssignmentItem, size: CGFloat) -> AnyView {
    AnyView(ComputerIcon(appearance: .init(), symbol: item.symbol, size: size)
        .environment(\.offersComputerAppearance, false)
        .environment(\.computerIconColours, (Color.markDisc, Color.markInk)))
}
