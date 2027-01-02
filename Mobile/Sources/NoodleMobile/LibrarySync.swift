// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink

@MainActor enum LibrarySync {
    typealias Load = @MainActor @Sendable () async throws -> Void

    /// A slow or failing list must not hold up the others. Report the first
    /// failure in the original order to callers that show a refresh error.
    static func together(_ loads: [Load]) async throws {
        let failures = await withTaskGroup(of: (Int, Error?).self) { group in
            for (i, load) in loads.enumerated() {
                group.addTask {
                    do { try await load(); return (i, nil) }
                    catch { return (i, error) }
                }
            }
            var failed: [Int: Error] = [:]
            for await (i, error) in group { failed[i] = error }
            return failed
        }
        if let first = failures.keys.min(), let error = failures[first] { throw error }
    }

    static func recent(_ ids: [UUID], last: (UUID) -> Date) -> [UUID] {
        ids.map { ($0, last($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
    }
}

/// A shared limit for all the phone's Hubs. Two speculative loads leave a
/// slot for a visible card. Windows asking for the same revision share a load.
@MainActor final class PreviewLoads {
    typealias Fetch = @MainActor @Sendable () async -> URL?
    @TaskLocal static var isPreparing = false

    private final class Job {
        let key: String
        var fetch: Fetch
        var task: Task<Void, Never>?
        var waiting: [UUID: CheckedContinuation<URL?, Never>] = [:]
        init(_ key: String, fetch: @escaping Fetch) {
            self.key = key
            self.fetch = fetch
        }
    }

    private var jobs: [Job] = []

    private let quiet: Duration
    private(set) var delay: Task<Void, Never>?
    private var eligible = true

    init(quiet: Duration = .seconds(5)) { self.quiet = quiet }

    func prepare(_ key: String, fetch: @escaping Fetch) {
        guard !jobs.contains(where: { $0.key == key }) else { return }
        jobs.append(Job(key, fetch: fetch))
        start()
    }

    func visible(_ key: String, fetch: @escaping Fetch) async -> URL? {
        guard !Task.isCancelled else { return nil }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { result in
                let job = jobs.first { $0.key == key } ?? Job(key, fetch: fetch)
                if !jobs.contains(where: { $0 === job }) { jobs.append(job) }
                job.fetch = fetch
                job.waiting[token] = result
                start()
            }
        } onCancel: {
            Task { @MainActor in
                guard let job = self.jobs.first(where: { $0.key == key }),
                      let result = job.waiting.removeValue(forKey: token) else { return }
                result.resume(returning: nil)
                if job.waiting.isEmpty && job.task == nil { self.jobs.removeAll { $0 === job } }
            }
        }
    }

    func requestStarting(_ request: LinkRequest) {
        // Quiet bookkeeping can run throughout a session. Give interactive
        // requests and bulk transfers five seconds without speculative work.
        switch request {
        case .status, .addressReader, .subscribe, .markRead, .takeEffect, .ownerAway, .pushTopic, .callPush, .replyPush,
             .widgetAccess, .widgetBots, .bots, .people, .groups, .connections, .toolCatalog,
             .computers, .browsers, .noodlets, .hostedMembers, .linkCard, .usage, .activity, .watchActivity:
            return
        case .messagePage(let page) where page.before == nil && page.limit <= 100:
            return
        case .noodletCall(let call) where call.total < 64 * 1024:
            return
        default:
            pause()
        }
    }

    private func pause() {
        guard !Self.isPreparing else { return }
        delay?.cancel()
        delay = Task { [weak self, quiet] in
            do { try await Task.sleep(for: quiet) } catch { return }
            guard !Task.isCancelled else { return }
            self?.delay = nil
            self?.start()
        }
        stopPreparing()
    }

    func setEligible(_ value: Bool) {
        eligible = value
        if value { start() } else { stopPreparing() }
    }

    private func stopPreparing() {
        for job in jobs where job.waiting.isEmpty { job.task?.cancel() }
    }

    private func start() {
        while true {
            let active = jobs.filter { $0.task != nil }.count
            guard active < 3 else { return }
            let visible = jobs.first { $0.task == nil && !$0.waiting.isEmpty }
            let canPrepare = eligible && delay == nil && active < 2
            guard let next = visible ?? (canPrepare ? jobs.first { $0.task == nil } : nil) else { return }
            let preparing = visible == nil
            next.task = Task(priority: preparing ? .background : .userInitiated) {
                let file = await Self.$isPreparing.withValue(preparing) {
                    if Task.isCancelled { return nil as URL? }
                    return await next.fetch()
                }
                // Preserve queue order on pause. A card that joined a speculative
                // fetch as the network changed gets its ordinary foreground load.
                if preparing && file == nil && (Task.isCancelled || !next.waiting.isEmpty) {
                    next.task = nil
                    start()
                    return
                }
                jobs.removeAll { $0 === next }
                for result in next.waiting.values { result.resume(returning: file) }
                start()
            }
        }
    }
}
