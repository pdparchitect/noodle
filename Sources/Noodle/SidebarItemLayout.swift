// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleRuntimeSettings
import NoodleRuntime
import HubLink

enum SidebarItemDensity: Sendable {
    case standard, compact

    var rowPicture: CGFloat { self == .compact ? 22 : 42 }
    var tilePicture: CGFloat { self == .compact ? 36 : 60 }
    var rowHeight: CGFloat { self == .compact ? 30 : 66 }
}

private struct SidebarItemDensityKey: EnvironmentKey {
    static let defaultValue = SidebarItemDensity.standard
}

extension EnvironmentValues {
    var sidebarItemDensity: SidebarItemDensity {
        get { self[SidebarItemDensityKey.self] }
        set { self[SidebarItemDensityKey.self] = newValue }
    }
}

struct SidebarGridHeading: View {
    let title: String
    /// For a section that folds.
    var isOpen: Binding<Bool>? = nil

    var body: some View {
        Group {
            if let isOpen { FoldingHeading(title, isOpen: isOpen) } else { Text(title) }
        }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
            .padding(.top, 10)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The content geometry used by Noodle's sidebar. Hosts supply their own artwork, text and actions.
struct SidebarItemRow<Picture: View>: View {
    var title: String
    var detail: String
    var timestamp = ""
    var pause: String?
    var pauseTone = PauseTone.attention
    @Environment(\.sidebarItemDensity) private var density
    @ViewBuilder var picture: (CGFloat) -> Picture

    var body: some View {
        HStack(spacing: density == .compact ? 8 : 10) {
            picture(density.rowPicture)
            if density == .compact {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.callout.weight(.semibold)).lineLimit(1).layoutPriority(1)
                    Text(pause ?? detail).font(.caption)
                        .foregroundStyle(pause == nil ? AnyShapeStyle(.secondary) : pauseTone.style)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .help([title, pause, detail, timestamp].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(timestamp).font(.system(size: 11.5)).foregroundStyle(.tertiary)
                    }
                    if let pause {
                        Text(pause).font(.system(size: 12.5, weight: .medium)).foregroundStyle(pauseTone.style).lineLimit(1)
                    }
                    Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
                        .lineLimit(pause == nil ? 2 : 1).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(height: density.rowHeight)
        .contentShape(Rectangle())
    }
}

extension View {
    func sidebarItemInsets() -> some View {
        modifier(SidebarRowInsets())
    }
}

private struct SidebarRowInsets: ViewModifier {
    @Environment(\.sidebarItemDensity) private var density

    func body(content: Content) -> some View {
        content
            .listRowInsets(density == .compact ? EdgeInsets(top: 1, leading: 14, bottom: 1, trailing: 8)
                                               : EdgeInsets(top: 2, leading: 14, bottom: 2, trailing: 10))
            .listRowSeparator(.visible, edges: .bottom)
            .listRowSeparatorTint(Color.primary.opacity(0.12))
    }
}

struct SidebarItemTile<Picture: View>: View {
    var title: String
    var detail: String
    var tone = AnyShapeStyle(.secondary)
    var emphasized = false
    var selected = false
    var targeted = false
    @Environment(\.sidebarItemDensity) private var density
    @ViewBuilder var picture: (CGFloat) -> Picture

    var body: some View {
        VStack(spacing: 4) {
            picture(density.tilePicture).padding(.top, density == .compact ? 2 : 4)
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Text(detail).font(.system(size: 10.5, weight: emphasized ? .medium : .regular))
                .foregroundStyle(tone).multilineTextAlignment(.center).lineLimit(2)
                .frame(height: 28, alignment: .top)
        }
        .padding(.vertical, density == .compact ? 4 : 6).padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .background {
            if selected || targeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(targeted ? 0.25 : 0.18)).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }
}

/// A titled part of the sidebar: a section of its list, or pictures under a heading set like one.
struct SidebarSection<Content: View>: View {
    let title: String
    let icons: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if icons {
            SidebarGridHeading(title: title)
            ConversationIconGrid { content }.padding(.vertical, 4)
        } else {
            Section(title) { content }
        }
    }
}

/// What is pinned, on top of the sidebar, dragged into the order the person wants.
struct SidebarPins<Item: Identifiable, Row: View>: View where Item.ID: Sendable {
    let items: [Item]
    let icons: Bool
    let arrange: ([Item.ID]) -> Void
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        if items.isEmpty {
            EmptyView()
        } else if icons {
            SidebarGridHeading(title: "Pinned")
            ArrangeableIconGrid(items: items, arrange: arrange, icon: row).padding(.vertical, 4)
        } else {
            Section("Pinned") {
                ForEach(items) { row($0) }
                    .onMove { source, destination in
                        var order = items.map(\.id)
                        order.move(fromOffsets: source, toOffset: destination)
                        arrange(order)
                    }
            }
        }
    }
}

/// Something in the sidebar that opens in the window and is no conversation, such as a computer: a row the list selects,
/// or a picture to click.
struct SidebarPlace<Picture: View>: View {
    let title: String
    let detail: String
    let icons: Bool
    let selected: Bool
    let select: () -> Void
    @ViewBuilder let picture: (CGFloat) -> Picture

    var body: some View {
        if icons {
            Button(action: select) {
                SidebarItemTile(title: title, detail: detail, selected: selected, picture: picture)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(title)
        } else {
            SidebarItemRow(title: title, detail: detail, picture: picture).sidebarItemInsets()
        }
    }
}

/// What the sidebar's search found that is no conversation: a click opens it.
struct SidebarFoundRow<Picture: View>: View {
    let title: String
    let open: () -> Void
    @ViewBuilder let picture: (CGFloat) -> Picture

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                picture(22)
                Text(title).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A grid of pictures, where one dragged onto another's place takes it while the others make room, and the
/// new order is handed over once it is let go.
struct ArrangeableIconGrid<Item: Identifiable, Icon: View>: View where Item.ID: Sendable {
    let items: [Item]
    let arrange: ([Item.ID]) -> Void
    @ViewBuilder let icon: (Item) -> Icon
    @State private var frames: [Item.ID: CGRect] = [:]
    /// The picture in hand, where in it the pointer took hold, where the pointer is, and the order so far.
    @State private var dragged: (id: Item.ID, grip: CGPoint, pointer: CGPoint, order: [Item.ID])?

    private static var space: String { "icons" }

    var body: some View {
        ConversationIconGrid {
            ForEach(shown) { item in
                icon(item)
                    .offset(offset(of: item.id))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[item.id] = $0 }
                    // The one in hand stays under the pointer while the others make room.
                    .transaction { if dragged?.id == item.id { $0.animation = nil } }
                    .zIndex(dragged?.id == item.id ? 1 : 0)
                    // A press that moves is a drag, not a click.
                    .highPriorityGesture(drag(item.id), including: .all)
            }
        }
        .coordinateSpace(.named(Self.space))
    }

    /// One pinned or unpinned during the drag shows last or goes.
    private var shown: [Item] {
        guard let order = dragged?.order else { return items }
        return order.compactMap { id in items.first { $0.id == id } } + items.filter { !order.contains($0.id) }
    }

    private func offset(of id: Item.ID) -> CGSize {
        guard let dragged, dragged.id == id, let frame = frames[id] else { return .zero }
        return CGSize(width: dragged.pointer.x - dragged.grip.x - frame.minX, height: dragged.pointer.y - dragged.grip.y - frame.minY)
    }

    private func drag(_ id: Item.ID) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.space))
            .onChanged { value in
                guard let frame = frames[id] else { return }
                var next = dragged ?? (id, CGPoint(x: value.startLocation.x - frame.minX, y: value.startLocation.y - frame.minY),
                                       value.location, items.map(\.id))
                next.pointer = value.location
                dragged = next
                guard let from = next.order.firstIndex(of: id),
                      let to = next.order.firstIndex(where: { $0 != id && frames[$0]?.contains(value.location) == true }) else { return }
                next.order.insert(next.order.remove(at: from), at: to)
                withAnimation(.snappy) { dragged = next }
            }
            .onEnded { _ in
                let order = dragged?.order
                withAnimation(.snappy) {
                    if let order { arrange(order) }
                    dragged = nil
                }
            }
    }
}
