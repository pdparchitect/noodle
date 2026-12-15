import Foundation
import NoodleCore
import NoodleToolConnections

/// What Kandji's Prism keeps about every Mac (startup items, apps, system extensions, app permissions and local users),
/// read across the fleet so that what is odd or on one Mac only stands out, and what Iru EDR and Vulnerability Management
/// found, for tenants that have them. Prism says when it first recorded each thing, so "what is new" is asked of it.
extension Kandji {

    // MARK: Prism

    /// The most pages of a category one call reads as a rule, 30,000 records; what is rare is only known from a whole
    /// fleet, so a read cut short says so.
    static var prismPages: Int { ReadLimit.most(100) }

    /// The device a record is on, as every category gives it.
    struct PrismDevice: Decodable {
        let device_id: String?, serial_number: String?, created_at: String?
        /// The device's name, as v1 and v2 call it.
        private let device__name: String?, device_name: String?
        private var name: String? { device__name ?? device_name }
        var named: String { "\(Kandji.line(name ?? device_id ?? "?")) (\(serial_number ?? "no serial number"))" }
        /// What tells devices apart, as two may share a name.
        var key: String { device_id ?? serial_number ?? name ?? "?" }
    }

    /// A record: one thing on one device.
    struct Prism<Item: Decodable>: Decodable {
        let device: PrismDevice, item: Item
        init(from decoder: Decoder) throws { device = try PrismDevice(from: decoder); item = try Item(from: decoder) }
    }

    struct PrismPage<Item: Decodable>: Decodable { let data: [Prism<Item>]?, cursor: String? }
    /// A page's records by field name, whatever they are of.
    private struct PrismFields: Decodable { let data: [[String: CellValue]]? }

    /// What `v1` reads, or `v2` when the token may not use v1: Iru lists Prism's permissions once for each, and a token
    /// with either may read it. A refusal of both is v1's, unless v2 says it is the permission that is missing.
    static func eitherVersion<Answer>(_ v1: () async throws -> Answer, _ v2: () async throws -> Answer) async throws -> Answer {
        let refusal: ServiceError
        do { return try await v1() }
        catch ServiceError.rejected(let reason) { refusal = .rejected(reason) }
        catch ServiceError.forbidden(let reason) { refusal = .forbidden(reason) }
        do { return try await v2() } catch ServiceError.rejected, ServiceError.notFound { throw refusal }
    }

    /// A page of `category` through v2, and the cursor of the next, which it gives in a Link header.
    static func prism2(_ service: ServiceClient, _ category: String, query: [String: String?], repeated: [String: [String]] = [:]) async throws -> (data: Data, next: String?) {
        let (data, response) = try await service.at(host: service.base.host ?? "")
            .exchange(["api", "v2", "prism", category.replacingOccurrences(of: "_", with: "-")],
                      query: query.merging(["device_family": "Mac"]) { $1 }, repeated: repeated)
        let next = response.value(forHTTPHeaderField: "Link")?.components(separatedBy: ",").first { $0.contains("rel=\"next\"") }
            .flatMap { $0.firstMatch(of: /<([^>]*)>/) }.flatMap { URLComponents(string: String($0.1)) }
        return (data, next?.queryItems?.first { $0.name == "cursor" }?.value)
    }

    /// Every record of `category` on Macs that `filter` lets through, page by page, and whether every one was read.
    static func prism<Item: Decodable>(_ service: ServiceClient, _ category: String, filter: [String: Any] = [:],
                                       as: Item.Type = Item.self) async throws -> (records: [Prism<Item>], complete: Bool) {
        try await eitherVersion({ try await prismV1(service, category, filter: filter) }, { try await prismV2(service, category, filter: filter) })
    }

    private static func prismV1<Item: Decodable>(_ service: ServiceClient, _ category: String, filter: [String: Any]) async throws -> (records: [Prism<Item>], complete: Bool) {
        let filter = filter.isEmpty ? nil : String(decoding: try JSONSerialization.data(withJSONObject: filter, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        var records: [Prism<Item>] = [], cursor = ""
        for _ in 0..<prismPages {
            let page = try await service.get(["prism", category], query: ["device_families": "Mac", "limit": String(pageSize), "filter": filter, "cursor": cursor], as: PrismPage<Item>.self)
            records += page.data ?? []
            guard let next = page.cursor, !next.isEmpty, page.data?.isEmpty == false else { return (records, true) }
            cursor = next
        }
        return (records, false)
    }

    /// As `prismV1`, `filter` put as v2 takes it. v2 matches text only whole, so part of a name is looked for here, in
    /// more pages, as most of what they hold is left out.
    private static func prismV2<Item: Decodable>(_ service: ServiceClient, _ category: String, filter: [String: Any]) async throws -> (records: [Prism<Item>], complete: Bool) {
        var query: [String: String?] = [:], repeated: [String: [String]] = [:], part: (field: String, text: String)?
        for (field, asked) in filter {
            let asked = asked as? [String: Any]
            if let values = asked?["in"] as? [String] { repeated[field] = values }
            if let time = asked?["gte"] as? String { query[field + "_gte"] = time }
            if let text = (asked?["like"] as? [String])?.first { part = (field, text) }
        }
        var records: [Prism<Item>] = []
        query["limit"] = String(part == nil ? pageSize : 500)
        for _ in 0..<prismPages {
            let (data, next) = try await prism2(service, category, query: query, repeated: repeated)
            do {
                var page = try JSONDecoder().decode(PrismPage<Item>.self, from: data).data ?? []
                if let part {
                    let fields = try JSONDecoder().decode(PrismFields.self, from: data).data ?? []
                    page = zip(page, fields).filter { _, fields in
                        if case .text(let text)? = fields[part.field] { text.localizedCaseInsensitiveContains(part.text) } else { false }
                    }.map(\.0)
                }
                records += page
            } catch { throw ServiceError.unreadable }
            guard let next, !next.isEmpty else { return (records, true) }
            query["cursor"] = next
        }
        return (records, false)
    }

    /// Text a device reports, on one line and no longer than `limit`: whoever put a thing on a Mac chose its name, which
    /// must not pass for a line of Pion's own.
    static func line(_ text: String, limit: Int = 300) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > limit ? line.prefix(limit) + "…" : line
    }

    static func serial(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(value.count), value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw ServiceError.input("Give the serial number as letters and digits.")
        }
        return value
    }

    /// A time as Prism's filters take it, with a fraction of a second.
    static func prismTime(_ date: Date) -> String { ISO8601DateFormatter().string(from: date).replacingOccurrences(of: "Z", with: ".000Z") }

    /// What narrows an inventory read.
    struct InventoryInput: Decodable, Sendable {
        let serialNumber: String?, name: String?, days: Int?, all: Bool?, limit: Int?
        var listed: Int { get throws { try ReadLimit.listed(limit, 50, maximum: 200, "List between 1 and 200.") } }

        func filter(name field: String, time: String) throws -> [String: Any] {
            _ = try listed
            var filter: [String: Any] = [:]
            if let serialNumber { filter["serial_number"] = ["in": [try Kandji.serial(serialNumber).uppercased()]] }
            if let name {
                let name = name.trimmingCharacters(in: .whitespaces)
                guard (1...200).contains(name.count), !name.contains(where: \.isNewline) else { throw ServiceError.input("Give the name on one line.") }
                filter[field] = ["like": [name]]
            }
            if let days {
                guard (1...365).contains(days) else { throw ServiceError.input("Give days between 1 and 365.") }
                filter[time] = ["gte": Kandji.prismTime(Date().addingTimeInterval(-Double(days) * 86_400))]
            }
            return filter
        }
    }

    static func inventorySchema(name: String, days: String = "Only what Kandji first recorded in the last so many days. A Mac enrolled in that time has everything new.",
                                all: String? = nil) -> JSONSchema {
        var fields: [String: JSONSchema] = [
            "serialNumber": .string("Only on the Mac with this serial number. Every Mac when left out."),
            "name": .string(name),
            "days": .integer(days, minimum: 1, maximum: 365),
            "limit": .integer("How many to list, at most. 50 when left out.", minimum: 1, maximum: 200),
        ]
        if let all { fields["all"] = .boolean(all) }
        return .object(fields)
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

    /// The most devices named for one thing.
    static var namedDevices: Int { ReadLimit.most(10) }

    /// `records` as the things they are, those with most to look at first, then those on fewest devices.
    static func found<Item>(_ records: [Prism<Item>], _ describe: (Item) -> (name: String, detail: String, concerns: [String])) -> [Found] {
        var found: [String: Found] = [:], seen: [String: Set<String>] = [:]
        for record in records {
            let thing = describe(record.item), key = [thing.name, thing.detail, thing.concerns.joined()].joined(separator: "\u{0}")
            if found[key] == nil { found[key] = Found(name: thing.name, detail: thing.detail, concerns: thing.concerns, devices: 0, on: [], firstRecorded: nil) }
            if let time = record.device.created_at { found[key]!.firstRecorded = min(found[key]!.firstRecorded ?? time, time) }
            guard seen[key, default: []].insert(record.device.key).inserted else { continue }
            found[key]!.devices += 1
            if found[key]!.on.count < namedDevices { found[key]!.on.append(record.device.named) }
        }
        return found.values.sorted {
            $0.concerns.count != $1.concerns.count ? $0.concerns.count > $1.concerns.count
                : $0.devices != $1.devices ? $0.devices < $1.devices : ($0.name, $0.detail) < ($1.name, $1.detail)
        }
    }

    struct Inventory: Encodable { let records: Int, complete: Bool, macs: Int, different: Int, toLookAt: Int, items: [Found] }

    /// An inventory read as its result: how much there is, then what it found. `things` names them, one and several.
    static func inventory<Item>(_ read: (records: [Prism<Item>], complete: Bool), _ input: InventoryInput, _ things: (one: String, many: String), note: String? = nil,
                                _ describe: (Item) -> (name: String, detail: String, concerns: [String])) throws -> ServiceResult {
        let items = found(read.records, describe), macs = Set(read.records.map(\.device.key)).count, odd = items.filter { !$0.concerns.isEmpty }.count
        let limit = try input.listed, since = input.days.map { " first recorded in the last \(AccessCheck.count($0, "day", "days"))" } ?? ""
        var text: String
        if items.isEmpty, !read.complete {
            text = "No such \(things.many) in the records read, which are not all of them."
        } else if items.isEmpty {
            text = "Kandji has no \(input.serialNumber == nil && input.name == nil ? "" : "such ")\(things.many)\(since)."
        } else {
            text = "\(AccessCheck.count(read.records.count, "record", "records")) on \(AccessCheck.count(macs, "Mac", "Macs")): "
                + "\(items.count) different \(items.count == 1 ? things.one : things.many)\(since), \(odd) with something to look at."
            text += "\n" + items.prefix(limit).map(\.line).joined(separator: "\n")
            if items.count > limit { text += "\n… \(items.count - limit) more: raise limit, or give a name, serialNumber or everything." }
        }
        if let note { text += "\n" + note }
        if !read.complete { text += "\nStopped before every record was read, so counts of Macs are too low: give everything to read the rest, or serialNumber, name or days to read less." }
        return try ServiceResult(text: text, structured: Inventory(records: read.records.count, complete: read.complete, macs: macs, different: items.count,
                                                                   toLookAt: odd, items: Array(items.prefix(limit))))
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

    // MARK: Startup items

    struct StartupItems: ServiceOperation {
        typealias Input = InventoryInput
        struct Item: Decodable {
            let path: String?, label: String?, program: String?, program_arguments: String?, run_at_load: Bool?, disabled: Bool?, is_disabled: Bool?

            var name: String { Kandji.line(label ?? path ?? "?") }
            private var command: String { [program, program_arguments].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ") }
            var does: String {
                "\(Kandji.line(path ?? "?")), runs \(command.isEmpty ? "?" : Kandji.line(command))" + (disabled == true || is_disabled == true ? ", disabled" : "")
            }

            /// What is odd about it, for a person or agent to judge.
            var concerns: [String] { strong + weak }
            /// Whether it is odd enough to raise unasked: scripts and hidden folders alone are how developers' tools start.
            var isSuspect: Bool { !strong.isEmpty || weak.count > 1 }

            private var strong: [String] {
                var found: [String] = []
                if label?.hasPrefix("com.apple.") == true, path?.hasPrefix("/System/") != true { found.append("named as Apple's but outside /System") }
                if ["http://", "https://", "base64", "curl "].contains(where: command.contains) { found.append("fetches or decodes something as it starts") }
                return found + Kandji.oddPlaces(command).filter { $0 != Kandji.hiddenFolder }
            }
            private var weak: [String] {
                let start = program?.isEmpty == false ? program! : program_arguments?.components(separatedBy: ", ").first ?? ""
                let runner = start.split(separator: "/").last.map(String.init) ?? ""
                return (StartupItems.interpreters.contains(runner) ? ["runs through \(runner)"] : []) + Kandji.oddPlaces(command).filter { $0 == Kandji.hiddenFolder }
            }
        }
        static let name = "startup-items"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "Everything that starts by itself on the Macs (launch agents and daemons): what each runs, how many Macs have it and when Kandji first recorded it, those that look odd or are on fewest Macs first. Give days for what is new. Kandji does not say who signed them."
        static let input = Kandji.inventorySchema(name: "Only items whose label contains this, such as com.example.")
        /// Programs that run whatever they are given.
        static let interpreters: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "osascript", "python", "python3", "perl", "ruby", "node", "curl", "env"]

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let read = try await Kandji.prism(service, "launch_agents_and_daemons", filter: input.filter(name: "label", time: "created_at"), as: Item.self)
            return try Kandji.inventory(read, input, ("startup item", "startup items")) { ($0.name, ", " + $0.does, $0.concerns) }
        }
    }

    // MARK: Apps and system extensions

    struct Apps: ServiceOperation {
        typealias Input = InventoryInput
        struct Item: Decodable {
            let name: String?, path: String?, version: String?, obtained_from: String?, signature: String?, ad_hoc_code_signed: Bool?, developer_name: String?, team_id: String?
        }
        static let name = "apps"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "The apps on the Macs: version, where each is, who signed it, how many Macs have it and when Kandji first recorded it, unsigned, oddly placed and rare ones first. Give days for what is new, or a name to find one app."
        static let input = Kandji.inventorySchema(name: "Only apps whose name contains this.")

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let read = try await Kandji.prism(service, "apps", filter: input.filter(name: "name", time: "created_at"), as: Item.self)
            return try Kandji.inventory(read, input, ("app", "apps")) { item in
                let source = item.obtained_from?.lowercased() ?? "", path = item.path ?? ""
                var concerns: [String] = []
                if item.signature?.isEmpty != false, !source.contains("apple"), !source.contains("app store") { concerns.append("no signature recorded") }
                if item.ad_hoc_code_signed == true { concerns.append("ad hoc signed") }
                if source == "unknown" { concerns.append("from an unknown source") }
                concerns += Kandji.oddPlaces(path)
                let developer = [item.developer_name.map { Kandji.line($0) }, item.team_id.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
                return ([item.name ?? "?", item.version].compactMap { $0 }.map { Kandji.line($0) }.joined(separator: " "),
                        ", \(Kandji.line(path))" + (developer.isEmpty ? "" : ", " + developer), concerns)
            }
        }
    }

    struct SystemExtensions: ServiceOperation {
        typealias Input = InventoryInput
        struct Item: Decodable {
            let name: String?, identifier: String?, state: String?, short_version: String?, categories: String?, team_id: String?, is_mdm_managed: Bool?
        }
        static let name = "system-extensions"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "The system extensions on the Macs, which can see or filter files, processes and network traffic: what each is for, its team, its state and how many Macs have it, those MDM does not allow first. Give days for what is new."
        static let input = Kandji.inventorySchema(name: "Only extensions whose name contains this.")

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let read = try await Kandji.prism(service, "system_extensions", filter: input.filter(name: "name", time: "created_at"), as: Item.self)
            return try Kandji.inventory(read, input, ("system extension", "system extensions")) { item in
                let kind = item.categories?.replacingOccurrences(of: "com.apple.system_extension.", with: "")
                let parts = [item.identifier, item.team_id.map { "team " + $0 }, kind, item.state].compactMap { $0 }.map { Kandji.line($0) }
                return ([item.name ?? item.identifier ?? "?", item.short_version].compactMap { $0 }.map { Kandji.line($0) }.joined(separator: " "),
                        parts.map { ", " + $0 }.joined(), item.is_mdm_managed == false ? ["not allowed by MDM"] : [])
            }
        }
    }

    // MARK: App permissions and local users

    struct AppPermissions: ServiceOperation {
        typealias Input = InventoryInput
        struct Item: Decodable { let service: String?, application: String?, client_type: String?, status: String?, status_reason: String? }
        static let name = "app-permissions"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection, .audit]
        static let summary = "The privacy permissions given on the Macs (TCC): which apps and programs may read every file, record the screen, control the Mac, watch the keyboard, or use the camera or microphone, whether a person or MDM allowed it, and on how many Macs. Give days for those changed lately."
        static let input = Kandji.inventorySchema(name: "Only apps whose bundle ID or path contains this.", days: "Only permissions changed in the last so many days.",
                                                  all: "Also list permissions denied and less sensitive ones, such as Bluetooth.")
        /// The permissions that reach what people type, see and keep.
        static let sensitive = ["AllFiles", "ScreenCapture", "Accessibility", "ListenEvent", "PostEvent", "Microphone", "Camera", "SysAdminFiles", "EndpointSecurity", "AppleEvents"]

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let read = try await Kandji.prism(service, "transparency_database", filter: input.filter(name: "application", time: "last_modified"), as: Item.self)
            let shown = input.all == true ? read.records : read.records.filter { record in
                let service = record.item.service?.replacingOccurrences(of: " ", with: "") ?? ""
                return record.item.status?.lowercased() != "denied" && Self.sensitive.contains { service.localizedCaseInsensitiveContains($0) }
            }
            let omitted = read.records.count - shown.count
            let note = omitted == 0 ? nil : "\(AccessCheck.count(omitted, "other", "others")), denied or less sensitive, left out: give all to list them."
            // The time asked for is when a permission changed, which the records' own time is not.
            return try Kandji.inventory((shown, read.complete), InventoryInput(serialNumber: input.serialNumber, name: input.name, days: nil, all: input.all, limit: input.limit),
                                        ("app permission", "app permissions"), note: note) { item in
                let application = item.application ?? "?"
                var concerns = item.client_type?.lowercased().contains("path") == true ? ["given to a program by its path, not to an app"] : []
                if application.hasPrefix("/") { concerns += Kandji.oddPlaces(application) }
                return (Kandji.line(application), ": \([item.service, item.status].compactMap { $0 }.joined(separator: " "))" + (item.status_reason.map { ", " + $0 } ?? ""), concerns)
            }
        }
    }

    struct LocalUsers: ServiceOperation {
        typealias Input = InventoryInput
        struct Item: Decodable { let username: String?, full_name: String?, uid: Double?, type: String?, hidden_user: Bool? }
        static let name = "local-users"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection, .audit]
        static let summary = "The local accounts on the Macs, leaving out macOS's own: administrators, hidden accounts and those numbered as system accounts first, with the Macs each is on and when Kandji first recorded it. Give days for new accounts."
        static let input = Kandji.inventorySchema(name: "Only accounts whose username contains this.")
        /// macOS's own accounts without the underscore the rest start with.
        static let system: Set<String> = ["root", "daemon", "nobody"]

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let read = try await Kandji.prism(service, "local_users", filter: input.filter(name: "username", time: "created_at"), as: Item.self)
            let people = read.records.filter { record in record.item.username.map { !$0.hasPrefix("_") && !Self.system.contains($0) } ?? true }
            let omitted = read.records.count - people.count
            return try Kandji.inventory((people, read.complete), input, ("local account", "local accounts"),
                                        note: omitted == 0 ? nil : "\(AccessCheck.count(omitted, "system account", "system accounts")) left out.") { item in
                var concerns: [String] = []
                if item.type?.lowercased().hasPrefix("admin") == true { concerns.append("administrator") }
                if item.hidden_user == true { concerns.append("hidden from the login window") }
                if let uid = item.uid, uid < 500 { concerns.append("uid below 500, as system accounts have") }
                let name = Kandji.line(item.username ?? "?") + (item.full_name.flatMap { $0.isEmpty ? nil : " (\(Kandji.line($0)))" } ?? "")
                return (name, (item.uid.map { ", uid \(Int($0))" } ?? "") + (item.type.map { ", " + $0 } ?? ""), concerns)
            }
        }
    }

    // MARK: EDR

    /// A read of a part of Kandji the tenant pays for separately, its refusal naming both the permission and the part.
    static func addOn<Answer>(_ permission: Permission, _ product: String, _ read: () async throws -> Answer) async throws -> Answer {
        do { return try await read() } catch ServiceError.forbidden, ServiceError.notFound {
            throw ServiceError.input("Kandji would not give this: either the token lacks \(permission.rawValue), to tick under Account Menu › Access › API tokens, or the tenant does not have Iru's \(product), which is bought separately.")
        }
    }
    static let edr = "Endpoint Detection and Response", vulnerabilityManagement = "Vulnerability Management"

    /// A detection's time as listed: the day and the time to the second.
    static func moment(_ text: String?) -> String { text.map { String($0.prefix(19)).replacingOccurrences(of: "T", with: " ") } ?? "?" }

    struct DetectionInput: Decodable, Sendable {
        let days: Int?, term: String?, limit: Int?

        /// The query, newest first, and how many to list. Iru lists these at addresses it has replaced but whose answers
        /// alone it documents.
        func query() throws -> (days: Int, limit: Int, query: [String: String?]) {
            let days = days ?? 30, limit = try ReadLimit.listed(limit, 50, maximum: 200, "List between 1 and 200.")
            guard (1...365).contains(days) else { throw ServiceError.input("Give days between 1 and 365.") }
            let term = term?.trimmingCharacters(in: .whitespaces)
            if let term, !(1...200).contains(term.count) || term.contains(where: \.isNewline) { throw ServiceError.input("Give term on one line.") }
            return (days, limit, ["date_range": String(days), "term": term, "sort_by": "-detection_date"])
        }

        /// A page of the query: how many, and past how many.
        static func page(_ query: [String: String?], _ size: Int, _ skipped: Int) -> [String: String?] {
            query.merging(["limit": String(size), "offset": skipped == 0 ? nil : String(skipped)]) { $1 }
        }

        static let schema = JSONSchema.object([
            "days": .integer("How many days back to read. 30 when left out.", minimum: 1, maximum: 365),
            "term": .string("Only those whose device name, file hash or path contains this."),
            "limit": .integer("How many to list, at most. 50 when left out.", minimum: 1, maximum: 200),
        ])
    }

    /// The structured result of either kind of detection.
    struct Detections<Item: Encodable>: Encodable { let days: Int, total: Int, detections: [Item] }

    struct Threats: ServiceOperation {
        typealias Input = DetectionInput
        struct Threat: Codable {
            let threat_name: String?, classification: String?, status: String?, process_name: String?, process_owner: String?, device_name: String?
            let device_serial_number: String?, detection_date: String?, file_path: String?, file_hash: String?

            /// The file, what put it there and its hash.
            var found: String {
                [file_path, process_name.map { "by \($0)" + (process_owner.map { " as \($0)" } ?? "") }, file_hash.map { "SHA-256 " + $0 }]
                    .compactMap { $0.map { Kandji.line($0) } }.joined(separator: ", ")
            }
        }
        static let name = "threats"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "The malware and potentially unwanted files Iru EDR found, newest first: the device, file, hash and process, and whether each was quarantined. Needs Iru EDR."
        static let input = DetectionInput.schema

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            struct Page: Decodable { let count: Int?, malware_count: Int?, pup_count: Int?, results: [Threat]? }
            let (days, limit, query) = try input.query()
            var first: Page?
            let threats = try await ReadLimit.pages(limit, size: detectionPage) { size, skipped in
                let page = try await Kandji.addOn(.threatDetails, Kandji.edr) {
                    try await service.get(["threat-details"], query: DetectionInput.page(query, size, skipped), as: Page.self)
                }
                first = first ?? page
                return page.results ?? []
            }
            let total = first?.count ?? threats.count
            let loose = threats.filter { $0.status?.uppercased() != "QUARANTINED" }.count
            var text = "\(AccessCheck.count(total, "threat", "threats")) in the last \(AccessCheck.count(days, "day", "days")): \(first?.malware_count ?? 0) malware, \(first?.pup_count ?? 0) potentially unwanted; \(loose) not quarantined"
            text += threats.count < total ? " of the newest \(threats.count), listed here; give everything for the rest." : "."
            for threat in threats {
                let verdict = [threat.threat_name, threat.classification?.lowercased(), threat.status?.lowercased().replacingOccurrences(of: "_", with: " ")]
                text += "\n- \(Kandji.moment(threat.detection_date)) \(Kandji.line(threat.device_name ?? "?")) (\(threat.device_serial_number ?? "?")): "
                    + (verdict.compactMap { $0.map { Kandji.line($0) } } + [threat.found]).joined(separator: ", ")
            }
            return try ServiceResult(text: text, structured: Detections(days: days, total: total, detections: threats))
        }
    }

    struct BehavioralDetections: ServiceOperation {
        typealias Input = DetectionInput
        struct Process: Codable { let name: String?, command_line: String?, image_path: String?, owner: String?, sha256: String? }
        struct Device: Codable { let id: String?, name: String?, serial_number: String? }
        struct Detection: Codable {
            let id: String?, threat_id: String?, description: String?, classification: String?, malware_family: [String]?, detection_date: String?, threat_status: String?
            let device_info: Device?, parent_process: Process?, target_process: Process?

            var rule: String {
                let names = ([threat_id ?? "no rule"] + (malware_family ?? []).prefix(5)).joined(separator: ", ")
                return "\(Kandji.line(description ?? "no description", limit: 200)) (\(Kandji.line(names)))"
            }
            /// What ran, from what, as whom and with which command line.
            var processes: String {
                Kandji.line([parent_process?.name, target_process?.name].compactMap { $0 }.joined(separator: " › "))
                    + (target_process?.owner.map { " as \(Kandji.line($0))" } ?? "") + (target_process?.command_line.map { ": " + Kandji.line($0) } ?? "")
            }
        }
        static let name = "behavioral-detections"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "The malicious and suspicious behavior Iru EDR saw, newest first: the rule, the device, the process with its command line and parent, and whether it was blocked. Needs Iru EDR."
        static let input = DetectionInput.schema

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            struct Page: Decodable { let total_count: Int?, malicious_count: Int?, suspicious_count: Int?, results: [Detection]? }
            let (days, limit, query) = try input.query()
            var first: Page?
            let found = try await ReadLimit.pages(limit, size: detectionPage) { size, skipped in
                let page = try await Kandji.addOn(.behavioralDetections, Kandji.edr) {
                    try await service.get(["behavioral-detections"], query: DetectionInput.page(query, size, skipped), as: Page.self)
                }
                first = first ?? page
                return page.results ?? []
            }
            let total = first?.total_count ?? found.count
            let loose = found.filter { $0.threat_status?.lowercased() != "blocked" }.count
            var text = "\(AccessCheck.count(total, "behavioral detection", "behavioral detections")) in the last \(AccessCheck.count(days, "day", "days")): \(first?.malicious_count ?? 0) malicious, \(first?.suspicious_count ?? 0) suspicious; \(loose) not blocked"
            text += found.count < total ? " of the newest \(found.count), listed here; give everything for the rest." : "."
            for detection in found {
                text += "\n- \(Kandji.moment(detection.detection_date)) \(Kandji.line(detection.device_info?.name ?? "?")) (\(detection.device_info?.serial_number ?? "?")): "
                    + "\(detection.classification ?? "?"), \(detection.threat_status ?? "?"), \(detection.rule); \(detection.processes)"
            }
            return try ServiceResult(text: text, structured: Detections(days: days, total: total, detections: found))
        }
    }

    // MARK: Vulnerabilities

    struct Vulnerabilities: ServiceOperation {
        struct Input: Decodable, Sendable { let cve: String?, severity: String? }
        struct Vulnerability: Codable {
            let cve_id: String?, severity: String?, cvss_score: Double?, kev_score: Double?, device_count: Int?, software: [String]?, status: String?, first_detection_date: String?
        }
        struct Affected: Codable {
            struct Software: Codable { let name: String?, path: String?, version: String? }
            let name: String?, serial_number: String?, os_version: String?, assigned_user: String?, software_summary: Software?
        }
        static let name = "vulnerabilities"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection, .audit]
        static let summary = "The known vulnerabilities in the fleet's apps and systems, highest CVSS score first, with those known to be exploited marked and how many devices each affects; or, for one CVE, those devices. Reads the first 50. Needs Iru Vulnerability Management."
        static let input = JSONSchema.object([
            "cve": .string("List the devices this CVE affects, such as CVE-2026-1111."),
            "severity": .string("Only vulnerabilities of this severity.", oneOf: severities),
        ])
        static let severities = ["Critical", "High", "Medium", "Low"]

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            struct Page<Item: Decodable>: Decodable { let total: Int?, results: [Item]? }
            /// The first 50 of a list, or all of it, and how many it has.
            func read<Item: Decodable>(_ permission: Permission, _ path: [String], _ query: [String: String?] = [:]) async throws -> (items: [Item], total: Int) {
                var total: Int?
                let items = try await ReadLimit.pages(ReadLimit.most(50), size: 50) { size, skipped in
                    let page = try await Kandji.addOn(permission, Kandji.vulnerabilityManagement) {
                        try await service.get(["vulnerability-management", "vulnerabilities"] + path,
                                              query: query.merging(["size": String(size), "page": skipped == 0 ? nil : String(skipped / 50 + 1)]) { $1 }, as: Page<Item>.self)
                    }
                    total = total ?? page.total
                    return page.results ?? []
                }
                return (items, total ?? items.count)
            }
            if let cve = input.cve?.trimmingCharacters(in: .whitespaces).uppercased() {
                guard cve.range(of: #"^CVE-\d{4}-\d{4,}$"#, options: .regularExpression) != nil else { throw ServiceError.input("Give the CVE in full, such as CVE-2026-1111.") }
                let (devices, total): ([Affected], Int) = try await read(.affectedDevices, [cve, "devices"])
                var text = "\(cve) affects \(AccessCheck.count(total, "device", "devices"))" + (devices.count < total ? ", the first \(devices.count) listed; give everything for the rest" : "") + (devices.isEmpty ? "." : ":")
                for device in devices {
                    let software = device.software_summary.map { [$0.name, $0.version].compactMap { $0 }.joined(separator: " ") + ($0.path.map { " at " + $0 } ?? "") }
                    text += "\n- \(Kandji.line(device.name ?? "?")) (\(device.serial_number ?? "?"))" + [device.assigned_user, device.os_version, software].compactMap { $0.map { ", " + Kandji.line($0) } }.joined()
                }
                struct Result: Encodable { let cve: String, total: Int, devices: [Affected] }
                return try ServiceResult(text: text, structured: Result(cve: cve, total: total, devices: devices))
            }
            let severity = try input.severity.map { try ServiceInput.oneOf($0, Self.severities, "severity") }
            let (found, total): ([Vulnerability], Int) = try await read(.vulnerabilities, [],
                                                                        ["sort_by": "-cvss_score", "filter": severity.map { #"{"severity":{"in":["\#($0)"]}}"# }])
            var text = AccessCheck.count(total, "vulnerability", "vulnerabilities") + (severity.map { " of \($0.lowercased()) severity" } ?? "")
                + (found.count < total ? ", the \(found.count) with the highest scores listed; give everything for the rest" : "") + (found.isEmpty ? "." : ":")
            for item in found {
                text += "\n- \(item.cve_id ?? "?"), \(item.severity ?? "?")\(item.cvss_score.map { " \($0)" } ?? "")" + ((item.kev_score ?? 0) > 0 ? ", known to be exploited" : "")
                    + ", \(AccessCheck.count(item.device_count ?? 0, "device", "devices")), \(Kandji.line((item.software ?? []).prefix(5).joined(separator: ", ")))"
                    + (item.first_detection_date.map { ", since \($0.prefix(10))" } ?? "") + (item.status.map { $0 == "Active" ? "" : ", \($0.lowercased())" } ?? "")
            }
            struct Result: Encodable { let total: Int, vulnerabilities: [Vulnerability] }
            return try ServiceResult(text: text, structured: Result(total: total, vulnerabilities: found))
        }
    }
}
