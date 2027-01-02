// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFAudio
import Foundation
import Synchronization

/// AVAudioSession is shared by all the app's sounds. Keep even slow system calls
/// ordered with engine changes, without making a view wait on the audio service.
enum AppAudio {
    enum Use: Sendable { case call, recording, playback, noodlet, voiceMessage }

    static let shared = Coordinator(isRecording: {
        AVAudioSession.sharedInstance().category == .playAndRecord
    }, deactivate: {
        let session = AVAudioSession.sharedInstance()
        do { try session.setActive(false, options: .notifyOthersOnDeactivation) } catch { return }
        try? session.setCategory(.ambient, mode: .default)
    })

    static func acquire(_ use: Use) -> Lease { shared.acquire(use) }
    static func drain() async { await shared.drain() }

    static func rest() {
        shared.queue.async {
            guard shared.owner == nil else { return }
            try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default)
        }
    }

    /// The queue alone reads and changes the owner. A lease identifies one start,
    /// even when the next sound needs exactly the same category and mode.
    final class Coordinator: @unchecked Sendable {
        fileprivate let queue = DispatchQueue(label: "Noodle.Audio", qos: .userInitiated)
        fileprivate var owner: (id: UUID, use: Use)?
        fileprivate var borrower: UUID?
        private let isRecording: @Sendable () -> Bool
        private let deactivate: @Sendable () -> Void

        init(isRecording: @escaping @Sendable () -> Bool, deactivate: @escaping @Sendable () -> Void) {
            self.isRecording = isRecording
            self.deactivate = deactivate
        }

        func acquire(_ use: Use) -> Lease {
            let lease = Lease(coordinator: self)
            queue.async { [self] in
                // A voice message can play through an existing microphone session
                // without changing its category or giving it back on pause.
                if use == .voiceMessage && (owner?.use == .call || owner?.use == .recording || isRecording()) {
                    borrower = lease.id
                    return
                }
                if use != .call && owner?.use == .call { return }
                if use == .playback || use == .noodlet {
                    guard owner?.use != .recording, !isRecording() else { return }
                }
                borrower = nil
                owner = (lease.id, use)
            }
            return lease
        }

        fileprivate func release(_ id: UUID) {
            if borrower == id { borrower = nil }
            guard let current = owner, current.id == id else { return }
            borrower = nil
            owner = nil
            // CallKit may already have switched the category before delivering its callback.
            if current.use != .call && current.use != .recording && isRecording() { return }
            deactivate()
        }

        func drain() async {
            await withCheckedContinuation { done in queue.async { done.resume() } }
        }

        func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
            try await withCheckedThrowingContinuation { done in
                queue.async { done.resume(with: Result { try work() }) }
            }
        }
    }

    final class Lease: Sendable {
        fileprivate let id = UUID()
        private let coordinator: Coordinator
        private let released = Mutex(false)

        fileprivate init(coordinator: Coordinator) { self.coordinator = coordinator }

        private var current: Bool { (coordinator.owner?.id == id || coordinator.borrower == id) && !released.withLock { $0 } }

        func startVoiceMessage(_ play: @escaping @Sendable () throws -> TimeInterval) async throws -> TimeInterval {
            try await run { [self] in
                if coordinator.owner?.id == id {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playback, mode: .spokenAudio)
                    try session.setActive(true)
                }
                guard current else { throw CancellationError() }
                return try play()
            }
        }

        func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
            try Task.checkCancellation()
            return try await coordinator.perform { [self] in
                guard current else { throw CancellationError() }
                return try work()
            }
        }

        func enqueue(_ work: @escaping @Sendable () -> Void) {
            coordinator.queue.async { [self] in if current { work() } }
        }

        /// Stop this owner's engine even if a later owner has taken the session.
        func release(_ stop: @escaping @Sendable () -> Void = {}) {
            let first = released.withLock { released in
                defer { released = true }
                return !released
            }
            guard first else { return }
            coordinator.queue.async { [self] in
                stop()
                coordinator.release(id)
            }
        }
    }
}
