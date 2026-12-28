// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Confluence Cloud: policy and procedure pages, who owns them, their current version and every earlier one with its
/// author, date and message, and their text, read as evidence that policies are owned, approved and reviewed.
///
/// It reads as an Atlassian service account, through an API token holding read scopes alone, sent as HTTP Basic to
/// Atlassian's API gateway, the only address that takes a scoped token; the site is named by its cloud ID. The v2 API
/// reads spaces, pages, versions and people; searching by space, label, title or text needs CQL, which only the older
/// search API takes. check-access tries each read once.
///
/// The tool's guide is Incubator/Pion/docs/tools/confluence.md. Change it with the setup steps, scopes or operations here.
public enum Confluence {
    public static let preset = ToolDefinition(
        id: "d601b0b0-e0df-4099-80cc-242404151518", name: "Confluence",
        summary: "Policy and procedure pages, with their owners, versions, review history and text, read-only.",
        defaultInstructions: """
        Use Confluence to collect evidence that policies and procedures are written, owned, approved and reviewed: \
        spaces lists the spaces the account sees, with their owners; find-pages searches pages by space, label, title or \
        text, oldest change first, and marks those not changed within the review period; page reads one page's owner, \
        author, current version, labels, restrictions and text; page-versions lists its versions with each author, date \
        and message, which shows how often it is reviewed. An edit is not an approval: cite a version's message or the \
        page's own approval record, and say when there is none. Record what you find as evidence, citing the space, the \
        page's ID and title, and the version. These tools only read. When a tool is refused, run check-access and tell \
        the champion exactly what it says to change.

        ## Caveats

        - The restrictions shown are the page's own. A parent page can restrict it too, which is not shown.
        - Last changed counts small edits, such as a typo, so a page can look reviewed when it was not: page-versions \
        shows which were minor.
        - A review that changed nothing leaves no version, so an old page is not proof it was never reviewed: ask for \
        the record.
        - Spaces and pages the account may not see are missing.
        """,
        iconName: "atlassian",
        configuration: .connection(.init(endpointTemplate: "https://api.atlassian.com/ex/confluence/{cloudId}/wiki",
            fields: [ToolField(key: "cloudId", title: "Cloud ID", placeholder: "1a11d016-8984-4c3e-b9ab-142dd06acb1b", kind: .identifier)],
            tokenHeader: "Authorization", tokenScheme: "Basic",
            composedToken: ComposedToken(first: "Service Account Email", second: "API Token", format: .basic), adapter: "confluence")),
        setup: setup)

    /// Only reading scopes, each for one part the tool reads.
    static let scopes = ["read:space:confluence", "read:page:confluence", "read:user:confluence", "search:confluence"]

    /// The operations Confluence lists for a page that change it or its space; read, copy, export and use do not, and
    /// a Viewer may hold them.
    static let changing: Set<String> = ["administer", "archive", "clear_permissions", "create", "create_space", "delete", "move",
                                        "purge", "purge_version", "restore", "restrict_content", "update"]

    static let setup = [
        "In [Atlassian Administration](https://admin.atlassian.com), open **Directory › Service accounts** and choose **Create a service account**, named for Pion. For Confluence, give it the **User** role, not an admin role, and no other app. Each organisation has five service accounts free, and they take no Confluence licence.",
        "In each space that holds policies or procedures, open **Space settings › Users**, choose **Add people**, and give the service account the **Viewer** role; where the site still has the older permissions, give it only **View** under **Space settings › Permissions**. A page restricted from viewing needs the account added to its restrictions too.",
        "Back in **Directory › Service accounts**, open the account, choose **Create credentials › API token**, set an expiry of up to a year, and select only the scopes \(scopes.map { "`\($0)`" }.joined(separator: ", ")). Copy the token here with the service account's email address.",
        "For the cloud ID, open `https://<your-site>.atlassian.net/_edge/tenant_info` and copy the `cloudId` it shows. Then ask an agent to run check-access.",
    ]

    public static let adapter = OperationAdapter(operations: [Spaces(), FindPages(), Page(), PageVersions(), CheckAccess()])

    // MARK: Refusals

    /// What one part the tool reads needs: the token's scope.
    struct Need: Sendable {
        let title: String
        let scope: String
    }

    static let spacesNeed = Need(title: "Spaces", scope: "read:space:confluence")
    static let searchNeed = Need(title: "Page search", scope: "search:confluence")
    static let pagesNeed = Need(title: "Pages and their versions", scope: "read:page:confluence")
    static let peopleNeed = Need(title: "People's names", scope: "read:user:confluence")

    /// What to change when Atlassian refused, or nil when it did not.
    static func fix(for error: Error, _ need: Need) -> String? {
        switch error {
        case ServiceError.rejected:
            // Atlassian's gateway answers a scope the token lacks as it does a wrong token.
            return "Atlassian did not accept the token for this: the email or token is wrong, the token expired or was revoked, or it lacks the scope \(need.scope). Create a new token for the service account with the scopes in Setup Steps and enter it again in Settings › Tools."
        case ServiceError.forbidden:
            return "the service account may not use Confluence on this site: in Atlassian Administration, give it the Confluence User role."
        case ServiceError.notFound:
            return "Atlassian has not found it: check the cloud ID in Settings › Tools, and that the service account may use Confluence on that site."
        default: return nil
        }
    }

    /// A request, with a refusal said as what to change, and a 404 as `missing` where one is given.
    static func read<Result>(_ need: Need, missing: String? = nil, _ body: () async throws -> Result) async throws -> Result {
        do { return try await body() } catch {
            if let missing, case ServiceError.notFound = error { throw ServiceError.input(missing) }
            guard let fix = fix(for: error, need) else { throw error }
            throw ServiceError.input("Confluence refused \(need.title.lowercased()): \(fix) Running check-access shows what the token reaches.")
        }
    }

    /// What Confluence's 404 for a page means: it is missing, or the account may not view it.
    static func missing(_ id: String) -> String {
        "Confluence has no page \(id) that the service account may view: check the ID, from find-pages, and that its space gives the account the Viewer role and no restriction keeps it out."
    }

    /// Tries a read once, and says whether it works.
    static func probe(_ need: Need, _ body: () async throws -> String) async -> String {
        do {
            let found = try await body()
            return "✓ \(need.title) (\(need.scope))" + (found.isEmpty ? "" : ": \(found)")
        } catch {
            return "✗ \(need.title): " + (fix(for: error, need) ?? error.localizedDescription)
        }
    }

    // MARK: Reading

    /// A page ID as Confluence gives it: digits.
    static func pageID(_ value: String) throws -> String {
        let id = value.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, id.count <= 20, id.allSatisfy(\.isASCII), id.allSatisfy(\.isNumber) else {
            throw ServiceError.input("Give the page by its ID from find-pages, such as 98306.")
        }
        return id
    }

    /// One answer of a listing: its results, the relative address of the next, and how many matched where it says.
    struct Listing<Item: Decodable>: Decodable {
        struct Links: Decodable { let next: String? }
        let results: [Item]?; let totalSize: Int?; let _links: Links?
    }

    /// Up to `limit` results of a listing Confluence pages with a cursor, `size` at a time; whether more remain; and
    /// how many matched, where the listing says.
    static func list<Item: Decodable>(_ path: [String], query: [String: String?], limit: Int, size: Int,
                                      on service: ServiceClient) async throws -> (items: [Item], more: Bool, total: Int?) {
        var items: [Item] = [], cursor: String?, total: Int?
        repeat {
            var query = query
            query["limit"] = String(min(size, limit - items.count))
            if let cursor { query["cursor"] = cursor }
            let listing = try await service.get(path, query: query, as: Listing<Item>.self)
            items += listing.results ?? []
            total = total ?? listing.totalSize
            // The next page's address is relative, with its cursor in the query.
            cursor = listing._links?.next.flatMap { URLComponents(string: $0)?.queryItems?.first { $0.name == "cursor" }?.value }
            if (listing.results ?? []).isEmpty { break }
        } while cursor != nil && items.count < limit
        return (Array(items.prefix(limit)), cursor != nil, total)
    }

    struct Person: Codable { let accountId: String?; let displayName: String?; let email: String?; let accountStatus: String? }

    /// The people behind account IDs, by ID, or nil when Confluence would not say, so results show the IDs instead.
    /// Confluence looks up at most 250 at a time.
    static func people(_ ids: [String?], on service: ServiceClient) async -> [String: Person]? {
        let ids = Array(Set(ids.compactMap { $0 }.filter { !$0.isEmpty })).sorted()
        struct Lookup: Encodable { let accountIds: [String] }
        struct Users: Decodable { let results: [Person]? }
        var people: [String: Person] = [:]
        for start in stride(from: 0, to: ids.count, by: 250) {
            let batch = Array(ids[start..<min(start + 250, ids.count)])
            guard let users = try? await service.post(["api", "v2", "users-bulk"], body: Lookup(accountIds: batch), as: Users.self) else { return nil }
            for person in users.results ?? [] { if let id = person.accountId, people[id] == nil { people[id] = person } }
        }
        return people
    }

    /// A person's name, said as not active when their account is not, as an owner who left is a finding.
    static func name(_ id: String?, _ people: [String: Person]?) -> String {
        guard let id, !id.isEmpty else { return "nobody" }
        guard let person = people?[id] else { return "account \(id)" }
        let status = person.accountStatus.flatMap { $0 == "active" ? nil : " (\($0))" } ?? ""
        return (person.displayName ?? person.email ?? "account \(id)") + status
    }

    static let namesUnread = "\nNames could not be read, so account IDs are shown: run check-access."

    /// A day, as CQL and these results give dates.
    static func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: date)
    }

    static func day(_ time: String?) -> String { time.flatMap { ServiceAlert.time($0) }.map { day($0) } ?? time ?? "?" }

    /// A page's text from Confluence's storage format: macros' settings dropped, blocks on their own lines, and
    /// entities read.
    static func plainText(_ storage: String) -> String {
        // Code kept as CDATA is text, escaped so its own < and > are not read as markup.
        var text = storage
        while let range = text.range(of: #"(?s)<!\[CDATA\[.*?\]\]>"#, options: .regularExpression) {
            text.replaceSubrange(range, with: text[range].dropFirst(9).dropLast(3).replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;"))
        }
        let rules: [(String, String)] = [
            (#"(?s)<ac:parameter\b[^>]*>.*?</ac:parameter>"#, ""),
            (#"(?i)<br\s*/?>"#, "\n"),
            (#"(?i)<li\b[^>]*>"#, "\n• "),
            (#"(?i)</(p|h[1-6]|li|tr|div|blockquote|pre)>"#, "\n"),
            (#"(?i)</t[dh]>"#, " | "),
            (#"<[^>]+>"#, ""),
        ]
        for (pattern, replacement) in rules {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        let entities = ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&rsquo;": "’",
                        "&lsquo;": "‘", "&rdquo;": "”", "&ldquo;": "“", "&ndash;": "–", "&mdash;": "—", "&hellip;": "…"]
        for (entity, character) in entities { text = text.replacingOccurrences(of: entity, with: character) }
        while let range = text.range(of: #"&#(x?)([0-9A-Fa-f]{1,6});"#, options: .regularExpression) {
            let code = text[range].dropFirst(2).dropLast()
            let scalar = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
            text.replaceSubrange(range, with: scalar.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? "")
        }
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        text = text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #" *\n *"#, with: "\n", options: .regularExpression)
        return text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension Confluence {
    struct Spaces: ServiceOperation {
        struct Input: Decodable, Sendable { let keys: [String]?; let limit: Int? }
        static let name = "spaces"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The current spaces the account sees, or those with the given keys, each with its key, name, type, owner and when it was made."
        static let input = JSONSchema.object([
            "keys": .array(.string("A space key, such as POL."), "Only these spaces, up to 50."),
            "limit": .integer("How many spaces, at most. 100 when left out.", minimum: 1, maximum: 500),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 100, maximum: 500, "Ask for between 1 and 500 spaces.")
            let keys = try input.keys.map { try ServiceInput.list($0, limit: 50) { key in
                let key = key.trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty, key.count <= 255, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "~:-_".contains($0)) }) else {
                    throw ServiceError.input("\"\(key)\" is not a space key; give it as Confluence shows it, such as POL.")
                }
                return key
            } }
            struct Space: Codable {
                let id: String?, key: String?, name: String?, type: String?, status: String?, spaceOwnerId: String?, createdAt: String?
            }
            let (spaces, more, _): ([Space], Bool, Int?) = try await Confluence.read(Confluence.spacesNeed) {
                try await Confluence.list(["api", "v2", "spaces"], query: ["status": "current", "keys": keys?.joined(separator: ",")],
                                          limit: limit, size: 250, on: service)
            }
            let people = await Confluence.people(spaces.map(\.spaceOwnerId), on: service)
            var text = spaces.isEmpty ? (keys == nil ? "The account sees no spaces." : "The account sees no space with these keys.") : spaces.map {
                "\($0.key ?? "?") — \($0.name ?? "?") (\($0.type ?? "?"), ID \($0.id ?? "?")), owner \(Confluence.name($0.spaceOwnerId, people)), made \(Confluence.day($0.createdAt))"
            }.joined(separator: "\n")
            if more { text += "\nMore spaces exist: ask for more, or give their keys." }
            if people == nil, spaces.contains(where: { $0.spaceOwnerId != nil }) { text += Confluence.namesUnread }
            struct Kept: Encodable { let spaces: [Space]; let owners: [String: Person]; let more: Bool }
            return try ServiceResult(text: text, structured: Kept(spaces: spaces, owners: people ?? [:], more: more))
        }
    }

    struct FindPages: ServiceOperation {
        struct Input: Decodable, Sendable {
            let space: String?, label: String?, title: String?, text: String?, reviewDays: Int?, overdueOnly: Bool?, limit: Int?
        }
        static let name = "find-pages"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Search pages by space, label, title or text, oldest change first, with each one's ID, space and when it last changed, marking those not changed within the review period."
        static let input = JSONSchema.object([
            "space": .string("Only pages in this space, by its key, such as POL."),
            "label": .string("Only pages with this label, such as policy."),
            "title": .string("Words the title contains, such as access control."),
            "text": .string("Words the page contains."),
            "reviewDays": .integer("Pages not changed in this many days are marked overdue. 365 when left out.", minimum: 1, maximum: 3650),
            "overdueOnly": .boolean("Only pages not changed within the review period."),
            "limit": .integer("How many pages, at most. 50 when left out.", minimum: 1, maximum: 200),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let limit = try ReadLimit.listed(input.limit, 50, maximum: 200, "Ask for between 1 and 200 pages."), reviewDays = input.reviewDays ?? 365
            guard (1...3650).contains(reviewDays) else { throw ServiceError.input("Give a review period between 1 and 3650 days.") }
            let filters = [("space", "space =", input.space), ("label", "label =", input.label), ("title", "title ~", input.title), ("text", "text ~", input.text)]
            var clauses = ["type = page"]
            for (name, field, value) in filters {
                guard let value else { continue }
                clauses.append("\(field) \"\(try ServiceInput.quoted(value, "the \(name)"))\"")
            }
            guard clauses.count > 1 else { throw ServiceError.input("Give a space, label, title or text to search by.") }
            let cutoff = Date().addingTimeInterval(-Double(reviewDays) * 86_400)
            if input.overdueOnly == true { clauses.append("lastmodified < \"\(Confluence.day(cutoff))\"") }
            let cql = clauses.joined(separator: " AND ") + " ORDER BY lastmodified ASC"
            struct Content: Codable { let id: String?; let title: String? }
            struct Container: Codable { let title: String?; let displayUrl: String? }
            struct Result: Decodable { let content: Content?; let title: String?; let url: String?; let lastModified: String?; let resultGlobalContainer: Container? }
            let (results, more, total): ([Result], Bool, Int?) = try await Confluence.read(Confluence.searchNeed) {
                try await Confluence.list(["rest", "api", "search"], query: ["cql": cql, "excerpt": "none"], limit: limit, size: 100, on: service)
            }
            struct Found: Encodable { let id: String?, title: String?, space: String?, url: String?, lastModified: String?, overdue: Bool }
            let found = results.map { result in
                Found(id: result.content?.id, title: result.content?.title ?? result.title, space: result.resultGlobalContainer?.title,
                      url: result.url, lastModified: result.lastModified, overdue: (result.lastModified.flatMap { ServiceAlert.time($0) } ?? .distantPast) < cutoff)
            }
            let overdue = found.filter(\.overdue).count
            var text = found.isEmpty ? "No pages match \(cql)." : "\(AccessCheck.count(total ?? found.count, "page matches", "pages match")); \(found.count) shown, oldest change first, \(overdue) not changed in \(reviewDays) days:\n"
                + found.map { "\($0.overdue ? "overdue " : "")\($0.title ?? "?") (ID \($0.id ?? "?")) in \($0.space ?? "?"), last changed \(Confluence.day($0.lastModified))" }.joined(separator: "\n")
            if more { text += "\nMore pages match: narrow the search or ask for more." }
            struct Kept: Encodable { let cql: String; let total: Int?; let pages: [Found]; let more: Bool }
            return try ServiceResult(text: text, structured: Kept(cql: cql, total: total, pages: found, more: more))
        }
    }

    struct Page: ServiceOperation {
        struct Input: Decodable, Sendable { let id: String; let maxCharacters: Int? }
        static let name = "page"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "One page: its owner, author, current version with its author, date and message, labels, restrictions and link, and its text."
        static let input = JSONSchema.object([
            "id": .string("The page's ID, from find-pages."),
            "maxCharacters": .integer("How much of the page's text, at most. 20000 when left out.", minimum: 0, maximum: 100_000),
        ], required: ["id"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let id = try Confluence.pageID(input.id), most = input.maxCharacters ?? ReadLimit.most(20_000)
            guard (0...ReadLimit.most(100_000)).contains(most) else { throw ServiceError.input("Ask for between 0 and 100000 characters of text.") }
            struct Version: Codable { let number: Int?; let createdAt: String?; let authorId: String?; let message: String?; let minorEdit: Bool? }
            struct Representation: Decodable { let value: String? }
            struct Body: Decodable { let storage: Representation? }
            struct Label: Decodable { let name: String? }
            struct Labels: Decodable { let results: [Label]? }
            struct Links: Decodable { let webui: String?; let base: String? }
            struct Detail: Decodable {
                let id: String?, status: String?, title: String?, spaceId: String?, authorId: String?, ownerId: String?, createdAt: String?
                let version: Version?, body: Body?, labels: Labels?, _links: Links?
            }
            let page = try await Confluence.read(Confluence.pagesNeed, missing: Confluence.missing(id)) {
                try await service.get(["api", "v2", "pages", id], query: ["body-format": "storage", "include-labels": "true"], as: Detail.self)
            }
            struct Restriction: Codable { let state: String?; let createdAt: String?; let createdBy: String? }
            let restriction = try? await service.get(["api", "v2", "pages", id, "restriction-state"], as: Restriction.self)
            let people = await Confluence.people([page.ownerId, page.authorId, page.version?.authorId, restriction?.createdBy], on: service)
            let whole = Confluence.plainText(page.body?.storage?.value ?? "")
            let body = String(whole.prefix(most))
            let labels = (page.labels?.results ?? []).compactMap(\.name)
            let link = page._links?.webui.map { (page._links?.base ?? "") + $0 }
            var lines = ["\(page.title ?? "?") (page \(page.id ?? id), \(page.status ?? "?")) in space \(page.spaceId ?? "?")"]
            lines.append("Owner: \(Confluence.name(page.ownerId, people)); made by \(Confluence.name(page.authorId, people)) on \(Confluence.day(page.createdAt))")
            if let version = page.version {
                lines.append("Current version \(version.number.map(String.init) ?? "?"), \(Confluence.day(version.createdAt)), by \(Confluence.name(version.authorId, people))"
                    + (version.message.flatMap { $0.isEmpty ? nil : ", message \"\($0)\"" } ?? ", no message") + (version.minorEdit == true ? " (minor edit)" : ""))
            }
            lines.append("Labels: " + (labels.isEmpty ? "none" : labels.joined(separator: ", ")))
            switch restriction?.state {
            case nil: lines.append("Restrictions: not read.")
            case "OPEN": lines.append("Restrictions: none on the page itself; a parent page may still restrict it.")
            case let state?: lines.append("Restrictions: \(state)" + (restriction?.createdBy.map { ", set by \(Confluence.name($0, people))" } ?? "")
                + (restriction?.createdAt.map { " on \(Confluence.day($0))" } ?? ""))
            }
            if let link { lines.append("Link: \(link)") }
            if most > 0 {
                lines.append("")
                lines.append(body.isEmpty ? "The page has no text." : body)
                if whole.count > body.count { lines.append("[\(whole.count - body.count) more characters: ask for more with maxCharacters.]") }
            }
            var text = lines.joined(separator: "\n")
            if people == nil { text += Confluence.namesUnread }
            struct Kept: Encodable {
                let id: String, title: String?, status: String?, spaceId: String?, owner: String, author: String, createdAt: String?
                let version: Version?, versionAuthor: String?, labels: [String], restriction: Restriction?, link: String?, text: String, truncated: Bool
            }
            return try ServiceResult(text: text, structured: Kept(
                id: page.id ?? id, title: page.title, status: page.status, spaceId: page.spaceId, owner: Confluence.name(page.ownerId, people),
                author: Confluence.name(page.authorId, people), createdAt: page.createdAt, version: page.version,
                versionAuthor: page.version.map { Confluence.name($0.authorId, people) }, labels: labels, restriction: restriction, link: link,
                text: body, truncated: whole.count > body.count))
        }
    }

    struct PageVersions: ServiceOperation {
        struct Input: Decodable, Sendable { let id: String; let limit: Int? }
        static let name = "page-versions"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "A page's versions, newest first, each with its number, date, author, message and whether it was a minor edit, and how many fell in the last year."
        static let input = JSONSchema.object([
            "id": .string("The page's ID, from find-pages."),
            "limit": .integer("How many versions, at most. 100 when left out.", minimum: 1, maximum: 500),
        ], required: ["id"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let id = try Confluence.pageID(input.id), limit = try ReadLimit.listed(input.limit, 100, maximum: 500, "Ask for between 1 and 500 versions.")
            struct Version: Codable { let number: Int?; let createdAt: String?; let authorId: String?; let message: String?; let minorEdit: Bool? }
            let (versions, more, _): ([Version], Bool, Int?) = try await Confluence.read(Confluence.pagesNeed, missing: Confluence.missing(id)) {
                try await Confluence.list(["api", "v2", "pages", id, "versions"], query: ["sort": "-modified-date"], limit: limit, size: 250, on: service)
            }
            let people = await Confluence.people(versions.map(\.authorId), on: service)
            let yearAgo = Date().addingTimeInterval(-365 * 86_400)
            let lastYear = versions.filter { ($0.createdAt.flatMap { ServiceAlert.time($0) } ?? .distantPast) >= yearAgo }
            let editors = Set(lastYear.compactMap(\.authorId))
            var text = versions.isEmpty ? "Page \(id) has no versions the account may see." :
                "Page \(id): \(versions.count) versions shown, newest first. In the last 365 days: \(lastYear.count), "
                + "\(lastYear.filter { $0.minorEdit != true }.count) of them not minor, by \(AccessCheck.count(editors.count, "person", "people")).\n"
                + versions.map { version in
                    "v\(version.number.map(String.init) ?? "?") \(Confluence.day(version.createdAt)) by \(Confluence.name(version.authorId, people))"
                        + (version.message.flatMap { $0.isEmpty ? nil : " — \"\($0)\"" } ?? "") + (version.minorEdit == true ? " (minor)" : "")
                }.joined(separator: "\n")
            if more { text += "\nOlder versions exist: ask for more." }
            if people == nil, !versions.isEmpty { text += Confluence.namesUnread }
            struct Kept: Encodable { let id: String; let versions: [Version]; let authors: [String: Person]; let more: Bool }
            return try ServiceResult(text: text, structured: Kept(id: id, versions: versions, authors: people ?? [:], more: more))
        }
    }
}

extension Confluence {
    /// Tries each part the tool reads once, on the spaces and a page the account sees, and says what works and what to
    /// change; and whether the account's space roles let it change that page, which these tools never do.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Tries each thing this tool reads once, spaces, page search, a page with its versions, and people's names, and says what works and, for what does not, what to change; and whether the account may change pages, which it needs not. It sends only reads."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var lines = ["· The Confluence site with cloud ID \(try service.setting("cloudId")), reached through api.atlassian.com."]
            struct Space: Decodable { let key: String? }
            lines.append(await Confluence.probe(Confluence.spacesNeed) {
                let (spaces, more, _): ([Space], Bool, Int?) = try await Confluence.list(["api", "v2", "spaces"], query: ["status": "current"], limit: 25, size: 25, on: service)
                guard !spaces.isEmpty else { return "the account sees no spaces: give it the Viewer role in the spaces that hold policies" }
                return "it sees \(more ? "more than 25 spaces" : AccessCheck.count(spaces.count, "space", "spaces")): \(spaces.compactMap(\.key).joined(separator: ", "))\(more ? ", …" : ""). Check it sees only the spaces agents should read"
            })
            struct Content: Decodable { let id: String? }
            struct Result: Decodable { let content: Content? }
            var pageID: String?
            lines.append(await Confluence.probe(Confluence.searchNeed) {
                let (results, _, _): ([Result], Bool, Int?) = try await Confluence.list(["rest", "api", "search"], query: ["cql": "type = page", "excerpt": "none"], limit: 1, size: 1, on: service)
                pageID = results.first?.content?.id
                return pageID == nil ? "it finds no pages: give the account the Viewer role in the spaces that hold policies" : ""
            })
            guard let pageID, (try? Confluence.pageID(pageID)) != nil else {
                lines.append("· \(Confluence.pagesNeed.title) and \(Confluence.peopleNeed.title.lowercased()): no page to try them on; they take \(Confluence.pagesNeed.scope) and \(Confluence.peopleNeed.scope).")
                return try ServiceResult(text: lines.joined(separator: "\n"), structured: ["checks": lines])
            }
            struct Operation: Decodable { let operation: String? }
            struct Operations: Decodable { let results: [Operation]? }
            struct Detail: Decodable { let authorId: String?; let operations: Operations? }
            struct Version: Decodable { let number: Int? }
            var page: Detail?
            lines.append(await Confluence.probe(Confluence.pagesNeed) {
                page = try await service.get(["api", "v2", "pages", pageID], query: ["include-operations": "true"], as: Detail.self)
                let _: ([Version], Bool, Int?) = try await Confluence.list(["api", "v2", "pages", pageID, "versions"], query: [:], limit: 1, size: 1, on: service)
                return "page \(pageID) and its versions can be read"
            })
            if let author = page?.authorId {
                struct Lookup: Encodable { let accountIds: [String] }
                struct Users: Decodable { let results: [Person]? }
                lines.append(await Confluence.probe(Confluence.peopleNeed) {
                    _ = try await service.post(["api", "v2", "users-bulk"], body: Lookup(accountIds: [author]), as: Users.self)
                    return ""
                })
            }
            let changes = Set((page?.operations?.results ?? []).compactMap(\.operation)).intersection(Confluence.changing).sorted()
            if !changes.isEmpty {
                lines.append("· The account's space role also lets it \(changes.joined(separator: ", ")) page \(pageID). The token's read scopes keep Pion from doing so, but the Viewer role is enough.")
            }
            lines.append("· Atlassian does not say which scopes a token holds. Give it only \(Confluence.scopes.joined(separator: ", ")): Pion never needs a write scope.")
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: ["checks": lines])
        }
    }
}
