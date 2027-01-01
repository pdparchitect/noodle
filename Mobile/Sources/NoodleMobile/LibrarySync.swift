// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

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
        let fetch: Fetch
        var task: Task<Void, Never>?
        var waiting: [UUID: CheckedContinuation<URL?, Never>] = [:]
        init(_ key: String, fetch: @escaping Fetch) {
            self.key = key
            self.fetch = fetch
        }
    }

    private var jobs: [Job] = []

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

    func interrupt() {
        guard !Self.isPreparing else { return }
        jobs.removeAll { job in
            guard job.waiting.isEmpty else { return false }
            job.task?.cancel()
            return true
        }
    }

    private func start() {
        while true {
            let active = jobs.filter { $0.task != nil }.count
            guard active < 3 else { return }
            let visible = jobs.first { $0.task == nil && !$0.waiting.isEmpty }
            guard let next = visible ?? (active < 2 ? jobs.first { $0.task == nil } : nil) else { return }
            let preparing = visible == nil
            next.task = Task(priority: preparing ? .background : .userInitiated) {
                let file = await Self.$isPreparing.withValue(preparing) {
                    if Task.isCancelled { return nil as URL? }
                    return await next.fetch()
                }
                jobs.removeAll { $0 === next }
                for result in next.waiting.values { result.resume(returning: file) }
                start()
            }
        }
    }
}
