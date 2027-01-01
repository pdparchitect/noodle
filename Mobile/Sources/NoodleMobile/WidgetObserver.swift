// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import Observation
import UIKit
import WidgetKit

/// Watches cheap invalidations, independent of whether the chat list is onscreen.
@MainActor final class WidgetObserver {
    private weak var publisher: BotWidgetPublisher?
    private let source = WidgetSource()
    private var chats: [HubChats] = []
    private var spaces: SpaceList?
    private var order = ""
    private var generation = UUID()
    private var background = false
    private var installed: Bool?
    private var earliest = ContinuousClock.now
    private var deadline: ContinuousClock.Instant?
    private var pending: Task<Void, Never>?
    private var working: Task<Void, Never>?
    private var assertion = UIBackgroundTaskIdentifier.invalid
    private let configurations: () async -> Bool?
    private(set) var gathers = 0

    init(publisher: BotWidgetPublisher, configurations: @escaping () async -> Bool? = {
        try? await !WidgetCenter.shared.currentConfigurations().isEmpty
    }) {
        self.publisher = publisher
        self.configurations = configurations
    }

    func watch(_ chats: [HubChats], spaces: SpaceList, order: String) {
        if self.chats.map(ObjectIdentifier.init) != chats.map(ObjectIdentifier.init) || self.spaces !== spaces {
            reset()
            self.chats = chats
            self.spaces = spaces
            observe()
        }
        self.order = order
        changed()
    }

    func updateOrder(_ order: String) {
        self.order = order
        changed()
    }

    private func observe() {
        let token = generation
        withObservationTracking {
            _ = spaces?.kept
            for hub in chats {
                _ = hub.isLoaded
                _ = hub.error
                _ = hub.isConnected
                _ = hub.threadRevision
                _ = hub.messageRevision
                _ = hub.pairing.hub
                _ = hub.pairing.status
                _ = hub.computers
                _ = hub.browsers
                _ = hub.library.noodlets
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                self.observe()
                self.changed()
            }
        }
    }

    /// Half a second of quiet, with a deadline so a busy conversation cannot starve the widgets.
    private func changed() {
        guard !background, !chats.isEmpty, chats.allSatisfy({ $0.isLoaded || $0.error != nil }) else { return }
        let now = ContinuousClock.now
        if deadline == nil { deadline = now + .seconds(4) }
        let next = max(earliest, min(deadline ?? now, now + .milliseconds(500)))
        if next <= now {
            start(background: false)
            return
        }
        pending?.cancel()
        pending = Task { [weak self] in
            do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            self?.start(background: false)
        }
    }

    func foreground() {
        background = false
        changed()
    }

    func flush() {
        guard !background, !chats.isEmpty else { return }
        background = true
        if assertion == .invalid {
            assertion = UIApplication.shared.beginBackgroundTask(withName: "Update widgets") { [weak self] in
                Task { @MainActor in
                    self?.working?.cancel()
                    self?.finishBackground()
                }
            }
        }
        start(background: true)
    }

    private func finishBackground() {
        if assertion != .invalid { UIApplication.shared.endBackgroundTask(assertion); assertion = .invalid }
    }

    func clear() {
        reset()
        chats = []
        spaces = nil
        start(background: true)
    }

    private func reset() {
        generation = UUID()
        pending?.cancel()
        working?.cancel()
        publisher?.cancel()
        deadline = nil
        earliest = .now
        finishBackground()
    }

    private func start(background: Bool) {
        pending?.cancel()
        pending = nil
        deadline = nil
        let previous = working
        if background { previous?.cancel() }
        let token = generation
        working = Task { [weak self] in
            await previous?.value
            guard let self, token == generation else { return }
            defer { if background { finishBackground() } }
            guard !Task.isCancelled, chats.allSatisfy({ $0.isLoaded || $0.error != nil }) else { return }
            // A quick launch can reach the background before the first scheduled gather.
            if !chats.isEmpty, (!background || installed == nil), let available = await configurations() {
                guard !Task.isCancelled else { return }
                if installed == true && !available { publisher?.cancel() }
                installed = available
            }
            guard !Task.isCancelled else { return }
            earliest = .now + .seconds(3)
            gathers += 1
            let snapshot = await BotWidgetPublisher.source(chats: chats, spaces: spaces?.spaces ?? [], order: order, builder: source)
            guard !Task.isCancelled, token == generation else { return }
            await publisher?.publish(snapshot, hasWidgets: installed == true, background: background)
        }
    }
}
