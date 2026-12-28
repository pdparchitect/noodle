// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// What bots may use of the machine: all of them together, or each person on a plan with all their bots.
public struct ResourceLimits: Equatable, Sendable {
    public enum Memory: Equatable, Sendable {
        case bytes(UInt64)
        /// A share of the machine's memory, in percent.
        case share(Int)

        /// How many bytes this is on a machine with `total` bytes of memory.
        public func bytes(of total: UInt64) -> UInt64 {
            switch self {
            case .bytes(let bytes): bytes
            case .share(let percent): total * UInt64(percent) / 100
            }
        }
    }

    public var memory: Memory?
    /// How many processes and threads at once.
    public var processes: Int?

    public init(memory: Memory? = nil, processes: Int? = nil) {
        self.memory = memory
        self.processes = processes
    }
}
