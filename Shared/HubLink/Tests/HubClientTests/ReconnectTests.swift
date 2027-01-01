// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import HubClient
import XCTest

/// Reaching a Hub again, as a client's Try Again asks.
extension ChatsTests {
    func testNetworkChangeEndsTheWaitAndChecksInWithoutWaitingForTheNextInterval() async throws {
        let list = try await joined()
        let pairing = try XCTUnwrap(list.memberships.hubs.first)
        let waits = Waits()
        var attempts = 0
        let following = Task {
            await pairing.follow(pause: { _ in
                await waits.count()
                try await Task.sleep(for: .seconds(60))
            }) {
                attempts += 1
                return false
            }
        }
        defer { following.cancel() }
        let end = ContinuousClock.now + .seconds(5)
        while await waits.number < 1, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        list.memberships.networkChanged()
        try await waitUntil { attempts == 2 && self.hub.requests.contains { if case .status = $0 { true } else { false } } }
    }

    func testNetworkChangeInterruptsAnOpenSubscriptionWithoutAnExtraBackoff() async throws {
        let pairing = try await joinedChats().pairing
        var attempts = 0
        let waits = Waits()
        let following = Task {
            await pairing.follow(pause: { _ in
                await waits.count()
                try await Task.sleep(for: .seconds(60))
            }) {
                attempts += 1
                try? await Task.sleep(for: .seconds(60))
                return true
            }
        }
        defer { following.cancel() }
        try await waitUntil { attempts == 1 }
        pairing.networkChanged()
        try await waitUntil { attempts == 2 }
        let count = await waits.number
        XCTAssertEqual(count, 0)
        following.cancel()
        await following.value
        pairing.networkChanged()
        await Task.yield()
        XCTAssertEqual(attempts, 2)
    }

    func testTryingAgainEndsTheWaitBeforeTheNextTry() async throws {
        let joined = try await joinedChats()
        hub.stop()
        let waits = Waits()
        let chats = HubChats(pairing: joined.pairing) { _ in
            await waits.count()
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                await waits.end()
                throw error
            }
        }
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        while await waits.number < 1 { try await Task.sleep(for: .milliseconds(20)) }

        chats.retryNow()

        // The next try then connects afresh to a Hub that is gone, which can take as long as the connect timeout;
        // what Try Again promises is that the wait before it ends at once.
        let deadline = Date().addingTimeInterval(5)
        while await !waits.ended, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let ended = await waits.ended
        XCTAssertTrue(ended, "Try Again ends the wait before the next try")
    }
}

extension ChatsTests {
    /// A Hub that refuses the live stream has not taken it on: each wait before the next try is
    /// longer than the last, instead of starting over from a second.
    func testARefusedLiveStreamWaitsLongerEachTime() async throws {
        hub.answering = { request in
            if case .subscribe = request { return .failure("Not now.") }
            return nil
        }
        let joined = try await joinedChats()
        let pauses = Pauses()
        let chats = HubChats(pairing: joined.pairing) { pause in
            await pauses.take(pause)
            try await Task.sleep(for: .milliseconds(20))
        }
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        let deadline = Date().addingTimeInterval(60)
        while await pauses.all.count < 4, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let all = await pauses.all
        XCTAssertGreaterThanOrEqual(all.count, 4)
        // A second, then two, four and eight, each less up to half for jitter.
        for (index, pause) in all.prefix(4).enumerated() {
            XCTAssertGreaterThanOrEqual(pause, .milliseconds(500 << index), "wait \(index + 1) of \(all)")
        }
        XCTAssertFalse(chats.isConnected)
    }
}

private actor Pauses {
    var all: [Duration] = []
    func take(_ pause: Duration) { all.append(pause) }
}

private actor Waits {
    var number = 0
    var ended = false
    func count() { number += 1 }
    func end() { ended = true }
}
