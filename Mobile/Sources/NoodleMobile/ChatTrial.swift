// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if NOODLE_KEYBOARD_TRIAL
import SwiftUI
import UIKit

/// Chat scrolling with the newest message as the fixed point (#951), on 5,000 made-up messages.
/// Only in the internal build, and apart from the real chat.
struct ChatTrial: View {
    @StateObject private var trial = ChatTrialModel()
    @State private var words = ""
    @FocusState private var typing: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var systemSize

    var body: some View {
        VStack(spacing: 0) {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                Text(verbatim: trial.metrics.summary)
                    .font(.system(size: 11, design: .monospaced)).minimumScaleFactor(0.6)
                    .lineLimit(2).frame(maxWidth: .infinity).frame(height: 36)
            }
            ChatTrialList(trial: trial)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .dynamicTypeSize(trial.larger ? .xxxLarge : systemSize)
                .clipped()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { trial.metrics.viewport = $0 }
            Divider()
            HStack {
                Menu("Actions") {
                    Button("Replay follow test") { trial.replay() }
                        .disabled(trial.next != 5000 || trial.rows.count != 5000 || !trial.following)
                    Button("Text") { trial.sendText() }
                    Button("One reply") { trial.reply() }
                    Button("Whole reply") { trial.run(stream: false) }
                    Button("Stream reply") { trial.run(stream: true) }
                    Button("Stop run") { trial.cancel() }
                    Button("Prepend 100") { trial.prepend() }
                    Button("Reflow older row") { trial.reflow() }
                    Button("Open task 2500") { trial.go(2500) }
                    Button("Larger text") { trial.metrics.begin("text size"); trial.larger.toggle() }
                    Button("Grow composer") { trial.metrics.begin("composer"); trial.growing.toggle() }
                    Button("Report") { trial.metrics.report() }
                }
                Spacer()
                Button(trial.recording ? "Send voice" : "Record") {
                    if trial.recording { typing = false; trial.sendVoice() }
                    else { trial.metrics.begin("record"); trial.recording = true }
                }
                Spacer()
                Button("Latest") { trial.go(nil) }
            }
            .font(.subheadline).padding(.horizontal).frame(height: 48)
            HStack {
                TextField("Message", text: $words, axis: .vertical).textFieldStyle(.roundedBorder).focused($typing)
                Button("Send") {
                    words = ""
                    typing = false
                    trial.sendText()
                }
            }
            .padding([.horizontal, .bottom]).padding(.bottom, trial.growing ? 62 : 0)
            if trial.recording { Text("Recorder").frame(height: 44) }
            if trial.keyboard && !typing { Text("Keyboard inset").frame(height: 185) }
        }
        .navigationTitle("Chat Trial")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { trial.metrics.start() }
        .onDisappear { trial.cancel(); trial.metrics.report(); trial.metrics.stop() }
        .onChange(of: phase) { _, next in
            if next == .active { trial.metrics.begin("resume"); trial.metrics.start() }
            else { trial.metrics.stop() }
        }
    }
}

@MainActor final class ChatTrialModel: ObservableObject {
    let metrics = ChatTrialMetrics()
    var rows = ChatTrialRow.history
    var target: Int?
    var changedID: Int?
    var following: Bool { metrics.following }
    var next: Int { (rows.last?.id ?? -1) + 1 }
    private var sequence: Task<Void, Never>?
    @Published var revision = 0
    @Published var recording = false
    @Published var keyboard = false
    @Published var growing = false
    @Published var larger = false

    private func refresh(_ name: String?, target: Int? = nil, changed: Int? = nil) {
        if let name { metrics.begin(name) }
        metrics.last = next - 1
        self.target = target
        changedID = changed
        revision += 1
    }

    func beginReading() {
        metrics.begin("scroll")
        metrics.following = false
        metrics.moving = true
        metrics.reader = nil
        target = nil
    }

    func finishReading(atEnd: Bool) {
        metrics.moving = false
        metrics.following = atEnd
        if !atEnd { metrics.markReader() }
    }

    func go(_ id: Int?) {
        metrics.following = id == nil
        metrics.reader = nil
        if let id { metrics.markReader(id: id) }
        refresh(id == nil ? "latest" : "task", target: id)
    }

    private func append(_ row: ChatTrialRow, _ name: String, mine: Bool = false) {
        if mine {
            metrics.following = true
            metrics.reader = nil
            keyboard = false
            recording = false
        }
        let long = following && row.lines == 120
        if long {
            metrics.following = false
            metrics.markReader(id: row.id)
        }
        rows.append(row)
        refresh(name, target: long ? row.id : nil)
    }

    func sendVoice() { append(.voice(next), "voice", mine: true) }
    func sendText() { append(ChatTrialRow(next, lines: 1), "text", mine: true) }
    func reply() { append(ChatTrialRow(next, lines: 1), "short") }

    func prepend() {
        let start = rows[0].id
        rows.insert(contentsOf: ((start - 100)..<start).map { ChatTrialRow($0) }, at: 0)
        refresh("prepend")
    }

    func reflow() {
        let i = rows.count - 10
        let row = rows[i]
        rows[i] = ChatTrialRow(row.id, lines: row.lines == 120 ? 2 : 120)
        refresh("reflow", changed: row.id)
    }

    func cancel() { sequence?.cancel(); sequence = nil }

    /// Follows the end through every step. The ordinary commands below
    /// instead leave a long reply open at its beginning until the reader moves.
    func replay() {
        cancel()
        sequence = Task {
            do {
                for row in [ChatTrialRow(4997, lines: 120), ChatTrialRow(4997)] {
                    guard next == 5000, rows.first?.id == 0 else { return }
                    rows[4997] = row
                    refresh(row.lines == 120 ? "late-grow" : "late-shrink", changed: row.id)
                    try await Task.sleep(for: .milliseconds(500))
                }
                for row in [ChatTrialRow(5000, lines: 1), ChatTrialRow(5001, lines: 120), ChatTrialRow(5002, lines: 1)] {
                    guard next == row.id else { return }
                    rows.append(row)
                    refresh("follow-\(row.id)")
                    try await Task.sleep(for: .milliseconds(500))
                }
                for batch in 1...30 {
                    guard next == (batch == 1 ? 5003 : 5004), rows.first?.id == 0 else { return }
                    let row = ChatTrialRow(5003, lines: batch * 4)
                    if batch == 1 { rows.append(row) } else { rows[5003] = row }
                    refresh("stream-\(batch)", changed: row.id)
                    try await Task.sleep(for: .milliseconds(80))
                }
                reply()
                try await Task.sleep(for: .milliseconds(500))
                metrics.begin("keyboard")
                keyboard = true
                recording = true
                try await Task.sleep(for: .milliseconds(500))
                sendVoice()
            } catch {}
        }
    }

    func run(stream: Bool) {
        cancel()
        sequence = Task {
            reply()
            do {
                try await Task.sleep(for: .seconds(1))
                let id = next
                append(ChatTrialRow(id, lines: stream ? 4 : 120), stream ? "stream" : "whole")
                if stream {
                    for lines in stride(from: 8, through: 120, by: 4) {
                        try await Task.sleep(for: .milliseconds(80))
                        guard rows.last?.id == id else { return }
                        let pinTop = following && metrics.latestHeight > metrics.viewport.height - 16
                        if pinTop {
                            metrics.following = false
                            metrics.markReader(id: id)
                        }
                        rows[rows.count - 1] = ChatTrialRow(id, lines: lines)
                        refresh(nil, target: pinTop ? id : nil, changed: id)
                    }
                }
                try await Task.sleep(for: .seconds(1))
                reply()
            } catch {}
        }
    }
}

private final class ChatTrialLayout: UICollectionViewLayout {
    var geometry = ChatTrialGeometry()
    override var collectionViewContentSize: CGSize {
        CGSize(width: collectionView?.bounds.width ?? 0, height: geometry.height)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        geometry.items(in: rect).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard path.item + 1 < geometry.starts.count else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
        attributes.frame = geometry.frame(path.item, width: collectionViewContentSize.width)
        return attributes
    }
}

struct ChatTrialList: UIViewRepresentable {
    @ObservedObject var trial: ChatTrialModel
    @Environment(\.dynamicTypeSize) private var size

    func makeUIView(context: Context) -> ChatTrialListView { ChatTrialListView(trial: trial) }
    func updateUIView(_ view: ChatTrialListView, context: Context) { view.update(size: size) }
}

final class ChatTrialListView: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    private let trial: ChatTrialModel
    private let layout = ChatTrialLayout()
    private let list: UICollectionView
    private var rows: [ChatTrialRow] = []
    private var measured = [Int: CGFloat]()
    private var textSize = DynamicTypeSize.large
    private var revision = -1
    private var changing = false
    private var metrics: ChatTrialMetrics { trial.metrics }
    private let sizing = UICollectionViewCell(frame: .zero)

    init(trial: ChatTrialModel) {
        self.trial = trial
        list = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        addSubview(list)
        addSubview(sizing)
        sizing.isHidden = true
        list.contentInsetAdjustmentBehavior = .never
        list.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "bubble")
        list.dataSource = self
        list.delegate = self
        list.backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError() }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = list.dequeueReusableCell(withReuseIdentifier: "bubble", for: path)
        cell.contentConfiguration = UIHostingConfiguration {
            ChatTrialMeasuredBubble(row: rows[path.item], metrics: metrics).dynamicTypeSize(textSize)
        }.margins(.all, 0)
        return cell
    }

    func update(size: DynamicTypeSize) {
        if size != textSize {
            textSize = size
            measured.removeAll()
            revision = -1
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if list.bounds.size != bounds.size || revision != trial.revision { arrange() }
    }

    // Preserve the first intersecting row's local offset while reading. At the end,
    // keep the last row's bottom fixed instead. Measure only around the destination.
    private func arrange() {
        guard !changing, bounds.width > 0, bounds.height > 0 else { return }
        changing = true
        let started = CACurrentMediaTime()
        defer {
            changing = false
            metrics.layoutMS += (CACurrentMediaTime() - started) * 1000
        }
        let old = layout.geometry.items(in: list.bounds).first
        let previous = old.map { rows[$0].id }
        var top = old.map { layout.geometry.starts[$0] - list.bounds.minY } ?? 0
        let reload = revision != trial.revision
        let resize = list.bounds.size != bounds.size
        if list.bounds.width != bounds.width { measured.removeAll() }
        if reload {
            if let last = rows.last, let updated = trial.rows.last, last.id == updated.id && last != updated {
                measured[last.id] = nil
            }
            if let changed = trial.changedID { measured[changed] = nil }
            rows = trial.rows
            revision = trial.revision
        }
        list.frame = bounds
        let target = reload ? trial.target : nil
        let anchor = target ?? (trial.following ? nil : previous)
        if target != nil { top = 8 }
        // IDs are contiguous across prepends, appends and in-place streaming.
        let index = anchor.flatMap { id -> Int? in
            let i = id - (rows.first?.id ?? 0)
            return rows.indices.contains(i) ? i : nil
        }
        if reload || resize { layout.geometry.build(rows, viewport: bounds.height, measured: measured) }
        var updated = reload || resize
        var origin: CGFloat
        repeat {
            origin = layout.geometry.offset(row: index, rowTop: top, viewport: bounds.height)
            let window = CGRect(x: 0, y: origin - 120, width: bounds.width, height: bounds.height + 240)
            var found = false
            for i in layout.geometry.items(in: window) where measured[rows[i].id] == nil {
                let row = rows[i]
                sizing.contentConfiguration = UIHostingConfiguration {
                    ChatTrialBubble(row: row).dynamicTypeSize(textSize)
                }.margins(.all, 0)
                let size = sizing.contentView.systemLayoutSizeFitting(CGSize(width: bounds.width, height: 0),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
                measured[row.id] = max(1, ceil(size.height))
                found = true
            }
            if !found { break }
            updated = true
            layout.geometry.build(rows, viewport: bounds.height, measured: measured)
        } while true
        guard updated else { return }
        if reload { list.reloadData() }
        layout.invalidateLayout()
        list.contentSize = layout.collectionViewContentSize
        list.contentOffset = CGPoint(x: 0, y: origin)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { trial.beginReading() }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if !changing && (list.isDragging || list.isDecelerating || list.isTracking) { arrange() }
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { finish() }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finish() }
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool { trial.beginReading(); return true }
    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { arrange(); finish() }
    private func finish() {
        trial.finishReading(atEnd: list.contentSize.height - list.bounds.maxY <= 8)
    }
}

/// Coordinates from the first row down. Offscreen estimates above the anchor
/// contribute the same amount to its position and to the viewport's origin.
struct ChatTrialGeometry {
    private(set) var starts = [CGFloat]()
    private(set) var height: CGFloat = 0

    mutating func build(_ rows: [ChatTrialRow], viewport: CGFloat, measured: [Int: CGFloat]) {
        starts.removeAll(keepingCapacity: true)
        var y: CGFloat = 8
        for row in rows {
            starts.append(y)
            y += (measured[row.id] ?? Self.estimate(row)) + 6
        }
        starts.append(y)
        height = max(viewport, y + 2)
        if height > y + 2 {
            for i in starts.indices { starts[i] += height - y - 2 }
        }
    }

    private static func estimate(_ row: ChatTrialRow) -> CGFloat {
        switch row.kind {
        case .text: CGFloat(row.lines) * 21 + 20
        case .picture: 240
        case .voice: 64
        case .table: 250
        }
    }

    func frame(_ index: Int, width: CGFloat) -> CGRect {
        CGRect(x: 0, y: starts[index], width: width, height: starts[index + 1] - starts[index] - 6)
    }

    func items(in rect: CGRect) -> Range<Int> {
        var low = 0, high = max(starts.count - 1, 0)
        while low < high {
            let mid = (low + high) / 2
            if starts[mid + 1] - 6 <= rect.minY { low = mid + 1 } else { high = mid }
        }
        var end = low
        while end + 1 < starts.count && starts[end] < rect.maxY { end += 1 }
        return low..<end
    }

    func offset(row index: Int?, rowTop: CGFloat, viewport: CGFloat) -> CGFloat {
        let end = max(0, height - viewport)
        guard let index else { return end }
        return min(end, max(0, starts[index] - rowTop))
    }
}

struct ChatTrialRow: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case text, picture, table, voice }

    let id: Int
    let kind: Kind
    let lines: Int

    static var history: [ChatTrialRow] { (0..<5000).map { ChatTrialRow($0) } }

    init(_ id: Int) {
        self.id = id
        switch (id % 20 + 20) % 20 {
        case 0: kind = .text; lines = 120
        case 1: kind = .picture; lines = 0
        case 2: kind = .table; lines = 0
        case 3: kind = .voice; lines = 0
        case 4: kind = .text; lines = 12
        default: kind = .text; lines = 1 + (id % 3 + 3) % 3
        }
    }

    init(_ id: Int, lines: Int) {
        self.id = id
        kind = .text
        self.lines = lines
    }

    static func voice(_ id: Int) -> Self { Self(voice: id) }

    private init(voice id: Int) {
        self.id = id
        kind = .voice
        lines = 0
    }
}

/// The caller provides row spacing and end padding.
struct ChatTrialBubble: View {
    let row: ChatTrialRow

    var body: some View {
        content
            .background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: .infinity, alignment: row.id.isMultiple(of: 2) ? .leading : .trailing)
            .padding(.horizontal, 12)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        switch row.kind {
        case .text:
            Text(verbatim: (1...row.lines).map { "Message \(row.id) · \($0)" }.joined(separator: "\n"))
                .font(.body).padding(10)
        case .picture:
            Image(decorative: Self.landscape, scale: 2)
                .resizable().aspectRatio(4.0 / 3, contentMode: .fit)
                .frame(maxWidth: 320)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .accessibilityLabel("Picture \(row.id)")
        case .table:
            Grid(horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow { Text("#\(row.id)"); Text("Count"); Text("Total") }.bold()
                ForEach(1...8, id: \.self) { i in
                    GridRow { Text("Row \(i)"); Text("\(i * 3)"); Text("\(i * 4)") }
                }
            }
            .font(.body).padding(10)
        case .voice:
            HStack {
                Image(systemName: "play.circle.fill").font(.title)
                Image(systemName: "waveform")
                Text("#\(row.id) · 0:12")
            }
            .font(.body).padding(.horizontal, 12).frame(height: 64)
        }
    }

    // A single local raster so all hosts have the same pixels, without assets or downloads.
    private static let landscape: CGImage = {
        let context = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.33, green: 0.63, blue: 0.92, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        context.setFillColor(red: 1, green: 0.87, blue: 0.55, alpha: 1)
        context.fillEllipse(in: CGRect(x: 382, y: 242, width: 148, height: 148))
        for i in 0..<3 {
            context.setFillColor(red: 0.1, green: 0.49 - CGFloat(i) * 0.09, blue: 0.54, alpha: 1)
            context.fillEllipse(in: CGRect(x: CGFloat(i * 230 - 150), y: -250, width: 560, height: CGFloat(530 - i * 55)))
        }
        return context.makeImage()!
    }()
}

struct ChatTrialMeasuredBubble: View {
    let row: ChatTrialRow
    let metrics: ChatTrialMetrics

    var body: some View {
        ChatTrialBubble(row: row)
            .textSelection(.enabled)
            .contextMenu { Button("Print row number") { print("Selected", row.id) } }
            .background {
                ChatTrialProbe(metrics: metrics, id: row.id)
            }
    }
}

// Use window coordinates even for a flipped row. A reused cell does not leave
// a cached frame behind, and a row taller than the viewport still counts.
private struct ChatTrialProbe: UIViewRepresentable {
    let metrics: ChatTrialMetrics
    let id: Int
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        metrics.probes.add(view)
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) { uiView.tag = id }
}

@MainActor final class ChatTrialMetrics {
    fileprivate let probes = NSHashTable<UIView>.weakObjects()
    var viewport = CGRect.zero
    var layoutMS = 0.0
    var latestHeight: CGFloat { visible()[last]?.height ?? 0 }
    var following = true
    var moving = false
    var last = 4999
    var reader: (id: Int, offset: CGFloat)?
    var title = "open"
    private var unsettled = false
    private var displayLink: CADisplayLink?
    private var previous = 0.0
    private var started = CACurrentMediaTime()
    private var peakGap: CGFloat = 0
    private var gap: CGFloat?
    private var drift: CGFloat = 0
    private var firstMS: Double?
    private var blanks = 0, frames = 0, late = 0
    private var worst = 0.0
    private let initialMemory = ChatTrialMetrics.footprint()
    private var peakMemory = 0
    private var settledPrinted = false

    func start() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() { displayLink?.invalidate(); displayLink = nil; previous = 0 }

    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    private func visible() -> [Int: CGRect] {
        var rows = [Int: CGRect]()
        // The list keeps recycled cells in its window, hidden, where they last were.
        for probe in probes.allObjects where probe.window != nil && !hidden(probe) {
            let rect = probe.convert(probe.bounds, to: nil).standardized
            if rect.intersects(viewport), rect.height > 0 { rows[probe.tag] = rect }
        }
        return rows
    }

    private func hidden(_ view: UIView) -> Bool {
        sequence(first: view, next: \.superview).contains { $0.isHidden }
    }

    func markReader(id: Int? = nil) {
        // The row is only there once the list has been laid out again.
        unsettled = id != nil
        if let id { reader = (id, 8); return }
        reader = visible().min { $0.value.minY < $1.value.minY }.map { ($0.key, $0.value.minY - viewport.minY) }
    }

    func begin(_ name: String) {
        if frames > 0 { report() }
        title = name
        started = CACurrentMediaTime()
        peakGap = 0; gap = nil; drift = 0; firstMS = nil
        blanks = 0; frames = 0; late = 0; worst = 0; layoutMS = 0
        peakMemory = Self.footprint()
        settledPrinted = false
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard !viewport.isEmpty else { return }
        let interval = link.timestamp - previous
        if previous > 0 {
            if interval > 1.5 * (link.targetTimestamp - link.timestamp) { late += 1 }
            worst = max(worst, interval * 1000)
        }
        previous = link.timestamp
        frames += 1
        let rows = visible()
        if rows.isEmpty { blanks += 1 }
        gap = rows[last].map { viewport.maxY - $0.maxY - 8 }
        if let gap {
            if firstMS == nil { firstMS = (CACurrentMediaTime() - started) * 1000 }
            if following && !moving { peakGap = max(peakGap, gap) }
        }
        if unsettled { unsettled = false } else if let reader, !following && !moving {
            let offset = rows[reader.id].map { $0.minY - viewport.minY } ?? CGFloat.infinity
            drift = max(drift, abs(offset - reader.offset))
        }
        if frames % 15 == 1 { peakMemory = max(peakMemory, Self.footprint()) }
        if !settledPrinted && CACurrentMediaTime() - started > 0.75 {
            settledPrinted = true
            report()
        }
    }

    var summary: String {
        let bottom = gap.map { String(format: "%.1f", Double($0)) } ?? "–"
        return "\(title)  \(moving ? "drag" : following ? "follow" : "read")  gap \(bottom)  peak \(Int(peakGap))  blank \(blanks)\n"
            + "drift \(drift.isFinite ? String(Int(drift)) : "lost")  late \(late)/\(frames)  worst \(Int(worst))ms  \(peakMemory)MiB"
    }

    func report() {
        let rows = visible().sorted { $0.key < $1.key }.map {
            "\($0.key)@\(Int($0.value.minY - viewport.minY))..\(Int($0.value.maxY - viewport.minY))"
        }.joined(separator: ",")
        print("trial951", summary.replacingOccurrences(of: "\n", with: " "),
              "firstLatestMS", firstMS.map { Int($0) } ?? -1, "startMiB", initialMemory, "layoutMS", layoutMS,
              "viewport", viewport, "target", reader?.id ?? last, "rows", rows)
    }
}
#endif
