// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Whether a link's host can be a site on the open web, read from the way it is written. A link in a message is opened on
/// its own for its preview, so one that names this device or the network it is on must never pass. Nothing is looked up: a
/// public name whose owner points it at a private address still passes.
public enum PublicHost {
    /// `allowingNetworkNames` lets through a name only the network may know, such as grafana or tools.corp, for an address
    /// a person chose. This device, .local names and private addresses never pass.
    public static func isPublic(_ host: String, allowingNetworkNames: Bool = false) -> Bool {
        var name = host.lowercased()
        // The dot that may end a full name changes nothing about where it leads.
        if name.hasSuffix(".") { name.removeLast() }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard let last = labels.last, !labels.contains(""), !name.contains(":"), last != "localhost", last != "local" else { return false }
        // No name ends in a part that starts with a digit, so this is an IPv4 address. Systems also read 127.1, 0x7f.0.0.1
        // and 2130706433 as one, which nobody writes for a site: only four plain numbers pass.
        if last.first?.isNumber == true {
            let octets = labels.compactMap { label in UInt8(label).flatMap { String($0) == label ? $0 : nil } }
            return labels.count == 4 && octets.count == 4 && isPublic(octets)
        }
        return allowingNetworkNames || (labels.count > 1 && !networkNames.contains(String(last)) && !name.hasSuffix(".home.arpa"))
    }

    /// Endings that home and company networks use and the public internet does not.
    private static let networkNames: Set<String> = ["internal", "lan", "home", "corp"]

    private static func isPublic(_ octets: [UInt8]) -> Bool {
        switch (octets[0], octets[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 0), (192, 168), (100, 64...127), (172, 16...31), (198, 18...19), (224...255, _): false
        default: true
        }
    }
}
