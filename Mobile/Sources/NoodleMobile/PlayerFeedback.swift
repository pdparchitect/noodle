// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CoreHaptics
import GameController
import NoodletRuntime
import UIKit

/// One output for a local page. The page bridge owns validation, rate limits and cancellation.
@MainActor final class PlayerFeedback {
    struct Visibility: Equatable {
        var active, ready, small, separate, call, menu: Bool

        // A TV is still in front: the phone is the controller. A detached iPad window
        // has no reliable focus information here, so don't rumble from it.
        var inFront: Bool { active && ready && !small && !separate && !call && !menu }
    }

    enum Destination { case phone, controller }

    /// A paired controller may be sitting in a drawer. Prefer the last input actually used.
    static func destination(phone: Bool, controller: TimeInterval?, touch: TimeInterval) -> Destination? {
        if let controller, controller > touch { return .controller }
        return phone ? .phone : nil
    }

    private let phone = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    // Compare controller timestamps only with each other. They have no specified epoch.
    private var touch = GCController.current?.input.lastEventTimestamp ?? 0
    private var engine: CHHapticEngine?
    private var device: GCDeviceHaptics?
    private var player: (any CHHapticPatternPlayer)?
    private lazy var output = NoodletHaptics { [weak self] in self?.play($0) }

    var bridge: NoodletHaptics? {
        phone || GCController.controllers().contains { $0.haptics != nil } ? output : nil
    }

    func update(enabled: Bool, visibility: Visibility) {
        output.enabled = enabled
        output.inFront = visibility.inFront
    }

    func leave() {
        output.inFront = false
        releaseEngine()
    }

    func touched() {
        touch = GCController.current?.input.lastEventTimestamp ?? 0
    }

    private func releaseEngine() {
        engine?.stop(completionHandler: nil)
        engine = nil
        device = nil
    }

    private func play(_ effect: NoodletHaptics.Effect) {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
        guard effect != .stop else { return }

        let controller = GCController.current
        let rumble = controller?.haptics
        guard let route = Self.destination(phone: phone, controller: rumble == nil ? nil : controller?.input.lastEventTimestamp,
                                           touch: touch) else { return }
        let target = route == .controller ? rumble : nil
        if target !== device { releaseEngine() }
        if case let .tap(tap) = effect, route == .phone {
            Self.tap(tap)
            return
        }

        do {
            if engine == nil {
                if let target {
                    engine = target.createEngine(withLocality: .default)
                    device = target
                } else {
                    engine = try CHHapticEngine()
                }
                engine?.playsHapticsOnly = true
                engine?.isAutoShutdownEnabled = true
            }
            guard let engine else { return }
            let pattern = try CHHapticPattern(events: Self.events(effect), parameters: [])
            try engine.start()
            let next = try engine.makePlayer(with: pattern)
            try next.start(atTime: CHHapticTimeImmediate)
            player = next
        } catch {
            // An interruption or a controller disconnect may invalidate the engine.
            // Start fresh on the next input. Never replay a missed hit.
            releaseEngine()
        }
    }

    private static func tap(_ tap: NoodletHaptics.Tap) {
        switch tap {
        case .selection: UISelectionFeedbackGenerator().selectionChanged()
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error: UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .light: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .medium: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .heavy: UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case .soft: UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        case .rigid: UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        }
    }

    static func events(_ effect: NoodletHaptics.Effect) -> [CHHapticEvent] {
        func pulse(_ strength: Float, _ sharpness: Float, at time: Double = 0, duration: Double = 0) -> CHHapticEvent {
            let parameters = [CHHapticEventParameter(parameterID: .hapticIntensity, value: strength),
                              CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)]
            if duration > 0 {
                return CHHapticEvent(eventType: .hapticContinuous, parameters: parameters, relativeTime: time, duration: duration)
            }
            return CHHapticEvent(eventType: .hapticTransient, parameters: parameters, relativeTime: time)
        }
        switch effect {
        case .stop: return []
        case .pattern(let pulses):
            return pulses.map { pulse(Float($0.strength), Float($0.sharpness), at: $0.time / 1000, duration: $0.duration / 1000) }
        case .tap(let tap):
            // Controller equivalents of the system's phone feedback.
            switch tap {
            case .selection: return [pulse(0.25, 0.7)]
            case .light: return [pulse(0.4, 0.5)]
            case .medium: return [pulse(0.65, 0.5)]
            case .heavy: return [pulse(1, 0.45)]
            case .soft: return [pulse(0.5, 0.1)]
            case .rigid: return [pulse(0.8, 1)]
            case .success: return [pulse(0.4, 0.4), pulse(0.8, 0.8, at: 0.1)]
            case .warning: return [pulse(0.8, 0.8), pulse(0.4, 0.4, at: 0.1)]
            case .error: return [0.0, 0.1, 0.2].map { pulse(0.9, 0.5, at: $0) }
            }
        }
    }
}
