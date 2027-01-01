// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import NoodleMobile
import Testing

@MainActor struct LibrarySyncTests {
    @Test func newestKnownConversationsFirstAndStableOnTies() {
        let a = UUID(), b = UUID(), c = UUID()
        let order = LibrarySync.recent([a, b, c]) { $0 == c ? .distantFuture : .distantPast }
        #expect(order == [c, a, b])
    }

    @Test func slowHubDoesNotHoldTheOtherListOrMaskItsResult() async {
        var ready = false, seen = false
        try? await LibrarySync.together([
            {
                try await Task.sleep(for: .milliseconds(100))
                seen = ready
                throw CancellationError()
            },
            { ready = true }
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

    @Test func twoBackgroundSlotsOneVisibleSlotAndOneRequestPerRevision() async {
        let queue = PreviewLoads()
        var started = [String](), cancelled = 0, visible = 0
        for name in ["recent", "next", "old"] {
            queue.prepare(name) {
                started.append(name)
                queue.requestStarting(.stop(botID: UUID())) // Its own request must not preempt it.
                do { try await Task.sleep(for: .seconds(1)) } catch { cancelled += 1 }
                return nil
            }
        }
        let load: PreviewLoads.Fetch = {
            visible += 1
            try? await Task.sleep(for: .milliseconds(50))
            return URL(fileURLWithPath: "/picture")
        }
        async let left = queue.visible("front", fetch: load)
        async let right = queue.visible("front", fetch: load)
        let files = await [left, right]
        queue.requestStarting(.stop(botID: UUID()))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(Set(started) == ["recent", "next"])
        #expect(visible == 1 && files[0] != nil && files[0] == files[1])
        #expect(cancelled == 2)
    }

    @Test func checkInsAndReadMarksAllowAllThirtyPictures() async {
        let queue = PreviewLoads()
        var completed = Set<Int>()
        for i in 0..<30 {
            queue.prepare(String(i)) {
                await Task.yield()
                if !Task.isCancelled { completed.insert(i) }
                return nil
            }
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while completed.count < 30 && ContinuousClock.now < deadline {
            queue.requestStarting(.status)
            queue.requestStarting(.markRead(.init(conversationID: UUID(), messageID: UUID())))
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(completed.count == 30)
    }

    @Test func quietPeriodRestartsAndWaitsForWiFi() async {
        let queue = PreviewLoads(quiet: .milliseconds(100))
        var attempts = 0, finished = 0
        for i in 0..<4 {
            queue.prepare(String(i)) {
                attempts += 1
                if attempts <= 2 {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return nil }
                }
                finished += 1
                return nil
            }
        }
        let initial = ContinuousClock.now + .seconds(2)
        while attempts < 2 && ContinuousClock.now < initial { await Task.yield() }
        queue.requestStarting(.stop(botID: UUID()))
        try? await Task.sleep(for: .milliseconds(60))
        queue.requestStarting(.stop(botID: UUID()))
        try? await Task.sleep(for: .milliseconds(60))
        #expect(attempts == 2 && finished == 0)
        queue.setEligible(false)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(attempts == 2)
        queue.setEligible(true)
        let deadline = ContinuousClock.now + .seconds(2)
        while finished < 4 && ContinuousClock.now < deadline { await Task.yield() }
        #expect(attempts == 6 && finished == 4)
    }

    @Test func visibleCardTakesOverWhenPreparationLosesWiFi() async {
        let queue = PreviewLoads()
        let file = URL(fileURLWithPath: "/visible")
        var started = false
        queue.prepare("item") {
            started = true
            try? await Task.sleep(for: .seconds(1))
            return nil
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while !started && ContinuousClock.now < deadline { await Task.yield() }
        queue.setEligible(false)
        let result = await queue.visible("item") { PreviewLoads.isPreparing ? nil : file }
        #expect(result == file)
        queue.prepare("queued") { nil }
        let queued = await queue.visible("queued") { PreviewLoads.isPreparing ? nil : file }
        #expect(queued == file)
    }
}
