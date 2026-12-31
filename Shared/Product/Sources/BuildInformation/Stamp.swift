// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// Ordinary builds need only this source. Packaging supplies ReleaseStamp.swift.
#if !NOODLE_RELEASE_STAMP
enum Stamp {
    static let build = "development"
    static let noodle = build
    static let server = build
    static let terminal = build
    static let computer = build
    static let browser = build
}
#endif
