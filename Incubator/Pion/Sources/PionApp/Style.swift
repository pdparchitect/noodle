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
