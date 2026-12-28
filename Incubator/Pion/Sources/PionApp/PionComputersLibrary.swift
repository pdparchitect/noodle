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

struct PionComputerSidebar: View {
    @ObservedObject var store: ComputerStore
    let icons: Bool
    let selected: UUID?
    var interactive = true
    let select: (UUID) -> Void

    var body: some View {
        if !store.sessions.isEmpty {
            if icons {
                SidebarGridHeading(title: "Computers")
                ConversationIconGrid { items }.padding(.vertical, 4)
            } else {
                Section("Computers") { items }
            }
        }
    }

    private var items: some View {
        ForEach(store.sessions) { session in
            PionComputerSidebarItem(store: store, session: session, icons: icons, selected: selected == session.id, interactive: interactive) {
                select(session.id)
            }
            .tag(WindowState.SidebarItem.computer(session.id))
        }
    }
}

private struct PionComputerSidebarItem: View {
    let store: ComputerStore
    @ObservedObject var session: ComputerSession
    let icons: Bool
    let selected: Bool
    let interactive: Bool
    let select: () -> Void

    private var detail: String {
        session.offersImageUpgrade && !session.phase.busy ? "Upgrade available" : session.phase.label
    }

    var body: some View {
        if interactive {
            item.modifier(EmbeddedComputerSidebarActions(store: store, session: session))
        } else {
            item
        }
    }

    private var item: some View {
        Group {
            if icons {
                Button(action: select) {
                    SidebarItemTile(title: session.computer.name, detail: detail, tone: AnyShapeStyle(.secondary),
                                    emphasized: false, selected: selected) { size in ComputerMark(session: session, size: size) }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(session.computer.name)
            } else {
                SidebarItemRow(title: session.computer.name, detail: detail, timestamp: "") { size in
                    ComputerMark(session: session, size: size)
                }
                .sidebarItemInsets()
            }
        }
    }
}


func pionComputerAvatar(_ item: CompanionAssignmentItem, size: CGFloat) -> AnyView {
    AnyView(ComputerIcon(appearance: .init(), symbol: item.symbol, size: size)
        .environment(\.offersComputerAppearance, false)
        .environment(\.computerIconColours, (Color.markDisc, Color.markInk)))
}
