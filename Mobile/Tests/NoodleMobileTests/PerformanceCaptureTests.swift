// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import MarketplaceKit
@testable import NoodleMobile
import Testing

@MainActor struct PerformanceCaptureTests {
    @Test func recordingRequiresTheDevelopmentAppOrConfirmedTestFlight() {
        let release = "com.pdparchitect.noodle.mobile"
        let local = release + ".local"
        #expect(PerformanceCapture.enabled(bundle: local, debug: true, distributor: nil))
        #expect(PerformanceCapture.enabled(bundle: release, debug: false, distributor: .testFlight))
        #expect(!PerformanceCapture.enabled(bundle: release, debug: false, distributor: .appStore))
        #expect(!PerformanceCapture.enabled(bundle: release, debug: true, distributor: .appStore))
        #expect(!PerformanceCapture.enabled(bundle: release, debug: false, distributor: .other))
        #expect(!PerformanceCapture.enabled(bundle: release, debug: false, distributor: .marketplace("Example")))
        #expect(!PerformanceCapture.enabled(bundle: release, debug: false, distributor: nil))
        #expect(!PerformanceCapture.enabled(bundle: local, debug: false, distributor: nil))
        #expect(!PerformanceCapture.enabled(bundle: nil, debug: false, distributor: .testFlight))
    }

    @Test func scrollingCountsMissedDeadlinesAndAllowsRefreshRateChanges() {
        var counter = ScrollFrames()
        let frame = 1.0 / 120
        counter.tick(timestamp: 1, target: 1 + frame)
        counter.tick(timestamp: 1 + frame, target: 1 + 2 * frame)
        counter.tick(timestamp: 1 + 3 * frame, target: 1 + 5 * frame)
        #expect(counter.lateFrames == 0)
        counter.tick(timestamp: 1 + 9 * frame, target: 1 + 11 * frame)
        #expect(counter.lateFrames == 2)
        #expect(abs(counter.seconds - 9 * frame) < 0.00001)
    }

    @Test func noScrollingOrOnlyOneFrameRecordsNoLateFrames() {
        var counter = ScrollFrames()
        #expect(counter.seconds == 0)
        counter.tick(timestamp: 10, target: 10.016)
        #expect(counter.seconds == 0)
        #expect(counter.lateFrames == 0)
    }

    @Test func diagnosticsUseOnlyOurFixedActivitiesAndTheCorrectDistribution() {
        #expect(PerformanceActivity.label(category: "NoodlePerformance", name: "Chat") == .chat)
        #expect(PerformanceActivity.label(category: "NoodlePerformance", name: "List") == .list)
        #expect(PerformanceActivity.label(category: "NoodlePerformance", name: "Noodlet") == .noodlet)
        #expect(PerformanceActivity.label(category: "NoodlePerformance", name: "HubNoodlet") == .hubNoodlet)
        #expect(PerformanceActivity.label(category: "NoodlePerformance", name: "Private message") == nil)
        #expect(PerformanceActivity.label(category: "Unrelated", name: "Chat") == nil)
        let release = "com.pdparchitect.noodle.mobile"
        #expect(!PerformanceCapture.acceptsDiagnostic(bundle: release, testFlight: false, current: release))
        #expect(PerformanceCapture.acceptsDiagnostic(bundle: release, testFlight: true, current: release))
        #expect(!PerformanceCapture.acceptsDiagnostic(bundle: release, testFlight: true, current: release + ".local"))
    }
}
