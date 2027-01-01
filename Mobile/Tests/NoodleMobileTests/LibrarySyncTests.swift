// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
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
                queue.interrupt() // Its own request must not preempt it.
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
        queue.interrupt()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(Set(started) == ["recent", "next"])
        #expect(visible == 1 && files[0] != nil && files[0] == files[1])
        #expect(cancelled == 2)
    }
}
