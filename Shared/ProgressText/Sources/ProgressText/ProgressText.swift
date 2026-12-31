// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// For live labels using tabular digits. Reserve six columns for 999.99 and three for the unit.
/// Figure spaces keep the padding together with the digits.
public enum ProgressText {
    private static func padded(_ text: String, to width: Int) -> String {
        String(repeating: "\u{2007}", count: max(0, width - text.count)) + text
    }

    public static func items(_ total: Int, completed: Int? = nil) -> String {
        let label = total == 1 ? "1 item" : "\(total) items"
        guard let completed else { return label }
        return padded(String(completed), to: String(total).count) + " of " + label
    }

    public static func amount(_ bytes: Int64, locale: Locale = .current) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        var value = Double(max(0, bytes))
        var unit = 0
        while value >= 1000 {
            value /= 1000
            unit += 1
        }
        // Promote a rounded 1000 before it can overflow the field.
        let digits = [0, 0, 1, 2, 2, 2, 2]
        let scale = [1.0, 10, 100][digits[unit]]
        if (value * scale).rounded() >= 1000 * scale {
            value = 1
            unit += 1
        }
        let number = value.formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(digits[unit])))
        return padded(number + " " + units[unit], to: 9)
    }

    public static func transfer(_ done: Int64, of total: Int64) -> String {
        amount(done) + " of " + amount(total).trimmingCharacters(in: .whitespaces)
    }
}
