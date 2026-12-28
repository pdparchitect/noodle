// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ContainerizationExtras
import Containerization
import Foundation

/// What a computer's processes print, kept to its last 256 KB.
public final class ComputerOutput: Writer, @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    public init() {}
    public func write(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        buffer.append(data)
        if buffer.count > 262_144 { buffer.removeFirst(buffer.count - 262_144) }
    }
    public func close() throws {}
    public func text() -> String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: buffer, as: UTF8.self)
    }
}
