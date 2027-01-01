// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore

/// Display-only observations of a bot or a tool connection. These never acknowledge messages or drive a runtime.
public struct ActivityEvent {
    var title: String
    var detail = ""
    var streamID: String? = nil
    var appending = false

    public init(title: String, detail: String = "", streamID: String? = nil, appending: Bool = false) {
        self.title = title
        self.detail = detail
        self.streamID = streamID
        self.appending = appending
    }
}

public struct ActivityEntry: Equatable {
    public let id: UUID
    public let date: Date
    public internal(set) var title: String
    public internal(set) var detail: String
    var streamID: String?
    /// The log's revision when it was added or last changed, so a device that has the log up to a revision is sent
    /// only what came after.
    public internal(set) var revision = 0

    public var text: String {
        let time = date.formatted(.dateTime.hour().minute().second())
        let output = detail.trimmingCharacters(in: .newlines)
        return "[\(time)] \(title)\n" + (output.isEmpty ? "" : "\(output)\n")
    }

    /// `entries` with each run of the same line and nothing under it shown as its latest, saying how many and since
    /// when, such as a check that found nothing every few minutes. A line with output under it is never folded.
    public static func collapsingRepeats(_ entries: [ActivityEntry]) -> [ActivityEntry] {
        var shown: [ActivityEntry] = [], run: (first: ActivityEntry, count: Int)?
        func close() {
            guard let (first, count) = run, var last = shown.popLast() else { return }
            if count > 1 { last.title = "\(first.title) (\(count) times since \(first.date.formatted(.dateTime.hour().minute())))" }
            shown.append(last)
        }
        for entry in entries {
            let quiet = entry.detail.isEmpty && entry.streamID == nil
            if quiet, let current = run, current.first.title == entry.title {
                shown[shown.count - 1] = entry
                run?.count += 1
                continue
            }
            close()
            shown.append(entry)
            run = quiet ? (entry, 1) : nil
        }
        close()
        return shown
    }

    var byteCount: Int { title.utf8.count + detail.utf8.count + (streamID?.utf8.count ?? 0) }
}

@MainActor
public final class ActivityLog {
    public private(set) var entries: [ActivityEntry] = []
    public private(set) var revision = 0
    /// The login a bot is temporarily running on while its own is out of usage; nil on its own.
    public var fallbackLogin: String? {
        didSet { if oldValue != fallbackLogin { revision &+= 1 } }
    }
    private var mirroredTitle: String?
    public private(set) var modelID: String?
    private var harness: String?
    private(set) var modelName: String?
    public var activityTitle: String? { mirroredTitle ?? header(forOwner: true).activityTitle }

    /// The Hub itself and the owner see the login. No guest gets to read the log.
    public func header(forOwner owner: Bool) -> (activityTitle: String?, fallbackLogin: String?) {
        guard let harness else { return (nil, nil) }
        let title = modelName.map { "\(harness) · \($0)" } ?? harness
        guard owner, let login = fallbackLogin else { return (title, nil) }
        let suffix = login.hasPrefix(harness) ? String(login.dropFirst(harness.count)) : " · \(login)"
        return ("\(title)\(suffix) (temporary)", login)
    }

    func start(_ provider: HarnessProvider) {
        harness = provider.displayName
        revision &+= 1
    }

    func report(model id: String?, displayName: String?, reason: String?) {
        guard let harness, id != modelID else { return }
        let previous = modelName
        modelID = id
        modelName = displayName ?? id
        revision &+= 1
        guard let modelName else { return }
        if let previous {
            let explanation = reason.map { " (\($0))" } ?? ""
            record(.init(title: "\(harness) switched from \(previous) to \(modelName)\(explanation)"))
        } else if phase == .ready || phase == .working {
            record(.init(title: "\(harness) · \(modelName)"))
        }
    }

    func end() {
        guard harness != nil || fallbackLogin != nil else { return }
        harness = nil
        fallbackLogin = nil
        modelID = nil
        modelName = nil
        revision &+= 1
    }

    /// A mirror replaces the entire header, including nils from older Hubs.
    public func show(activityTitle: String?, modelID: String?, fallbackLogin: String?) {
        guard mirroredTitle != activityTitle || self.modelID != modelID || self.fallbackLogin != fallbackLogin else { return }
        mirroredTitle = activityTitle
        self.modelID = modelID
        self.fallbackLogin = fallbackLogin
        revision &+= 1
    }

    private(set) var byteCount = 0
    private(set) var status = "Not started"
    private var phase: AgentRuntimePhase?
    private let entryLimit: Int
    private let byteLimit: Int

    public init(entryLimit: Int = 500, byteLimit: Int = 256 * 1024) {
        self.entryLimit = max(1, entryLimit)
        self.byteLimit = max(1024, byteLimit)
    }

    public func record(_ event: ActivityEvent, at date: Date = Date()) {
        let title = Self.bounded(event.title, bytes: 256)
        let streamID = event.streamID.map { Self.bounded($0, bytes: 512) }
        let detail = Self.bounded(event.detail, bytes: min(16 * 1024, byteLimit - 768))
        if let streamID, let index = entries.lastIndex(where: { $0.streamID == streamID }) {
            byteCount -= entries[index].byteCount
            entries[index].title = title
            entries[index].detail = event.appending
                ? Self.bounded(entries[index].detail + detail, bytes: min(16 * 1024, byteLimit - 768))
                : detail
            entries[index].revision = revision &+ 1
            byteCount += entries[index].byteCount
        } else {
            let entry = ActivityEntry(id: UUID(), date: date, title: title, detail: detail, streamID: streamID, revision: revision &+ 1)
            entries.append(entry)
            byteCount += entry.byteCount
        }
        trim()
    }

    /// Shows a line another host keeps, such as the Noodle Hub that runs the bot: it takes the place of the line with its
    /// ID, or else comes last.
    public func show(id: UUID, date: Date, title: String, detail: String) {
        let entry = ActivityEntry(id: id, date: date, title: title, detail: detail, revision: revision &+ 1)
        if let index = entries.firstIndex(where: { $0.id == id }) {
            byteCount -= entries[index].byteCount
            entries[index] = entry
        } else {
            entries.append(entry)
        }
        byteCount += entry.byteCount
        trim()
    }

    /// Keeps the latest lines within the limits, and moves the revision on.
    private func trim() {
        while entries.count > entryLimit || byteCount > byteLimit {
            byteCount -= entries.removeFirst().byteCount
        }
        revision &+= 1
    }

    func record(_ snapshot: AgentRuntimeSnapshot) {
        guard phase != snapshot.phase || status != snapshot.detail else { return }
        phase = snapshot.phase
        status = snapshot.detail
        // End stream coalescing at lifecycle boundaries, including a new turn.
        for index in entries.indices {
            byteCount -= entries[index].streamID?.utf8.count ?? 0
            entries[index].streamID = nil
        }
        let suffix = snapshot.phase == .ready && snapshot.detail.hasSuffix(" ready") ? modelName.map { " · \($0)" } : nil
        record(.init(title: snapshot.detail + (suffix ?? "")))
    }

    public func clear() {
        entries.removeAll()
        byteCount = 0
        revision &+= 1
    }

    public var text: String { entries.map(\.text).joined() }

    /// Retain recent output, trim oversized payloads, and remove terminal controls.
    static func bounded(_ text: String, bytes: Int) -> String {
        let suffix = text.utf8.suffix(bytes)
        let cleaned = String(decoding: suffix, as: UTF8.self).unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0)
        }
        let result = String(String.UnicodeScalarView(cleaned))
        return text.utf8.count > bytes ? "…\n" + result : result
    }
}

/// One log for each bot, or for each tool connection, kept in memory only.
@MainActor
public final class ActivityStore {
    private var logs: [UUID: ActivityLog] = [:]

    func end(_ id: UUID) { logs[id]?.end() }

    public init() {}

    public func log(for id: UUID) -> ActivityLog {
        if let log = logs[id] { return log }
        let log = ActivityLog()
        logs[id] = log
        return log
    }

    func record(_ message: [String: Any], provider: HarnessProvider, agentID: UUID) {
        for event in AgentActivityParser.events(message, provider: provider) {
            log(for: agentID).record(event)
        }
    }

    func recordSnapshots(_ snapshots: [UUID: AgentRuntimeSnapshot]) {
        for (id, snapshot) in snapshots { log(for: id).record(snapshot) }
    }

    /// Clears the fallback login without creating a log for a bot that has none.
    func clearFallbackLogin(_ agentID: UUID) { logs[agentID]?.fallbackLogin = nil }

    /// Forgets the logs of everything not in `ids`.
    public func retain(_ ids: Set<UUID>) {
        logs = logs.filter { ids.contains($0.key) }
    }
}
