// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore

/// What is on the Macs of a fleet, as a device manager such as Kandji or Jamf Pro lists it, grouped so that what is odd or
/// on one Mac only stands out. Each service says what its things are and what it cannot list; judging, grouping and
/// listing them is here.
struct FleetInventory: Encodable {
    /// One thing on one Mac, in words.
    struct Record {
        /// What tells Macs apart, as two may share a name, and the Mac as it is named to a bot.
        let key: String, mac: String
        /// When the service first recorded it, where it says.
        var recorded: String?
        let name: String, detail: String, concerns: [String]
    }

    /// One thing as found across the fleet: the same on every device it is on.
    struct Found: Encodable {
        let name: String, detail: String, concerns: [String]
        var devices: Int, on: [String], firstRecorded: String?

        var line: String {
            "- \(name)\(detail); on \(AccessCheck.count(devices, "Mac", "Macs")): \(on.joined(separator: ", "))" + (devices > on.count ? ", …" : "")
                + (firstRecorded.map { "; first recorded \($0.prefix(10))" } ?? "") + (concerns.isEmpty ? "" : ": " + concerns.joined(separator: "; "))
        }
    }

    /// What narrows an inventory read.
    struct Input: Decodable, Sendable {
        let serialNumber: String?, name: String?, days: Int?, all: Bool?, limit: Int?
        var listed: Int { get throws { try ReadLimit.listed(limit, 50, maximum: 200, "List between 1 and 200.") } }
        /// The name asked for, if any.
        var asked: String? {
            get throws {
                guard let name = name?.trimmingCharacters(in: .whitespaces) else { return nil }
                guard (1...200).contains(name.count), !name.contains(where: \.isNewline) else { throw ServiceError.input("Give the name on one line.") }
                return name
            }
        }
    }

    let records: Int, complete: Bool, macs: Int, different: Int, toLookAt: Int
    /// How many Macs were read that list nothing of the kind, for a service that gives those too.
    let macsListingNone: Int?
    let items: [Found]

    /// The input of an inventory read. `days` is left out for a service that does not say when it first recorded a thing.
    static func schema(name: String, days: String? = nil, all: String? = nil) -> JSONSchema {
        var fields: [String: JSONSchema] = [
            "serialNumber": .string("Only on the Mac with this serial number. Every Mac when left out."),
            "name": .string(name),
            "limit": .integer("How many to list, at most. 50 when left out.", minimum: 1, maximum: 200),
        ]
        if let days { fields["days"] = .integer(days, minimum: 1, maximum: 365) }
        if let all { fields["all"] = .boolean(all) }
        return .object(fields)
    }

    /// The most devices named for one thing.
    static var namedDevices: Int { ReadLimit.most(10) }

    /// `records` as the things they are, those with most to look at first, then those on fewest devices.
    private static func found(_ records: [Record]) -> [Found] {
        var found: [String: Found] = [:], seen: [String: Set<String>] = [:]
        for record in records {
            let key = [record.name, record.detail, record.concerns.joined()].joined(separator: "\u{0}")
            if found[key] == nil { found[key] = Found(name: record.name, detail: record.detail, concerns: record.concerns, devices: 0, on: [], firstRecorded: nil) }
            if let time = record.recorded { found[key]!.firstRecorded = min(found[key]!.firstRecorded ?? time, time) }
            guard seen[key, default: []].insert(record.key).inserted else { continue }
            found[key]!.devices += 1
            if found[key]!.on.count < namedDevices { found[key]!.on.append(record.mac) }
        }
        return found.values.sorted {
            $0.concerns.count != $1.concerns.count ? $0.concerns.count > $1.concerns.count
                : $0.devices != $1.devices ? $0.devices < $1.devices : ($0.name, $0.detail) < ($1.name, $1.detail)
        }
    }

    /// An inventory read as its result: how much there is, then what it found. `service` listed it, `things` names them,
    /// one and several, and `narrowing` is what would make a read cut short read less.
    static func result(_ records: [Record], complete: Bool, _ input: Input, service: String, _ things: (one: String, many: String), narrowing: String,
                       macsListingNone: Int? = nil, note: String? = nil) throws -> ServiceResult {
        let items = found(records), macs = Set(records.map(\.key)).count, odd = items.filter { !$0.concerns.isEmpty }.count
        let limit = try input.listed, since = input.days.map { " first recorded in the last \(AccessCheck.count($0, "day", "days"))" } ?? ""
        var text: String
        if items.isEmpty, !complete {
            text = "No such \(things.many) in the records read, which are not all of them."
        } else if items.isEmpty {
            text = "\(service) has no \(input.serialNumber == nil && input.name == nil ? "" : "such ")\(things.many)\(since)."
        } else {
            text = "\(AccessCheck.count(records.count, "record", "records")) on \(AccessCheck.count(macs, "Mac", "Macs")): "
                + "\(items.count) different \(items.count == 1 ? things.one : things.many)\(since), \(odd) with something to look at."
            text += "\n" + items.prefix(limit).map(\.line).joined(separator: "\n")
            if items.count > limit { text += "\n… \(items.count - limit) more: raise limit, or give a name, serialNumber or everything." }
        }
        if let note { text += "\n" + note }
        if !complete { text += "\nStopped before every record was read, so counts of Macs are too low: give everything to read the rest, or \(narrowing) to read less." }
        return try ServiceResult(text: text, structured: FleetInventory(records: records.count, complete: complete, macs: macs, different: items.count, toLookAt: odd,
                                                                        macsListingNone: macsListingNone, items: Array(items.prefix(limit))))
    }

    // MARK: Judging

    /// Text a device reports, on one line and no longer than `limit`: whoever put a thing on a Mac chose its name, which
    /// must not pass for a line of Pion's own.
    static func line(_ text: String, limit: Int = 300) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > limit ? line.prefix(limit) + "…" : line
    }

    static let hiddenFolder = "in a hidden folder"

    /// Where in `path` software that belongs on a Mac is seldom kept, said in words.
    static func oddPlaces(_ path: String) -> [String] {
        var odd: [String] = []
        if ["/tmp/", "/private/tmp/", "/var/tmp/", "/private/var/tmp/"].contains(where: path.contains) { odd.append("in a temporary folder") }
        if path.contains("/Users/Shared/") { odd.append("in /Users/Shared") }
        if path.contains("/Downloads/") { odd.append("in Downloads") }
        if path.contains("/.") { odd.append(hiddenFolder) }
        return odd
    }

    /// macOS's own accounts without the underscore the rest start with.
    private static let systemAccounts: Set<String> = ["root", "daemon", "nobody"]

    /// Whether an account is not one macOS makes for itself.
    static func isPersons(_ username: String?) -> Bool { username.map { !$0.hasPrefix("_") && !systemAccounts.contains($0) } ?? true }

    static func accountConcerns(administrator: Bool, hidden: Bool, uid: Int?) -> [String] {
        (administrator ? ["administrator"] : []) + (hidden ? ["hidden from the login window"] : [])
            + (uid.map { $0 < 500 } == true ? ["uid below 500, as system accounts have"] : [])
    }

    static func account(_ username: String?, fullName: String?) -> String {
        line(username ?? "?") + (fullName.flatMap { $0.isEmpty ? nil : " (\(line($0)))" } ?? "")
    }

    static func systemAccountsNote(_ omitted: Int) -> String? {
        omitted == 0 ? nil : "\(AccessCheck.count(omitted, "system account", "system accounts")) left out."
    }
}
