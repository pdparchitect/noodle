// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleCore

enum TranscriptScrollTarget: Hashable, Sendable {
    case start
    case message(UUID)
    case bottom

    var messageID: UUID? {
        if case .message(let id) = self { return id }
        return nil
    }
}

private struct TranscriptGeometry: Equatable {
    let viewport: TranscriptViewport
    let contentHeight: CGFloat
    let containerHeight: CGFloat
    let farFromEnd: Bool
    let scrolls: Bool
}

/// Records geometry without publishing a SwiftUI update for every scrolled pixel.
private final class TranscriptViewportRecorder {
    var viewport: TranscriptViewport
    var lastUserViewport: TranscriptViewport?
    /// Whether the last scroll asked for anchored its row at the leading side rather than the middle.
    var anchorsLeading = false
    /// Where the last row ends in the content, which is the content's height unless the stack counts too much.
    var endOfRows: CGFloat?
    var contentHeight: CGFloat = 0
    /// While lost rows are brought back, the moves themselves lose and show them.
    var isBringingRowsBack = false
    /// Whether there is more than the window shows; a short transcript ends wherever its last row does.
    var scrolls = false
    /// Looks, once nothing moves any more, whether a transcript that follows its end is there.
    var look: Task<Void, Never>?
    /// The content's height when bringing it there last failed, so it is not tried again and again.
    var failedAt: CGFloat?
    /// Whether the look found it elsewhere; otherwise only lost rows start bringing it there.
    var isElsewhere = false
    init(_ viewport: TranscriptViewport) { self.viewport = viewport }
}

/// Layout figures the transcript and its rows share.
enum TranscriptMetrics {
    /// The coordinate space of everything in the transcript's scroll view.
    static let content = "transcript"
    /// The gap between transcript rows.
    static let rowSpacing: CGFloat = 10
    /// Below this width, as in a column, bubbles may take nearly all of it.
    static let narrowWidth: CGFloat = 560
}

extension EnvironmentValues {
    @Entry var isNarrowTranscript = false
    /// A video or shader plays behind the transcript. It is not dimmed, so bubbles and cards are dark glass over
    /// it, outgoing bubbles solid accent, and captions white with a shadow.
    @Entry var transcriptOverMotion = false
}

/// The dark glass bubbles and cards take over a moving background.
struct TranscriptGlass<S: Shape>: View {
    let shape: S
    var body: some View {
        shape.fill(.ultraThinMaterial).overlay { shape.fill(Color.black.opacity(0.4)) }
    }
}

/// A caption in the transcript, such as a time or a delivery state: in the given style, or over a moving
/// background white with a soft shadow, as the background's colours vary beneath it.
struct TranscriptCaptionStyle: ViewModifier {
    let style: HierarchicalShapeStyle
    @Environment(\.transcriptOverMotion) private var overMotion

    func body(content: Content) -> some View {
        if overMotion {
            content.foregroundStyle(Color.white.opacity(0.85)).shadow(color: .black.opacity(0.35), radius: 2, y: 0.5)
        } else {
            content.foregroundStyle(style)
        }
    }
}

/// The native transcript scroll container, also exercised by the resize fixture.
/// Message IDs let SwiftUI retain the reading position when rows reflow, without
/// corrective scrolling from geometry callbacks (which can cause layout loops).
struct TranscriptScrollView<Content: View>: View {
    private let initialViewport: TranscriptViewport
    let lastMessageID: UUID?
    let lastMessageIsFromUser: Bool
    let bottomOverlayHeight: CGFloat
    let saveViewport: (TranscriptViewport) -> Void
    let onInteraction: () -> Void
    /// Whether a message this view could be asked to reveal is one of its rows.
    let containsMessage: (UUID) -> Bool
    /// A click that lands on no message, which starts typing.
    let onBackgroundTap: () -> Void
    private let content: Content
    @State private var position: ScrollPosition
    @State private var viewportRecorder: TranscriptViewportRecorder
    @State private var followsLatest: Bool
    @State private var userIsScrolling = false
    @State private var userHasScrolled = false
    @State private var didRestoreInitialViewport = false
    /// Whether the reader is more than `TranscriptScrollMetrics.scrollToLatestDistance` above the end.
    /// Changes only when that distance is crossed, not for every scrolled pixel.
    @State private var farFromEnd: Bool
    @State private var isNarrow = false
    /// Whether nothing of any message is in view.
    @State private var isBlank = false
    @State private var measuresAnew = false
    /// How often rows were lost, or the end of them was not where it belongs.
    @State private var timesLost = 0
    @Environment(\.colorScheme) private var colorScheme

    init(initialViewport: TranscriptViewport, lastMessageID: UUID?, lastMessageIsFromUser: Bool,
         bottomOverlayHeight: CGFloat, saveViewport: @escaping (TranscriptViewport) -> Void,
         onInteraction: @escaping () -> Void = {}, containsMessage: @escaping (UUID) -> Bool = { _ in false },
         onBackgroundTap: @escaping () -> Void = {}, @ViewBuilder content: () -> Content) {
        self.initialViewport = initialViewport
        self.lastMessageID = lastMessageID
        self.lastMessageIsFromUser = lastMessageIsFromUser
        self.bottomOverlayHeight = bottomOverlayHeight
        self.saveViewport = saveViewport
        self.onInteraction = onInteraction
        self.containsMessage = containsMessage
        self.onBackgroundTap = onBackgroundTap
        self.content = content()
        let target = initialViewport.isAtBottom ? TranscriptScrollTarget.bottom
            : initialViewport.messageID.map(TranscriptScrollTarget.message) ?? .start
        let initialPosition = ScrollPosition(id: target, anchor: initialViewport.isAtBottom ? .bottom : .top)
        _position = State(initialValue: initialPosition)
        _viewportRecorder = State(initialValue: TranscriptViewportRecorder(initialViewport))
        _followsLatest = State(initialValue: initialViewport.isAtBottom)
        _farFromEnd = State(initialValue: !initialViewport.isAtBottom)
    }

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: TranscriptMetrics.rowSpacing) {
                content
                // Clearance above the overlaid composer, not an anchor message.
                Color.clear.frame(height: bottomOverlayHeight + 20)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TranscriptMetrics.content)).maxY } action: { viewportRecorder.endOfRows = $0 }
                    .id(TranscriptScrollTarget.bottom)
            }
            .scrollTargetLayout()
            // Half a point, which nobody sees, has the stack measure its rows anew.
            .padding(.horizontal, measuresAnew ? 15.5 : 15)
            .padding(.top, 30)
            .coordinateSpace(.named(TranscriptMetrics.content))
            .environment(\.isNarrowTranscript, isNarrow)
            // Handed on explicitly: rows the lazy stack had already drawn kept the scheme they were drawn in, white
            // text on dark bubbles in a light window after the Mac changed from dark to light.
            .environment(\.colorScheme, colorScheme)
            // Behind the rows, so only clicks between and beside messages reach it.
            .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: onBackgroundTap) }
        }
        // The space below a short transcript.
        .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: onBackgroundTap) }
        .onGeometryChange(for: Bool.self) { $0.size.width < TranscriptMetrics.narrowWidth } action: { isNarrow = $0 }
        .scrollIndicators(.automatic, axes: .vertical)
        .contentMargins(.bottom, bottomOverlayHeight + 8, for: .scrollIndicators)
        .scrollPosition($position, anchor: .top)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { oldSize, newSize in
            // A lazy stack may revise estimated row heights during reflow.
            // Reassert the reading message only when the viewport changes size,
            // never when content height/offset changes, so this cannot feed back
            // into itself. Leave gestures and bottom-following to native scrolling.
            guard didRestoreInitialViewport, oldSize.width > 0, oldSize != newSize, !followsLatest, !userIsScrolling,
                  let target = position.viewID(type: TranscriptScrollTarget.self) else { return }
            scroll(to: target, at: .top)
        }
        .defaultScrollAnchor(initialViewport.isAtBottom ? .bottom : .top, for: .initialOffset)
        .defaultScrollAnchor(followsLatest ? .bottom : .top, for: .sizeChanges)
        .defaultScrollAnchor(.top, for: .alignment)
        .task(id: lastMessageID) {
            // Reassert a concrete row after attachment to the window. An edge
            // offset can land in a lazy stack's estimated, not-yet-realized extent.
            guard !didRestoreInitialViewport, lastMessageID != nil else { return }
            await Task.yield()
            guard !Task.isCancelled, !userHasScrolled else { return }
            didRestoreInitialViewport = true
            let target = initialViewport.isAtBottom ? TranscriptScrollTarget.bottom
                : initialViewport.messageID.map(TranscriptScrollTarget.message) ?? .start
            // The position already names this row, so only a new request scrolls.
            scroll(to: target, at: initialViewport.isAtBottom ? .bottom : .top)
        }
        .onScrollGeometryChange(for: TranscriptGeometry.self) { geometry in
            let metrics = TranscriptScrollMetrics(
                contentOffset: geometry.contentOffset.y,
                contentHeight: geometry.contentSize.height,
                // containerSize leaves out the titlebar the transcript runs up behind,
                // which would put the end that much further down than it is.
                viewportHeight: geometry.visibleRect.height,
                topInset: geometry.contentInsets.top,
                bottomInset: geometry.contentInsets.bottom
            )
            return TranscriptGeometry(
                // ScrollPosition(y:) uses the inset-adjusted top, not raw offset.
                viewport: TranscriptViewport(offset: metrics.offset, isAtBottom: metrics.isAtBottom),
                contentHeight: geometry.contentSize.height,
                containerHeight: geometry.containerSize.height,
                farFromEnd: metrics.isFarFromEnd,
                scrolls: geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom > geometry.visibleRect.height + 2
            )
        } action: { _, updated in
            viewportRecorder.viewport = updated.viewport
            viewportRecorder.scrolls = updated.scrolls
            viewportRecorder.contentHeight = updated.contentHeight
            lookSoon()
            if farFromEnd != updated.farFromEnd { farFromEnd = updated.farFromEnd }
            // A later layout change must not be mistaken for a user scroll.
            if userIsScrolling, followsLatest != updated.viewport.isAtBottom {
                followsLatest = updated.viewport.isAtBottom
            }
            if userIsScrolling {
                viewportRecorder.lastUserViewport = readingViewport()
            }
            // Never write ScrollPosition here: native identity anchoring handles
            // reflow without a geometry -> corrective scroll -> geometry loop.
        }
        // SwiftUI can lose a lazy stack's rows when several at its end grow after they showed, as loading pictures and cards
        // do: the transcript is at its end, and nothing of it is drawn until it is scrolled (#951). So it is scrolled, and
        // back. Only then: one that shows any part of a message, or was scrolled away from its end, never moves here.
        .onScrollTargetVisibilityChange(idType: TranscriptScrollTarget.self, threshold: 0.0001) { shown in
            let blank = !shown.contains { $0 != .bottom }
            guard isBlank != blank else { return }
            isBlank = blank
            if blank, !viewportRecorder.isBringingRowsBack { timesLost += 1 }
        }
        .task(id: timesLost) { await bringRowsBack() }
        .onScrollPhaseChange { oldPhase, newPhase in
            let wasUserScrolling = oldPhase != .idle && oldPhase != .animating
            let isUserScrolling = newPhase != .idle && newPhase != .animating
            if isUserScrolling && !wasUserScrolling { onInteraction() }
            userIsScrolling = isUserScrolling
            if isUserScrolling {
                userHasScrolled = true
                didRestoreInitialViewport = true
            }
            if wasUserScrolling && !isUserScrolling {
                let finalViewport = readingViewport()
                followsLatest = finalViewport.isAtBottom
                viewportRecorder.lastUserViewport = finalViewport
                saveViewport(finalViewport)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // Once the person has left the end and is well above it, as on iPhone.
            let showsScrollToLatest = !followsLatest && farFromEnd
            ZStack {
                if showsScrollToLatest { scrollToLatestButton.transition(.opacity.combined(with: .scale(scale: 0.8))) }
            }
            // Only the button fades: animating the transcript with it would move its rows too.
            .animation(.easeOut(duration: 0.2), value: showsScrollToLatest)
        }
        .onChange(of: lastMessageID) { _, _ in
            // Initial hydration isn't a newly sent message, even if the last
            // stored message was authored by the user. Restoration owns it.
            guard didRestoreInitialViewport else { return }
            if lastMessageIsFromUser {
                followsLatest = true
                let latest = TranscriptViewport(offset: viewportRecorder.viewport.offset, isAtBottom: true)
                viewportRecorder.lastUserViewport = latest
                saveViewport(latest)
            }
            if followsLatest && !userIsScrolling {
                scroll(to: .bottom, at: .bottom)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .revealTranscriptMessage)) { notification in
            guard let id = notification.object as? UUID, containsMessage(id) else { return }
            // The store already saved this position; an older checkpoint must not replace it.
            didRestoreInitialViewport = true
            viewportRecorder.lastUserViewport = nil
            followsLatest = id == lastMessageID
            Task { @MainActor in
                await Task.yield()
                if followsLatest { scroll(to: .bottom, at: .bottom) }
                else { scroll(to: .message(id), at: .top) }
            }
        }
        .onDisappear { saveLastUserViewport() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            saveLastUserViewport()
        }
        // Save the captured user checkpoint, never an outgoing view's resized
        // teardown geometry. This also covers switching chats during a gesture.
    }

    /// Above the composer, clear of the scroller.
    private var scrollToLatestButton: some View {
        Button(action: scrollToLatest) {
            Image(systemName: "chevron.down")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .help("Scroll to Latest")
        .accessibilityLabel("Scroll to Latest")
        .padding(.trailing, 18)
        .padding(.bottom, bottomOverlayHeight + 10)
    }

    /// Back to the latest message, following new ones again.
    private func scrollToLatest() {
        onInteraction()
        didRestoreInitialViewport = true
        followsLatest = true
        let latest = TranscriptViewport(offset: viewportRecorder.viewport.offset, isAtBottom: true)
        viewportRecorder.lastUserViewport = latest
        saveViewport(latest)
        withAnimation { scroll(to: .bottom, at: .bottom) }
    }

    /// Scrolls a row to the top or bottom of the transcript, even when the position already names it. SwiftUI scrolls
    /// only when the position changes, and until the person scrolls it holds the row last asked for, so asking for the
    /// end again did nothing: an opening transcript stayed wherever its first layout, on estimated row heights, left
    /// it, short of its end or past the rows it had built, showing nothing until scrolled. Each request alternates the
    /// anchor's horizontal half, which moves nothing in a transcript that only scrolls vertically.
    private func scroll(to target: TranscriptScrollTarget, at edge: VerticalEdge) {
        viewportRecorder.anchorsLeading.toggle()
        position.scrollTo(id: target, anchor: UnitPoint(x: viewportRecorder.anchorsLeading ? 0 : 0.5, y: edge == .top ? 0 : 1))
    }

    private var mayReturnToEnd: Bool { followsLatest && !userIsScrolling && !Task.isCancelled }

    /// Whether the last message ends where the transcript does, with something of it in view: what following it means.
    private var isAtEndOfRows: Bool {
        let space = abs((viewportRecorder.endOfRows ?? .infinity) - viewportRecorder.contentHeight)
        return !isBlank && viewportRecorder.viewport.isAtBottom && space < 2
    }

    /// SwiftUI can also say that rows show which are not there, or stop short of the end when one grows late (#951). Once
    /// nothing has moved for a moment, a transcript that follows its end has to be there.
    private func lookSoon() {
        viewportRecorder.look?.cancel()
        guard followsLatest, !userIsScrolling, !viewportRecorder.isBringingRowsBack, viewportRecorder.scrolls else { return }
        viewportRecorder.look = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard mayReturnToEnd, !viewportRecorder.isBringingRowsBack, !isAtEndOfRows, viewportRecorder.failedAt != viewportRecorder.contentHeight else { return }
            viewportRecorder.isElsewhere = true
            timesLost += 1
        }
    }

    /// A move of some distance makes the stack build its rows again. Which distance does varies, so the next one is tried
    /// while nothing shows or the stack still counts twice what grew, which leaves space below the last message. On a busy
    /// Mac rows also come and go in between, and a try can end before they are built: all of it is one run, which starts
    /// only once, and a chat that stays blank is tried again ever more seldom.
    private func bringRowsBack() async {
        guard timesLost > 0 else { return }
        viewportRecorder.isBringingRowsBack = true
        defer { viewportRecorder.isBringingRowsBack = false }
        // Opening and switching conversations pass through a moment without rows.
        try? await Task.sleep(for: .milliseconds(60))
        guard isBlank || viewportRecorder.isElsewhere else { return }
        viewportRecorder.isElsewhere = false
        let distances: [CGFloat] = [300, 1_200, 500, 2_400, 900, 200], most = 15
        var tries = 0
        // One that only stopped short needs no more than to go on.
        if !isBlank, !viewportRecorder.viewport.isAtBottom, mayReturnToEnd {
            scroll(to: .bottom, at: .bottom)
            try? await Task.sleep(for: .milliseconds(120))
        }
        while !isAtEndOfRows, tries < (isBlank ? most : distances.count) {
            if tries >= distances.count { try? await Task.sleep(for: .milliseconds(min(4_000, 250 << (tries - distances.count)))) }
            guard followsLatest, lastMessageID != nil, !Task.isCancelled else { return }
            guard !userIsScrolling, didRestoreInitialViewport else {
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            print("[951] cure \(UInt(bitPattern: ObjectIdentifier(viewportRecorder).hashValue) % 9973) try \(tries): blank=\(isBlank) atBottom=\(viewportRecorder.viewport.isAtBottom) rowsEnd=\(viewportRecorder.endOfRows ?? -1) of \(viewportRecorder.contentHeight) offset=\(viewportRecorder.viewport.offset)")
            // On macOS 26 no move helps where the stack counted rows twice, only another width.
            if tries % 3 == 2 { measuresAnew.toggle() }
            position.scrollTo(y: max(0, viewportRecorder.viewport.offset - distances[tries % distances.count]))
            tries += 1
            try? await Task.sleep(for: .milliseconds(40))
            guard mayReturnToEnd else { continue }
            scroll(to: .bottom, at: .bottom)
            try? await Task.sleep(for: .milliseconds(80))
            // The rows built again can grow once more, or be lost once more.
            for _ in 0..<5 where isAtEndOfRows { try? await Task.sleep(for: .milliseconds(200)) }
        }
        print("[951] cure \(UInt(bitPattern: ObjectIdentifier(viewportRecorder).hashValue) % 9973) ended after \(tries): right=\(isAtEndOfRows) blank=\(isBlank) atBottom=\(viewportRecorder.viewport.isAtBottom) rowsEnd=\(viewportRecorder.endOfRows ?? -1) of \(viewportRecorder.contentHeight)")
        viewportRecorder.failedAt = isAtEndOfRows ? nil : viewportRecorder.contentHeight
        if mayReturnToEnd, !viewportRecorder.viewport.isAtBottom { scroll(to: .bottom, at: .bottom) }
    }

    private func readingViewport() -> TranscriptViewport {
        var viewport = viewportRecorder.viewport
        viewport.messageID = viewport.isAtBottom ? nil : position.viewID(type: TranscriptScrollTarget.self)?.messageID
        return viewport
    }

    private func saveLastUserViewport() {
        if let viewport = viewportRecorder.lastUserViewport { saveViewport(viewport) }
    }
}

/// The row at the top of a transcript with older messages: reaching it shows the page before. Rows keep their place by ID.
struct TranscriptOlderPage: View {
    let first: Int
    let load: () -> Void

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            // Keyed by the first row, so a page too short to push it off screen still loads the next.
            .task(id: first, load)
    }
}

extension View {
    /// Holds a transcript's first shown message once it shows, and moves it back to show a message revealed above it.
    func transcriptPaging(firstShownID: Binding<UUID?>, shown: ArraySlice<ChatMessage>, all: [ChatMessage], first: Int) -> some View {
        onAppear { firstShownID.wrappedValue = firstShownID.wrappedValue ?? shown.first?.id }
            .onChange(of: shown.first?.id) { _, id in firstShownID.wrappedValue = firstShownID.wrappedValue ?? id }
            .onReceive(NotificationCenter.default.publisher(for: .revealTranscriptMessage)) { notification in
                guard let id = notification.object as? UUID, let index = all.firstIndex(where: { $0.id == id }),
                      index < first else { return }
                firstShownID.wrappedValue = id
            }
    }
}
