// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity

/// One mapping's complete lifecycle, shared by desktop Hub settings and every explicit server binding.
@MainActor final class RouterPortLease {
    private let mapper: any RouterPortMapper
    private let port: UInt16
    private let checks: RouterChecks
    private var lookup = false

    /// Re-arm an existing lease when the Hub setting changes. Keep shorter lease
    /// and test intervals, including retries while the router itself is offline.
    func useAddressLookup(_ enabled: Bool) {
        guard lookup != enabled else { return }
        lookup = enabled
        if self.enabled { checkSoon() }
    }

    func checkSoon() {
        guard enabled else { return }
        generation += 1
        schedule(after: .zero)
    }

    func delay(_ normal: Duration) -> Duration { lookup ? min(normal, .seconds(30)) : normal }
    private let changed: () -> Void
    private var enabled = false
    private var generation = 0
    private var failures = 0
    private var renewal: Task<Void, Never>?
    /// A failed check does not prove the router closed its last mapping. Keep it until removal is requested.
    private var held: RouterMapping?
    private(set) var state = HubLinkService.RouterState.off { didSet { if oldValue != state { changed() } } }
    init(port: UInt16, mapper: any RouterPortMapper, checks: RouterChecks, changed: @escaping () -> Void) {
        self.port = port; self.mapper = mapper; self.checks = checks; self.changed = changed
    }
    func open() async {
        guard !enabled else { return }
        enabled = true; generation += 1; state = .opening
        let delay = await check(generation: generation, afresh: true)
        if enabled, renewal == nil { schedule(after: delay) }
    }
    func networkChanged() {
        guard enabled else { return }
        generation += 1
        schedule(after: checks.settle, afresh: true)
    }
    private func schedule(after delay: Duration, afresh: Bool = false) {
        renewal?.cancel()
        let ticket = generation
        renewal = Task { [weak self] in
            var delay = delay, afresh = afresh
            while !Task.isCancelled {
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, self.enabled, self.generation == ticket else { return }
                delay = await self.check(generation: ticket, afresh: afresh)
                afresh = false
            }
        }
    }
    private func check(generation ticket: Int, afresh: Bool) async -> Duration {
        do {
            let mapping: RouterMapping
            if !afresh, let current = held, let renewed = try? await mapper.renew(current) { mapping = renewed }
            else { mapping = try await mapper.map(port: port) }
            guard enabled else { await mapper.unmap(mapping); return .zero }
            guard ticket == generation, !Task.isCancelled else { return .zero }
            failures = 0; held = mapping; state = .open(mapping)
            return delay(checks.delay(keeping: mapping))
        } catch {
            guard enabled, ticket == generation, !Task.isCancelled else { return .zero }
            state = .failed(error.localizedDescription); failures += 1
            ProductLog(.hub, .link).warning("Router mapping for UDP port \(port) failed: \(error.localizedDescription, privacy: .public)")
            return delay(checks.retry(after: failures))
        }
    }
    func refresh() async {
        guard enabled else { return }
        _ = await check(generation: generation, afresh: false)
    }
    @discardableResult func close() -> Task<Void, Never>? {
        enabled = false; generation += 1; renewal?.cancel(); renewal = nil; failures = 0
        let cleanup: Task<Void, Never>?
        if let mapping = held { let mapper = mapper; cleanup = Task { await mapper.unmap(mapping) } }
        else { cleanup = nil }
        state = .off
        held = nil
        return cleanup
    }
}
