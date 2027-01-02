// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import NoodleMobile
import Testing

@MainActor struct LibrarySyncTests {
    /// One event, buffered even if it happens before the wait. Only a missing event costs the full deadline.
    @MainActor private final class Event {
        private let channel = AsyncStream.makeStream(of: Void.self)

        func signal() {
            channel.continuation.yield(())
        }

        func wait(at location: SourceLocation = #_sourceLocation) async throws {
            let deadline = Task {
                try await Task.sleep(for: .seconds(120))
                channel.continuation.finish()
            }
            defer { deadline.cancel() }
            var events = channel.stream.makeAsyncIterator()
            let received: Void? = await events.next()
            try #require(received != nil, "Timed out waiting for the preview queue", sourceLocation: location)
        }
    }

    @Test func newestKnownConversationsFirstAndStableOnTies() {
        let a = UUID(), b = UUID(), c = UUID()
        let order = LibrarySync.recent([a, b, c]) { $0 == c ? .distantFuture : .distantPast }
        #expect(order == [c, a, b])
    }

    @Test func slowHubDoesNotHoldTheOtherListOrMaskItsResult() async {
        let ready = Event()
        var seen = false
        try? await LibrarySync.together([
            {
                try await ready.wait()
                seen = true
                throw CancellationError()
            },
            { ready.signal() }
        ])
        #expect(seen)
    }

    @Test func backgroundPicturesRequireUnmeteredCoolAndPowered() {
        func allowed(_ online: Bool = true, cellular: Bool = false, expensive: Bool = false,
                     constrained: Bool = false, lowPower: Bool = false, thermal: ProcessInfo.ThermalState = .nominal) -> Bool {
            LibraryPictures.allowed(online: online, cellular: cellular, expensive: expensive,
                                    constrained: constrained, lowPower: lowPower, thermal: thermal)
        }
        #expect(allowed() && allowed(thermal: .fair))
        #expect(!allowed(false) && !allowed(cellular: true) && !allowed(expensive: true))
        #expect(!allowed(constrained: true) && !allowed(lowPower: true))
        #expect(!allowed(thermal: .serious) && !allowed(thermal: .critical))
    }

    @Test func twoBackgroundSlotsOneVisibleSlotAndOneRequestPerRevision() async throws {
        let queue = PreviewLoads(quiet: .seconds(30))
        let running = Event(), stopped = Event()
        var started = [String](), cancelled = 0, visible = 0
        for name in ["recent", "next", "old"] {
            queue.prepare(name) { [weak queue] in
                started.append(name)
                queue?.requestStarting(.stop(botID: UUID())) // Its own request must not preempt it.
                if started.count == 2 { running.signal() }
                // Hold this slot until the foreground request actually cancels it.
                do { try await Task.sleep(for: .seconds(30)) } catch {
                    cancelled += 1
                    if cancelled == 2 { stopped.signal() }
                }
                return nil
            }
        }
        try await running.wait()
        let load: PreviewLoads.Fetch = {
            visible += 1
            return URL(fileURLWithPath: "/picture")
        }
        // Register both waiters on the main actor before letting the shared fetch run.
        let left = Task.immediate { await queue.visible("front", fetch: load) }
        let right = Task.immediate { await queue.visible("front", fetch: load) }
        let files = await [left.value, right.value]
        #expect(cancelled == 0)
        queue.requestStarting(.stop(botID: UUID()))
        try await stopped.wait()
        #expect(Set(started) == ["recent", "next"])
        #expect(visible == 1 && files[0] != nil && files[0] == files[1])
        #expect(cancelled == 2)
    }

    @Test func checkInsAndReadMarksAllowAllThirtyPictures() async throws {
        let queue = PreviewLoads()
        let done = Event()
        var completed = Set<Int>()
        for i in 0..<30 {
            queue.prepare(String(i)) {
                // Simulate bookkeeping outside the speculative request, even on a fast executor.
                PreviewLoads.$isPreparing.withValue(false) {
                    queue.requestStarting(.status)
                    queue.requestStarting(.markRead(.init(conversationID: UUID(), messageID: UUID())))
                }
                await Task.yield()
                if !Task.isCancelled { completed.insert(i) }
                if completed.count == 30 { done.signal() }
                return nil
            }
        }
        try await done.wait()
        #expect(completed == Set(0..<30))
    }

    @Test func quietPeriodRestartsAndWaitsForWiFi() async throws {
        let queue = PreviewLoads(quiet: .milliseconds(100))
        let running = Event(), done = Event()
        var attempts = 0, finished = 0
        for i in 0..<4 {
            queue.prepare(String(i)) {
                attempts += 1
                if attempts <= 2 {
                    if attempts == 2 { running.signal() }
                    // Only cancellation should free either slot before the quiet period.
                    do { try await Task.sleep(for: .seconds(30)) } catch { return nil }
                }
                finished += 1
                if finished == 4 { done.signal() }
                return nil
            }
        }
        try await running.wait()
        // Both requests run on the main actor before either timer can fire.
        queue.requestStarting(.stop(botID: UUID()))
        let first = try #require(queue.delay)
        queue.requestStarting(.stop(botID: UUID()))
        let restarted = try #require(queue.delay)
        #expect(first.isCancelled && !restarted.isCancelled)
        #expect(attempts == 2 && finished == 0)
        queue.setEligible(false)
        await restarted.value
        #expect(attempts == 2)
        queue.setEligible(true)
        try await done.wait()
        #expect(attempts == 6 && finished == 4)
    }

    @Test func visibleCardTakesOverWhenPreparationLosesWiFi() async throws {
        let queue = PreviewLoads()
        let file = URL(fileURLWithPath: "/visible")
        let started = Event()
        queue.prepare("item") {
            started.signal()
            try? await Task.sleep(for: .seconds(30))
            return nil
        }
        try await started.wait()
        queue.setEligible(false)
        let result = await queue.visible("item") { PreviewLoads.isPreparing ? nil : file }
        #expect(result == file)
        queue.prepare("queued") { nil }
        let queued = await queue.visible("queued") { PreviewLoads.isPreparing ? nil : file }
        #expect(queued == file)
    }
}
