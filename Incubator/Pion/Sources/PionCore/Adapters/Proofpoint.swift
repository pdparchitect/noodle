// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections
import Synchronization

/// Proofpoint Targeted Attack Protection: the threats in mail it delivered or blocked, and the clicks on them,
/// read with a service principal and its secret. check-access reads the last minute of the SIEM API once.
///
/// The tool's guide is Incubator/Pion/docs/tools/proofpoint-tap.md. Change it with the setup steps or operations here.
public enum Proofpoint {
    public static let preset = ToolDefinition(
        id: "4dc2d401-b944-4add-b211-1ce69fdd48b5", name: "Proofpoint TAP", summary: "Malicious messages delivered and blocked, and who clicked their links.",
        defaultInstructions: """
        Use Proofpoint TAP to see the email threats Proofpoint recorded: siem-events lists messages with threats that \
        were delivered or blocked, with sender, recipients, subject and the threat; and clicks on threat links that \
        were permitted or blocked, with who clicked and from where. It reads the last hour, or from since to until. \
        When woken, give the note's since and leave until out, as what it names may have been recorded later than its \
        time. Record each finding as evidence. These tools only read: recommend pulling a message or blocking a sender \
        to the champion. When a tool is refused, run check-access and tell the champion exactly what it says to change.

        ## Caveats

        - You are woken only for what reached people: a threat message delivered or a click permitted. Read siem-events \
        for what was blocked.
        - Proofpoint keeps seven days. Anything older, and anything missed while Pion was closed for longer, has to be \
        looked up in the TAP Dashboard by the champion.
        - since and until go by when Proofpoint recorded something, not when the mail arrived: mail found to be a threat \
        hours later is listed with its delivery time, so a message can be older than the window you asked for.
        - One call reads at most 24 hours; for more, ask a day at a time. Each hour is one of the 1,800 requests \
        Proofpoint allows in 24 hours, which the alert watch shares: keep windows narrow.
        - Only mail and clicks with threats are listed, never ordinary mail: finding none of someone's mail does not mean \
        they received none.
        """,
        iconName: "proofpoint",
        configuration: .connection(.init(endpoint: URL(string: "https://tap-api-v2.proofpoint.com/v2")!, tokenHeader: "Authorization", tokenScheme: "Basic",
                                  composedToken: ComposedToken(first: "Service Principal", second: "Secret", format: .basic), adapter: "proofpoint")),
        setup: setup)

    static let setup = [
        "In the TAP Dashboard, open **Settings › Connected Applications** and choose **Create New Credential**.",
        "Name it, such as Pion, and copy the **Service Principal** and **Secret** here; the secret is shown only once. Then ask an agent to run check-access.",
    ]

    public static let adapter = OperationAdapter(operations: [SIEMEvents(), CheckAccess()], trigger: ThreatsThrough())

    /// Proofpoint keeps this long, less a little so the clocks may differ.
    static let kept: TimeInterval = 7 * 86_400 - 300
    /// The longest one request may ask for.
    static let hour: TimeInterval = 3_600

    struct Threat: Codable { let threat: String?, classification: String?, threatStatus: String? }
    struct Message: Codable {
        let GUID: String?, messageTime: String?, sender: String?, recipient: [String]?, subject: String?, senderIP: String?, threatsInfoMap: [Threat]?
    }
    struct Click: Codable { let id: String?, clickTime: String?, recipient: String?, url: String?, classification: String?, clickIP: String? }
    struct Events: Codable { var messagesDelivered: [Message]?, messagesBlocked: [Message]?, clicksPermitted: [Click]?, clicksBlocked: [Click]? }

    /// What Proofpoint recorded from `since` to `until`, or to now, read an hour at a time from the latest back. The last
    /// hour is asked for as Proofpoint's own clock has it, and the hours before reach a little into it, as the two
    /// clocks may differ; what two requests both give counts once.
    static func events(since: Date, until: Date? = nil, on service: ServiceClient) async throws -> Events {
        let now = Date(), format = ISO8601DateFormatter()
        var asked: [[String: String?]] = [], end = until ?? now
        if until == nil {
            asked.append(["sinceSeconds": String(Int(min(hour, max(60, now.timeIntervalSince(since).rounded(.up)))))])
            end = now.addingTimeInterval(120 - hour)
        }
        while end > since {
            // A request may not ask for less than half a minute.
            let start = min(max(since, end.addingTimeInterval(-hour)), end.addingTimeInterval(-60))
            asked.append(["interval": format.string(from: start) + "/" + format.string(from: end)])
            end = start
        }
        var found = Events(messagesDelivered: [], messagesBlocked: [], clicksPermitted: [], clicksBlocked: []), seen = Set<String>()
        func new<Item>(_ items: [Item]?, _ id: (Item) -> String?) -> [Item] { (items ?? []).filter { id($0).map { seen.insert($0).inserted } ?? true } }
        for query in asked {
            let answer = try await service.get(["siem", "all"], query: query.merging(["format": "json"]) { $1 }, as: Events.self)
            found.messagesDelivered! += new(answer.messagesDelivered, \.GUID)
            found.messagesBlocked! += new(answer.messagesBlocked, \.GUID)
            found.clicksPermitted! += new(answer.clicksPermitted, \.id)
            found.clicksBlocked! += new(answer.clicksBlocked, \.id)
        }
        return found
    }

    /// Threat messages delivered and clicks on threat links permitted: those that reached people, not those blocked.
    struct ThreatsThrough: ServiceTrigger {
        var tool: String { SIEMEvents.name }
        /// Enough to overlap, as Proofpoint's range is when it recorded something, and little enough that a quiet check
        /// is one request of the day's 1,800.
        var lookBack: TimeInterval { 1_800 }
        /// What each account's checks returned lately, by ID, with when. A message can be recorded long after its time,
        /// which the watch, going by that time, would take for new at each check until it leaves the window.
        static let told = Mutex<[UUID: [String: Date]]>([:])

        func check(since: Date, on service: ServiceClient) async throws -> [ServiceAlert] {
            let from = max(since, Date().addingTimeInterval(-kept)), events = try await events(since: from, on: service)
            let threats = (events.messagesDelivered ?? []).map { ($0.GUID, $0.messageTime) } + (events.clicksPermitted ?? []).map { ($0.id, $0.clickTime) }
            return Array(threats.compactMap { id, time in
                // Dated within what was read, so one recorded long after its time is not taken for something already seen.
                guard let id, let time = ServiceAlert.time(time) else { return nil }
                return ServiceAlert(id: id, time: max(time, from))
            }.sorted { $0.time > $1.time }.prefix(ServiceAlert.most))
        }

        func check(since: Date, on service: ServiceClient, account: UUID) async throws -> [ServiceAlert] {
            let found = try await check(since: since, on: service), now = Date()
            return Self.told.withLock { told in
                let before = (told[account] ?? [:]).filter { now.timeIntervalSince($0.value) < 86_400 }
                told[account] = before.merging(found.map { ($0.id, now) }) { $1 }
                return found.filter { before[$0.id] == nil }
            }
        }
    }
}

extension Proofpoint {
    struct SIEMEvents: ServiceOperation {
        struct Input: Decodable, Sendable { let since: String?, until: String? }
        static let name = "siem-events"
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "Threat messages delivered and blocked, and clicks on threat links permitted and blocked, that Proofpoint recorded in the last hour or in a window of up to 24 hours within the last seven days."
        static let input = JSONSchema.object([
            "since": .string("The earliest time Proofpoint recorded it, in ISO 8601, up to seven days ago. An hour before until when left out."),
            "until": .string("The latest, in ISO 8601, at most 24 hours after since. Now when left out."),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let now = Date(), until = try input.until.flatMap { ServiceAlert.time(try ServiceInput.time($0)) }
            let since = try input.since.flatMap { ServiceAlert.time(try ServiceInput.time($0)) } ?? (until ?? now).addingTimeInterval(-hour)
            guard since < until ?? now, until ?? now <= now.addingTimeInterval(60) else { throw ServiceError.input("Give a since before until, and neither in the future.") }
            guard since >= now.addingTimeInterval(-kept) else { throw ServiceError.input("Proofpoint keeps seven days: give a later since.") }
            guard (until ?? now).timeIntervalSince(since) <= 86_400 + 60 else {
                throw ServiceError.input("One call reads at most 24 hours: give until, and ask a day at a time.")
            }
            let events = try await Proofpoint.events(since: since, until: until, on: service)
            func message(_ item: Message, _ outcome: String) -> String {
                let threats = (item.threatsInfoMap ?? []).map { "\($0.classification ?? "threat") \($0.threat ?? "")" }
                return "\(item.messageTime ?? "?") \(outcome): \"\(item.subject ?? "")\" from \(item.sender ?? "?")\(item.senderIP.map { " (\($0))" } ?? "") to \((item.recipient ?? []).joined(separator: ", ")) — \(threats.joined(separator: "; "))"
            }
            func click(_ item: Click, _ outcome: String) -> String {
                "\(item.clickTime ?? "?") \(item.recipient ?? "?") clicked \(item.url ?? "?") (\(item.classification ?? "threat"), \(outcome))\(item.clickIP.map { " from \($0)" } ?? "")"
            }
            // What reached people first, so what was blocked never crowds it out.
            let lines = (events.messagesDelivered ?? []).map { message($0, "delivered") } + (events.clicksPermitted ?? []).map { click($0, "permitted") }
                + (events.messagesBlocked ?? []).map { message($0, "blocked") } + (events.clicksBlocked ?? []).map { click($0, "blocked") }
            let window = "\(ISO8601DateFormatter().string(from: since)) to \(ISO8601DateFormatter().string(from: until ?? now))"
            var text = lines.isEmpty ? "No threats recorded from \(window)." : lines.prefix(40).joined(separator: "\n")
            if lines.count > 40 { text += "\n… \(lines.count - 40) more in the structured result." }
            return try ServiceResult(text: text, structured: events)
        }
    }
}

extension Proofpoint {
    static let fixes = AccessCheck.Fixes(
        rejected: "Proofpoint did not accept the service principal and secret: they are wrong, or the credential was deleted or has expired. Create a new credential under Settings › Connected Applications in the TAP Dashboard and enter both again in Settings › Tools.",
        forbidden: "Proofpoint accepted the credential but it may not read this organisation's data: create the credential in the TAP Dashboard of the organisation agents should read.",
        rateLimited: "the credential has used Proofpoint's 1,800 requests in the last 24 hours: wait for the oldest to age out.")

    /// Reads the last minute of the SIEM API once, the only part the tool reads, and counts what it holds.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "Tries the credential once with a read of the last minute of threats and clicks, and says whether it works and, if not, what to change. It sends only that read, which counts toward Proofpoint's daily limit of SIEM API requests."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(Proofpoint.fixes)
            struct Item: Decodable {}
            struct Answer: Decodable { let messagesDelivered: [Item]?, messagesBlocked: [Item]?, clicksPermitted: [Item]?, clicksBlocked: [Item]? }
            await check.probe("SIEM API") {
                let answer = try await service.get(["siem", "all"], query: ["format": "json", "sinceSeconds": "60"], as: Answer.self)
                let messages = (answer.messagesDelivered ?? []).count + (answer.messagesBlocked ?? []).count
                let clicks = (answer.clicksPermitted ?? []).count + (answer.clicksBlocked ?? []).count
                return "\(AccessCheck.count(messages, "threat message", "threat messages")) and \(AccessCheck.count(clicks, "click", "clicks")) in the last minute"
            }
            return try check.result()
        }
    }
}
