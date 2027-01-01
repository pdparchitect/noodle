// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import GameController
import HubLink
import Network
import NoodletRuntime
import SwiftUI

/// One of the person's noodlets on the console's shelves.
struct ConsoleTitle: Identifiable, Equatable {
    let hub: HubChats
    let item: LiveItem
    /// The bots that made it.
    let detail: String
    let category: String
    var isGame: Bool { category == "games" }

    var opened: Date?
    var id: LinkSource { item.id }
    var gridID: String { "\(ObjectIdentifier(hub)):\(id)" }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hub === rhs.hub && lhs.item == rhs.item && lhs.detail == rhs.detail &&
            lhs.category == rhs.category && lhs.opened == rhs.opened
    }
}

struct ConsoleShelf: Identifiable, Equatable {
    let id: String
    let titles: [ConsoleTitle]
    var name: String { PlayCategories.title(for: id) }
}

/// The card chosen on the console's shelves.
struct ConsoleSelection: Equatable {
    var shelf = 0
    var item = 0

    func title(in shelves: [ConsoleShelf]) -> ConsoleTitle? {
        let at = clamped(shelves.map(\.titles.count))
        return shelves.indices.contains(at.shelf) ? shelves[at.shelf].titles[at.item] : nil
    }

    mutating func select(_ id: String, in shelves: [ConsoleShelf]) {
        for (shelf, row) in shelves.enumerated() {
            if let item = row.titles.firstIndex(where: { $0.gridID == id }) {
                self = Self(shelf: shelf, item: item)
                return
            }
        }
    }

    /// `counts` holds how many cards each shelf has, none empty.
    func moved(_ input: HardwareGamepad.MenuInput, counts: [Int]) -> Self {
        var next = clamped(counts)
        guard !counts.isEmpty else { return next }
        switch input {
        case .left: next.item = max(next.item - 1, 0)
        case .right: next.item = min(next.item + 1, counts[next.shelf] - 1)
        case .up where next.shelf > 0:
            next.shelf -= 1
            next.item = min(next.item, counts[next.shelf] - 1)
        case .down where next.shelf < counts.count - 1:
            next.shelf += 1
            next.item = min(next.item, counts[next.shelf] - 1)
        default: break
        }
        return next
    }

    /// A shelf's tab tapped: its first card, or the card already chosen on it.
    func showing(shelf: Int, counts: [Int]) -> Self {
        guard !counts.isEmpty else { return Self() }
        let shelf = min(max(shelf, 0), counts.count - 1)
        return shelf == self.shelf ? clamped(counts) : Self(shelf: shelf, item: 0)
    }

    /// The same card, or the nearest one left after the shelves changed.
    func clamped(_ counts: [Int]) -> Self {
        guard !counts.isEmpty else { return Self() }
        let shelf = min(shelf, counts.count - 1)
        return Self(shelf: shelf, item: min(item, max(counts[shelf] - 1, 0)))
    }
}

/// The phone's own controller while the console shows on a TV: a d-pad to move and a button to play.
enum ConsolePad {
    static let gamepad = Gamepad(pads: [Gamepad.Pad(left: "left", right: "right", up: "up", down: "down")],
                                 buttons: [Gamepad.Button(key: "enter", label: "A")])

    static func input(for change: GamepadKeyChange) -> HardwareGamepad.MenuInput? {
        guard change.pressed else { return nil }
        switch change.key {
        case "left": return .left
        case "right": return .right
        case "up": return .up
        case "down": return .down
        case "enter": return .choose
        default: return nil
        }
    }
}

/// The phone as a games console: controller-ready noodlets from their Hubs, games first, played on the
/// phone or, with a TV connected, on the TV with the phone as the controller.
@MainActor @Observable final class Console {
    private(set) var hubs: [HubChats] = []
    var selection = ConsoleSelection()
    /// The noodlet playing, in place of the shelves.
    private(set) var playing: ConsoleTitle?
    var waiting: [HubChats] { hubs.filter(\.loadingGames) }
    var isLoading: Bool { !waiting.isEmpty }
    private var pictures: [String: Data] = [:]
    /// A controller in hand steers the shelves.
    let board = PlayBoard()
    var hardware: HardwareGamepad { board.pad }
    @ObservationIgnored var grid: PlayScreen.Display?

    /// Show cached shelves immediately. Each live Hub owns its refresh,
    /// and only cards on screen ask for a picture.
    func show(_ hubs: [HubChats]) async {
        self.hubs = hubs
        try? await LibrarySync.together(hubs.map { hub in { await hub.ensureLibrary() } })
    }

    var shelves: [ConsoleShelf] {
        Self.shelves(HubChats.library(of: hubs).compactMap { item in
            guard let category = item.listing.playCategory else { return nil }
            return ConsoleTitle(hub: item.chats, item: item.live, detail: item.chats.names(of: item.listing.bots),
                                category: category, opened: item.listing.openedAt)
        })
    }

    var titles: [ConsoleTitle] { shelves.flatMap(\.titles) }

    var selected: ConsoleTitle? { selection.title(in: shelves) }

    static func shelves(_ titles: [ConsoleTitle]) -> [ConsoleShelf] {
        PlayCategories(titles.map(\.category)).ordered.map { category in
            ConsoleShelf(id: category, titles: titles.filter { $0.category == category })
        }
    }

    /// The card a title shows: with its picture once fetched.
    func shown(_ title: ConsoleTitle) -> LiveItem {
        var item = title.item
        item.image = item.streamsOnly(in: title.hub.library) ? nil : pictures[title.gridID]
        return item
    }

    func fetchPicture(_ title: ConsoleTitle) async {
        guard pictures[title.gridID] == nil else { return }
        pictures[title.gridID] = await title.hub.fetched(title.item).image
    }

    func move(_ input: HardwareGamepad.MenuInput) {
        selection = selection.moved(input, counts: shelves.map(\.titles.count))
    }

    func show(shelf: Int) {
        selection = selection.showing(shelf: shelf, counts: shelves.map(\.titles.count))
    }

    func select(_ title: ConsoleTitle) { selection.select(title.gridID, in: shelves) }

    func updateGrid(_ titles: [ConsoleTitle], restoring: Bool) {
        board.update(titles.map { title in
            PlayTitle(id: title.gridID, name: title.item.title, source: hubs.count > 1 ? title.hub.pairing.hubName : nil,
                      category: title.category, opened: title.opened, picture: { [weak self] in
                await self?.fetchPicture(title)
                guard let data = self?.shown(title).image, let image = DecodedImages.picture(data) else { return nil }
                return Image(uiImage: image)
            }, clip: { nil })
        })
        let rows = Self.shelves(titles)
        if restoring, let selected = selection.title(in: rows) { board.focus(selected.gridID) }
        // A refresh can move a title without changing the grid's selected ID.
        if let id = board.current?.id { selection.select(id, in: rows) }
    }

    func showGrid(_ display: PlayScreen.Display) {
        grid = display
        board.controller = true
        hardware.repeatsDirections = true
        board.activate = { [weak self] item in
            if let title = self?.titles.first(where: { $0.gridID == item.id }) { self?.play(title) }
        }
    }

    func hideGrid(_ display: PlayScreen.Display) {
        // The replacement screen can appear before the previous one disappears.
        guard grid == display else { return }
        if playing == nil, let id = board.current?.id { selection.select(id, in: shelves) }
        grid = nil
        hardware.repeatsDirections = false
        board.activate = { _ in }
    }

    /// A controller's press on the shelves.
    func respond(_ input: HardwareGamepad.MenuInput) {
        guard playing == nil, !board.intro.skip() else { return }
        if grid != nil {
            board.controller = true
            board.move(input)
            return
        }
        switch input {
        case .choose:
            if let selected { play(selected) }
            else if !isLoading { board.openLibrary() }
        case .back: board.exit()
        case .leftShoulder, .rightShoulder: switchCategory(input, in: shelves)
        default: move(input)
        }
    }

    /// The stack uses the grid’s remembered title IDs, even after a rotation or a reorder.
    func switchCategory(_ input: HardwareGamepad.MenuInput, in shelves: [ConsoleShelf]) {
        guard shelves.count > 1, let title = selection.title(in: shelves) else { return }
        board.focus(title.gridID)
        board.move(input)
        if let id = board.current?.id { selection.select(id, in: shelves) }
    }

    /// The noodlet takes the controller in hand while it plays.
    func play(_ title: ConsoleTitle) {
        board.leaveShelves()
        select(title)
        releaseController()
        playing = title
    }

    func leave() {
        if let playing { select(playing) }
        playing = nil
    }

    /// Read Recents when View is pressed. Resolve the chosen game on its original
    /// Hub even if a refresh moves it while the menu is open.
    func menu(for playing: ConsoleTitle) -> NoodletMenu {
        let choices = titles
        return NoodletMenu(choices: choices.map(shown), current: playing.id, fromPlay: true) { [weak self] item in
            guard let self, let id = choices.first(where: { $0.id == item.id })?.gridID,
                  let title = titles.first(where: { $0.gridID == id }) else { return }
            play(title)
        }
    }

    /// The controller in hand steers the shelves, taking it back from a noodlet that has closed.
    func takeController(exit: @escaping () -> Void) {
        // One exit action survives rotation, Split View and moving Play to a TV.
        board.exit = exit
        hardware.attach(Gamepad()) { _ in }
        hardware.menu = { [weak self] in self?.respond($0) }
    }

    func releaseController() {
        board.openLibrary = {}
        board.exit = {}
        hardware.menu = nil
        hardware.detach()
    }
}

/// The console, over the whole screen: its start-up, then the shelves, and the noodlet chosen.
struct ConsoleView: View {
    let hubs: [HubChats]
    let openLibrary: () -> Void
    @Environment(\.closeNoodlet) private var close
    @Environment(\.floatingPlayer) private var player
    @Environment(\.floatingSession) private var owner
    private func dismiss() { close?() }
    @AppStorage(ScreenControlHaptics.key) private var haptics = false
    @State private var console = Console()
    @State private var tvAvailable = false

    var body: some View {
        Group {
            if let playing = console.playing {
                NoodletScreen(chats: playing.hub, item: console.shown(playing))
                    .id(playing.gridID)
                    .environment(\.openedInPlay, true)
                    .environment(\.noodletMenu, { console.menu(for: playing) })
                    .environment(\.closeNoodlet) { console.leave() }
            } else {
                shelves
            }
        }
        .onAppear {
            ScreenOrientation.resting = UIDevice.current.userInterfaceIdiom == .phone ? .landscape : nil
            ScreenOrientation.hold(nil)
            KeepAwake.resting = true
            KeepAwake.set(false)
        }
        .onDisappear {
            console.releaseController()
            guard player?.owns(owner) != false else { return }
            ScreenOrientation.resting = nil
            ScreenOrientation.hold(nil)
            KeepAwake.resting = false
            KeepAwake.set(false)
        }
        .onChange(of: console.playing?.gridID) {
            player?.changed(to: console.playing?.item, on: console.playing?.hub)
        }
        .onChange(of: player?.small) {
            let small = player?.small == true
            ScreenOrientation.resting = !small && UIDevice.current.userInterfaceIdiom == .phone ? .landscape : nil
            KeepAwake.resting = !small
            if small { ScreenOrientation.hold(nil); KeepAwake.set(false) }
        }
        .task { await console.show(hubs) }
    }

    /// On the phone, or on the TV while the phone becomes its controller.
    private var shelves: some View {
        ZStack {
            if tvAvailable {
                ConsoleController(console: console, haptics: haptics) { dismiss() }
            } else {
                ConsoleHome(console: console, onTV: false) { dismiss() }
            }
        }
        .playIntro(console.board, drawsWordmark: !tvAvailable)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            console.board.openLibrary = {
                openLibrary()
                dismiss()
            }
            console.takeController { dismiss() }
        }
        .externalScreen(enabled: .constant(true), available: $tvAvailable) {
            ConsoleHome(console: console, onTV: true) { dismiss() }
                .playIntro(console.board)
        }
    }
}

/// A phone always keeps the stack. A narrow iPad window needs it too.
enum ConsoleLayout {
    static func grid(size: CGSize, phone: Bool, onTV: Bool) -> Bool {
        onTV || (!phone && size.width >= 600 && size.height >= 480)
    }
}

private struct ConsoleGrid: View {
    let console: Console
    let display: PlayScreen.Display
    let previews: Bool
    let download: Bool

    var body: some View {
        let board = console.board
        let titles = console.titles
        let loading = titles.isEmpty && console.isLoading
        PlayScreen(board: board, display: display) { item in
            guard previews, let title = titles.first(where: { $0.gridID == item.id }),
                  let clip = ConsolePreview(library: title.hub.library, source: title.id, isGame: title.isGame, chosen: true) else { return nil }
            return AnyView(ConsoleClip(library: title.hub.library, id: clip.id, download: download).id(clip))
        }
        .onChange(of: titles, initial: true) { old, new in
            console.updateGrid(new, restoring: old == new)
            board.loading = loading
        }
        .onChange(of: loading) { board.loading = loading }
        .onChange(of: board.current?.id) {
            if let id = board.current?.id { console.selection.select(id, in: Console.shelves(titles)) }
        }
        .onAppear { console.showGrid(display) }
        .onDisappear { console.hideGrid(display) }
    }
}

/// One shelf of cards at a time, stacked with the chosen one in front, named large under them over
/// its own picture; the shelves are tabs along the top.
private struct ConsoleHome: View {
    let console: Console
    let onTV: Bool
    let exit: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var download = false

    private var previews: Bool {
        ConsolePreview.enabled(active: phase == .active, playing: console.playing != nil,
                               reduceMotion: reduceMotion, lowPower: lowPower)
    }

    var body: some View {
        GeometryReader { proxy in
            if ConsoleLayout.grid(size: proxy.size, phone: UIDevice.current.userInterfaceIdiom == .phone, onTV: onTV) {
                ConsoleGrid(console: console, display: onTV ? .television : .tablet, previews: previews, download: download)
            } else {
                carousel(proxy.size)
            }
        }
        .overlay(alignment: .topLeading) {
            if console.isLoading {
                VStack(alignment: .leading) { LibraryProgress(hubs: console.waiting) }
                    .padding(10).background(.thinMaterial, in: .rect(cornerRadius: 12)).padding()
                    .allowsHitTesting(false)
            }
        }
        .foregroundStyle(.white)
        .background(.black)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea(edges: onTV ? .all : [])
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .task(id: previews) {
            download = false
            guard previews else { return }
            let monitor = NWPathMonitor()
            defer { monitor.cancel() }
            for await path in monitor {
                guard !Task.isCancelled else { return }
                download = ConsolePreview.canDownload(online: path.status == .satisfied, constrained: path.isConstrained)
            }
        }
    }

    private func carousel(_ size: CGSize) -> some View {
        let cardWidth = ConsoleStack.cardWidth(in: size, onTV: false)
        let shelves = console.shelves
        let at = console.selection.clamped(shelves.map(\.titles.count))
        return ZStack(alignment: .top) {
            ConsoleBackdrop(image: console.selected.flatMap { console.shown($0).image })
            VStack(spacing: 0) {
                ConsoleTopBar(pad: console.hardware, shelves: shelves.count > 1 ? shelves.map(\.name) : [],
                              shelf: at.shelf, exit: exit) { console.show(shelf: $0) }
                Spacer(minLength: 0)
                if shelves.indices.contains(at.shelf) {
                    let titles = shelves[at.shelf].titles
                    ConsoleCarousel(count: titles.count, selected: at.item, cardWidth: cardWidth) { item, chosen in
                        let title = titles[item]
                        ConsoleCard(item: console.shown(title), isGame: title.isGame, chosen: chosen, width: cardWidth,
                                    preview: previews ? title.hub.library : nil, download: download)
                            .task(id: title.gridID) { await console.fetchPicture(title) }
                    } select: { item in
                        console.select(titles[item])
                    } activate: { item in
                        console.play(titles[item])
                    }
                    .id(shelves[at.shelf].id)
                    .transition(.opacity)
                }
                if let selected = console.selected {
                    ConsoleCaption(title: selected.item.title, detail: subtitle(selected), cardWidth: cardWidth, onTV: false)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 12)
            .animation(.easeOut(duration: 0.25), value: at.shelf)
            if shelves.isEmpty {
                Group {
                    if console.isLoading {
                        ProgressView().tint(.white)
                    } else {
                        ContentUnavailableView {
                            Label("Nothing to play yet", systemImage: "gamecontroller.fill")
                        } description: {
                            Text(PlayScreen.emptyMessage)
                        } actions: {
                            Button("Open Library", action: console.board.openLibrary).buttonStyle(.borderedProminent)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: console.selection.title(in: shelves)?.gridID) { _, id in
            if let id { console.board.focus(id) }
        }
        .onChange(of: shelves, initial: true) { old, new in
            let id = console.selection.title(in: old)?.gridID
            console.selection = console.selection.clamped(new.map(\.titles.count))
            if let id { console.selection.select(id, in: new) }
            console.updateGrid(new.flatMap(\.titles), restoring: true)
        }
        // The backdrop's picture fills the screen without making it any larger.
        .frame(width: size.width, height: size.height)
    }

    private func subtitle(_ title: ConsoleTitle) -> String {
        ([title.detail] + (console.hubs.count > 1 ? [title.hub.pairing.hubName] : [])).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The chosen card's name, and what it belongs to, under the stack.
private struct ConsoleCaption: View {
    let title: String
    let detail: String?
    let cardWidth: CGFloat
    let onTV: Bool

    var body: some View {
        VStack(spacing: 4) {
            Text(title).font(.system(size: cardWidth * 0.085, weight: .bold, design: .rounded)).lineLimit(1)
            if let detail { Text(detail).font(onTV ? .title3 : .subheadline).foregroundStyle(.white.opacity(0.7)) }
        }
        .padding(.top, cardWidth * 0.1)
        .padding(.horizontal, 24)
        .id(title)
        .transition(.opacity)
        .animation(.easeOut(duration: 0.2), value: title)
    }
}

/// How Play stacks its cards.
enum ConsoleStack {
    /// The front card's width: as large as the screen allows with room for the stack around it.
    static func cardWidth(in size: CGSize, onTV: Bool) -> CGFloat {
        min(size.width * (onTV ? 0.36 : 0.42), size.height * (onTV ? 0.42 : 0.5) * 16 / 9)
    }

    /// Where a card sits, `offset` cards from the front: sideways, smaller, turned and further back.
    static func placement(offset: CGFloat, cardWidth: CGFloat) -> (x: CGFloat, scale: CGFloat, angle: Double, opacity: Double) {
        let distance = abs(offset), side: CGFloat = offset < 0 ? -1 : 1
        let x = side * (min(distance, 1) * cardWidth * 0.62 + max(distance - 1, 0) * cardWidth * 0.24)
        let scale = 1 - min(distance, 3) * 0.12
        let angle = -Double(max(min(offset, 1), -1)) * 42
        let opacity = Double(max(0, 1 - max(distance - 2.5, 0)))
        return (x, scale, angle, opacity)
    }
}

/// Cards stacked in depth: the chosen one in front, the others turned away and shrinking to each
/// side. A swipe moves along them, a tap brings one to the front and a tap on the front one plays it.
struct ConsoleCarousel<Card: View>: View {
    let count: Int
    let selected: Int
    let cardWidth: CGFloat
    /// Whether touches steer it; on the TV only a controller does.
    var interactive = true
    @ViewBuilder let card: (_ index: Int, _ chosen: Bool) -> Card
    var select: (Int) -> Void = { _ in }
    var activate: (Int) -> Void = { _ in }
    /// How far a finger has dragged the stack, in cards, until it lets go.
    @State private var dragged: CGFloat = 0

    var body: some View {
        let position = CGFloat(selected) - dragged
        let last = max(0, min(count - 1, Int(position.rounded(.up)) + 4))
        let shown = Array(min(max(0, Int(position.rounded(.down)) - 4), last)...last)
        ZStack {
            ForEach(count == 0 ? [] : shown, id: \.self) { index in
                let offset = CGFloat(index) - position
                let place = ConsoleStack.placement(offset: offset, cardWidth: cardWidth)
                card(index, index == selected && dragged == 0)
                    .contentShape(RoundedRectangle(cornerRadius: cardWidth * 0.07, style: .continuous))
                    .rotation3DEffect(.degrees(place.angle), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                    .scaleEffect(place.scale)
                    .offset(x: place.x)
                    .opacity(place.opacity)
                    .brightness(-min(abs(offset), 2) * 0.12)
                    .zIndex(-Double(abs(offset)))
                    .onTapGesture {
                        guard interactive else { return }
                        if index == selected { activate(index) } else { withAnimation(.spring(duration: 0.35, bounce: 0.2)) { select(index) } }
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction {
                        guard interactive else { return }
                        select(index)
                        activate(index)
                    }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: cardWidth * 9 / 16 * 1.12)
        .contentShape(Rectangle())
        .animation(.spring(duration: 0.35, bounce: 0.2), value: selected)
        .gesture(DragGesture(minimumDistance: 10).onChanged { drag in
            guard interactive else { return }
            dragged = drag.translation.width / (cardWidth * 0.5)
        }.onEnded { drag in
            guard interactive else { return }
            let target = (CGFloat(selected) - drag.predictedEndTranslation.width / (cardWidth * 0.5)).rounded()
            withAnimation(.spring(duration: 0.35, bounce: 0.2)) {
                dragged = 0
                select(Int(max(0, min(CGFloat(count - 1), target))))
            }
        })
    }
}

/// The View button opens the stack with a fixed way home above it.
struct ConsoleMenuView: View {
    let menu: NoodletMenu
    let selected: Int
    let homeFocused: Bool
    let onTV: Bool
    let select: (Int) -> Void
    let activate: (Int) -> Void
    let home: () -> Void

    @ScaledMetric(relativeTo: .headline) private var homeSize: CGFloat = 17

    var body: some View {
        GeometryReader { proxy in
            let size = onTV ? max(26, proxy.size.height * 0.035) : homeSize
            // Leave room for the button at accessibility sizes, even on a phone on its side.
            let available = max(0, proxy.size.height - max(44, size * 1.3 + 20) - 24)
            let cardWidth = min(ConsoleStack.cardWidth(in: proxy.size, onTV: onTV), available / 0.96)
            ZStack {
                Color.black.opacity(0.8)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Button(action: home) {
                        Label("Home", systemImage: "house.fill")
                            .font(.system(size: size, weight: .semibold, design: .rounded))
                            .foregroundStyle(homeFocused ? .black : .white)
                            .padding(.horizontal, onTV ? size : 22)
                            .padding(.vertical, onTV ? size * 0.45 : 10)
                            .frame(minHeight: 44)
                            .background(homeFocused ? .white : Color(white: 0.18), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.4), lineWidth: homeFocused ? 0 : 1))
                            .shadow(color: .white.opacity(homeFocused ? 0.32 : 0), radius: onTV ? 18 : 10)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Close the game and return to Play")
                    .accessibilityAddTraits(homeFocused ? .isSelected : [])
                    .padding(.bottom, min(cardWidth * 0.12, proxy.size.height * 0.055))
                    ConsoleCarousel(count: menu.choices.count, selected: selected, cardWidth: cardWidth, interactive: !onTV) { index, chosen in
                        ConsoleCard(item: menu.choices[index], isGame: false, chosen: chosen && !homeFocused, width: cardWidth)
                    } select: { select($0) } activate: { activate($0) }
                    if menu.choices.indices.contains(selected) {
                        ConsoleCaption(title: menu.choices[selected].title, detail: nil, cardWidth: cardWidth, onTV: onTV)
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

/// The chosen card's picture, blurred and dimmed behind everything.
private struct ConsoleBackdrop: View {
    let image: Data?

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.08, green: 0.07, blue: 0.16), .black], startPoint: .top, endPoint: .bottom)
            if let image, let picture = DecodedImages.picture(image) {
                Color.clear.overlay { Image(uiImage: picture).resizable().scaledToFill() }
                    .blur(radius: 40).opacity(0.45)
                    .transition(.opacity)
                    .id(image.hashValue)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.4), value: image?.hashValue)
    }
}

/// A new Hub, game or recording starts a fresh wait, even if the carousel index stays the same.
struct ConsolePreview: Hashable {
    let hub: ObjectIdentifier
    let id: UUID
    let revision: String

    @MainActor init?(library: HubLibrary, source: LinkSource, isGame: Bool, chosen: Bool) {
        guard chosen, isGame, case .own(.noodlet(let id)) = source,
              let revision = library.noodlets.first(where: { $0.id == id })?.clipRevision else { return nil }
        hub = ObjectIdentifier(library)
        self.id = id
        self.revision = revision
    }

    static func enabled(active: Bool, playing: Bool, reduceMotion: Bool, lowPower: Bool) -> Bool {
        active && !playing && !reduceMotion && !lowPower
    }

    static func canDownload(online: Bool, constrained: Bool) -> Bool {
        online && !constrained
    }

    @MainActor static func afterRest(_ load: @MainActor () async throws -> URL?) async -> URL? {
        do {
            try await Task.sleep(for: .milliseconds(350))
            let file = try await load()
            return Task.isCancelled ? nil : file
        } catch { return nil }
    }
}

/// This view exists only for the selected game, never on the in-game switcher.
/// Removing it cancels the Hub request and dismantles the muted player.
private struct ConsoleClip: View {
    let library: HubLibrary
    let id: UUID
    let download: Bool
    @State private var file: URL?

    var body: some View {
        Color.clear
            .overlay { if let file { ClipView(url: file).id(file) } }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: download) {
                guard file == nil else { return }
                let copy = await ConsolePreview.afterRest { try await library.clip(of: id, allowDownload: download) }
                if !Task.isCancelled { file = copy }
            }
    }
}

/// Only use the artwork already here. Shared cards carry their own picture and cannot
/// borrow a Library clip or replay a cached card clip without asking the Hub.
struct LaunchBackdrop: View {
    let library: HubLibrary
    let item: LiveItem
    let isGame: Bool
    let background: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        background
            .overlay {
                if let data = item.image, let picture = DecodedImages.picture(data) {
                    Image(uiImage: picture).resizable().scaledToFill()
                }
                if !reduceMotion, let clip = ConsolePreview(library: library, source: item.source, isGame: isGame, chosen: true) {
                    ConsoleClip(library: library, id: clip.id, download: false).id(clip)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

private struct ConsoleCard: View {
    let item: LiveItem
    let isGame: Bool
    let chosen: Bool
    let width: CGFloat
    var preview: HubLibrary?
    var download = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: width * 0.07, style: .continuous)
        ZStack {
            shape.fill(Color(white: 0.16))
            if let data = item.image, let image = DecodedImages.picture(data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                VStack(spacing: 8) {
                    Image(systemName: isGame ? "gamecontroller.fill" : item.symbol).font(.system(size: width * 0.16))
                    Text(item.title).font(.system(size: width * 0.07, weight: .semibold)).lineLimit(1).padding(.horizontal, 8)
                }
                .foregroundStyle(.white.opacity(0.8))
            }
        }
        .frame(width: width, height: width * 9 / 16)
        .overlay {
            if let preview, let clip = ConsolePreview(library: preview, source: item.source, isGame: isGame, chosen: chosen) {
                ConsoleClip(library: preview, id: clip.id, download: download).id(clip).transition(.identity)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white, lineWidth: chosen ? max(width * 0.012, 3) : 0))
        .shadow(color: .white.opacity(chosen ? 0.35 : 0), radius: width * 0.08)
        .animation(.easeOut(duration: 0.2), value: chosen)
        .accessibilityElement()
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The shelves as tabs, the time and the controllers connected, as a console shows them, and the way out on the phone.
private struct ConsoleTopBar: View {
    let pad: HardwareGamepad
    let shelves: [String]
    let shelf: Int
    let exit: () -> Void
    var choose: (Int) -> Void = { _ in }
    /// Bumped as controllers come and go.
    @State private var changes = 0

    var body: some View {
        HStack(spacing: pad.shoulderSymbols == nil ? 18 : 8) {
            Button("Done", action: exit).buttonStyle(.glass)
            if shelves.isEmpty {
                Spacer()
            } else {
                PlayTabs(pad, selection: shelf, scale: 0.8) {
                    HStack(spacing: 18) {
                        ForEach(Array(shelves.enumerated()), id: \.element) { index, name in
                            Button { choose(index) } label: {
                                Text(name).font(.headline).fixedSize()
                                    .foregroundStyle(.white.opacity(index == shelf ? 1 : 0.55))
                                    .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(index == shelf ? .isSelected : [])
                            .id(index)
                        }
                    }
                }
            }
            let _ = changes
            ForEach(ConnectedController.list(GCController.controllers())) { controller in
                Image(systemName: controller.symbol)
            }
            TimelineView(.everyMinute) { context in
                Text(context.date, style: .time).monospacedDigit()
            }.fixedSize()
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 16)
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)) { _ in changes += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidDisconnect)) { _ in changes += 1 }
    }
}

/// The phone while the console shows on the TV: a controller, or the controllers in hand once one is used.
private struct ConsoleController: View {
    let console: Console
    let haptics: Bool
    let exit: () -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 10) {
                Image(systemName: "tv").font(.system(size: 34))
                if let selected = console.selected {
                    Text(selected.item.title).font(.title3.weight(.semibold)).lineLimit(1)
                }
            }
            .foregroundStyle(.white.opacity(0.8))
            .padding(.bottom, 120)
            if console.hardware.controller == nil {
                GamepadOverlay(gamepad: ConsolePad.gamepad, haptics: haptics) { change in
                    if let input = ConsolePad.input(for: change) { console.respond(input) }
                }
            } else {
                ConnectedControllersView().padding(.top, 120)
            }
        }
        .overlay(alignment: .topLeading) {
            Button("Done", action: exit).buttonStyle(.glass).padding(.horizontal, 12)
        }
    }
}
