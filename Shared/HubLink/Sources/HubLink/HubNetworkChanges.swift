// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(Network)
import Network
import Synchronization
#endif

/// How long to wait before connecting to a Hub again: twice as long after each failure, from a
/// second up to half a minute, each wait cut by a random part so devices that lost the Hub together
/// do not all come back at once.
public struct HubBackoff: Sendable {
    static let first: Duration = .seconds(1)
    private let longest: Duration
    /// The part of each wait that is kept, from half of it to all of it.
    private let jitter: @Sendable () -> Double
    private var failures = 0

    public init(longest: Duration = .seconds(30), jitter: @escaping @Sendable () -> Double = { .random(in: 0.5...1) }) {
        self.longest = longest
        self.jitter = jitter
    }

    public mutating func next() -> Duration {
        let full = min(longest, Self.first * (1 << min(failures, 16)))
        failures += 1
        return full * jitter()
    }

    public mutating func reset() { failures = 0 }
}

/// A name alone misses a new lease on the same interface. Compare stable facts, not the
/// enumeration order or changing traffic counters. Addresses stay on this device.
struct HubNetworkChanges: Equatable, Sendable {
    let addresses: Set<String>
    let routes: Set<String>

    init(interfaces: [LinkInterfaceAddress] = LinkInterfaceAddress.system(), routes: [String]) {
        addresses = Set(interfaces.filter { !$0.isLoopback }.map { "\($0.interface)/\($0.address)" })
        self.routes = Set(routes)
    }

    static func live() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            #if canImport(Network)
            let monitor = NWPathMonitor()
            let previous = Mutex<HubNetworkChanges?>(nil)
            monitor.pathUpdateHandler = { path in
                let routes = path.gateways.map { String(describing: $0) }
                    + [path.availableInterfaces.first?.name ?? "", "\(path.status)", "\(path.supportsIPv4)/\(path.supportsIPv6)/\(path.supportsDNS)"]
                let next = HubNetworkChanges(routes: routes)
                let changed = previous.withLock { last in
                    defer { last = next }
                    return last != nil && last != next
                }
                if changed && path.status == .satisfied { continuation.yield() }
            }
            monitor.start(queue: DispatchQueue(label: "HubLink.path"))
            continuation.onTermination = { _ in monitor.cancel() }
            #elseif os(Linux)
            // The terminal has no application lifecycle or window messages. One watcher for all
            // its Hubs also sees a resume after a suspended interval.
            let task = Task.detached {
                var previous = linuxPath()
                while !Task.isCancelled {
                    let start = ContinuousClock.now
                    do { try await Task.sleep(for: .seconds(1)) } catch { break }
                    let next = linuxPath()
                    if next != previous || ContinuousClock.now - start > .seconds(3) { continuation.yield() }
                    previous = next
                }
            }
            continuation.onTermination = { _ in task.cancel() }
            #else
            // Windows delivers changes through the host's network and power notifications.
            continuation.finish()
            #endif
        }
    }

    #if os(Linux)
    private static func linuxPath() -> Self {
        var routes: [String] = []
        for (file, fields) in [("route", [0, 1, 2, 3, 6, 7]), ("ipv6_route", [0, 1, 2, 3, 4, 5, 8, 9])] {
            guard let table = try? String(contentsOfFile: "/proc/net/" + file, encoding: .utf8) else { continue }
            for row in table.split(separator: "\n") {
                let columns = row.split(whereSeparator: { $0.isWhitespace })
                guard columns.count > fields.last! else { continue }
                routes.append(fields.map { columns[$0] }.joined(separator: "/"))
            }
        }
        return Self(routes: routes)
    }
    #endif
}
