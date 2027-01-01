// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
@testable import NoodletRuntime
import Testing

@MainActor struct PlayRefreshTests {
    private enum Failure: Error { case offline }

    private func title(_ id: String) -> PlayTitle {
        PlayTitle(id: id, name: id, category: "games", opened: nil, picture: { nil }, clip: { nil })
    }

    @Test(.timeLimit(.minutes(1))) func eachSourceCanFinishWithoutTheOthers() async {
        let board = PlayBoard()
        let local = AsyncStream<Void>.makeStream()
        let hub = AsyncStream<Void>.makeStream()
        let snapshots = AsyncStream<Void>.makeStream()
        var updates = snapshots.stream.makeAsyncIterator()
        var cache = [title("Cached")]
        let task = board.refresh(from: [
            {
                for await _ in hub.stream {}
                cache.append(title("A"))
            },
            {
                for await _ in local.stream {}
                cache.append(title("B"))
            },
            { throw Failure.offline },
        ]) {
            snapshots.continuation.yield()
            return cache
        }
        #expect(board.current?.id == "Cached")
        #expect(!board.loading)
        _ = await updates.next()
        local.continuation.finish()
        _ = await updates.next()
        #expect(board.items.map(\.id) == ["B", "Cached"])
        board.point(board.items[0])
        hub.continuation.finish()
        await task?.value
        #expect(board.items.map(\.id) == ["A", "B", "Cached"])
        #expect(board.current?.id == "B")
    }

    @Test func offlineWithNoCacheFinishesLoading() async {
        let board = PlayBoard()
        let task = board.refresh(from: [{ throw Failure.offline }]) { [] }
        #expect(board.loading)
        await task?.value
        #expect(!board.loading && board.items.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func cancelledSessionIgnoresLateReplies() async {
        let board = PlayBoard()
        let started = AsyncStream<Void>.makeStream()
        var events = started.stream.makeAsyncIterator()
        var reply: CheckedContinuation<Void, Never>?
        var cancelled = false
        let task = board.refresh(from: [{
            await withCheckedContinuation {
                reply = $0
                started.continuation.finish()
            }
            cancelled = Task.isCancelled
        }]) { [title("Old")] }
        _ = await events.next()
        task?.cancel()
        board.update([title("New")])
        reply?.resume()
        await task?.value
        #expect(cancelled)
        #expect(board.current?.id == "New")
    }
}
#endif
