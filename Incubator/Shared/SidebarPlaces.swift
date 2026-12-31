// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Combine
import ComputerEngine
import SwiftUI

/// The computers in the sidebar under the conversations, the same in Pion and Rook. Those pinned are among the pins instead.
struct ComputerSidebar<Tag: Hashable>: View {
    @ObservedObject var store: ComputerStore
    let sessions: () -> [ComputerSession]
    let icons: Bool
    let selected: UUID?
    let pins: [UUID]
    /// Pins and unpins each; nil in a scenario, whose computers offer no menu.
    let pinned: ((UUID) -> Binding<Bool>)?
    let tag: (UUID) -> Tag
    let select: (UUID) -> Void

    var body: some View {
        let shown = sessions().filter { !pins.contains($0.id) }
        if !shown.isEmpty {
            SidebarSection(title: "Computers", icons: icons) {
                ForEach(shown) { session in
                    ComputerSidebarItem(store: store, session: session, icons: icons, selected: selected == session.id,
                                        pinned: pinned?(session.id)) { select(session.id) }
                        .tag(tag(session.id))
                }
            }
        }
    }
}

struct ComputerSidebarItem: View {
    let store: ComputerStore
    @ObservedObject var session: ComputerSession
    let icons: Bool
    let selected: Bool
    let pinned: Binding<Bool>?
    let select: () -> Void

    var body: some View {
        // Says a newer image is ready, as Noodle Computer's library does, in place of the status.
        SidebarPlace(title: session.computer.name,
                     detail: session.offersImageUpgrade && !session.phase.busy ? "Upgrade available" : session.phase.label,
                     icons: icons, selected: selected, select: select) { ComputerMark(session: session, size: $0) }
            .modifier(ComputerMenu(store: store, session: session, pinned: pinned))
    }
}

/// A computer the sidebar's search found.
struct ComputerFoundRow: View {
    let store: ComputerStore
    let session: ComputerSession
    let pinned: Binding<Bool>?
    let select: () -> Void

    var body: some View {
        SidebarFoundRow(title: session.computer.name, open: select) { ComputerMark(session: session, size: $0) }
            .modifier(ComputerMenu(store: store, session: session, pinned: pinned))
    }
}

private struct ComputerMenu: ViewModifier {
    let store: ComputerStore
    let session: ComputerSession
    let pinned: Binding<Bool>?

    func body(content: Content) -> some View {
        if let pinned {
            content.modifier(EmbeddedComputerSidebarActions(store: store, session: session, pinned: pinned))
        } else {
            content
        }
    }
}

/// Draws `content` again whenever `object` changes, where there is one: the pins, among things several libraries hold.
struct Observed<Object: ObservableObject, Content: View>: View {
    let object: Object?
    @ViewBuilder let content: () -> Content

    var body: some View {
        if let object { Follower(object: object, content: content) } else { content() }
    }

    private struct Follower: View {
        @ObservedObject var object: Object
        let content: () -> Content

        var body: some View { content() }
    }
}

extension MenuBarComputer {
    @MainActor init(_ session: ComputerSession) {
        self.init(id: session.id, name: session.computer.name, status: session.phase.label, symbol: session.computer.displaySymbol)
    }
}
