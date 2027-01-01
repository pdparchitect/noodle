// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodletWeb

@MainActor final class HapticsTests: XCTestCase {
    func testNoHardwareIsSilentEvenForDirectBridgeMessages() async {
        let bridge = NoodletBridge(store: MemoryStore(), log: { _, _ in })
        XCTAssertFalse(bridge.features.contains("haptics"))
        let (result, error) = await bridge.handle(operation: "haptics", body: ["tap": "light"])
        XCTAssertNil(error)
        XCTAssertEqual(result as? Bool, false)
    }

    func testOnlyWhileEnabledAndInFrontAndCancelOnLeaving() async {
        var events = [NoodletHaptics.Effect]()
        let output = NoodletHaptics { events.append($0) }
        let bridge = NoodletBridge(store: MemoryStore(), haptics: output, log: { _, _ in })
        XCTAssertTrue(bridge.features.contains("haptics"))
        func tap() async -> Bool {
            let result = await bridge.handle(operation: "haptics", body: ["tap": "light"])
            return result.0 as? Bool == true
        }
        output.inFront = true
        let disabled = await tap()
        XCTAssertFalse(disabled)
        output.inFront = false
        output.enabled = true
        let background = await tap()
        XCTAssertFalse(background)
        output.inFront = true
        let played = await tap()
        XCTAssertTrue(played)
        output.inFront = false
        XCTAssertEqual(events, [.tap(.light), .stop])
        output.inFront = true
        XCTAssertTrue(output.play(["tap": "heavy"], now: ProcessInfo.processInfo.systemUptime + 1))
        output.enabled = false
        XCTAssertEqual(events.suffix(2), [.tap(.heavy), .stop])
        output.enabled = true
        XCTAssertTrue(output.play(["tap": "selection"], now: ProcessInfo.processInfo.systemUptime + 2))
        bridge.stop()
        let stopped = await tap()
        XCTAssertFalse(stopped)
        XCTAssertEqual(events.suffix(2), [.tap(.selection), .stop])
    }

    func testOnlyKnownTapsAndShortOrderedPulses() async {
        var events = [NoodletHaptics.Effect]()
        let output = NoodletHaptics { events.append($0) }
        output.enabled = true
        output.inFront = true
        for (index, tap) in NoodletHaptics.Tap.allCases.enumerated() {
            XCTAssertTrue(output.play(["tap": tap.rawValue], now: Double(index) * 2))
            XCTAssertEqual(events.last, .tap(tap))
        }
        let start = ["time": 0.0, "strength": 0.8, "sharpness": 0.4]
        let end = ["time": 100.0, "strength": 0.3, "sharpness": 1.0]
        XCTAssertFalse(output.play(["tap": "thud"], now: 20))
        for bad in [[], [end, start], [start, start], [start, ["time": 10]],
                    [start.merging(["time": 1001]) { $1 }], [start.merging(["sharpness": -1]) { $1 }],
                    [start.merging(["strength": .infinity]) { $1 }], [start.merging(["strength": 1.01]) { $1 }]] {
            XCTAssertFalse(output.play(["pattern": bad], now: 20))
        }
        XCTAssertFalse(output.play(["pattern": [["time": false, "strength": 1, "sharpness": 0]]], now: 20))
        XCTAssertTrue(output.play(["pattern": [start, end]], now: 20))
        XCTAssertEqual(events.last, .pattern([.init(time: 0, duration: 0, strength: 0.8, sharpness: 0.4),
                                             .init(time: 100, duration: 0, strength: 0.3, sharpness: 1)]))
    }

    func testTenSelectionsPerSecondForThreeSeconds() async {
        var events = [NoodletHaptics.Effect]()
        let output = NoodletHaptics { events.append($0) }
        output.enabled = true
        output.inFront = true
        for tick in 0..<30 {
            _ = output.play(["tap": "selection"], now: Double(tick) / 10)
        }
        XCTAssertEqual(events.count, 30)
        XCTAssertTrue(events.allSatisfy { $0 == .tap(.selection) })
        // 30 selections reserve 600 ms. The remaining 400 fit six heavy taps and two light ones.
        for tick in 30..<36 {
            XCTAssertTrue(output.play(["tap": "heavy"], now: Double(tick) / 10))
        }
        XCTAssertFalse(output.play(["tap": "heavy"], now: 3.6))
        XCTAssertTrue(output.play(["tap": "light"], now: 3.6))
        XCTAssertFalse(output.play(["tap": "soft"], now: 3.659))
        XCTAssertTrue(output.play(["tap": "soft"], now: 3.66))
        XCTAssertFalse(output.play(["tap": "selection"], now: 4))
    }

    func testBoundariesAndSwitchCyclingDoNotBypassTheBudget() async {
        var events = [NoodletHaptics.Effect]()
        let output = NoodletHaptics { events.append($0) }
        output.enabled = true
        output.inFront = true
        let pulses = (0..<9).map { ["time": $0 * 25, "strength": 1, "sharpness": 1] }
        XCTAssertFalse(output.play(["pattern": pulses], now: 0))
        XCTAssertTrue(output.play(["pattern": Array(pulses.prefix(8))], now: 0))
        XCTAssertFalse(output.play(["pattern": [["time": 0, "strength": 1, "sharpness": 1],
                                                 ["time": 24, "strength": 1, "sharpness": 1]]], now: 0.1))
        XCTAssertFalse(output.play(["vibrate": [501]], now: 0.1))
        XCTAssertTrue(output.play(["vibrate": [500]], now: 0.1))
        output.enabled = false
        output.enabled = true
        XCTAssertFalse(output.play(["tap": "heavy"], now: 1))
        XCTAssertEqual(events.last, .stop)
        XCTAssertTrue(output.play(["tap": "soft"], now: 5))
    }

    func testVibrationPausesLimitsAndCancellationShareTheTapBudget() async {
        var events = [NoodletHaptics.Effect]()
        let output = NoodletHaptics { events.append($0) }
        output.enabled = true
        output.inFront = true
        for bad in [[-1], [1, 20, 4000], Array(repeating: 1, count: 17), [500, 200, 500]] {
            XCTAssertFalse(output.play(["vibrate": bad], now: 0))
        }
        let burst = ["vibrate": [250, 100, 250]]
        XCTAssertTrue(output.play(burst, now: 0))
        guard case let .pattern(pulses) = events.last else { return XCTFail("Missing vibration") }
        XCTAssertEqual(pulses.map { $0.time }, [0, 350])
        XCTAssertEqual(pulses.map { $0.duration }, [250, 250])
        XCTAssertFalse(output.play(["tap": "light"], now: 0.01))
        XCTAssertTrue(output.play(["vibrate": [0]], now: 0.02))
        XCTAssertEqual(events.last, .stop)
        XCTAssertTrue(output.play(burst, now: 1))
        XCTAssertTrue(output.play(["vibrate": [Int]()], now: 1.01))
        XCTAssertEqual(events.last, .stop)
        XCTAssertFalse(output.play(["tap": "light"], now: 4.99))
        XCTAssertTrue(output.play(["tap": "light"], now: 5))
        XCTAssertTrue(output.play(["stop": true], now: 5))
        XCTAssertEqual(events.last, .stop)
    }
}
