// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CNComputer
import Foundation

/// The capabilities containers' networks take: CAP_NET_ADMIN for their bridge and TAP devices, and CAP_NET_RAW too
/// for the iptables that gives them NAT. ncomputerd holds them as a system service by its unit's
/// AmbientCapabilities, or in a desktop's user service from capabilities set on its program.
public enum NetworkCapabilities {
    static let admin = 12, raw = 13

    /// The capabilities a process's `/proc/PID/status` says it holds.
    static func effective(status: String) -> Set<Int> {
        guard let line = status.split(separator: "\n").first(where: { $0.hasPrefix("CapEff:") }),
              let mask = UInt64(line.dropFirst("CapEff:".count).trimmingCharacters(in: .whitespaces), radix: 16) else { return [] }
        return Set((0..<64).filter { mask & (1 << UInt64($0)) != 0 })
    }

    static func canMakeNetworks(holding held: Set<Int>) -> Bool { held.isSuperset(of: [admin, raw]) }

    /// Whether this process can give containers a network, and if so passes the capabilities on to the programs it
    /// starts, as iptables, which they would otherwise lose.
    public static func prepare() -> Bool {
        let status = (try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)) ?? ""
        guard canMakeNetworks(holding: effective(status: status)) else { return false }
        return ncomputer_raise_ambient(Int32(admin)) == 0 && ncomputer_raise_ambient(Int32(raw)) == 0
    }
}
