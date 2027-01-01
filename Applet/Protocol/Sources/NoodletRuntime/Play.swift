// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import GameController
import NoodleBrand
import Surface
import SwiftUI

/// Identity includes where the title came from: two Hubs may have the same noodlet.
@Observable public final class PlayTitle: Identifiable {
    @MainActor var still: Image?
    public let id: String
    let name: String
    let source: String?
    let offer: String?
    public let category: String
    let opened: Date?
    let picture: @MainActor () async -> Image?
    let clip: @MainActor () async -> URL?

    public init(id: String, name: String, source: String? = nil, category: String, opened: Date?,
                picture: @escaping @MainActor () async -> Image?, clip: @escaping @MainActor () async -> URL?, offer: String? = nil) {
        self.id = id
        self.name = name
        self.offer = offer
        self.source = source
        self.category = category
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

/// Keep the shoulders next to the tabs when they fit, and in sight when the tabs scroll.
public struct PlayTabs<ID: Hashable, Tabs: View>: View {
    let pad: HardwareGamepad
    let selection: ID
    let scale: CGFloat
    let tabs: Tabs

    public init(_ pad: HardwareGamepad, selection: ID, scale: CGFloat, @ViewBuilder tabs: () -> Tabs) {
        self.pad = pad
        self.selection = selection
        self.scale = scale
        self.tabs = tabs()
    }

    public var body: some View {
        HStack(spacing: 10 * scale) {
            if let symbols = pad.shoulderSymbols { hint(symbols.left) }
            ViewThatFits(in: .horizontal) {
                tabs.fixedSize()
                ScrollViewReader { reader in
                    ScrollView(.horizontal) { tabs }
                        .scrollIndicators(.never)
                        .onChange(of: selection, initial: true) { reader.scrollTo(selection, anchor: .center) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let symbols = pad.shoulderSymbols { hint(symbols.right) }
        }
        .frame(maxWidth: .infinity)
    }

    private func hint(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 22 * scale, weight: .medium))
            .fixedSize().accessibilityHidden(true)
    }
}

/// Each opening gets a single four-second reminder. Rebuilding the view on
/// rotation or a display change can resume that interval, never restart it.
struct PlayHints {
    private var deadline: ContinuousClock.Instant?
    private(set) var dismissed = false
    private(set) var atEdge = false

    mutating func start(afterIntro: Bool, now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        guard afterIntro, !dismissed else { return nil }
        if deadline == nil { deadline = now.advanced(by: .seconds(4)) }
        return deadline
    }

    mutating func dismiss(keepingPointer: Bool = false) {
        dismissed = true
        if !keepingPointer { atEdge = false }
    }

    /// Leave room to reach the Exit button from the bottom without losing it.
    mutating func hover(distanceFromBottom: CGFloat, scale: CGFloat) {
        let reveal = distanceFromBottom <= (atEdge ? 80 : 18) * scale
        if reveal != atEdge { atEdge = reveal }
    }

    func visible(controller: Bool, instructions: Bool, voiceOver: Bool) -> Bool {
        instructions || voiceOver || atEdge || (!controller && !dismissed)
    }
}

/// The same moves from a controller or the keyboard. Selection survives a change in order.
@MainActor @Observable public final class PlayBoard {
    public let intro = PlayIntro()
    var hints = PlayHints()

    public func leaveShelves() {
        intro.skip()
        hints.dismiss()
    }

    public init() {
        pad.onOtherMenuButton = { [weak self] in
            self?.intro.skip()
            self?.hints.dismiss()
        }
    }

    private(set) var tabs: [String] = []
    private(set) var category = "games"
    private var titles: [PlayTitle] = []
    private var selection: [String: String] = [:]
    private(set) var onTabs = false
    var columns = 3
    public var loading = true
    public var controller = false
    var pointing = false
    var problem: String?
    public let pad = HardwareGamepad()
    public var activate: (PlayTitle) -> Void = { _ in }
    public var openLibrary: () -> Void = {}
    public var exit: () -> Void = {}

    var needsInstructions: Bool { problem != nil || (current == nil && !loading) }

    func showsHints(voiceOver: Bool) -> Bool {
        hints.visible(controller: pad.hasController, instructions: needsInstructions, voiceOver: voiceOver)
    }

    var buttons: PlayButtons? {
        controller && pad.hasController ? PlayButtons(category: pad.category, hasView: pad.hasView) : nil
    }

    var items: [PlayTitle] { titles.filter { $0.category == category } }
    var index: Int { items.firstIndex { $0.id == selection[category] } ?? 0 }
    public var current: PlayTitle? { items.isEmpty ? nil : items[index] }

    public func update(_ entries: [PlayTitle]) {
        // A recent launch can reorder the shelf. Keep visible art under the new
        // cards while their current previews load, including across that reorder.
        let previous = current?.id
        let pictures = Dictionary(titles.compactMap { item in item.still.map { (item.id, $0) } },
                                  uniquingKeysWith: { first, _ in first })
        for item in entries where item.still == nil { item.still = pictures[item.id] }
        titles = entries.sorted {
            if ($0.offer == nil) != ($1.offer == nil) { return $0.offer == nil }
            let a = $0.opened ?? .distantPast, b = $1.opened ?? .distantPast
            if a != b { return a > b }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let categories = PlayCategories(titles.map(\.category))
        tabs = categories.tabs
        if let previous, let moved = titles.first(where: { $0.id == previous }) {
            category = moved.category
            selection[category] = previous
        } else if !categories.ordered.contains(category) {
            category = categories.ordered.first ?? "games"
        }
        if tabs.isEmpty { onTabs = false }
        if let current { selection[category] = current.id }
        loading = false
    }

    public func focus(_ id: String) {
        guard let item = titles.first(where: { $0.id == id }) else { return }
        show(item.category)
        point(item)
    }

    func show(_ category: String) {
        self.category = category
        onTabs = false
    }

    func point(_ item: PlayTitle) {
        onTabs = false
        selection[category] = item.id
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
            if input == .choose && !loading { openLibrary() }
            return
        }
        if input == .leftShoulder || input == .rightShoulder || (onTabs && (input == .left || input == .right)) {
            guard let index = tabs.firstIndex(of: category) else { return }
            let next = index + (input == .left || input == .leftShoulder ? -1 : 1)
            if tabs.indices.contains(next) { category = tabs[next] }
            return
        }
        if onTabs {
            if input == .choose || input == .down { onTabs = false }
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

/// A game can still be opened in the Library even when it cannot be played with a controller.
public struct ControllerNote: View {
    public static let text = "No controller support"

    public static func isVisible(unsupported: Bool, selected: Bool, hovered: Bool) -> Bool {
        unsupported && (selected || hovered)
    }

    public init() {}

    public var body: some View {
        Text(Self.text).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(.white).padding(.horizontal, 9).padding(.vertical, 5)
            .background(.black.opacity(0.72), in: Capsule()).padding(8).allowsHitTesting(false)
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
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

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
                        message("Nothing to play yet", scale: scale, detail: Self.emptyMessage, icon: "gamecontroller.fill")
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
        .onChange(of: board.pad.hasController, initial: true) {
            if board.pad.hasController { board.hints.dismiss() }
        }
        .task(id: board.intro.finished) {
            guard let deadline = board.hints.start(afterIntro: board.intro.finished, now: .now) else { return }
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) { board.hints.dismiss(keepingPointer: true) }
        }
        .background(.black).foregroundStyle(.white).buttonStyle(.plain)
        .preferredColorScheme(.dark)
    }

    public static let emptyMessage = "Play shows games and other noodlets with controller support. Find the rest in the Library."

    private func header(_ scale: CGFloat) -> some View {
        HStack(spacing: 20 * scale) {
            HStack {
                Wordmark.symbol(size: 32 * scale).fill(.white)
                    .frame(width: 32 * scale, height: 32 * scale)
                    .accessibilityElement().accessibilityLabel("Noodle Play")
                if local { Text("This Mac").opacity(0.8) }
            }.fixedSize()
            if !board.tabs.isEmpty && board.problem == nil {
                PlayTabs(board.pad, selection: board.category, scale: scale) {
                    HStack(spacing: 0) {
                        ForEach(board.tabs, id: \.self) { category in
                            let selected = category == board.category
                            Button {
                                if display == .tablet { board.controller = false }
                                board.show(category)
                            } label: {
                                Text(PlayCategories.title(for: category)).bold().fixedSize()
                                    .padding(.horizontal, 22 * scale).padding(.vertical, 8 * scale)
                                    .foregroundStyle(selected ? Color.black : .white)
                                    .background(selected ? Color.white : .clear, in: Capsule())
                            }
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .id(category)
                        }
                    }
                    .background(.white.opacity(0.15), in: Capsule())
                    .overlay(Capsule().inset(by: -5).stroke(.white, lineWidth: board.onTabs ? 3 : 0))
                    .padding(6)
                }
            } else { Spacer() }
            if board.pad.hasController { Image(systemName: "gamecontroller.fill") }
            TimelineView(.everyMinute) { Text($0.date, style: .time).monospacedDigit() }.fixedSize()
        }
    }

    private func message(_ title: String, scale: CGFloat, detail: String, icon: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: icon).font(.system(size: 120 * scale))
                .foregroundStyle(LinearGradient(colors: [.white, .cyan, .blue], startPoint: .top, endPoint: .bottom))
                .shadow(color: .blue, radius: 26 * scale)
            Text(title).font(.system(size: 42 * scale, weight: .bold, design: .rounded))
            Text(detail).multilineTextAlignment(.center).frame(maxWidth: 530 * scale)
            Button { board.move(.choose) } label: {
                Text(board.problem == nil ? "Open Library" : "Done").bold().foregroundStyle(.black).padding(.horizontal, 42).padding(.vertical, 10)
                    .background(.white, in: Capsule())
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private enum GridAnchor { case top }

    private struct GridFocus: Equatable {
        let id: String?
        let index: Int
        let columns: Int
        let onTabs: Bool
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
                }.padding(.vertical, 10 * scale).id(GridAnchor.top)
            }
            .scrollIndicators(.never)
            .defaultScrollAnchor(.center, for: .alignment)
            .onChange(of: GridFocus(id: selected, index: board.index, columns: columns, onTabs: board.onTabs),
                      initial: true) { old, focus in
                // Reveal the padding above the first row too, even when a held direction
                // reaches the tabs before the last card has finished scrolling.
                if focus.onTabs || focus.index < columns {
                    reader.scrollTo(GridAnchor.top, anchor: .top)
                } else if let selected {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        reader.scrollTo(selected, anchor: old.columns != columns ? .center : nil)
                    }
                }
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

    private func footer(_ scale: CGFloat) -> some View {
        let visible = board.showsHints(voiceOver: voiceOver)
        return HStack {
            // Fade only the instructions. The footer keeps its space, and touch always has a way out.
            Group {
                if display == .tablet && board.buttons == nil {
                    Text(board.loading || board.needsInstructions ? "" : "Tap to select, then tap to play")
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    hints(scale)
                }
            }
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            if display == .tablet {
                Button { board.exit() } label: {
                    Text("Exit Play").bold().padding(.horizontal, 32).frame(minHeight: 44)
                        .background(.white.opacity(0.15), in: Capsule())
                }
            }
        }
    }

    private func hints(_ scale: CGFloat) -> some View {
        let remote = display == .television && !board.pad.hasController
        return HStack(spacing: 30 * scale) {
            if board.current != nil && board.problem == nil {
                hint(display != .desktop || board.buttons != nil ? "✚" : "← ↑ ↓ →", "Move", scale)
                hint(board.buttons?.choose ?? (remote ? "A" : "Return"), board.onTabs ? "Select" : board.current?.offer == nil ? "Play" : "Open", scale)
            } else if !board.loading && board.problem == nil {
                hint(board.buttons?.choose ?? (remote ? "A" : "Return"), "Open Library", scale)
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
                    else { Image(systemName: item.category == "games" ? "gamecontroller.fill" : "square.grid.2x2.fill").font(.largeTitle) }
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
