// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// What noodled prints, which the journal or a log file shows as it happens.
public enum ServerOutput {
    /// Makes each line written to `stream` go out as it ends.
    public static func writeEachLine(_ stream: UnsafeMutablePointer<FILE>) {
        setvbuf(stream, nil, _IOLBF, 0)
    }
}
