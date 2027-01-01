// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire

/// A bounded history on this device, in memory only. One handshake row per address in a
/// race (including the transport's retries), and one row per request awaiting a reply.
public final class HubRouteHistory: @unchecked Sendable {
    public enum Network: String, Sendable { case wifi, cellular, wired, other, unknown }
    public enum Stage: String, Sendable { case handshake, reply }
    public enum Result: String, Sendable {
        case waiting, connected, unanswered, refused, cancelled, answered, interrupted
    }

    public struct Attempt: Identifiable, Sendable {
        public let id: UUID
        public let started: Date
        public let network: Network
        /// For the local screen only. Use report() to share.
        public let endpoint: LinkEndpoint
        public let stage: Stage
        public fileprivate(set) var result: Result = .waiting
        public fileprivate(set) var elapsed: Duration?
    }

    @TaskLocal static var current: HubRouteHistory?
    private let lock = NSLock()
    private var rows: [Attempt] = []
    private var network: Network = .unknown

    public var attempts: [Attempt] { lock.withLock { rows } }

    /// Only values generated here. Never interpolate a host, port, error, name or request.
    public func report() -> String {
        var labels: [LinkEndpoint: Int] = [:]
        return attempts.map { row in
            let number = labels[row.endpoint] ?? labels.count + 1
            labels[row.endpoint] = number
            let elapsed = row.elapsed.map { String(Int($0 / .milliseconds(1))) + " ms" } ?? "pending"
            return "\(row.started.ISO8601Format()) \(row.network.rawValue) Address \(number) \(row.stage.rawValue) \(row.result.rawValue) \(elapsed)"
        }.joined(separator: "\n")
    }

    func clear() { lock.withLock { rows.removeAll() } }

    struct Timer: Sendable {
        let history: HubRouteHistory
        let id: UUID
        let start = ContinuousClock.now

        func finish(_ result: Result) {
            history.lock.withLock {
                guard let index = history.rows.firstIndex(where: { $0.id == id && $0.result == .waiting }) else { return }
                history.rows[index].elapsed = ContinuousClock.now - start
                history.rows[index].result = result
            }
        }
    }

    func begin(_ endpoint: LinkEndpoint, _ stage: Stage) -> Timer {
        let timer = Timer(history: self, id: UUID())
        lock.withLock {
            if rows.count >= 64 { rows.removeFirst() }
            rows.append(Attempt(id: timer.id, started: Date(), network: network, endpoint: endpoint, stage: stage))
        }
        return timer
    }
}
