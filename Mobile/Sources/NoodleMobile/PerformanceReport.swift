// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation
import UIKit

/// Only the published name can come from a noodlet. The other inputs are counts,
/// durations and fixed categories, never chat, page or diagnostic contents.
@MainActor @Observable final class PerformanceReport: NSObject {
    static let shared = PerformanceReport(file: URL.applicationSupportDirectory
        .appending(path: "Performance", directoryHint: .isDirectory).appending(path: "report.jsonl"))
    static let emptyText = "No performance measurements yet."

    enum Activity: String, Codable, Sendable {
        case chat, list, noodlet, hubNoodlet = "Hub noodlet", other = "activity unknown"
    }

    private(set) var enabled = false
    private(set) var generation = UUID()
    private let archive: PerformanceArchive
    private let now: () -> Date
    @ObservationIgnored private var openings: [UUID: Opening] = [:]
    @ObservationIgnored private var pending: [Measurement] = []
    @ObservationIgnored private var lastWrite: Task<Bool, Never>?
    @ObservationIgnored private var deletedThrough: Date?
    @ObservationIgnored private var active = true

    init(file: URL, now: @escaping () -> Date = Date.init) {
        archive = PerformanceArchive(file: file)
        self.now = now
    }

    func start(enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        if enabled {
            NotificationCenter.default.addObserver(self, selector: #selector(memoryWarning(_:)),
                name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            save() // Prune an older installation's report, without creating an empty file.
        } else {
            NotificationCenter.default.removeObserver(self)
            clearPending()
        }
    }

    private struct Opening {
        let start: Date
        let title: String
        let streamed: Bool
        let initial = PhoneSample()
        var activeSince: Date?
        var elapsed: Double = 0
        var typical: Double?
        var slowest: Double?
        var late = 0
        var read: (@MainActor () -> Void)?

        func duration(at date: Date) -> Double {
            elapsed + max(0, activeSince.map { date.timeIntervalSince($0) } ?? 0)
        }
    }

    /// The caller supplies only the published title. Reject path, address, identifier
    /// and multiline forms instead of trying to remove private pieces from them.
    private static func displayTitle(_ title: String) -> String {
        let name = title.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, UUID(uuidString: name) == nil,
              name.rangeOfCharacter(from: .newlines.union(CharacterSet(charactersIn: "/\\@"))) == nil
        else { return "Untitled" }
        return name
    }

    func openNoodlet(title: String, streamed: Bool) -> UUID {
        let id = UUID()
        guard enabled else { return id }
        let date = now()
        openings[id] = Opening(start: date, title: Self.displayTitle(title), streamed: streamed, activeSince: active ? date : nil)
        return id
    }

    func onSnapshot(id: UUID, _ read: @escaping @MainActor () -> Void) {
        openings[id]?.read = read
    }

    func frames(id: UUID, typicalFPS: Double, slowestFPS: Double, lateFrames: Int) {
        guard enabled, openings[id] != nil else { return }
        openings[id]?.typical = typicalFPS.isFinite && typicalFPS > 0 ? typicalFPS : nil
        openings[id]?.slowest = slowestFPS.isFinite && slowestFPS > 0 ? slowestFPS : nil
        openings[id]?.late = max(0, lateFrames)
    }

    private func snapshot(_ id: UUID, at date: Date) -> Measurement? {
        openings[id]?.read?()
        guard let item = openings[id] else { return nil }
        return Measurement(id: id, date: item.start, event: .noodlet(title: item.title, streamed: item.streamed,
            seconds: item.duration(at: date), typical: item.typical, slowest: item.slowest, late: item.late,
            start: item.initial, end: PhoneSample()))
    }

    func closeNoodlet(_ id: UUID) {
        guard enabled, let item = snapshot(id, at: now()) else { return }
        openings[id] = nil
        pending.append(item)
        save()
    }

    func scroll(list: Bool, seconds: Double, lateFrames: Int) {
        guard enabled, seconds.isFinite, seconds > 0, lateFrames >= 0 else { return }
        record(.scroll(list: list, seconds: seconds, late: lateFrames), at: now())
    }

    func freeze(at date: Date, seconds: Double, activity: Activity, index: Int? = nil) {
        guard enabled, date > (deletedThrough ?? .distantPast), seconds.isFinite, seconds > 0 else { return }
        record(.freeze(seconds: seconds, activity: activity, index: index), at: date)
    }

    @objc func memoryWarning(_ notification: Notification) {
        guard enabled else { return }
        record(.memoryWarning(PhoneSample()), at: now())
    }

    private func record(_ event: Measurement.Event, at date: Date) {
        // Bound the in-memory tail too, even over a long foreground run.
        if pending.count >= 8192 { pending.removeFirst(1024) }
        pending.append(Measurement(date: date, event: event))
    }

    func foreground() {
        guard !active else { return }
        active = true
        let date = now()
        for id in openings.keys { openings[id]?.activeSince = date }
    }

    func background() {
        active = false
        guard enabled else { return }
        let date = now()
        for (id, opening) in openings {
            openings[id]?.elapsed = opening.duration(at: date)
            openings[id]?.activeSince = nil
        }
        let token = UIApplication.shared.beginBackgroundTask(withName: "Save performance report", expirationHandler: nil)
        save()
        Task { [lastWrite] in
            _ = await lastWrite?.value
            if token != .invalid { UIApplication.shared.endBackgroundTask(token) }
        }
    }

    private func measurements(at date: Date) -> [Measurement] {
        pending + openings.keys.compactMap { snapshot($0, at: date) }
    }

    /// Retain the order of writes, previews and deletion even on a rapid close
    /// followed by Delete. All file and formatting work runs off the main actor.
    private func save() {
        let date = now(), rows = measurements(at: date)
        pending.removeAll(keepingCapacity: true)
        lastWrite = Task { [archive, lastWrite] in
            _ = await lastWrite?.value
            return await archive.save(rows, at: date)
        }
    }

    func text() async -> String {
        guard enabled else { return Self.emptyText }
        let date = now(), rows = measurements(at: date), current = generation
        _ = await lastWrite?.value
        let text = await archive.text(rows, at: date)
        guard current == generation else { return Self.emptyText }
        return text ?? Self.emptyText
    }

    private func clearPending() {
        generation = UUID()
        openings.removeAll()
        pending.removeAll()
    }

    @discardableResult func delete() async -> Bool {
        guard enabled else { return false }
        deletedThrough = now()
        clearPending()
        let deletion = Task { [archive, lastWrite] in
            _ = await lastWrite?.value
            return await archive.delete()
        }
        lastWrite = deletion
        return await deletion.value
    }
}

private struct PhoneSample: Codable, Sendable {
    let megabytes: Int?
    let heat: String
    let lowPower: Bool

    init() {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let capacity = Int(count)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        megabytes = status == KERN_SUCCESS ? Int(info.phys_footprint / 1_000_000) : nil
        let process = ProcessInfo.processInfo
        lowPower = process.isLowPowerModeEnabled
        heat = switch process.thermalState {
        case .nominal: "normal"
        case .fair: "warm"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    var label: String {
        let memory = megabytes.map { "\($0) MB" } ?? "memory unavailable"
        return "\(memory), heat \(heat), Low Power Mode \(lowPower ? "on" : "off")"
    }
}

private struct Measurement: Codable, Sendable {
    enum Event: Codable, Sendable {
        case scroll(list: Bool, seconds: Double, late: Int)
        case freeze(seconds: Double, activity: PerformanceReport.Activity, index: Int?)
        case memoryWarning(PhoneSample)
        case noodlet(title: String, streamed: Bool, seconds: Double, typical: Double?, slowest: Double?, late: Int,
                     start: PhoneSample, end: PhoneSample)
    }

    var id = UUID()
    let date: Date
    let event: Event

    var description: String {
        func decimal(_ value: Double) -> String { String(format: "%.2f", value) }
        switch event {
        case let .scroll(list, seconds, late):
            return "\(list ? "List" : "Chat") scrolling · \(decimal(seconds)) s · \(late) late frames · \(decimal(Double(late) / seconds)) late frames/s"
        case let .freeze(seconds, activity, index):
            return "Freeze · \(decimal(seconds)) s · \(activity.rawValue)" + (index == nil ? "" : " (time of system report)")
        case let .memoryWarning(sample):
            return "Memory warning · " + sample.label
        case let .noodlet(title, streamed, seconds, typical, slowest, late, start, end):
            let fps = typical.map { "usual \(decimal($0)) fps" } ?? "no frame rate measured"
            let minimum = slowest.map { " · slowest \(decimal($0)) fps" } ?? ""
            return """
            \(title) · \(streamed ? "from Hub" : "on device") · \(decimal(seconds)) s
            \(fps)\(minimum) · \(late) late frames
            Start · \(start.label)
            End · \(end.label)
            """
        }
    }
}

/// One bounded, backup-excluded file. A background snapshot replaces the previous
/// entry for the same opening, so a later close never counts that opening twice.
private actor PerformanceArchive {
    private let file: URL
    private static let limit = 1_000_000
    private static let week: TimeInterval = 7 * 86_400
    private var saved: [Measurement]?
    private var needsWrite = false

    init(file: URL) { self.file = file }

    private func load() throws -> [Measurement] {
        if let saved { return saved }
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.limit else {
            needsWrite = true
            return []
        }
        let decoder = JSONDecoder()
        let lines = try Data(contentsOf: file).split(separator: 10)
        let rows = lines.compactMap { try? decoder.decode(Measurement.self, from: Data($0)) }
        if rows.count != lines.count { needsWrite = true }
        saved = rows
        return rows
    }

    private struct Freeze: Hashable {
        let date: Date
        let seconds: Double
        let activity: PerformanceReport.Activity
        let index: Int?
    }

    private func merged(_ incoming: [Measurement], at now: Date) throws -> [Measurement] {
        let old = try load()
        let replacing = Set(incoming.map(\.id))
        var freezes = Set<Freeze>()
        return (incoming + old.filter { !replacing.contains($0.id) }).filter { row in
            guard (0..<Self.week).contains(now.timeIntervalSince(row.date)) else { return false }
            if case let .freeze(seconds, activity, index) = row.event {
                return freezes.insert(Freeze(date: row.date, seconds: seconds, activity: activity, index: index)).inserted
            }
            return true
        }.sorted { $0.date > $1.date }
    }

    func save(_ incoming: [Measurement], at now: Date) -> Bool {
        do {
            let rows = try merged(incoming, at: now)
            guard needsWrite || !incoming.isEmpty || rows.count != (saved?.count ?? 0) else { return true }
            if rows.isEmpty { return delete() }
            let encoder = JSONEncoder()
            var data = Data(), count = 0
            for row in rows {
                let line = try encoder.encode(row)
                guard data.count + line.count + 1 <= Self.limit else { break }
                data.append(line)
                data.append(10)
                count += 1
            }
            saved = Array(rows.prefix(count))
            needsWrite = true
            var folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            needsWrite = false
            return true
        } catch { return false }
    }

    func delete() -> Bool {
        do {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            saved = []
            needsWrite = false
            return true
        } catch { return false }
    }

    func text(_ incoming: [Measurement], at now: Date) -> String? {
        do {
            let rows = try merged(incoming, at: now)
            guard !rows.isEmpty else { return nil }
            let info = Bundle.main.infoDictionary
            let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
            let build = info?["CFBundleVersion"] as? String ?? "unknown"
            let os = ProcessInfo.processInfo.operatingSystemVersion
            var system = utsname()
            uname(&system)
            let model = withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let format = DateFormatter()
            format.dateStyle = .medium
            format.timeStyle = .medium
            let measurements = rows.map { format.string(from: $0.date) + " · " + $0.description }
            return """
            Noodle performance · last seven days
            Current version \(version) (build \(build)) · iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) · \(model)
            Scrolling estimates missed refreshes per second. Noodlet rates use animation callbacks on the device or changed pictures from the Hub. Usual means median. Gaps over 25 ms on the device or 50 ms from the Hub count as late during playback. Still pages may have no frame rate.
            Freezes come from iOS. Activity is shown when it can be identified.

            """ + measurements.joined(separator: "\n\n")
        } catch { return "Couldn’t read the saved performance report." }
    }
}
