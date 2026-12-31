// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import GameController
import Surface
import SwiftUI

/// Identity includes where the title came from: two Hubs may have the same noodlet.
@Observable public final class PlayTitle: Identifiable {
    @MainActor var still: Image?
    public let id: String
    let name: String
    let source: String?
    let offer: String?
    let game: Bool
    let opened: Date?
    let picture: @MainActor () async -> Image?
    let clip: @MainActor () async -> URL?

    public init(id: String, name: String, source: String? = nil, game: Bool, opened: Date?,
                picture: @escaping @MainActor () async -> Image?, clip: @escaping @MainActor () async -> URL?, offer: String? = nil) {
        self.id = id
        self.name = name
        self.offer = offer
        self.source = source
        self.game = game
        self.opened = opened
        self.picture = picture
        self.clip = clip
    }
}

struct PlayButtons: Equatable {
    var choose = "A"
    var exit = "Menu"
    var leave = "View"

    init(category: String?, hasView: Bool) {
        switch category {
        case GCProductCategoryDualSense, GCProductCategoryDualShock4:
            choose = "✕"
            exit = "Options"
            leave = category == GCProductCategoryDualSense ? "Create" : "Share"
        default: break
        }
        if !hasView { leave = "Hold \(exit)" }
    }
}

/// The same moves from a controller or the keyboard. Selection survives a change in order.
@MainActor @Observable public final class PlayBoard {
    public init() {}

    private(set) var tabs: [Bool] = []
    private(set) var games = true
    private var titles: [PlayTitle] = []
    private var selection: [Bool: String] = [:]
    private(set) var onTabs = false
    var columns = 3
    public var loading = true
    public var controller = false
    var pointing = false
    var problem: String?
    public let pad = HardwareGamepad()
    public var activate: (PlayTitle) -> Void = { _ in }
    public var exit: () -> Void = {}

    var buttons: PlayButtons? {
        controller && pad.hasController ? PlayButtons(category: pad.category, hasView: pad.hasView) : nil
    }

    var items: [PlayTitle] { titles.filter { $0.game == games } }
    var index: Int { items.firstIndex { $0.id == selection[games] } ?? 0 }
    public var current: PlayTitle? { items.isEmpty ? nil : items[index] }

    public func update(_ entries: [PlayTitle]) {
        // A recent launch can reorder the shelf. Keep visible art under the new
        // cards while their current previews load, including across that reorder.
        let pictures = Dictionary(titles.compactMap { item in item.still.map { (item.id, $0) } },
                                  uniquingKeysWith: { first, _ in first })
        for item in entries where item.still == nil { item.still = pictures[item.id] }
        titles = entries.sorted {
            if ($0.offer == nil) != ($1.offer == nil) { return $0.offer == nil }
            let a = $0.opened ?? .distantPast, b = $1.opened ?? .distantPast
            if a != b { return a > b }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        tabs = [true, false].filter { kind in titles.contains { $0.game == kind } }
        if !tabs.contains(games) { games = tabs.first ?? true }
        if tabs.count < 2 { onTabs = false }
        if let current { selection[games] = current.id }
        loading = false
    }

    public func focus(_ id: String) {
        guard let item = titles.first(where: { $0.id == id }) else { return }
        show(item.game)
        point(item)
    }

    func show(_ games: Bool) {
        self.games = games
        onTabs = false
    }

    func point(_ item: PlayTitle) {
        onTabs = false
        selection[games] = item.id
    }

    func tap(_ item: PlayTitle, tablet: Bool) {
        // On touch, select to preview and tap the selected title to play, like the phone.
        let launch = !tablet || (!onTabs && current?.id == item.id)
        if tablet { controller = false }
        point(item)
        if launch { move(.choose) }
    }

    public func move(_ input: HardwareGamepad.MenuInput) {
        if problem != nil {
            if input == .back || input == .choose { problem = nil }
            return
        }
        if input == .back { return exit() }
        guard let current else {
            if input == .choose && !loading { exit() }
            return
        }
        if onTabs {
            switch input {
            case .left: games = true
            case .right: games = false
            case .choose, .down: onTabs = false
            default: break
            }
            return
        }
        let i = index, last = items.count - 1
        switch input {
        case .up where i < columns: onTabs = tabs.count > 1
        case .up: point(items[i - columns])
        case .down where (i / columns + 1) * columns <= last: point(items[min(i + columns, last)])
        case .left where i % columns > 0: point(items[i - 1])
        case .right where i % columns < columns - 1 && i < last: point(items[i + 1])
        case .choose: activate(current)
        default: break
        }
    }
}

/// Large-screen Play. Only the focused card fetches a clip; its still remains behind the first frame.
public struct PlayScreen: View {
    public enum Display { case desktop, tablet, television }

    struct Layout {
        let portrait: Bool
        let scale: CGFloat
        let columns: Int
        let width: CGFloat

        init(size: CGSize, display: Display) {
            portrait = display != .desktop && size.height > size.width
            scale = portrait ? max(0.7, size.width / 834) : max(0.65, min(size.width / 1180, size.height / 665))
            columns = portrait ? 2 : max(1, min(4, Int((size.width / scale + 30) / 370)))
            if portrait {
                // Show four complete rows on taller tablets, three on squarer ones.
                let rows: CGFloat = size.height / scale >= 1140 ? 4 : 3
                let height = (size.height - 172 * scale) / rows - 20 * scale
                width = max(1, min((size.width - 80 * scale) / 2, height / 0.67))
            } else {
                width = max(1, min((size.width - 120 * scale) / CGFloat(columns), 395 * scale))
            }
        }
    }

    public init(board: PlayBoard, local: Bool = false, display: Display = .desktop,
                preview: ((PlayTitle) -> AnyView?)? = nil) {
        self.board = board
        self.local = local
        self.display = display
        self.preview = preview
    }

    let display: Display
    let preview: ((PlayTitle) -> AnyView?)?
    let board: PlayBoard
    let local: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let layout = Layout(size: size, display: display)
            let scale = layout.scale, columns = layout.columns, width = layout.width
            ZStack {
                LinearGradient(colors: [Color.indigo.opacity(0.45), Color.black, Color.cyan.opacity(0.28)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let backdrop = board.current?.still {
                    backdrop.resizable().scaledToFill()
                        .frame(width: size.width * 1.45, height: size.height * 1.45)
                        .blur(radius: 70 * scale, opaque: true)
                        .frame(width: size.width, height: size.height).clipped().opacity(0.46)
                }
                VStack(spacing: 12 * scale) {
                    header(scale)
                    if let problem = board.problem {
                        message("Couldn’t play", scale: scale, detail: problem, icon: "exclamationmark.triangle")
                    } else if board.loading {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if board.items.isEmpty {
                        message("Nothing to play yet", scale: scale, detail: emptyMessage, icon: "gamecontroller.fill")
                    } else {
                        grid(width: width, columns: columns, scale: scale)
                            .frame(maxHeight: layout.portrait ? .infinity : width * 1.34 + 27 * scale)
                            .frame(maxHeight: .infinity)
                    }
                    footer(scale)
                }
                .padding(.horizontal, 24 * scale).padding(.vertical, 22 * scale)
                .font(.system(size: 20 * scale, weight: .medium, design: .rounded))
            }
            .onChange(of: columns, initial: true) { board.columns = columns }
        }
        .background(.black).foregroundStyle(.white).buttonStyle(.plain)
        .preferredColorScheme(.dark)
    }

    private var emptyMessage: String {
        if display != .desktop { return "Ask a bot to make a game on your Hub." }
        return local ? "Open a noodlet on this Mac." : "Ask a bot to make a game or open a noodlet on this Mac."
    }

    private func header(_ scale: CGFloat) -> some View {
        ZStack {
            HStack {
                Text("Play").font(.system(size: 33 * scale, weight: .heavy, design: .rounded))
                if local { Text("This Mac").opacity(0.8) }
                Spacer()
                if board.pad.hasController { Image(systemName: "gamecontroller.fill") }
                TimelineView(.everyMinute) { Text($0.date, style: .time).monospacedDigit() }
            }
            if board.tabs.count > 1 && board.problem == nil {
                HStack(spacing: 0) {
                    ForEach(board.tabs, id: \.self) { games in
                        Button {
                            if display == .tablet { board.controller = false }
                            board.show(games)
                        } label: {
                            Text(games ? "Games" : "Noodlets").bold().padding(.horizontal, 25).padding(.vertical, 8)
                                .foregroundStyle(games == board.games ? Color.black : .white)
                                .background(games == board.games ? Color.white : .clear, in: Capsule())
                        }
                        .accessibilityAddTraits(games == board.games ? .isSelected : [])
                    }
                }
                .background(.white.opacity(0.15), in: Capsule())
                .overlay(Capsule().inset(by: -5).stroke(.white, lineWidth: board.onTabs ? 3 : 0))
            }
        }
    }

    private func message(_ title: String, scale: CGFloat, detail: String, icon: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: icon).font(.system(size: 120 * scale))
                .foregroundStyle(LinearGradient(colors: [.white, .cyan, .blue], startPoint: .top, endPoint: .bottom))
                .shadow(color: .blue, radius: 26 * scale)
            Text(title).font(.system(size: 42 * scale, weight: .bold, design: .rounded))
            Text(detail).multilineTextAlignment(.center)
            Button { board.move(.choose) } label: {
                Text("Done").bold().foregroundStyle(.black).padding(.horizontal, 42).padding(.vertical, 10)
                    .background(.white, in: Capsule())
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func grid(width: CGFloat, columns: Int, scale: CGFloat) -> some View {
        let items = board.items
        let count = min(columns, items.count)
        let selected = board.current?.id
        return ScrollViewReader { reader in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 18 * scale), count: count), spacing: 20 * scale) {
                    ForEach(items) { item in
                        let focused = !board.onTabs && item.id == selected
                        Button {
                            board.tap(item, tablet: display == .tablet)
                        } label: {
                            PlayCard(item: item, width: width, focused: focused, preview: preview)
                        }
                        .accessibilityAddTraits(focused ? .isSelected : [])
                        .onContinuousHover { phase in
                            if case .active = phase, board.pointing, !focused { board.point(item) }
                        }
                        .id(item.id)
                    }
                }.padding(.vertical, 10 * scale)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .onChange(of: columns) {
                if let selected { reader.scrollTo(selected, anchor: .center) }
            }
            .onChange(of: items.firstIndex { $0.id == selected }, initial: true) {
                if let selected { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { reader.scrollTo(selected) } }
            }
        }
    }

    private func hint(_ key: String, _ action: String, _ scale: CGFloat) -> some View {
        HStack(spacing: 8 * scale) {
            Text(key).font(.system(size: 21 * scale, weight: .semibold, design: .rounded))
                .padding(.horizontal, 9 * scale).padding(.vertical, 4 * scale)
                .background(.white.opacity(0.1), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.45), lineWidth: 1))
            Text(action).font(.system(size: 21 * scale, weight: .medium, design: .rounded))
        }
    }

    @ViewBuilder private func footer(_ scale: CGFloat) -> some View {
        if display == .tablet && board.buttons == nil {
            Button { board.move(.back) } label: {
                Text("Exit Play").bold().padding(.horizontal, 32).frame(minHeight: 44)
                    .background(.white.opacity(0.15), in: Capsule())
            }
        } else {
            hints(scale)
        }
    }

    private func hints(_ scale: CGFloat) -> some View {
        let remote = display == .television && !board.pad.hasController
        return HStack(spacing: 30 * scale) {
            if board.current != nil && board.problem == nil {
                hint(display != .desktop || board.buttons != nil ? "✚" : "← ↑ ↓ →", "Move", scale)
                hint(board.buttons?.choose ?? (remote ? "A" : "Return"), board.onTabs ? "Select" : board.current?.offer == nil ? "Play" : "Open", scale)
            }
            Button { board.move(.back) } label: {
                hint(board.buttons?.exit ?? (remote ? "Done" : "Esc"), board.problem == nil ? "Exit" : "Back", scale)
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            if board.items.count > 2 * board.columns && board.problem == nil {
                Text("\(board.index + 1) of \(board.items.count)").monospacedDigit()
            }
        }
    }
}

private struct PlayCard: View {
    let item: PlayTitle
    let width: CGFloat
    let focused: Bool
    let preview: ((PlayTitle) -> AnyView?)?
    @State private var clip: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: width * 0.055)
        VStack(spacing: width * 0.028) {
            Color(white: 0.14)
                .frame(width: width, height: width * 9 / 16)
                .overlay {
                    if let offer = item.offer {
                        VStack(spacing: width * 0.03) {
                            Image(systemName: "arrow.down.circle").font(.system(size: width * 0.12))
                            Text(offer).font(.system(size: width * 0.059)).multilineTextAlignment(.center)
                        }.padding(.horizontal, width * 0.06)
                    } else if let still = item.still { still.resizable().scaledToFill() }
                    else { Image(systemName: item.game ? "gamecontroller.fill" : "square.grid.2x2.fill").font(.largeTitle) }
                }
                .overlay {
                    if focused {
                        if let preview { preview(item) }
                        else if let clip { ClipView(url: clip).id(clip).allowsHitTesting(false) }
                    }
                }
                .clipShape(shape)
                .overlay(shape.strokeBorder(.white, lineWidth: focused ? width * 0.012 : 0))
                .shadow(color: .white.opacity(focused ? 0.38 : 0), radius: width * 0.035)
            HStack(spacing: 5) {
                Text(item.name).bold().layoutPriority(1)
                if let source = item.source { Text("· " + source).opacity(0.85) }
            }.font(.system(size: width * 0.063, design: .rounded)).lineLimit(1)
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .task(id: ObjectIdentifier(item)) {
            let image = await item.picture()
            if !Task.isCancelled { item.still = image }
        }
        .task(id: focused && !reduceMotion) {
            clip = nil
            guard preview == nil, focused, !reduceMotion, item.offer == nil else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let file = await item.clip()
            if !Task.isCancelled { clip = file }
        }
    }
}
