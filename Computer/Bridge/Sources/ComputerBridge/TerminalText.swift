// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A terminal's output as people read it.
public enum TerminalText {
    /// Output without colour and cursor codes. A control sequence's parameters are any of 0–9 : ; < = > ?, as in
    /// ESC[>4;2m, ESC[<u and ESC[38:2:255:0:0m, then its intermediates and final byte.
    public static func plainText(_ output: Data) -> String {
        let text = String(decoding: output, as: UTF8.self)
        return text.replacingOccurrences(of: "\u{1b}\\[[0-?]*[ -/]*[@-~]|\u{1b}\\][^\u{07}\u{1b}]*(\u{07}|\u{1b}\\\\)|\u{1b}[()][0-9A-Za-z]|\u{1b}[=>]",
                                         with: "", options: .regularExpression)
    }
}
