// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if NOODLE_KEYBOARD_TRIAL
import HubLink
import SwiftUI
import UIKit

/// The switch between the present chat and the one that holds its end (#951). Only in the internal build.
enum PinnedChat {
    static let key = "pinnedChat"
}

/// What holds still in a conversation while rows are measured, added, or given more or less room.
enum PinnedPlace: Equatable {
    /// The end, following new messages.
    case end
    /// A new reply: the end, until the reply is so long that its first line would leave the top. Then that line.
    case reply(UUID)
    /// Gone to, as from a task: in the middle, or from its first line when it is taller than the screen.
    case landing(UUID)
    /// Where the person is reading: a row, and how far its top is below the top of the visible part.
    case reading(UUID, CGFloat)
}

/// The rows' places, from the first down. A row not shown yet has an estimated height, which only ever
/// moves what is off screen, as the offset is worked out from the row that holds still.
struct PinnedRows {
    static let padding: CGFloat = 8
    static let estimate: CGFloat = 80
    let spacing: CGFloat
    private(set) var ids: [UUID] = []
    private(set) var indices: [UUID: Int] = [:]
    private(set) var starts: [CGFloat] = []
    private(set) var height: CGFloat = 0
    private var heights: [UUID: CGFloat] = [:]

    init(spacing: CGFloat) { self.spacing = spacing }

    mutating func show(_ ids: [UUID]) {
        self.ids = ids
        indices = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        heights = heights.filter { indices[$0.key] != nil }
        place()
    }

    /// Returns by how much the row changed.
    @discardableResult mutating func measured(_ id: UUID, _ height: CGFloat) -> CGFloat {
        let old = heights[id] ?? Self.estimate
        heights[id] = height
        guard height != old else { return 0 }
        place()
        return height - old
    }

    private mutating func place() {
        starts.removeAll(keepingCapacity: true)
        var y = Self.padding
        for id in ids {
            starts.append(y)
            y += (heights[id] ?? Self.estimate) + spacing
        }
        height = y - (ids.isEmpty ? 0 : spacing) + Self.padding
    }

    func rect(_ index: Int, width: CGFloat) -> CGRect {
        CGRect(x: 0, y: starts[index], width: width, height: heights[ids[index]] ?? Self.estimate)
    }

    func rows(in rect: CGRect) -> Range<Int> {
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if self.rect(middle, width: 1).maxY <= rect.minY { low = middle + 1 } else { high = middle }
        }
        var end = low
        while end < starts.count, starts[end] < rect.maxY { end += 1 }
        return low..<end
    }

    /// The offset that shows the end above the composer. A conversation shorter than the screen stays at its start.
    func end(viewport: CGFloat, insets: UIEdgeInsets) -> CGFloat {
        max(height + insets.bottom - viewport, -insets.top)
    }

    func offset(for place: PinnedPlace, viewport: CGFloat, insets: UIEdgeInsets) -> CGFloat {
        let end = end(viewport: viewport, insets: insets)
        func top(_ id: UUID, below: CGFloat) -> CGFloat? {
            indices[id].map { min(end, max(-insets.top, starts[$0] - insets.top - below)) }
        }
        switch place {
        case .end: return end
        case .reply(let id): return top(id, below: Self.padding) ?? end
        case .reading(let id, let below): return top(id, below: below) ?? end
        case .landing(let id):
            guard let index = indices[id] else { return end }
            let room = viewport - insets.top - insets.bottom
            return top(id, below: max(Self.padding, (room - rect(index, width: 1).height) / 2)) ?? end
        }
    }
}

/// A conversation that keeps its newest message, or the one being read, in place.
struct PinnedConversation<Row: View>: View {
    let ids: [UUID]
    /// The row that loads the page before, which the person never reads.
    let loading: UUID?
    let latest: LinkMessage?
    let landing: UUID?
    let spacing: CGFloat
    @ViewBuilder let row: (UUID) -> Row
    @State private var away = false
    @State private var jumps = 0

    var body: some View {
        // The bars', the composer's and the keyboard's room, which the list takes as insets to scroll under them.
        GeometryReader { proxy in
            PinnedList(ids: ids, loading: loading, latest: latest, landing: landing, spacing: spacing,
                       insets: proxy.safeAreaInsets, jumps: jumps, row: row, away: $away)
                .ignoresSafeArea()
        }
        .overlay(alignment: .bottomTrailing) {
            ZStack {
                if away {
                    Button { jumps += 1 } label: {
                        Image(systemName: "chevron.down").font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .accessibilityLabel("Scroll to Latest")
                    .padding(.trailing, 12)
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .animation(.easeOut(duration: 0.2), value: away)
        }
    }
}

/// Built by the cell that shows it, so only rows on screen are, and what a row reads updates that row.
private struct PinnedRowContent<Row: View>: View {
    let id: UUID
    let environment: EnvironmentValues
    let row: (UUID) -> Row
    // A cell passes on none of the conversation's environment, which holds the bubbles' actions.
    var body: some View { row(id).id(id).environment(\.self, environment) }
}

private struct PinnedList<Row: View>: UIViewRepresentable {
    let ids: [UUID]
    let loading: UUID?
    let latest: LinkMessage?
    let landing: UUID?
    let spacing: CGFloat
    let insets: EdgeInsets
    let jumps: Int
    let row: (UUID) -> Row
    @Binding var away: Bool

    func makeUIView(context: Context) -> PinnedListView { PinnedListView(spacing: spacing) }

    func updateUIView(_ view: PinnedListView, context: Context) {
        let environment = context.environment, row = row, away = $away
        view.content = { id in
            UIHostingConfiguration { PinnedRowContent(id: id, environment: environment, row: row) }.margins(.all, 0)
        }
        view.awayChanged = { now in
            // Told while laying out, when SwiftUI takes no changes.
            Task { if away.wrappedValue != now { away.wrappedValue = now } }
        }
        let insets = UIEdgeInsets(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
        // With the keyboard's own animation, when it is what changed the room.
        context.animate {
            view.update(ids: ids, loading: loading, latest: latest, landing: landing, insets: insets, jumps: jumps)
        }
    }
}

private final class PinnedListLayout: UICollectionViewLayout {
    var rows: PinnedRows
    /// A row on screen turned out to have another height, also long after it was first shown.
    var resized: () -> Void = {}

    init(spacing: CGFloat) {
        rows = PinnedRows(spacing: spacing)
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override var collectionViewContentSize: CGSize { CGSize(width: collectionView?.bounds.width ?? 0, height: rows.height) }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        rows.rows(in: rect).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard rows.ids.indices.contains(path.item) else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
        attributes.frame = rows.rect(path.item, width: collectionViewContentSize.width)
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange bounds: CGRect) -> Bool {
        bounds.width != collectionView?.bounds.width
    }

    override func shouldInvalidateLayout(forPreferredLayoutAttributes preferred: UICollectionViewLayoutAttributes,
                                         withOriginalAttributes original: UICollectionViewLayoutAttributes) -> Bool {
        abs(preferred.size.height - original.size.height) > 0.25
    }

    override func invalidationContext(forPreferredLayoutAttributes preferred: UICollectionViewLayoutAttributes,
                                      withOriginalAttributes original: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forPreferredLayoutAttributes: preferred, withOriginalAttributes: original)
        guard let list = collectionView, rows.ids.indices.contains(original.indexPath.item) else { return context }
        let index = original.indexPath.item
        let above = rows.starts[index] < list.bounds.minY + list.contentInset.top
        let change = rows.measured(rows.ids[index], preferred.size.height)
        context.contentSizeAdjustment.height += change
        resized()
        // While the person scrolls, a row above what shows grows upwards, away from what they look at.
        // At rest the view works out the offset itself.
        if above, list.isTracking || list.isDecelerating { context.contentOffsetAdjustment.y += change }
        return context
    }
}

final class PinnedListView: UIView, UICollectionViewDelegate {
    private let layout: PinnedListLayout
    private let list: UICollectionView
    private var source: UICollectionViewDiffableDataSource<Int, UUID>!
    private var place = PinnedPlace.end
    private var loading: UUID?
    private var latest: UUID?
    private var landing: UUID?
    private var jumps = 0
    private var settling = false
    private var away = false
    var content: ((UUID) -> any UIContentConfiguration)?
    var awayChanged: (Bool) -> Void = { _ in }

    private var end: CGFloat { layout.rows.end(viewport: list.bounds.height, insets: list.contentInset) }
    private var scrolling: Bool { list.isTracking || list.isDragging || list.isDecelerating }

    init(spacing: CGFloat) {
        layout = PinnedListLayout(spacing: spacing)
        list = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        list.backgroundColor = .clear
        list.contentInsetAdjustmentBehavior = .never
        list.keyboardDismissMode = .interactive
        list.alwaysBounceVertical = true
        list.allowsSelection = false
        // A row is only worth measuring where it shows.
        list.isPrefetchingEnabled = false
        list.delegate = self
        addSubview(list)
        layout.resized = { [weak self] in
            guard let self, !settling else { return }
            setNeedsLayout()
        }
        let cell = UICollectionView.CellRegistration<UICollectionViewCell, UUID> { [weak self] cell, _, id in
            cell.contentConfiguration = self?.content?(id)
            cell.backgroundConfiguration = .clear()
        }
        source = UICollectionViewDiffableDataSource(collectionView: list) { list, path, id in
            list.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
        }
    }

    required init?(coder: NSCoder) { nil }

    func update(ids: [UUID], loading: UUID?, latest: LinkMessage?, landing: UUID?, insets: UIEdgeInsets, jumps: Int) {
        let old = list.contentOffset.y
        let opened = !layout.rows.ids.isEmpty
        var moves = false
        self.loading = loading
        if opened, scrolling { place = reading() }
        if let latest, latest.id != self.latest {
            self.latest = latest.id
            if opened, let next = Self.place(after: latest, from: place, atEnd: atEnd) {
                place = next
                moves = true
            }
        }
        if landing != self.landing {
            self.landing = landing
            if let landing, landing != latest?.id { place = .landing(landing) }
        }
        if jumps != self.jumps {
            self.jumps = jumps
            place = .end
            moves = true
        }
        if list.contentInset != insets {
            list.contentInset = insets
            list.verticalScrollIndicatorInsets = UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
        }
        // The list takes each row once, where the present chat shows a repeated one twice.
        var seen = Set<UUID>()
        let ids = ids.filter { seen.insert($0).inserted }
        if ids != layout.rows.ids {
            layout.rows.show(ids)
            var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
            snapshot.appendSections([0])
            snapshot.appendItems(ids)
            source.apply(snapshot, animatingDifferences: false)
        }
        // The rows' views come anew with each update of the conversation.
        for path in list.indexPathsForVisibleItems {
            guard let id = source.itemIdentifier(for: path) else { continue }
            list.cellForItem(at: path)?.contentConfiguration = content?(id)
        }
        // One who is scrolling goes on doing so, unless they sent something or asked for the end. Messages
        // loaded above leave what they look at where it is.
        if scrolling, !moves {
            if case .reading = place {
                let target = layout.rows.offset(for: place, viewport: list.bounds.height, insets: list.contentInset)
                if abs(target - list.contentOffset.y) > 0.5 { list.contentOffset.y = target }
            }
            return
        }
        if scrolling { list.setContentOffset(list.contentOffset, animated: false) }
        settle()
        let new = list.contentOffset.y
        // A new message slides in. Anything further simply shows, as rows in between were never measured.
        if moves, opened, new > old, new - old < list.bounds.height, !UIAccessibility.isReduceMotionEnabled {
            settling = true
            list.contentOffset.y = old
            list.layoutIfNeeded()
            settling = false
            UIView.animate(springDuration: 0.35) { settle() }
        }
    }

    /// Where a new message takes the conversation: yours to the end, a reply to the end or its first line for
    /// one who was at the end, and otherwise nowhere.
    static func place(after message: LinkMessage, from place: PinnedPlace, atEnd: Bool) -> PinnedPlace? {
        if message.author == .you { return .end }
        return place == .end || atEnd ? .reply(message.id) : nil
    }

    private var atEnd: Bool { end - list.contentOffset.y <= 8 }

    /// The first message that shows, and where.
    private func reading() -> PinnedPlace {
        if atEnd { return .end }
        let top = list.contentOffset.y + list.contentInset.top
        let shown = layout.rows.rows(in: CGRect(x: 0, y: top, width: 1, height: list.bounds.height))
        guard let index = shown.first(where: { layout.rows.ids[$0] != loading }) else { return .end }
        return .reading(layout.rows.ids[index], layout.rows.starts[index] - top)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if list.frame != bounds {
            if scrolling { place = reading() }
            list.frame = bounds
        }
        if !scrolling { settle() }
    }

    /// Goes to the place that holds, and again while rows first shown there turn out to have other heights.
    private func settle() {
        guard !settling, bounds.height > 0 else { return }
        settling = true
        defer { settling = false }
        for _ in 0..<12 {
            let target = layout.rows.offset(for: place, viewport: list.bounds.height, insets: list.contentInset)
            let height = layout.rows.height
            if abs(list.contentOffset.y - target) > 0.1 { list.contentOffset = CGPoint(x: 0, y: target) }
            list.layoutIfNeeded()
            if height == layout.rows.height, abs(list.contentOffset.y - target) <= 0.5 { break }
        }
        scrolled()
    }

    private func scrolled() {
        let now = !atEnd && end - list.contentOffset.y > ConversationScroll.scrollToLatestDistance
        if now != away {
            away = now
            awayChanged(now)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrolling, !settling { scrolled() }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        // A touch ends the way to the top, which then never says it arrived.
        settling = false
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { rest() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { rest() }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        // It moves on its own, with nothing to hold until it arrives.
        settling = true
        return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        settling = false
        rest()
    }

    private func rest() {
        place = reading()
        scrolled()
    }
}
#endif
