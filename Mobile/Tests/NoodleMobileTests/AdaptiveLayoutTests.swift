// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation
import UIKit
import HubLink
@testable import NoodleMobile
import SwiftUI
import Testing

/// The layouts for the iPhone Duo's cover screen, with the system's vertical bar on its right, and for wide screens.
@MainActor @Suite struct AdaptiveLayoutTests {
    /// The vertical bar's room on the iPhone Duo's cover screen.
    static let verticalBar: CGFloat = 84

    /// Beside the vertical bar the wordmark lines up with the Pair button, in the middle of the safe area,
    /// not of the whole screen under the bar.
    @Test func theWordmarkIsCentredBesideTheVerticalBar() async throws {
        let (ink, bounds, safe) = try await Self.ink(of: PairingWordmark(progress: 1), trailingInset: Self.verticalBar)
        #expect(abs(ink.midX - (safe.left + bounds.width - safe.right) / 2) < 2)
    }

    /// A short sheet beside the vertical bar spans the screen under it, so its buttons are centred in the
    /// sheet, under its grabber, rather than in the safe area left of the bar.
    @Test func aShortSheetIsCentredBesideTheVerticalBar() async throws {
        let sheet = MoreSheet { _ in }.modifier(SheetCentring(verticalBar: .some(.trailing)))
        let (ink, bounds, _) = try await Self.ink(of: sheet, trailingInset: Self.verticalBar)
        #expect(abs(ink.midX - bounds.midX) < 2)
    }

    /// Without a vertical bar a sheet keeps its safe area, as on any iPhone.
    @Test func aSheetKeepsItsSafeAreaWithoutAVerticalBar() {
        #expect(SheetCentring.ignoredEdges(verticalBar: nil) == [])
        #expect(SheetCentring.ignoredEdges(verticalBar: .trailing) == .horizontal)
        #expect(SheetCentring.ignoredEdges(verticalBar: .leading) == .horizontal)
    }

    /// Beside the vertical bar the pinned bots move into it, out of the list; without one the list shows
    /// them, as on any iPhone.
    @Test func pinnedBotsGoInTheVerticalBar() {
        #expect(HomeLayout.choose(size: Self.cover, verticalBar: .trailing) == .stackBesideBar)
        #expect(HomeLayout.choose(size: Self.cover, verticalBar: .leading) == .stackBesideBar)
        #expect(!HomeLayout.stackBesideBar.pinsInList)
        #expect(HomeLayout.choose(size: Self.cover, verticalBar: nil) == .stack)
        #expect(HomeLayout.stack.pinsInList)
    }

    /// The cover screen's room beside the vertical bar, and the inner screen's, unfolded, in points inside the safe area.
    static let cover = CGSize(width: 382, height: 562), inner = CGSize(width: 951, height: 621)

    /// The unfolded iPhone Duo and iPad show the list and a conversation side by side, with the pinned bots in
    /// the list; an iPhone keeps one column, upright or on its side.
    @Test func wideScreensShowTwoColumns() {
        #expect(HomeLayout.choose(size: Self.inner, verticalBar: nil) == .split)
        #expect(HomeLayout.choose(size: Self.inner, verticalBar: .trailing) == .split)
        #expect(HomeLayout.split.pinsInList)
        // iPad mini upright, and a large iPad on its side.
        #expect(HomeLayout.choose(size: CGSize(width: 744, height: 1069), verticalBar: nil) == .split)
        #expect(HomeLayout.choose(size: CGSize(width: 1366, height: 980), verticalBar: nil) == .split)
        // An iPhone Pro Max upright and on its side, and an iPad window in a third of the screen.
        #expect(HomeLayout.choose(size: CGSize(width: 440, height: 868), verticalBar: nil) == .stack)
        #expect(HomeLayout.choose(size: CGSize(width: 838, height: 419), verticalBar: nil) == .stack)
        #expect(HomeLayout.choose(size: CGSize(width: 320, height: 980), verticalBar: nil) == .stack)
    }

    /// The keyboard may shorten SwiftUI's proposal without resizing the app window. A change of
    /// navigation hierarchy here would replace the native editor and dismiss its keyboard.
    @Test func aShorterContentProposalKeepsTheFocusedEditorInTwoColumns() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 951, height: 621)
        let state = HomeViewportFixtureState()
        let host = UIHostingController(rootView: HomeViewportFixture(state: state))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(500))
        let room = window.bounds.inset(by: window.safeAreaInsets).size
        try #require(HomeLayout.isWide(room), "Fixture needs a wide app window")
        #expect(state.layout == .split)
        let editor = try #require(Self.editor(in: host.view))
        #expect(editor.becomeFirstResponder())

        state.proposedHeight = 300
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        #expect(state.layout == .split)
        #expect(Self.editor(in: host.view) === editor)
        #expect(editor.isFirstResponder)

        state.proposedHeight = 621
        try await Task.sleep(for: .milliseconds(500))
        #expect(state.layout == .split)
        #expect(Self.editor(in: host.view) === editor)
        editor.resignFirstResponder()
    }

    /// Model a keyboard shortening the available height and a Hub dropping its model rows.
    /// The keyboard itself need not be enabled on the CI simulator.
    @Test func shorterFormStillScrollsAfterChangingHub() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let fixture = FormFixtureState()
        let host = UIHostingController(rootView: FormFixture(state: fixture))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func scroller(_ view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView { return scroll }
            for child in view.subviews {
                if let scroll = scroller(child) { return scroll }
            }
            return nil
        }
        func layout(until ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            repeat {
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.async { continuation.resume() }
                }
                window.layoutIfNeeded()
                if ready() { return }
            } while ContinuousClock.now < deadline
            try #require(ready())
        }

        try await layout { (scroller(host.view)?.bounds.height ?? 0) > 240 }
        fixture.height = 240
        fixture.hasModels = false
        try await layout {
            guard let scroll = scroller(host.view) else { return false }
            return abs(scroll.bounds.height - fixture.height) < 1 && scroll.contentSize.height > fixture.height
        }
        let scroll = try #require(scroller(host.view))
        #expect(scroll.keyboardDismissMode == .onDrag || scroll.keyboardDismissMode == .onDragWithAccessory)
        func end() -> CGFloat { scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height }
        try #require(end() > 0)
        scroll.setContentOffset(CGPoint(x: 0, y: end()), animated: false)
        try await layout { abs(scroll.contentOffset.y - end()) < 1 }
        #expect(scroll.contentOffset.y > 0)
    }

    private static func editor(in view: UIView) -> PastingTextView? {
        if let editor = view as? PastingTextView { return editor }
        return view.subviews.lazy.compactMap { editor(in: $0) }.first
    }

    static let scout = ChatLink(hub: "Studio", thread: UUID()), house = ChatLink(hub: "Studio", thread: UUID())

    /// A tapped notification, a widget or a row pushes its conversation alone over the list in one column,
    /// and selects it beside the list in two.
    @Test func openingAConversationSelectsItInTwoColumns() {
        var navigation = HomeNavigation(path: [Self.house])
        navigation.open(Self.scout, in: .stack)
        #expect(navigation == HomeNavigation(path: [Self.scout]))

        navigation = HomeNavigation(selection: Self.house)
        navigation.open(Self.scout, in: .split)
        #expect(navigation == HomeNavigation(selection: Self.scout))

        navigation = HomeNavigation()
        navigation.open(Self.scout, in: .stackBesideBar)
        #expect(navigation == HomeNavigation(path: [Self.scout]))
    }

    /// A bot's profile in a group opens its conversation on top in one column, and selects it in two.
    @Test func openingFromAConversationSelectsItInTwoColumns() {
        var navigation = HomeNavigation(path: [Self.house])
        navigation.openFromConversation(Self.scout, in: .stack)
        #expect(navigation.path == [Self.house, Self.scout])
        navigation.openFromConversation(Self.house, in: .stack)
        #expect(navigation.path == [Self.house])

        navigation = HomeNavigation(selection: Self.house)
        navigation.openFromConversation(Self.scout, in: .split)
        #expect(navigation.current == Self.scout)
        navigation.close()
        #expect(navigation.current == Self.house)
    }

    @Test func groupFromCardKeepsItsHubAndBackDestinationAcrossLayouts() {
        let origin = ChatLink(hub: "Other", thread: Self.house.thread)
        var navigation = HomeNavigation(selection: origin)
        navigation.openFromConversation(Self.house, in: .split)
        #expect(navigation.current == Self.house)
        navigation.adapt(from: .split, to: .stack)
        #expect(navigation.path == [origin, Self.house])
        navigation.close()
        #expect(navigation.current == origin)
    }

    @Test func groupFromLibraryKeepsBackButtonWhenWideningAnEmptyDetailColumn() {
        var navigation = HomeNavigation(path: [Self.house])
        navigation.adapt(from: .stack, to: .split, returningToSheet: true)
        #expect(navigation.selection == nil)
        #expect(navigation.path == [Self.house])
        navigation.close()
        #expect(navigation.stack.isEmpty)
    }

    /// Unfolding keeps the conversation that was open, now beside the list, and folding keeps the selected one open.
    @Test func changingLayoutKeepsTheConversationOpen() {
        var navigation = HomeNavigation(path: [Self.house, Self.scout])
        navigation.adapt(from: .stackBesideBar, to: .split)
        #expect(navigation.current == Self.scout)
        navigation.adapt(from: .split, to: .stackBesideBar)
        #expect(navigation.path == [Self.house, Self.scout])
        navigation.adapt(from: .stackBesideBar, to: .stack)
        #expect(navigation.path == [Self.house, Self.scout])

        var empty = HomeNavigation()
        empty.adapt(from: .stack, to: .split)
        #expect(empty == HomeNavigation())
        empty.adapt(from: .split, to: .stack)
        #expect(empty == HomeNavigation())
    }

    /// A conversation deleted on another device closes, with any opened from it, in either layout.
    @Test func aConversationThatIsGoneCloses() {
        var navigation = HomeNavigation(path: [Self.house, Self.scout])
        navigation.remove { $0 == Self.house }
        #expect(navigation == HomeNavigation())

        navigation = HomeNavigation(selection: Self.scout)
        navigation.remove { $0 == Self.house }
        #expect(navigation == HomeNavigation(selection: Self.scout))
        navigation.remove { $0 == Self.scout }
        #expect(navigation == HomeNavigation())
    }

    /// The list takes about a third of two columns, within limits.
    @Test func theListTakesAboutAThird() {
        #expect(SplitColumns.layout(width: 744).list == 320)
        #expect(SplitColumns.layout(width: 1000).list == 360)
        #expect(SplitColumns.layout(width: 1366).list == 400)
        #expect(SplitColumns.layout(width: 1366).gap == 0)
    }

    /// On the unfolded iPhone Duo the crease divides the two columns, so neither the list nor the conversation
    /// is drawn on it.
    @Test func theCreaseDividesTheColumns() {
        let crease = CGRect(x: 466, y: -24, width: 19, height: 669)
        #expect(SplitColumns.layout(width: 951, divisions: [crease]) == SplitColumns(list: 466, gap: 19))
        // A fold across the screen, or a region near its edge, divides nothing between the columns.
        let across = CGRect(x: 0, y: 300, width: 951, height: 19)
        let edge = CGRect(x: 900, y: 0, width: 19, height: 669)
        #expect(SplitColumns.layout(width: 951, divisions: [across, edge]) == SplitColumns.layout(width: 951))
    }

    /// Messages keep the usual room beside them on a phone, and stay a readable width in a wide conversation.
    @Test func messagesStayAReadableWidth() {
        #expect(ReadableWidth.sideRoom(rowWidth: 369) == 48)
        #expect(ReadableWidth.sideRoom(rowWidth: 442) == 48)
        #expect(ReadableWidth.sideRoom(rowWidth: 942) == 942 - ReadableWidth.bubble)
    }

    /// iPad sizes, inside the safe area: an 11-inch iPad on its side and upright, and a 13-inch on its side.
    static let iPadSizes = [CGSize(width: 1194, height: 814), CGSize(width: 834, height: 1150), CGSize(width: 1366, height: 1004)]
    /// An iPhone Pro Max upright and on its side, an iPhone mini, and iPad windows in Split View or Stage Manager.
    static let narrowSizes = [CGSize(width: 440, height: 868), CGSize(width: 838, height: 419), CGSize(width: 375, height: 762),
                              CGSize(width: 320, height: 1004), CGSize(width: 507, height: 814), CGSize(width: 694, height: 1004),
                              CGSize(width: 980, height: 480)]

    /// On iPad the Pair screen's and the welcome's text and buttons keep the largest iPhone's width, centred,
    /// rather than spanning the screen; on a phone, upright or on its side, and in a narrow window they take its width.
    @Test func screensKeepAReadableColumnOnIPad() {
        for size in Self.iPadSizes + [Self.inner] {
            #expect(ReadableWidth.column(in: size) == 440, "\(size)")
        }
        for size in Self.narrowSizes + [Self.cover, .zero] {
            #expect(ReadableWidth.column(in: size) == .infinity, "\(size)")
        }
    }

    /// The … button's rarely used actions are a menu beside the list on iPad, as on the Mac, and the short sheet
    /// on a phone, in the same order with the same names.
    @Test func moreIsAMenuOnIPad() {
        #expect(MoreChoice.inMenu(.split))
        #expect(!MoreChoice.inMenu(.stack))
        #expect(!MoreChoice.inMenu(.stackBesideBar))
        #expect(MoreChoice.allCases.map(\.title) == ["New Bot", "New Group", "Library", "Play", "Hubs", "Settings"])
        #expect(MoreChoice.allCases.map(\.systemImage) == ["person.badge.plus", "person.2", "square.grid.2x2", "gamecontroller", "server.rack", "gear"])
        // The menu's groups hold each action once, in the same order.
        #expect(MoreChoice.sections.flatMap { $0 } == MoreChoice.allCases)
    }

    /// Resizing an iPad window in Split View or Stage Manager, through every width from a third of the screen to
    /// all of it and back, keeps the conversation open: beside the list when there is room, over it when not.
    @Test func resizingAWindowKeepsTheConversationOpen() {
        let widths: [CGFloat] = [1194, 981, 768, 700, 699, 694, 639, 551, 507, 438, 375, 320, 375, 507, 694, 700, 834, 1194, 1366]
        var navigation = HomeNavigation(selection: Self.scout)
        var layout = HomeLayout.split
        for width in widths {
            let next = HomeLayout.choose(size: CGSize(width: width, height: 1004), verticalBar: nil)
            #expect(next == (width >= 700 ? .split : .stack), "\(width)")
            if next != layout { navigation.adapt(from: layout, to: next) }
            layout = next
            #expect(navigation.current == Self.scout, "\(width)")
            #expect(navigation == (layout == .split ? HomeNavigation(selection: Self.scout) : HomeNavigation(path: [Self.scout])), "\(width)")
        }
        // A window made short in Stage Manager goes to one column too, and back.
        for height: CGFloat in [1004, 499, 500, 1004] {
            let next = HomeLayout.choose(size: CGSize(width: 1194, height: height), verticalBar: nil)
            navigation.adapt(from: layout, to: next)
            layout = next
            #expect(navigation.current == Self.scout, "\(height)")
        }
    }

    /// The narrowest window with two columns still leaves the conversation more room than an iPhone mini's screen.
    @Test func theNarrowestTwoColumnsLeaveRoomForTheConversation() {
        let columns = SplitColumns.layout(width: HomeLayout.splitWidth)
        #expect(columns.list == SplitColumns.narrowest)
        #expect(HomeLayout.splitWidth - columns.list - columns.gap >= 375)
    }

    /// Files waiting to be sent stay with their conversation when it is shown again, as after the window is
    /// resized between one column and two; each conversation keeps its own, and sending clears them.
    @Test func waitingFilesStayWithTheirConversation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chats = HubChats(pairing: HubPairing(directory: directory, deviceName: "iPad"))
        let scout = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Scout", provider: "claude"),
                            createdAt: Date(timeIntervalSince1970: 0))
        let atlas = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Atlas", provider: "codex"),
                            createdAt: Date(timeIntervalSince1970: 0))
        let file = OutgoingFile(url: directory.appendingPathComponent("Photo.jpg"), filename: "Photo.jpg", mediaType: "image/jpeg")
        #expect(chats.pendingFiles(for: scout).isEmpty)
        chats.setPendingFiles([file], for: scout)
        #expect(chats.pendingFiles(for: scout) == [file])
        #expect(chats.pendingFiles(for: atlas).isEmpty)
        chats.setPendingFiles([], for: scout)
        #expect(chats.pendingFiles(for: scout).isEmpty)
    }

    /// A menu naming this device shows an iPad on iPad.
    @Test func theDevicesPictureIsAnIPadOnIPad() {
        #expect(ThisDevice.symbol(for: .pad) == "ipad")
        #expect(ThisDevice.symbol(for: .phone) == "iphone")
    }

    /// Draws a view in a window whose safe area leaves `trailingInset` on the right, as the vertical bar
    /// does, on top of any the screen has, and finds where it put anything darker than the white behind it.
    static func ink(of view: some View, trailingInset: CGFloat) async throws -> (ink: CGRect, bounds: CGRect, safe: UIEdgeInsets) {
        let scene = try #require(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: view
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.ignoresSafeArea())
            .environment(\.colorScheme, .light))
        host.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: trailingInset)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))

        let bounds = host.view.bounds
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            _ = host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        let cgImage = try #require(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                let pixel = (y * width + x) * 4
                if pixels[pixel] < 200 || pixels[pixel + 1] < 200 || pixels[pixel + 2] < 200 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        try #require(maxX >= minX, "Nothing was drawn")
        let ink = CGRect(x: CGFloat(minX), y: CGFloat(minY), width: CGFloat(maxX - minX + 1), height: CGFloat(maxY - minY + 1))
        return (ink, CGRect(origin: .zero, size: CGSize(width: width, height: height)), host.view.safeAreaInsets)
    }
}

/// Repeats the home screen's two navigation branches around the real native composer. The shortened
/// proposal is controlled: it verifies hierarchy stability, not that a physical Duo sends that proposal.
@MainActor @Observable private final class HomeViewportFixtureState {
    var proposedHeight: CGFloat = 621
    var size = CGSize.zero
    var layout: HomeLayout { HomeLayout.choose(size: size, verticalBar: nil) }
}

private struct HomeViewportFixture: View {
    @Bindable var state: HomeViewportFixtureState
    @State private var text = ""
    @State private var caret = 0

    var body: some View {
        Group {
            if state.layout == .split {
                HStack {
                    Color.clear.frame(width: 320)
                    field
                }
            } else {
                VStack { field }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: state.proposedHeight)
        .background { HomeViewportReader(size: $state.size) }
    }

    private var field: some View {
        ComposerField(text: $text, caret: $caret, placeholder: "Message", pasted: { _ in })
    }
}

@MainActor @Observable private final class FormFixtureState {
    var height: CGFloat = 600
    var hasModels = true
}

private struct FormFixture: View {
    let state: FormFixtureState

    var body: some View {
        Form {
            TextField("Description", text: .constant("Hello"), axis: .vertical)
            Text("Backstory").frame(height: 180)
            Text("Hub")
            Text("Harness")
            if state.hasModels {
                Text("Model")
                Text("Voice")
            }
        }
        .editingForm()
        .frame(height: state.height)
    }
}

extension AdaptiveLayoutTests {
    @Test func newConversationsOpenOnTheChosenHubAfterDismissal() throws {
        let bot = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Scout", provider: "claude"), createdAt: .now)
        let group = LinkGroup(id: UUID(), draft: LinkGroupDraft(name: "Team", botIDs: [bot.id]), createdAt: .now)
        for thread in [HubThread.bot(bot), .group(group)] {
            for layout in [HomeLayout.stack, .stackBesideBar, .split] {
                var navigation = HomeNavigation()
                navigation.open(Self.house, in: layout)
                var creation = ChatCreation()
                let editor = ChatCreation.Editor(thread.bot == nil ? .group : .bot)
                creation.editor = editor
                let accepted = creation.completed(editor, hub: "Other", conversation: thread)
                #expect(accepted)
                #expect(navigation.current == Self.house)
                creation.editor = nil
                let destination = creation.dismissed()
                let link = try #require(destination)
                #expect(link == ChatLink(hub: "Other", thread: thread.id))
                navigation.open(link, in: layout)
                #expect(navigation.selection == (layout == .split ? link : nil))
                #expect(navigation.path == (layout == .split ? [] : [link]))
                #expect(creation.dismissed() == nil)
            }
        }
    }

    @Test func cancellingOrReplacingTheEditorIgnoresALateSuccess() {
        let bot = LinkBot(id: UUID(), conversationID: UUID(), draft: LinkBotDraft(name: "Scout", provider: "claude"), createdAt: .now)
        var creation = ChatCreation()
        let old = ChatCreation.Editor(.bot)
        creation.editor = old
        creation.editor = nil
        #expect(creation.dismissed() == nil)
        creation.editor = .init(.bot)
        let late = creation.completed(old, hub: "Studio", conversation: bot)
        #expect(!late)
        creation.editor = nil
        #expect(creation.dismissed() == nil)
    }

    @Test func newMessageFocusWaitsForTheWindowAndIsConsumedOnce() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let old = PastingTextView(frame: root.view.bounds, textContainer: nil)
        root.view.addSubview(old)
        #expect(old.becomeFirstResponder())
        let field = PastingTextView(frame: root.view.bounds, textContainer: nil)
        var requested = true
        let request = Binding(get: { requested }, set: { requested = $0 })
        field.focusOnOpen = request
        #expect(!field.isFirstResponder && requested)
        old.removeFromSuperview()
        root.view.addSubview(field)
        await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
        #expect(field.isFirstResponder && !requested)
        field.resignFirstResponder()
        field.focusOnOpen = request
        await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
        #expect(!field.isFirstResponder)
    }
}
