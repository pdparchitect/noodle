// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
import Synchronization

/// What wakes Kandji Detection's agents, kept to what one of them should stop for. A fleet repeats itself, so:
/// - only what nothing has stopped is raised: malware not quarantined, malicious behavior not blocked, and startup
///   items with something odd about them, never potentially unwanted files, suspicions or what was dealt with;
/// - what EDR found is urgent: raised by the next check, once for each Mac it reaches, and never held back;
/// - nothing is raised again until a day has passed without it;
/// - a startup item is raised only where no Mac had it before, and not for a Mac just enrolled, whose every item is new;
/// - startup items are raised at most once an hour, the rest waiting to come as one wake.
extension Kandji {
    struct Alert: Encodable {
        enum Kind: String, Encodable {
            case malware, behavior, startup
            /// Whether it is an attack under way that nothing stopped, rather than something odd.
            var isUrgent: Bool { self != .startup }
        }
        let kind: Kind
        /// What tells the thing from others, the same on every Mac.
        let id: String
        var time: Date
        let what: String, detail: String
        var times: Int, on: [String]
        var reference: String? = nil

        var line: String {
            let title = switch kind { case .malware: "Malware not quarantined"; case .behavior: "Malicious behavior not blocked"; case .startup: "New startup item" }
            return "- \(title): \(what), \(detail); \(kind == .startup ? "" : AccessCheck.count(times, "time", "times") + " ")on \(AccessCheck.count(on.count, "Mac", "Macs")): "
                + on.prefix(FleetInventory.namedDevices).joined(separator: ", ") + (on.count > FleetInventory.namedDevices ? ", …" : "")
                + "; \(kind == .startup ? "first recorded" : "last") \(ISO8601DateFormatter().string(from: time))"
        }
    }

    /// The most one read of detections gives.
    static let detectionPage = 1_000
    /// How long after a Mac enrolled what Kandji records on it is its first inventory rather than news.
    static let settling: TimeInterval = 86_400

    /// Everything to raise from `since` on, newest first, and what could not be read: a tenant without Iru EDR is
    /// refused its two feeds, which leaves the startup items. Only when nothing can be read does it fail.
    static func alerts(since: Date, on service: ServiceClient) async throws -> (alerts: [Alert], failures: [UnreadFeed]) {
        let days = String(Int((Date().timeIntervalSince(since) / 86_400).rounded(.up)) + 1)
        let (found, failures) = try await ServiceAlert.eachFeed([
            ("Malware", {
                struct Page: Decodable { let results: [Threats.Threat]? }
                let page = try await addOn(.threatDetails, edr) {
                    try await service.get(["threat-details"], query: ["classification": "malware", "status": "not_quarantined", "date_range": days,
                                                                      "limit": String(detectionPage), "sort_by": "-detection_date"], as: Page.self)
                }
                return once((page.results ?? []).compactMap { threat in
                    guard threat.classification?.uppercased() == "MALWARE", threat.status?.uppercased() == "NOT_QUARANTINED", let time = time(threat.detection_date) else { return nil }
                    return Alert(kind: .malware, id: "malware:" + (threat.file_hash ?? threat.threat_name ?? "?"), time: time, what: FleetInventory.line(threat.threat_name ?? "?"),
                                 detail: threat.found, times: 1, on: ["\(FleetInventory.line(threat.device_name ?? "?")) (\(threat.device_serial_number ?? "?"))"],
                                 reference: threat.file_hash.map { "malware:" + $0 })
                })
            }),
            ("Malicious behavior", {
                struct Page: Decodable { let results: [BehavioralDetections.Detection]? }
                let page = try await addOn(.behavioralDetections, edr) {
                    try await service.get(["behavioral-detections"], query: ["date_range": days, "limit": String(detectionPage), "sort_by": "-detection_date"], as: Page.self)
                }
                return once((page.results ?? []).compactMap { detection in
                    guard detection.classification?.lowercased() == "malicious", detection.threat_status?.lowercased() != "blocked", let time = time(detection.detection_date) else { return nil }
                    let target = detection.target_process
                    return Alert(kind: .behavior, id: "behavior:\(detection.threat_id ?? "?"):\(target?.sha256 ?? target?.image_path ?? target?.name ?? "?")", time: time,
                                 what: detection.rule, detail: detection.processes,
                                 times: 1, on: ["\(FleetInventory.line(detection.device_info?.name ?? "?")) (\(detection.device_info?.serial_number ?? "?"))"],
                                 reference: detection.threat_id.map { "behavior:" + $0 })
                })
            }),
            ("Startup items", { try await newStartupItems(since: since, on: service) }),
        ])
        return (found.filter { $0.time >= since }.sorted { $0.time > $1.time }, failures)
    }

    /// `alerts`, newest first, with each thing once: when it was last seen, how often and on which Macs.
    private static func once(_ alerts: [Alert]) -> [Alert] {
        var kept: [String: Alert] = [:]
        for alert in alerts {
            guard var first = kept[alert.id] else { kept[alert.id] = alert; continue }
            first.time = max(first.time, alert.time)
            first.times += 1
            if !first.on.contains(alert.on[0]) { first.on += alert.on }
            kept[alert.id] = first
        }
        return Array(kept.values)
    }

    /// The odd startup items no Mac had before `since`, each at the time the first Mac got it.
    private static func newStartupItems(since: Date, on service: ServiceClient) async throws -> [Alert] {
        typealias Record = Prism<StartupItems.Item>
        // The same item is in each person's own folder, so whose it is does not tell it from the rest.
        func identity(_ item: StartupItems.Item) -> String {
            let path = (item.path ?? "").replacingOccurrences(of: #"^/Users/(?!Shared/)[^/]+/"#, with: "~/", options: .regularExpression)
            return ["startup", item.label ?? "", path, item.concerns.joined(separator: ";")].joined(separator: ":")
        }
        let window = try await prism(service, "launch_agents_and_daemons", filter: ["created_at": ["gte": prismTime(since)]], as: StartupItems.Item.self)
        var items: [String: [Record]] = [:]
        for record in window.records where record.item.isSuspect { items[identity(record.item), default: []].append(record) }
        // Whoever made an item chose its label: one too long to ask about counts as never seen, so it cannot stop the read.
        let labels = Set(items.values.compactMap { $0[0].item.label }).filter { !$0.isEmpty && $0.count <= 200 }.sorted()
        for start in stride(from: 0, to: labels.count, by: 50) {
            let known = try await prism(service, "launch_agents_and_daemons", filter: ["label": ["in": Array(labels[start..<min(start + 50, labels.count)])]], as: StartupItems.Item.self)
            for record in known.records where items[identity(record.item)] != nil { items[identity(record.item)]!.append(record) }
        }
        var alerts: [Alert] = [], enrolled: [String: Date?] = [:]
        for (id, records) in items {
            let dated = records.compactMap { record in time(record.device.created_at).map { (record, $0) } }.sorted { $0.1 < $1.1 }
            guard let (first, time) = dated.first, time >= since else { continue }
            if let serial = first.device.serial_number, enrolled[serial] == nil, enrolled.count < FleetInventory.namedDevices * 2 {
                enrolled[serial] = .some(Kandji.time(try await devices(service, ["serial_number": serial], pages: 1).devices.first { $0.serial_number == serial }?.first_enrollment))
            }
            if let serial = first.device.serial_number, let since = enrolled[serial] ?? nil, time < since.addingTimeInterval(settling) { continue }
            let on = dated.map(\.0.device.named).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            alerts.append(Alert(kind: .startup, id: id, time: time, what: first.item.name, detail: first.item.does + " (\(first.item.concerns.joined(separator: "; ")))",
                                times: 1, on: on, reference: first.item.label.map { "startup:" + $0 }))
        }
        return alerts
    }

    // MARK: Pace

    /// Keeps findings that are not urgent to one wake an hour; what is held back comes with the next wake of any kind.
    struct Pace {
        static func gap(_ kind: Alert.Kind) -> TimeInterval { kind.isUrgent ? 0 : 3_600 }
        private var told: Set<String> = [], woke: [Alert.Kind: Date] = [:]

        /// Starts from what there was when Pion opened, which the watch tells from news itself.
        init(_ found: [Alert]) { told = Set(found.map(\.id)) }

        mutating func pass(_ found: [Alert], at now: Date) -> [Alert] {
            told.formIntersection(found.map(\.id))
            let new = found.filter { !told.contains($0.id) }
            guard new.contains(where: { now.timeIntervalSince(woke[$0.kind] ?? .distantPast) >= Self.gap($0.kind) }) else { return found.filter { told.contains($0.id) } }
            for alert in new { woke[alert.kind] = now; told.insert(alert.id) }
            return found
        }
    }

    struct NewSecurityAlerts: ServiceTrigger {
        var tool: String { SecurityAlerts.name }
        /// A Mac away from the network reports late, and a thing seen again within this is not news.
        var lookBack: TimeInterval { 86_400 }
        static let paces = Mutex<[UUID: Pace]>([:])
        /// What a feed missed while it failed is read once it answers, as each check reads a day back.
        static let unread = UnreadFeeds()

        func check(since: Date, on service: ServiceClient) async throws -> [ServiceAlert] { raised(try await alerts(since: since, on: service).alerts) }

        func check(since: Date, on service: ServiceClient, account: UUID) async throws -> [ServiceAlert] {
            let (found, failures) = try await alerts(since: since, on: service)
            let told = try Self.unread.take(failures, since: since, account: account)
            return told + raised(Self.paces.withLock { paces in
                guard paces[account] != nil else { paces[account] = Pace(found); return found }
                return paces[account]!.pass(found, at: Date())
            })
        }

        /// What is urgent counts on each Mac it is on, so it is news again where it spreads.
        private func raised(_ alerts: [Alert]) -> [ServiceAlert] {
            Array(alerts.flatMap { alert in
                alert.kind.isUrgent ? alert.on.map { ServiceAlert(id: alert.id + ":" + $0, time: alert.time, reference: alert.reference) }
                    : [ServiceAlert(id: alert.id, time: alert.time, reference: alert.reference)]
            }.prefix(ServiceAlert.most))
        }
    }

    struct SecurityAlerts: ServiceOperation {
        struct Input: Decodable, Sendable { let since: String? }
        static let name = "security-alerts"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "What needs looking at, newest first, each thing once with the Macs it is on: malware Iru EDR did not quarantine, malicious behavior it did not block, and odd startup items no Mac had before. This is what agents are woken for."
        static let input = JSONSchema.object(["since": .string("The earliest time, in ISO 8601, up to 30 days ago. The last day when left out.")])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let since = try input.since.flatMap { ServiceAlert.time(try ServiceInput.time($0)) } ?? Date().addingTimeInterval(-86_400)
            guard since <= Date(), since > Date().addingTimeInterval(-30 * 86_400 - 60) else { throw ServiceError.input("Give a time in the last 30 days.") }
            let (alerts, failures) = try await Kandji.alerts(since: since, on: service), start = ISO8601DateFormatter().string(from: since)
            var text = alerts.isEmpty ? "Nothing to look at since \(start)." : "\(AccessCheck.count(alerts.count, "alert", "alerts")) since \(start):"
            for alert in alerts.prefix(ReadLimit.most(50)) { text += "\n" + alert.line }
            if alerts.count > ReadLimit.most(50) { text += "\n… \(alerts.count - 50) more: give everything or a later since, or read threats, behavioral-detections and startup-items." }
            for failure in failures { text += "\n" + failure.line }
            struct Result: Encodable { let since: String, total: Int, alerts: [Alert], notRead: [String] }
            return try ServiceResult(text: text, structured: Result(since: start, total: alerts.count, alerts: Array(alerts.prefix(ReadLimit.most(50))), notRead: failures.map(\.line)))
        }
    }
}
