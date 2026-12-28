// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Notion: the policies and registers a workspace keeps, read with an internal connection's API token, as evidence that
/// policies exist, have owners and are reviewed. The connection reaches only the pages and databases shared with it,
/// and their children; Notion's search finds them by title, and may miss what it has not indexed yet. Every request
/// names the API version these reads were written for, as Notion requires, and Notion answers in that version's shape.
///
/// The tool's guide is Incubator/Pion/docs/tools/notion.md. Change it with the setup steps or operations here.
public enum Notion {
    public static let preset = ToolDefinition(
        id: "4c0dfc9d-533d-4087-a532-c7683c5f97f1", name: "Notion Audit",
        summary: "Policy pages and registers shared with Pion: who created and last edited them, their text, each register entry's owner, review date and status, and who verified each wiki page and until when, read-only.",
        defaultInstructions: """
        Use Notion Audit to collect evidence that policies exist, are owned and are reviewed. find-policies searches page and \
        database titles, such as "policy" or "risk register", with who created and last edited each and when; \
        policy-page reads one page's properties, including a wiki page's verification, and text; policy-register reads a \
        database of policies or risks, or a wiki, with each entry's owner, approver, review date, status and \
        verification, and flags reviews that are overdue or missing and verification that has lapsed. Notion \
        search matches titles only and may miss pages it has not indexed yet, so a page not found is not proof it does \
        not exist. Record each finding as evidence, citing the page's title, URL and last edited time. These tools only \
        read. When a tool is refused or finds nothing, run check-access and tell the champion exactly what it says to change.

        ## Caveats

        - Notion gives no version history, so earlier edits cannot be shown. A last edit shows that someone changed a \
        page, not that it was reviewed or approved.
        - A wiki page's verification shows only the latest one.
        - policy-register's flags go by the names of the columns: when it shows the wrong ones, read entries with \
        policy-page before calling a review missing.
        - Only pages shared with the connection are seen.
        """,
        iconName: "notion",
        configuration: .connection(.init(endpoint: URL(string: "https://api.notion.com/v1")!, tokenHeader: "Authorization", tokenScheme: "Bearer",
                                         adapter: "notion")),
        setup: setup)

    static let setup = [
        "In Notion, as a workspace owner, open the Developer portal at [app.notion.com/developers/connections](https://app.notion.com/developers/connections), choose **New connection**, name it **Pion**, choose **API token** under **Authentication method**, and choose **Create connection**.",
        "On the connection's **Configuration** tab, under capabilities, tick only **Read content**; leave **Update content**, **Insert content**, **Read comments**, **Insert comments**, **View sessions and interact with agents** and **Edit selected agents** off, and choose **User information without email addresses**, so results name who wrote and changed each policy.",
        "On its **Content access** tab choose **Edit access** and pick only the pages and databases that hold the policies and registers, such as the policy library and the risk register; their child pages come with them.",
        "Copy the **API token** from the **Configuration** tab here. Then ask an agent to run check-access.",
    ]

    public static let adapter = OperationAdapter(operations: [FindPolicies(), PolicyPage(), PolicyRegister(), CheckAccess()])

    /// The API version every request names. Search and data source queries answer only the title on this version unless
    /// asked for more properties, and a person without a name has none rather than their email.
    static let version = "2026-12-01"

    static func get<Answer: Decodable>(_ service: ServiceClient, _ path: [String], query: [String: String?] = [:],
                                       as answer: Answer.Type = Answer.self) async throws -> Answer {
        try decode(try await service.data(path, query: query, headers: ["Notion-Version": version]))
    }

    /// A search or query, which Notion takes as a POST of what to find.
    static func post<Answer: Decodable>(_ service: ServiceClient, _ path: [String], body: some Encodable, repeated: [String: [String]] = [:],
                                        as answer: Answer.Type = Answer.self) async throws -> Answer {
        try decode(try await service.exchange(path, repeated: repeated, method: "POST", body: JSONEncoder().encode(body),
                                              headers: ["Notion-Version": version]).data)
    }

    private static func decode<Answer: Decodable>(_ data: Data) throws -> Answer {
        do { return try JSONDecoder().decode(Answer.self, from: data) } catch { throw ServiceError.unreadable }
    }

    /// A Notion ID, with or without its dashes, in the dashed form Notion gives.
    static func id(_ value: String, _ name: String) throws -> String {
        let hex = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "-", with: "").lowercased()
        guard hex.count == 32, hex.allSatisfy(\.isHexDigit) else {
            throw ServiceError.input("Give \(name) as a Notion ID, 32 hexadecimal digits with or without dashes, as find-policies lists it.")
        }
        let digits = Array(hex)
        return [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(digits[$0]) }.joined(separator: "-")
    }
}

extension Notion {
    struct User: Codable {
        struct Person: Codable { let email: String? }
        struct Bot: Codable {
            /// Who owns the bot: the workspace, for an internal connection, or a person, for a personal access token or a
            /// public connection they authorised.
            struct Owner: Codable {
                struct Creator: Codable { let id: String; let name: String?; let person: Person? }
                let type: String?
                let user: Creator?
            }
            let owner: Owner?
            let workspace_name: String?
        }
        let id: String
        let type: String?
        let name: String?
        let person: Person?
        let bot: Bot?
    }
    struct RichText: Codable { let plain_text: String? }
    struct Parent: Codable { let type: String?; let page_id: String?; let database_id: String?; let data_source_id: String? }
    struct Option: Codable { let name: String? }
    struct DateValue: Codable { let start: String?; let end: String? }
    /// A wiki page's verification: verified, unverified or expired, by whom, and the period, whose end is when it expires.
    struct Verification: Codable { let state: String?; let date: DateValue?; let verified_by: User? }
    /// A page's property value, of the kinds a policy or register entry keeps.
    struct Value: Codable {
        let type: String?
        let title: [RichText]?
        let rich_text: [RichText]?
        let people: [User]?
        let date: DateValue?
        let status: Option?
        let select: Option?
        let verification: Verification?
    }
    struct Page: Codable {
        let id: String
        let created_time: String?
        let created_by: User?
        let last_edited_time: String?
        let last_edited_by: User?
        let in_trash: Bool?
        let parent: Parent?
        let properties: [String: Value]?
        let url: String?

        var title: String { properties?.values.first { $0.type == "title" }.map { Notion.text($0.title) } ?? "" }
    }
    /// A data source's column.
    struct Column: Codable { let id: String; let name: String; let type: String }
    struct DataSource: Codable {
        let id: String
        let title: [RichText]?
        let properties: [String: Column]?
        let parent: Parent?
        let created_time: String?
        let created_by: User?
        let last_edited_time: String?
        let last_edited_by: User?
        let in_trash: Bool?
    }
    /// What a search or query finds: a page, a data source, or something else these reads leave out.
    enum Found: Decodable {
        case page(Page), dataSource(DataSource), other
        init(from decoder: Decoder) throws {
            struct Kind: Decodable { let object: String? }
            switch try Kind(from: decoder).object {
            case "page": self = .page(try Page(from: decoder))
            case "data_source": self = .dataSource(try DataSource(from: decoder))
            default: self = .other
            }
        }
        var page: Page? { if case .page(let page) = self { return page }; return nil }
    }
    struct List: Decodable { let results: [Found]; let next_cursor: String?; let has_more: Bool? }

    static func text(_ parts: [RichText]?) -> String { (parts ?? []).compactMap(\.plain_text).joined() }

    /// The date `days` before today, as Notion writes a date, to compare with the start of a date property.
    static func day(_ days: Int = 0) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(identifier: "UTC"); formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date().addingTimeInterval(Double(-days) * 86_400))
    }

    /// Names for the people Notion gives by ID alone, as it gives every creator and editor, each looked up once and at
    /// most 25. `refused` says Notion would not name them, as for a connection without user information.
    struct Names {
        private(set) var names: [String: String] = [:]
        private(set) var refused = false

        mutating func learn(_ users: [User?], on service: ServiceClient) async throws {
            for user in users.compactMap({ $0 }) {
                if let name = user.name, !name.isEmpty { names[user.id] = name; continue }
                guard !refused, names[user.id] == nil, names.count < 25 else { continue }
                do {
                    let found: User = try await Notion.get(service, ["users", user.id])
                    names[user.id] = found.name ?? (found.type == "bot" ? "a connection" : "a person without a name")
                } catch ServiceError.forbidden { refused = true }
                catch ServiceError.notFound { names[user.id] = "a former member or guest" }
            }
        }

        func name(_ user: User?) -> String? { user.map { $0.name ?? names[$0.id] ?? "user \($0.id)" } }

        /// A wiki page's verification as an auditor reads it: who verified it, when, and until when.
        func verification(_ value: Verification?) -> String {
            guard let value, let state = value.state, state != "unverified" else { return "unverified" }
            let detail = ["verified" + (name(value.verified_by).map { " by \($0)" } ?? "") + (value.date?.start.map { " on \($0)" } ?? ""),
                          value.date?.end.map { (state == "expired" ? "lapsed " : "until ") + $0 }].compactMap { $0 }.joined(separator: ", ")
            return state == "verified" ? detail : "\(state) (\(detail))"
        }
        var notice: String { refused ? "\nNotion did not name people: the connection has no user information; run check-access." : "" }
    }
}

extension Notion {
    /// Pages and databases whose titles match, as auditors sample a policy set: who created and last edited each, and when.
    struct FindPolicies: ServiceOperation {
        struct Input: Decodable, Sendable { let query: String?; let kind: String?; let limit: Int? }
        static let name = "find-policies"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Pages and databases shared with Pion whose titles match, such as policies or a risk register, newest edit first, with who created and last edited each and when; pages not edited for a year are flagged."
        static let input = JSONSchema.object([
            "query": .string("Words in the title. \"policy\" when left out."),
            "kind": .string("Only pages or only databases. Both when left out.", oneOf: ["page", "database"]),
            "limit": .integer("How many to list. 50 when left out.", minimum: 1, maximum: 100),
        ])

        struct Item: Encodable {
            let kind: String, id: String, title: String, url: String?
            let createdTime: String?, createdBy: String?, lastEditedTime: String?, lastEditedBy: String?
            let notEditedForAYear: Bool
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let query = try input.query.map { try ServiceInput.query($0, limit: 200) } ?? "policy"
            let kind = try input.kind.map { try ServiceInput.oneOf($0, ["page", "database"], "kind") }
            let limit = try ReadLimit.listed(input.limit, 50, maximum: 100, "List between 1 and 100.")
            struct Filter: Encodable { let property = "object"; let value: String }
            struct Search: Encodable { let query: String; let filter: Filter?; let page_size: Int; let start_cursor: String? }
            var found: [Found] = [], cursor: String? = nil, more = false
            for _ in 0..<ReadLimit.most(5) {
                let list: List = try await Notion.post(service, ["search"], body: Search(
                    query: query, filter: kind.map { Filter(value: $0 == "database" ? "data_source" : "page") },
                    page_size: min(100, limit - found.count), start_cursor: cursor))
                found += list.results.filter { if case .other = $0 { return false }; return true }
                cursor = list.next_cursor
                more = list.has_more == true && cursor != nil
                if !more || found.count >= limit { break }
            }
            var names = Names()
            try await names.learn(found.flatMap { item -> [User?] in
                switch item {
                case .page(let page): [page.created_by, page.last_edited_by]
                case .dataSource(let source): [source.created_by, source.last_edited_by]
                case .other: []
                }
            }, on: service)
            let yearAgo = Notion.day(365)
            let items: [Item] = found.prefix(limit).compactMap { item in
                switch item {
                case .page(let page) where page.in_trash != true:
                    return Item(kind: "page", id: page.id, title: page.title, url: page.url, createdTime: page.created_time,
                                createdBy: names.name(page.created_by), lastEditedTime: page.last_edited_time,
                                lastEditedBy: names.name(page.last_edited_by), notEditedForAYear: (page.last_edited_time ?? "9") < yearAgo)
                case .dataSource(let source) where source.in_trash != true:
                    return Item(kind: "database", id: source.id, title: Notion.text(source.title), url: nil, createdTime: source.created_time,
                                createdBy: names.name(source.created_by), lastEditedTime: source.last_edited_time,
                                lastEditedBy: names.name(source.last_edited_by), notEditedForAYear: (source.last_edited_time ?? "9") < yearAgo)
                default: return nil
                }
            }
            guard !items.isEmpty else {
                return try ServiceResult(text: "Notion found no \(kind.map { $0 + "s" } ?? "pages or databases") titled like \"\(query)\" among those shared with the connection. Search matches titles only; try other words, or run check-access to see what is shared.",
                                         structured: ["query": query])
            }
            let stale = items.filter(\.notEditedForAYear).count
            var text = "\(items.count) \(items.count == 1 ? "match" : "matches") for \"\(query)\", newest edit first"
                + (stale > 0 ? "; \(stale) not edited for over a year" : "") + ":\n"
            text += items.map { item in
                "- \(item.kind == "page" ? "Page" : "Database") \"\(item.title.isEmpty ? "Untitled" : item.title)\": last edited \(item.lastEditedTime ?? "?") by \(item.lastEditedBy ?? "?"), created \(item.createdTime ?? "?") by \(item.createdBy ?? "?")"
                    + (item.notEditedForAYear ? " (not edited for over a year)" : "") + "; id \(item.id)" + (item.url.map { ", \($0)" } ?? "")
                    + (item.kind == "database" ? "; read it with policy-register" : "")
            }.joined(separator: "\n")
            if more { text += "\nThere are more matches: narrow the query, raise the limit or ask for everything." }
            text += "\nSearch matches titles only and may miss pages Notion has not indexed yet." + names.notice
            struct Report: Encodable { let query: String; let items: [Item]; let more: Bool }
            return try ServiceResult(text: text, structured: Report(query: query, items: items, more: more))
        }
    }
}

extension Notion {
    /// One page as an auditor reads a policy: who created and last edited it, its properties, such as owner and review
    /// date when it is a register entry, or who verified it and until when in a wiki, and its text, as Notion renders it
    /// in Markdown.
    struct PolicyPage: ServiceOperation {
        struct Input: Decodable, Sendable { let page: String; let maxCharacters: Int? }
        static let name = "policy-page"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "One page's title, URL, who created and last edited it and when, its properties such as owner, status, review date and a wiki's verification, and its text as Markdown, up to a length."
        static let input = JSONSchema.object([
            "page": .string("The page's ID, as find-policies lists it."),
            "maxCharacters": .integer("How much of the text to return. 20000 when left out.", minimum: 1000, maximum: 100_000),
        ], required: ["page"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let id = try Notion.id(input.page, "the page")
            let most = input.maxCharacters ?? ReadLimit.most(20_000)
            guard (1000...ReadLimit.most(100_000)).contains(most) else { throw ServiceError.input("Return between 1000 and 100000 characters.") }
            let page: Page
            do { page = try await Notion.get(service, ["pages", id]) } catch ServiceError.notFound {
                throw ServiceError.input("Notion has no page \(id) shared with the connection: share it, or a page above it, with the connection, or find it with find-policies.")
            }
            struct Markdown: Decodable { let markdown: String?; let truncated: Bool?; let unknown_block_ids: [String]? }
            let content: Markdown = try await Notion.get(service, ["pages", id, "markdown"])
            var names = Names()
            try await names.learn([page.created_by, page.last_edited_by] + (page.properties ?? [:]).values.flatMap { ($0.people ?? []) + [$0.verification?.verified_by].compactMap { $0 } }.map { Optional($0) }, on: service)
            let properties = (page.properties ?? [:]).compactMap { name, value -> (String, String)? in
                switch value.type {
                case "people": return (name, (value.people ?? []).compactMap { names.name($0) }.joined(separator: ", "))
                case "date": return (name, [value.date?.start, value.date?.end].compactMap { $0 }.joined(separator: " to "))
                case "status": return (name, value.status?.name ?? "")
                case "select": return (name, value.select?.name ?? "")
                case "rich_text": return (name, Notion.text(value.rich_text))
                case "verification": return (name, names.verification(value.verification))
                default: return nil
                }
            }.sorted { $0.0 < $1.0 }
            let markdown = content.markdown ?? ""
            let shortened = markdown.count > most
            var text = "\"\(page.title.isEmpty ? "Untitled" : page.title)\" (\(page.url ?? id))" + (page.in_trash == true ? ", in Notion's trash" : "")
                + ": created \(page.created_time ?? "?") by \(names.name(page.created_by) ?? "?"), last edited \(page.last_edited_time ?? "?") by \(names.name(page.last_edited_by) ?? "?")."
            if !properties.isEmpty { text += "\n" + properties.map { "\($0.0): \($0.1.isEmpty ? "(empty)" : $0.1)" }.joined(separator: "\n") }
            text += "\n---\n" + (markdown.isEmpty ? "(no text)" : String(markdown.prefix(most)))
            if shortened { text += "\n---\nShown: the first \(most) of \(markdown.count) characters." }
            if content.truncated == true || !(content.unknown_block_ids ?? []).isEmpty {
                text += "\n---\nNotion left out \(content.unknown_block_ids?.count ?? 0) blocks: they are not shared with the connection, or the page is too long."
            }
            text += names.notice
            struct Report: Encodable {
                let id: String, title: String, url: String?, inTrash: Bool
                let createdTime: String?, createdBy: String?, lastEditedTime: String?, lastEditedBy: String?
                let properties: [String: String], markdown: String, shortened: Bool, blocksLeftOut: Int
            }
            return try ServiceResult(text: text, structured: Report(
                id: page.id, title: page.title, url: page.url, inTrash: page.in_trash == true, createdTime: page.created_time,
                createdBy: names.name(page.created_by), lastEditedTime: page.last_edited_time, lastEditedBy: names.name(page.last_edited_by),
                properties: Dictionary(properties, uniquingKeysWith: { first, _ in first }), markdown: String(markdown.prefix(most)),
                shortened: shortened, blocksLeftOut: content.unknown_block_ids?.count ?? 0))
        }
    }
}

extension Notion {
    /// A database of policies or risks as an auditor samples it: each entry's owner, approver, review date and status,
    /// read from the columns whose names say so, and in a wiki who verified it and until when, with overdue and missing
    /// reviews, lapsed or missing verification and missing owners flagged.
    struct PolicyRegister: ServiceOperation {
        struct Input: Decodable, Sendable { let database: String; let limit: Int? }
        static let name = "policy-register"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "A database of policies or risks: each entry's owner, approver, review or approval date, status, a wiki's verification and last edit, read from the columns named so, flagging reviews overdue or more than a year old, verification expired or missing, and entries without an owner or review date."
        static let input = JSONSchema.object([
            "database": .string("The database's ID, as find-policies lists it, or the ID in its Notion address."),
            "limit": .integer("How many entries to read. 200 when left out.", minimum: 1, maximum: 500),
        ], required: ["database"])

        struct Entry: Encodable {
            let id: String, title: String, url: String?
            let owner: String?, approver: String?, reviewDate: String?, approvedDate: String?, status: String?, verification: String?
            let lastEditedTime: String?, lastEditedBy: String?
            let flags: [String]
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let id = try Notion.id(input.database, "the database")
            let limit = try ReadLimit.listed(input.limit, 200, maximum: 500, "Read between 1 and 500 entries.")
            // find-policies lists a data source; the address in Notion names its database, which holds one or more. Notion
            // does not say whether a database's ID is refused as not found or as invalid, so either leads to the database.
            var others: [String] = []
            let source: DataSource
            do { source = try await Notion.get(service, ["data_sources", id]) } catch ServiceError.notFound, ServiceError.refused(_), ServiceError.status(400, _) {
                struct Database: Decodable { struct Source: Decodable { let id: String; let name: String? }; let data_sources: [Source]? }
                let database: Database
                do { database = try await Notion.get(service, ["databases", id]) } catch ServiceError.notFound {
                    throw ServiceError.input("Notion has no database \(id) shared with the connection: share it with the connection, or find it with find-policies.")
                }
                guard let first = database.data_sources?.first else { throw ServiceError.input("Database \(id) has no data source the connection can read.") }
                others = (database.data_sources ?? []).dropFirst().map { "\($0.name ?? "untitled") (\($0.id))" }
                source = try await Notion.get(service, ["data_sources", first.id])
            }
            let columns = (source.properties ?? [:]).values.sorted { $0.name < $1.name }
            func column(_ types: Set<String>, named words: [String]) -> Column? {
                columns.first { column in types.contains(column.type) && words.contains { column.name.lowercased().contains($0) } }
            }
            let title = columns.first { $0.type == "title" }
            let approver = column(["people"], named: ["approv"])
            let owner = column(["people"], named: ["owner"]) ?? columns.first { $0.type == "people" && $0.id != approver?.id }
            let review = column(["date"], named: ["review"])
            let approved = column(["date"], named: ["approv"])
            let status = columns.first { $0.type == "status" } ?? column(["select"], named: ["status"])
            let verification = columns.first { $0.type == "verification" }
            // A date named next or due is when the review falls due; otherwise it is when the last one was done.
            let reviewIsDue = review.map { column in ["next", "due"].contains { column.name.lowercased().contains($0) } } ?? false
            let wanted = [title, owner, approver, review, approved, status, verification].compactMap { $0?.id }

            struct Query: Encodable { let page_size: Int; let start_cursor: String? }
            var pages: [Page] = [], cursor: String? = nil, more = false
            while pages.count < limit {
                let list: List = try await Notion.post(service, ["data_sources", source.id, "query"],
                                                       body: Query(page_size: min(100, limit - pages.count), start_cursor: cursor),
                                                       repeated: ["filter_properties": wanted])
                pages += list.results.compactMap(\.page)
                cursor = list.next_cursor
                more = list.has_more == true && cursor != nil
                if !more { break }
            }
            var names = Names()
            try await names.learn(pages.flatMap { page -> [User?] in
                [page.last_edited_by] + [owner, approver].compactMap { $0 }.flatMap { page.properties?[$0.name]?.people ?? [] }.map { Optional($0) }
                    + [verification.flatMap { page.properties?[$0.name]?.verification?.verified_by }]
            }, on: service)
            let today = Notion.day(), yearAgo = Notion.day(365)
            let entries = pages.prefix(limit).map { page -> Entry in
                func people(_ column: Column?) -> String? {
                    column.map { (page.properties?[$0.name]?.people ?? []).compactMap { names.name($0) }.joined(separator: ", ") }
                }
                func date(_ column: Column?) -> String? { column.flatMap { page.properties?[$0.name]?.date?.start } }
                let reviewDate = date(review), ownerName = people(owner)
                var flags: [String] = []
                if owner != nil, ownerName?.isEmpty != false { flags.append("no owner") }
                if review != nil {
                    if let day = reviewDate?.prefix(10) {
                        if reviewIsDue, day < today { flags.append("review overdue") }
                        if !reviewIsDue, day < yearAgo { flags.append("last review over a year ago") }
                    } else { flags.append("no review date") }
                }
                let verified = verification.map { names.verification(page.properties?[$0.name]?.verification) }
                if verified == "unverified" { flags.append("unverified") }
                if verified?.hasPrefix("expired") == true { flags.append("verification expired") }
                let state = status.flatMap { column in page.properties?[column.name].flatMap { $0.status?.name ?? $0.select?.name } }
                return Entry(id: page.id, title: page.title, url: page.url, owner: ownerName, approver: people(approver), reviewDate: reviewDate,
                             approvedDate: date(approved), status: state, verification: verified, lastEditedTime: page.last_edited_time,
                             lastEditedBy: names.name(page.last_edited_by), flags: flags)
            }
            let flagged = entries.filter { !$0.flags.isEmpty }
            func used(_ role: String, _ column: Column?) -> String? { column.map { "\(role) \"\($0.name)\"" } }
            let roles = [used("owner", owner), used("approver", approver), review.map { "review \"\($0.name)\" (\(reviewIsDue ? "when the next review is due" : "when the last review was done"))" },
                         used("approval date", approved), used("status", status), used("verification", verification)].compactMap { $0 }
            var text = "\"\(Notion.text(source.title).isEmpty ? "Untitled" : Notion.text(source.title))\" (data source \(source.id)): \(entries.count) \(entries.count == 1 ? "entry" : "entries")"
                + (more ? ", and more not read" : "") + ". Columns read: " + (roles.isEmpty ? "none named owner, approver, review or status, and no verification" : roles.joined(separator: ", ")) + "."
            if !flagged.isEmpty {
                let counts = Dictionary(grouping: flagged.flatMap(\.flags), by: { $0 }).map { "\($0.value.count) \($0.key)" }.sorted()
                text += " Flagged: " + counts.joined(separator: ", ") + "."
            }
            text += "\n" + (flagged + entries.filter { $0.flags.isEmpty }).prefix(100).map { entry in
                "- \"\(entry.title.isEmpty ? "Untitled" : entry.title)\"" + [entry.owner.map { "owner \($0.isEmpty ? "none" : $0)" }, entry.approver.map { "approver \($0.isEmpty ? "none" : $0)" },
                    entry.reviewDate.map { "review \($0)" }, entry.approvedDate.map { "approved \($0)" }, entry.status.map { "status \($0)" }, entry.verification,
                    "last edited \(entry.lastEditedTime ?? "?") by \(entry.lastEditedBy ?? "?")"].compactMap { $0 }.map { ", " + $0 }.joined()
                    + (entry.flags.isEmpty ? "" : " [\(entry.flags.joined(separator: ", "))]") + "; id \(entry.id)"
            }.joined(separator: "\n")
            if entries.count > 100 { text += "\n\(entries.count - 100) more are in the structured result." }
            if !others.isEmpty { text += "\nThe database has other data sources, not read: " + others.joined(separator: ", ") + "." }
            text += names.notice
            struct Report: Encodable { let dataSource: String; let title: String; let columns: [String: String]; let entries: [Entry]; let more: Bool }
            let named = [("owner", owner), ("approver", approver), ("review", review), ("approved", approved), ("status", status), ("verification", verification)]
                .compactMap { role, column in column.map { (role, $0.name) } }
            return try ServiceResult(text: text, structured: Report(dataSource: source.id, title: Notion.text(source.title),
                columns: Dictionary(named, uniquingKeysWith: { first, _ in first }), entries: Array(entries), more: more))
        }
    }
}

extension Notion {
    static let fixes = AccessCheck.Fixes(
        rejected: "Notion did not accept the token: it is wrong, has expired, was refreshed, or the connection was deleted. Copy the current API token from the connection's Configuration tab at app.notion.com/developers/connections and enter it again in Settings › Tools.",
        forbidden: "the connection may not read content: on its Configuration tab at app.notion.com/developers/connections, tick Read content.",
        rateLimited: "Notion is rate limiting the connection, which may average three requests a second, or ten on Business and Enterprise plans: wait before trying again.",
        notFound: "Notion has not found it: the page is not shared with the connection. Add it on the connection's Content access tab.")

    /// Tries the token, then a search for one shared page, that page's text, and the workspace's people, each once, and
    /// says what the token acts as and when it holds more than these reads need. Notion answers a personal access token
    /// with a bot owned by the person who made it, and lists no people for one, so for it the people step reads its
    /// maker instead.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Tries the token once on who it is, a search of shared pages, one page's text and the workspace's people, and says what to change for what does not work, and when it holds more than these reads need, such as a personal access token. It sends only reads."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(Notion.fixes)
            var me: User?
            guard await check.probe("Token", { () async throws -> String in
                me = try await Notion.get(service, ["users", "me"])
                return "it acts as \(me?.name ?? "an unnamed connection")" + (me?.bot?.workspace_name.map { " in \($0)" } ?? "")
            }) else { return try check.result() }
            let maker = me?.bot?.owner?.type == "user" ? me?.bot?.owner?.user : nil
            if me?.bot?.owner?.type == "user" {
                check.note("This token acts for \(maker?.name ?? "a person"): it is a personal access token, which reaches everything they can in Notion, or a public connection they authorised. Use an internal connection owned by the workspace and shared only with the policy pages; see the setup steps.")
            }
            var first: Page?
            let searched = await check.probe("Search of shared pages", { () async throws -> String in
                struct Filter: Encodable { let property = "object", value = "page" }
                struct Search: Encodable { let filter = Filter(); let page_size = 1 }
                let list: List = try await Notion.post(service, ["search"], body: Search())
                first = list.results.lazy.compactMap(\.page).first
                guard let first else {
                    throw ServiceError.input("no page is shared with the connection: on its Content access tab choose Edit access and add the policy pages and databases, or add it from a page's ••• › Connections.")
                }
                return "finds pages, such as \"\(first.title)\"; which ones depends on what is shared with the connection"
            })
            if searched, let first {
                await check.probe("Page text", { () async throws -> String in
                    struct Markdown: Decodable { let markdown: String? }
                    let content: Markdown = try await Notion.get(service, ["pages", first.id, "markdown"])
                    return "reads \"\(first.title)\" (\(content.markdown?.count ?? 0) characters)"
                })
            }
            var withEmail = maker?.person?.email != nil
            await check.probe("People's names", forbidden: "the token may not read user information, so results give people as IDs: on the internal connection's Configuration tab choose User information without email addresses. A personal access token keeps the capabilities it was made with.", { () async throws -> String in
                if let maker {
                    let user: User = try await Notion.get(service, ["users", maker.id])
                    withEmail = withEmail || user.person?.email != nil
                } else {
                    struct Users: Decodable { let results: [User] }
                    let users: Users = try await Notion.get(service, ["users"], query: ["page_size": "10"])
                    withEmail = users.results.contains { $0.person?.email != nil }
                }
                return "names who created and edited each page"
            })
            if withEmail {
                check.note("The connection also reads people's email addresses, which these tools do not need: choose User information without email addresses instead.")
            }
            check.note("Notion does not say whether the connection may also change content: on its Configuration tab, leave Update content, Insert content, the comment capabilities and the agent capabilities off.")
            return try check.result()
        }
    }
}
