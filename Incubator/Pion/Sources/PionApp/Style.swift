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

/// Spread the cards across the window, growing the canvas when the cards and links no longer fit.
struct ThreatGraphLayout {
    let size: CGSize
    let nodeSize: CGSize
    let firstX: CGFloat
    let columnStep: CGFloat

    init(viewport: CGSize, columns: Int, rows: Int) {
        let count = CGFloat(max(columns, 1))
        let margin: CGFloat = 24
        let columnGap: CGFloat = 36
        let rowGap: CGFloat = 14
        let spacing = 2 * margin + (count - 1) * columnGap
        let width = max(viewport.width, count * 144 + spacing)
        nodeSize = CGSize(width: min(168, (width - spacing) / count), height: 58)
        size = CGSize(width: width,
                      height: max(viewport.height, CGFloat(rows) * (nodeSize.height + rowGap) + rowGap))
        firstX = columns > 1 ? nodeSize.width / 2 + margin : size.width / 2
        columnStep = columns > 1 ? (size.width - firstX * 2) / (count - 1) : 0
    }
}

/// A link in the Threats graph. The line and its tip are drawn separately so only the line is dashed.
struct ThreatArrow {
    let shaft: Path
    let head: Path

    init(from start: CGPoint, to end: CGPoint) {
        let run = (end.x - start.x) / 2
        let rise = (end.y - start.y) / 2
        // Tilt both handles together. Limit steep approaches so both wings clear the card.
        let tilt = run > 0 ? min(1.5 * run, max(-1.5 * run, rise / 2)) : rise
        let angle = atan2(tilt, run)
        // Stop the rounded stroke inside the arrowhead to keep its point sharp.
        let inset = min(5, hypot(run, tilt) / 2)
        var path = Path()
        path.move(to: start)
        path.addCurve(to: CGPoint(x: end.x - inset * cos(angle), y: end.y - inset * sin(angle)),
                      control1: CGPoint(x: start.x + run, y: start.y + tilt),
                      control2: CGPoint(x: end.x - run, y: end.y - tilt))

        var head = Path()
        head.move(to: end)
        head.addLine(to: CGPoint(x: end.x - 9 * cos(angle - 0.45), y: end.y - 9 * sin(angle - 0.45)))
        head.addLine(to: CGPoint(x: end.x - 9 * cos(angle + 0.45), y: end.y - 9 * sin(angle + 0.45)))
        head.closeSubpath()
        self.shaft = path
        self.head = head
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
