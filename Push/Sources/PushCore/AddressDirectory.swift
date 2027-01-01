// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import PushWire

/// A hint cache for the single Push instance. Losing it on restart costs at most one
/// renewal interval. Never share its budget with registrations, calls or widgets.
public actor AddressDirectory {
    private var entries: [Data: PushAddress] = [:]
    private var sweepAt: Int64 = 0
    private var clients = RateLimiter(perMinute: 120)
    private var writers = RateLimiter(perMinute: 12)
    private var readers = RateLimiter(perMinute: 30)
    private let capacity: Int

    public init(capacity: Int = 10_000) { self.capacity = capacity }

    public func publish(_ body: Data, address: String, now: Date = Date()) -> PushHTTPResponse {
        guard clients.allow(PushService.clientAddress(address), now: now) else { return reply(429) }
        let time = milliseconds(now)
        guard body.count <= 8192, let record = try? JSONDecoder().decode(PushAddress.self, from: body),
              record.isValid(at: time) else { return reply(400) }
        guard writers.allow(record.slot.base64EncodedString(), now: now) else { return reply(429) }
        if let current = entries[record.slot] {
            guard current.issued < record.issued else { return reply(409) }
        } else if entries.count >= capacity { return reply(503) }
        // Empty blobs are signed withdrawals. Keep their revision to reject delayed writes.
        entries[record.slot] = record
        return reply(200)
    }

    public func lookup(_ body: Data, address: String, now: Date = Date()) -> PushHTTPResponse {
        guard clients.allow(PushService.clientAddress(address), now: now) else { return reply(429) }
        let time = milliseconds(now)
        guard body.count <= 512, let query = try? JSONDecoder().decode(PushAddressLookup.self, from: body),
              query.slot.count == 65 else { return reply(400) }
        guard readers.allow(query.slot.base64EncodedString(), now: now) else { return reply(429) }
        guard let record = entries[query.slot], !record.blob.isEmpty,
              record.issued > time - PushAddress.lifetime else { return reply(404) }
        return PushHTTPResponse(status: 200, json: record)
    }

    private func milliseconds(_ date: Date) -> Int64 {
        let time = Int64(date.timeIntervalSince1970 * 1000)
        if time >= sweepAt {
            entries = entries.filter { $0.value.issued > time - PushAddress.lifetime }
            sweepAt = time + 10_000
        }
        return time
    }

    private func reply(_ status: Int) -> PushHTTPResponse {
        PushHTTPResponse(status: status, json: [String: String]())
    }
}
