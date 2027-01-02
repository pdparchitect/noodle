// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore

/// What the runtime must remember across a restart, such as when each bot last had a heartbeat and which login is used up:
/// in an app's preferences, or in a file of its own where there are none to rely on. A server's account may have no home
/// folder, and outside Apple's systems preferences reach the disk only when told to.
@MainActor public final class RuntimeMemory {
    private struct Stored: Codable, Equatable {
        var dates: [String: [UUID: Date]] = [:]
        var data: [String: Data] = [:]
        var heartbeatMinutes: Int?
        var heartbeatEnabled: Bool?
    }

    private let defaults: UserDefaults?
    private let file: URL?
    private var stored = Stored() {
        didSet { if stored != oldValue { writeSoon() } }
    }
    private var writing: Task<Void, Never>?

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        file = nil
    }

    public init(file: URL) {
        defaults = nil
        self.file = file
        if let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Stored.self, from: data) { stored = kept }
    }

    /// Whether heartbeats come and how often, as last kept; nil in preferences, which `AgentHeartbeatConfiguration` reads.
    /// Without it, a server that applies its file at each start would take that for a change, and start every count again.
    var heartbeat: AgentHeartbeatConfiguration? {
        get {
            guard let enabled = stored.heartbeatEnabled, let minutes = stored.heartbeatMinutes else { return nil }
            return AgentHeartbeatConfiguration(isEnabled: enabled, intervalMinutes: minutes)
        }
        set {
            guard defaults == nil, let newValue else { return }
            (stored.heartbeatEnabled, stored.heartbeatMinutes) = (newValue.isEnabled, newValue.intervalMinutes)
        }
    }

    func data(_ key: String) -> Data? { defaults.map { $0.data(forKey: key) } ?? stored.data[key] }

    func set(_ data: Data, for key: String) {
        if let defaults { defaults.set(data, forKey: key) } else { stored.data[key] = data }
    }

    func dates(_ key: String) -> [UUID: Date] {
        guard let defaults else { return stored.dates[key] ?? [:] }
        guard let kept = defaults.dictionary(forKey: key) else { return [:] }
        return Dictionary(uniqueKeysWithValues: kept.compactMap { key, value in
            guard let id = UUID(uuidString: key), let seconds = value as? TimeInterval else { return nil }
            return (id, Date(timeIntervalSince1970: seconds))
        })
    }

    func set(_ dates: [UUID: Date], for key: String) {
        if let defaults {
            defaults.set(Dictionary(uniqueKeysWithValues: dates.map { ($0.key.uuidString, $0.value.timeIntervalSince1970) }), forKey: key)
        } else { stored.dates[key] = dates }
    }

    /// Changes come in bursts, several for each message: they are written together, a moment after the first.
    private func writeSoon() {
        guard file != nil, writing == nil else { return }
        writing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.writeNow() }
        }
    }

    /// Writes what has changed since the last time, as when the runtime stops.
    func writeNow() {
        guard let file, let pending = writing else { return }
        pending.cancel()
        writing = nil
        guard let data = try? JSONEncoder().encode(stored) else { return }
        // It names each login and its usage, so it is for this account only. AtomicFile keeps the permissions it finds.
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? AtomicFile.write(data, to: file)
    }
}
