import Foundation
import HubLink
@testable import HubClient
import XCTest

/// Reaching a Hub again, as a client's Try Again asks.
extension ChatsTests {
    func testTryingAgainEndsTheWaitBeforeTheNextTry() async throws {
        let joined = try await joinedChats()
        hub.stop()
        let waits = Waits()
        let chats = HubChats(pairing: joined.pairing) { _ in
            await waits.count()
            try await Task.sleep(for: .seconds(60))
        }
        let following = Task { await chats.follow() }
        defer { following.cancel() }
        while await waits.number < 1 { try await Task.sleep(for: .milliseconds(20)) }

        chats.retryNow()

        let deadline = Date().addingTimeInterval(10)
        while await waits.number < 2, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let number = await waits.number
        XCTAssertEqual(number, 2, "The next try comes at once, not after the wait")
    }
}

private actor Waits {
    var number = 0
    func count() { number += 1 }
}
