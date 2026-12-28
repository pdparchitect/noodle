// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Computer releases never use GitHub's repository-wide `latest` release,
/// which belongs to standard Noodle.
public enum ComputerDistribution {
    public static let documentation = URL(string: "https://github.com/pdparchitect/noodle/tree/main/Computer#build-and-run")!
    public static let feed = URL(string: "https://github.com/pdparchitect/noodle/releases/download/computer-latest/appcast.xml")!
}
