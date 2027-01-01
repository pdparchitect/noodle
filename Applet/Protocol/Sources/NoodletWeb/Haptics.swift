// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Foundation

/// One output per player. The host chooses the device and replaces the previous effect on each call.
/// Check here even for messages sent directly to the native handler, without the page's script.
@MainActor public final class NoodletHaptics {
    public enum Tap: String, CaseIterable, Sendable {
        case light, medium, heavy, soft, rigid, selection, success, warning, error
    }

    public struct Pulse: Equatable, Sendable {
        /// Milliseconds from the start, and milliseconds on. Zero duration is a transient.
        public let time, duration, strength, sharpness: Double
    }

    public enum Effect: Equatable, Sendable {
        case tap(Tap)
        case pattern([Pulse])
        case stop
    }

    /// The person's switch and whether this page is the one in front. Losing either cancels
    /// even pulses scheduled for later. Coming back never replays them or resets the budget.
    public var enabled = false { didSet { if !enabled { stop() } } }
    public var inFront = false { didSet { if !inFront { stop() } } }
    private let output: @MainActor (Effect) -> Void
    private var playing = false
    private var recent: [(at: TimeInterval, cost: Double)] = []

    public init(_ output: @escaping @MainActor (Effect) -> Void) { self.output = output }

    func stop() {
        guard playing else { return }
        playing = false
        output(.stop)
    }

    func play(_ body: [String: Any], now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard enabled, inFront else { return false }
        let effect: Effect
        let cost: Double
        if body["stop"] as? Bool == true {
            stop()
            return true
        } else if let name = body["tap"] as? String, let tap = Tap(rawValue: name) {
            effect = .tap(tap)
            switch tap {
            case .selection, .light, .soft: cost = 20
            case .success, .warning, .error: cost = 300
            default: cost = 60
            }
        } else if let pulses = body["pattern"] as? [[String: Any]], (1...8).contains(pulses.count) {
            var pattern = [Pulse]()
            for pulse in pulses {
                guard let time = Self.number(pulse["time"], upTo: 1000),
                      time >= (pattern.last?.time ?? -25) + 25,
                      let strength = Self.number(pulse["strength"], upTo: 1),
                      let sharpness = Self.number(pulse["sharpness"], upTo: 1) else { return false }
                pattern.append(Pulse(time: time, duration: 0, strength: strength, sharpness: sharpness))
            }
            effect = .pattern(pattern)
            cost = Double(pattern.count) * 60
        } else if let lengths = body["vibrate"] as? [Any], lengths.count <= 16 {
            // Alternating vibration and silence. A final pause has no effect.
            var pattern = [Pulse](), time = 0.0, on = 0.0
            for (index, value) in lengths.enumerated() {
                guard let length = Self.number(value, upTo: 1000) else { return false }
                if index.isMultiple(of: 2), length > 0 {
                    pattern.append(Pulse(time: time, duration: length, strength: 0.7, sharpness: 0.5))
                    on += length
                    guard time + length <= 1000, on <= 500 else { return false }
                }
                time += length
            }
            if pattern.isEmpty {
                stop()
                return true
            }
            effect = .pattern(pattern)
            cost = max(on, Double(pattern.count) * 60)
        } else { return false }

        // Reserve the whole effect up front. At most one start per 60 ms and one second of
        // feedback per rolling five seconds, shared across taps, patterns and navigator.vibrate.
        recent.removeAll { now - $0.at >= 5 }
        guard now >= (recent.last?.at ?? -1) + 0.06,
              recent.reduce(cost, { $0 + $1.cost }) <= 1000 else { return false }
        recent.append((now, cost))
        playing = true
        output(effect)
        return true
    }

    private static func number(_ value: Any?, upTo limit: Double) -> Double? {
        guard let n = value as? NSNumber, (0...limit).contains(n.doubleValue) else { return nil }
        #if canImport(CoreFoundation)
        guard CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        #else
        guard String(cString: n.objCType) != "c" else { return nil }
        #endif
        return n.doubleValue
    }
}
