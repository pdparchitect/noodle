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

private actor Waits {
    var number = 0
    var ended = false
    func count() { number += 1 }
    func end() { ended = true }
}
