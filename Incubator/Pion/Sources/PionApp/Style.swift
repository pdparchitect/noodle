// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import AppKit
import NoodleCore
import NoodleRuntimeSettings
import PionCore
import SwiftUI

// Pion is monochrome: black and white with the system's shading. Its blue, from its artwork, is in its icon and is the
// accent its controls take unless the person picked another in System Settings. Other colour is kept for what needs
// attention, including High and Critical ratings in the bars.

extension Investigation.Status {
    var color: Color { .secondary }

    var symbol: String {
        switch self {
        case .open: "circle"
        case .triaging: "circle.lefthalf.filled"
        case .contained: "shield.lefthalf.filled"
        case .closed: "checkmark.circle"
        }
    }
}

extension Investigation.Severity {
    var color: Color { self == .critical ? .red : .primary }
}

extension Investigation {
    /// The secondary colour until the lead assesses it.
    var severityColor: Color { severity?.color ?? .secondary }
}

/// A severity as a small bar of up to four steps, readable at a glance in a list; all empty while unassessed.
struct SeverityGlyph: View {
    let severity: Investigation.Severity?
    var closed = false
    var measure = "severity"

    var barColor: Color {
        if closed { return .secondary.opacity(0.6) }
        switch severity {
        case .critical: return .red
        case .high: return .orange
        case .medium, .low: return .primary.opacity(0.75)
        case nil: return .secondary
        }
    }

    var label: String { severity.map { "\($0.title) \(measure)" } ?? "Severity unassessed" }

    var body: some View {
        let level = severity.map { Investigation.Severity.allCases.firstIndex(of: $0)! + 1 } ?? 0
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(1...4, id: \.self) { step in
                RoundedRectangle(cornerRadius: 1)
                    .fill(step <= level ? barColor : Color.primary.opacity(0.12))
                    .frame(width: 3, height: CGFloat(4 + step * 2))
            }
        }
        .frame(width: 18, height: 12, alignment: .bottomLeading)
        .contentShape(Rectangle())
        .help(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

/// Assets and Threats share the counts. Give the optional recommendation the space left after the labels fit.
struct SummaryBar<Trailing: View>: View {
    private let counts: [(title: String, value: Int)]
    private let trailing: Trailing

    init(counts: [(String, Int)], @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.counts = counts
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(counts.indices, id: \.self) { index in
                if index > 0 { Divider().frame(height: 36) }
                summaryStat(counts[index].title, counts[index].value.formatted())
            }
            trailing.layoutPriority(1)
        }
        .padding(.vertical, 12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .padding([.horizontal, .top], 20)
        .padding(.bottom, 12)
    }
}

func summaryStat(_ title: String, _ value: String, wide: Bool = false) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(wide ? 1 : 0.6).truncationMode(.middle)
    }
    .frame(minWidth: wide ? 0 : 120, maxWidth: wide ? nil : .infinity, alignment: .leading)
    .padding(.horizontal, 16)
}

/// Where the Threats flow draws everything: entry points as cards down the left, targets down the right, the assets
/// between as bars in their columns, and each band as a ribbon from one to the next. Bands thin to fit the window and,
/// past the thinnest, the flow grows taller and scrolls.
struct ThreatFlowLayout {
    static let margin: CGFloat = 20
    static let cardSize = CGSize(width: 150, height: 40)
    /// The least room from one column to the next, before the flow scrolls sideways.
    static let narrowestColumn: CGFloat = 90
    static let barWidth: CGFloat = 12
    /// The corners of cards and bars. Each reaches past the bands meeting it by more than its corner, above and below.
    static let cardCorner: CGFloat = 8
    static let barCorner: CGFloat = 3
    /// How far a bar reaches past its bands.
    static let inset: CGFloat = 5
    /// Room above a bar for its name and what it carries.
    static let label: CGFloat = 30
    static let gap: CGFloat = 14
    /// The thickest and thinnest a threat's share of a band can be.
    static let thickest: CGFloat = 14
    static let thinnest: CGFloat = 3

    let size: CGSize
    /// As wide as a bar's name can be without running into the next column's.
    let labelWidth: CGFloat
    /// How thick one threat makes a band.
    let unit: CGFloat
    /// Each asset's card or bar.
    let frames: [String: CGRect]
    /// Each band's ribbon, where it leaves its start and reaches its end, and the middle of its run, for a label.
    let ribbons: [String: Path]
    let spans: [String: (from: ClosedRange<CGFloat>, to: ClosedRange<CGFloat>)]
    let middles: [String: CGPoint]

    /// Entry points and targets are cards; whatever lies between is a bar.
    static func isCard(column: Int, of count: Int) -> Bool { column == 0 || column == count - 1 }

    init(_ flow: ThreatModel.Flow, viewport: CGSize) {
        let columns = flow.columns, count = columns.count
        let card = Self.cardSize
        func height(_ node: ThreatModel.Node, _ column: Int, _ unit: CGFloat) -> CGFloat {
            let band = CGFloat(flow.load(node.id)) * unit
            return Self.isCard(column: column, of: count) ? max(card.height, band + 2 * (Self.cardCorner + 2)) : band + 2 * Self.inset
        }
        func extra(_ column: Int) -> CGFloat { Self.isCard(column: column, of: count) ? Self.gap : Self.label + Self.gap }
        func needed(_ unit: CGFloat) -> CGFloat {
            columns.enumerated().map { column, nodes in
                nodes.reduce(Self.gap) { $0 + height($1, column, unit) + extra(column) }
            }.max() ?? 0
        }
        let room = viewport.height - 2 * Self.margin
        var unit = Self.thickest
        while unit > Self.thinnest, needed(unit) > room { unit -= 0.5 }
        self.unit = unit
        size = CGSize(width: max(viewport.width, 2 * Self.margin + 2 * card.width + CGFloat(max(count - 1, 0)) * Self.narrowestColumn),
                      height: max(viewport.height, needed(unit) + 2 * Self.margin))
        labelWidth = min(160, (size.width - 2 * Self.margin - 2 * card.width) / CGFloat(max(count - 1, 1)) - 8)

        var frames: [String: CGRect] = [:]
        let left = Self.margin + card.width, right = size.width - Self.margin - card.width
        for (column, nodes) in columns.enumerated() {
            let x: CGFloat = column == 0 ? Self.margin
                : column == count - 1 ? right
                : left + (right - left) * CGFloat(column) / CGFloat(count - 1) - Self.barWidth / 2
            let total = nodes.reduce(0) { $0 + height($1, column, unit) + extra(column) }
            let spare = (size.height - 2 * Self.margin - total) / CGFloat(nodes.count + 1)
            var y = Self.margin + spare
            for node in nodes {
                if !Self.isCard(column: column, of: count) { y += Self.label }
                let h = height(node, column, unit)
                frames[node.id] = CGRect(x: x, y: y, width: Self.isCard(column: column, of: count) ? card.width : Self.barWidth, height: h)
                y += h + Self.gap + spare
            }
        }

        // Each asset's bands sit together in the middle of its card or bar, those leaving in the order they go,
        // those arriving in the order they come from.
        var leaving: [String: CGFloat] = [:], arriving: [String: CGFloat] = [:]
        for (id, frame) in frames {
            let top = frame.midY - CGFloat(flow.load(id)) * unit / 2
            leaving[id] = top + (CGFloat(flow.load(id)) - CGFloat(flow.outgoing(id).reduce(0) { $0 + $1.threats.count })) * unit / 2
            arriving[id] = top + (CGFloat(flow.load(id)) - CGFloat(flow.incoming(id).reduce(0) { $0 + $1.threats.count })) * unit / 2
        }
        var ribbons: [String: Path] = [:], spans: [String: (from: ClosedRange<CGFloat>, to: ClosedRange<CGFloat>)] = [:]
        var middles: [String: CGPoint] = [:]
        for id in frames.keys.sorted() {
            for band in flow.outgoing(id) {
                guard let start = frames[band.connection.from], let end = frames[band.connection.to],
                      let y0 = leaving[band.connection.from] else { continue }
                let thickness = CGFloat(band.threats.count) * unit
                leaving[band.connection.from] = y0 + thickness
                let y1 = arriving[band.connection.to]!
                arriving[band.connection.to] = y1 + thickness
                let x0 = start.maxX, x1 = end.minX, mid = (x0 + x1) / 2
                var path = Path()
                path.move(to: CGPoint(x: x0, y: y0))
                path.addCurve(to: CGPoint(x: x1, y: y1), control1: CGPoint(x: mid, y: y0), control2: CGPoint(x: mid, y: y1))
                path.addLine(to: CGPoint(x: x1, y: y1 + thickness))
                path.addCurve(to: CGPoint(x: x0, y: y0 + thickness), control1: CGPoint(x: mid, y: y1 + thickness),
                              control2: CGPoint(x: mid, y: y0 + thickness))
                path.closeSubpath()
                ribbons[band.id] = path
                spans[band.id] = (y0...y0 + thickness, y1...y1 + thickness)
                middles[band.id] = CGPoint(x: mid, y: (y0 + y1 + thickness) / 2)
            }
        }
        self.frames = frames
        self.ribbons = ribbons
        self.spans = spans
        self.middles = middles
    }
}

/// A small capsule label.
struct Tag: View {
    let text: String
    let color: Color
    var symbol: String?

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .foregroundStyle(color == .secondary ? Color.secondary : color)
        .background(color == .secondary ? Color.primary.opacity(0.07) : color.opacity(0.14), in: .capsule)
        .fixedSize()
    }
}

/// The strongest button in a view, black on white or white on black with the system's appearance.
struct ProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .foregroundStyle(Color(nsColor: .windowBackgroundColor))
            .background(Color.primary.opacity(!isEnabled ? 0.3 : configuration.isPressed ? 0.7 : 1), in: .capsule)
    }
}

extension Date {
    /// 15:12 today, Tue 15:12 within a week, or 4 Nov 15:12, always on the 24-hour clock as incident timelines are kept.
    var pionShort: String {
        let now = Date()
        let formatter = Calendar.current.isDate(self, inSameDayAs: now) ? Self.time
            : abs(timeIntervalSince(now)) < 6 * 86_400 ? Self.weekdayTime : Self.dayTime
        return formatter.string(from: self)
    }

    /// 15:12, the time alone on the 24-hour clock.
    var pionTime: String { Self.time.string(from: self) }

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        // HH in the template asks for the 24-hour clock whatever the locale prefers.
        formatter.dateFormat = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: .current)
        return formatter
    }

    private static let time = formatter("HHmm")
    private static let weekdayTime = formatter("EEEHHmm")
    private static let dayTime = formatter("dMMMHHmm")
}

/// Puts plain text on the pasteboard, as every Copy in Pion's menus does.
@MainActor func copyText(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
