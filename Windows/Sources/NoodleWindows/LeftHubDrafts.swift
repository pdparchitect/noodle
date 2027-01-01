// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A scanner can keep a file open past Leave. Only remember pairing UUIDs,
/// never paths. Joining again creates a different pairing directory.
@MainActor final class LeftHubDrafts {
    private let root: URL
    private let defaults: UserDefaults
    private let key = "Noodle.leftHubDrafts"
    private let remove: (URL) throws -> Void
    private var retry: Task<Void, Never>?

    init(root: URL, defaults: UserDefaults = .standard,
         remove: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) {
        self.root = root
        self.defaults = defaults
        self.remove = remove
    }

    func remember(_ pairing: URL) {
        guard let id = UUID(uuidString: pairing.lastPathComponent),
              pairing.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path else { return }
        let ids = Set(defaults.stringArray(forKey: key) ?? []).union([id.uuidString])
        defaults.set(Array(ids), forKey: key)
        schedule()
    }

    func retryNow() {
        retry?.cancel()
        retry = nil
        guard let ids = defaults.stringArray(forKey: key) else { return }
        var remaining: [String] = []
        for name in ids {
            guard let id = UUID(uuidString: name) else { continue }
            let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
                .appendingPathComponent("Drafts", isDirectory: true)
            do { try remove(directory) }
            catch CocoaError.fileNoSuchFile { continue }
            catch { remaining.append(id.uuidString) }
        }
        if remaining.isEmpty { defaults.removeObject(forKey: key) }
        else {
            defaults.set(remaining, forKey: key)
            schedule()
        }
    }

    private func schedule() {
        guard retry == nil else { return }
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            self?.retryNow()
        }
    }
}
