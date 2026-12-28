// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// 1Password Business: its audit events, sign-in attempts and item usage, through the Events API v3, as evidence of
/// who joined, left and changed access, how sign-ins fail, and who used items in a sensitive vault. Read through an
/// Events reporting OAuth application's client ID and secret, exchanged at the account's regional host for tokens of 15
/// minutes carrying the one scope the application was made with, `audit-events.view`. The API has one read, every
/// category in one stream filtered only by when 1Password stored the event and kept for 120 days, so each operation
/// reads a period page by page and keeps its own categories. check-access reads the newest event once.
///
/// The tool's guide is Incubator/Pion/docs/tools/onepassword.md. Change it with the setup steps or operations here.
public enum OnePassword {
    public static let preset = ToolDefinition(
        id: "67947e2b-05e4-4596-bebb-27ccdd941238", name: "1Password",
        summary: "A 1Password Business account's audit events, sign-in attempts and item usage, read-only.",
        defaultInstructions: """
        Use 1Password for evidence of how the company's password manager is run, from its audit events of the last 120 \
        days. admin-changes lists who joined, was suspended, reactivated or deleted (area people), group membership, \
        vault access, service accounts and OAuth applications (area access), and MFA, SSO, policy, firewall and account \
        settings (area settings), with who made each change and when, and flags changes to the Owners, Administrators, \
        Recovery, Security and Provision Managers groups; compare leavers with HR's list. sign-in-attempts counts sign-ins \
        by outcome and lists the failed ones, with who, why, from where and with which app, and lockouts. item-usage shows \
        who filled, revealed, copied, exported or shared items, in one vault or by one person. Times bound when 1Password \
        stored an event, which may come after it happened. Record each finding as evidence, citing the event's time, \
        action and ID. These tools only read. When a tool is refused, run check-access and tell the champion exactly what \
        it says to change.

        ## Caveats

        - Sign-in attempts are recorded from 28 October 2026, item usage from 9 July 2026 in shared vaults and 28 August \
        2026 in Employee vaults: nothing earlier means not recorded, not none.
        - Older events than 120 days have to be downloaded by the champion from the audit log on 1Password.com.
        - A read stops after 20,000 events of any kind and says the time to ask again from: go on from there, or ask for \
        everything, before counting.
        - Groups are flagged as privileged by name, so one renamed, or a custom group with the same rights, is not \
        flagged.
        """,
        iconName: "onepassword",
        configuration: .connection(.init(endpointTemplate: "https://{region}/v3/accounts/-", fields: [regionField],
                                         clientCredentials: ClientCredentialsPreset(tokenEndpointTemplate: "https://{region}/v1/oauth/token"),
                                         adapter: "onepassword")),
        setup: setup)

    /// The Events API's host for each region an account can be in; tokens work only at the host that issued them.
    static let regionField = ToolField(key: "region", title: "Region", placeholder: "api.1password.com", kind: .choice([
        .init(value: "api.1password.com", title: "1Password.com"), .init(value: "api.1password.ca", title: "1Password.ca"),
        .init(value: "api.1password.eu", title: "1Password.eu"), .init(value: "api.ent.1password.com", title: "ent.1password.com")]))

    /// The one scope the application needs, as 1Password names it, and as its page shows it.
    static let scope = "audit-events.view", scopeTitle = "View audit events"

    static let setup = [
        "Sign in to 1Password.com as an owner, an administrator or a member of the Security group, on a Business or Enterprise Password Manager account, and open [**Integrations › Directory**](https://start.1password.com/integrations/directory), or `/integrations/directory` at your own sign-in address, such as `kestrel.1password.eu`.",
        "Choose **Events reporting**, then **Continue with OAuth**. Name the application Pion, keep it for this tool alone, and check that **Scopes** has **\(scopeTitle)** (`\(scope)`) and nothing else. Choose **Next**.",
        "Copy the **Client ID** and **Client Secret** here; 1Password shows the secret only once. For the region, choose the address your account signs in at. Then ask an agent to run check-access.",
    ]

    public static let adapter = OperationAdapter(operations: [IssueAccessToken(), AdminChanges(), SignInAttempts(), ItemUsage(), CheckAccess()])

    // MARK: Reading

    /// One audit event, with the fields the tools read.
    struct Event: Codable {
        struct Actor: Codable { let type: String?, id: String?, name: String?, email: String? }
        struct Context: Codable {
            struct Account: Codable { let id: String?, name: String? }
            struct Location: Codable { let ip_address: String?, region_code: String?, city: String? }
            struct Client: Codable { let name: String?, version: String? }
            let account: Account?, location: Location?, client: Client?
        }
        struct Outcome: Codable { let result: String?, reason: String? }
        struct Diff: Codable { let type: String?, old_value: CellValue?, new_value: CellValue? }
        let id: String?, create_time: String?, insert_time: String?, category: String?, action: String?
        let actor: Actor?, context: Context?, targets: [[String: CellValue]]?, diff: Diff?, outcome: Outcome?
    }

    struct Page: Decodable { let results: [Event]?, next_page_token: String? }

    /// Events asked for in each page, the most 1Password gives, and pages read at most: 20,000 events, 20 of the
    /// account's 600 requests a minute.
    static let pageSize = 1000
    static var pages: Int { ReadLimit.most(20) }

    /// The period a tool reads: from `since`, a week before its end when not given, to `until` or now.
    struct Window {
        let since: String, until: String?

        init(since: String?, until: String?) throws {
            let until = try until.map(ServiceInput.time)
            let since = try since.map(ServiceInput.time)
                ?? ISO8601DateFormatter().string(from: (OnePassword.date(until) ?? Date()).addingTimeInterval(-7 * 86_400))
            guard let start = OnePassword.date(since), start > Date().addingTimeInterval(-120 * 86_400 - 3_600) else {
                throw ServiceError.input("1Password keeps events for 120 days: give since within them.")
            }
            if let until, let end = OnePassword.date(until), end <= start { throw ServiceError.input("until must come after since.") }
            self.since = since; self.until = until
        }

        var spoken: String { "from \(since) to \(until ?? "now")" }
    }

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return ISO8601DateFormatter().date(from: value) ?? precise.date(from: value) ?? ServiceAlert.time(value)
    }

    /// What a read found: the events kept, newest first, how many were read in all, and whether every one stored in
    /// the period was; when not, the time of the last one read, to ask again from.
    struct Found {
        var kept: [Event] = [], read = 0, complete = true, last: String?
    }

    /// Reads every event 1Password stored in `window`, page by page up to `pages`, keeping those `keep` takes.
    static func events(_ service: ServiceClient, _ window: Window, keep: (Event) -> Bool) async throws -> Found {
        var found = Found(), token: String?
        for page in 0..<pages {
            let query: [String: String?] = page == 0 ? ["max_page_size": String(pageSize), "start_time": window.since, "end_time": window.until]
                : ["page_token": token]
            let answer = try await service.get(["audit-events"], query: query, as: Page.self)
            let results = answer.results ?? []
            found.read += results.count
            found.kept += results.filter(keep)
            found.last = results.last?.insert_time ?? found.last
            guard let next = answer.next_page_token, !next.isEmpty else {
                found.kept.sort { ($0.create_time ?? "") > ($1.create_time ?? "") }
                return found
            }
            token = next
        }
        found.complete = false
        found.kept.sort { ($0.create_time ?? "") > ($1.create_time ?? "") }
        return found
    }

    /// What to say when a read stopped before the end of its period: where to read on from, a second early, since
    /// 1Password skips events stored at exactly `start_time` and more may share the last one's time.
    static func notice(_ window: Window, _ found: Found) -> String {
        guard !found.complete else { return "" }
        let resume = date(found.last).map { ISO8601DateFormatter().string(from: $0.addingTimeInterval(-1)) } ?? found.last ?? "?"
        return "\nPion read the first \(found.read) events stored in this period, up to \(found.last ?? "?"). For the rest, ask again with since \(resume)"
            + (window.until.map { " and until \($0)" } ?? "") + "; it starts a second early so nothing is missed, and may repeat a few events."
    }

    /// A value given empty, as 1Password gives some, is none.
    static func given(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }

    /// A text field of a target's own details, which sit under its type with hyphens made underscores.
    static func detail(_ target: [String: CellValue], _ key: String) -> String? {
        guard case .text(let type)? = target["type"], case .object(let details)? = target[type.replacingOccurrences(of: "-", with: "_")],
              case .text(let value)? = details[key] else { return nil }
        return given(value)
    }

    /// Who did it: a name and email where 1Password gives them.
    static func who(_ event: Event) -> String {
        let actor = event.actor
        switch (given(actor?.name), given(actor?.email)) {
        case let (name?, email?): return "\(name) (\(email))"
        case let (name?, nil): return name
        case let (nil, email?): return email
        case (nil, nil):
            let named = [given(actor?.type), given(actor?.id)].compactMap { $0 }.joined(separator: " ")
            return named.isEmpty ? "someone" : named
        }
    }

    /// What it affected: each target's type and its name or email where 1Password gives them, else its ID.
    static func label(_ target: [String: CellValue]) -> String {
        let type: String = if case .text(let value)? = target["type"] { value } else { "?" }
        let id: String? = if case .text(let value)? = target["id"] { given(value) } else { nil }
        switch (detail(target, "name"), detail(target, "email")) {
        case let (name?, email?): return "\(type) \(name) (\(email))"
        case let (name?, nil): return "\(type) \(name)"
        case let (nil, email?): return "\(type) \(email)"
        case (nil, nil): return [type, id].compactMap { $0 }.joined(separator: " ")
        }
    }

    /// Where it came from: city, country and IP address.
    static func place(_ event: Event) -> String? {
        let location = event.context?.location
        let parts = [given(location?.city), given(location?.region_code), given(location?.ip_address)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// The emails an event names, its actor's and its targets', lowercased.
    static func emails(_ event: Event) -> Set<String> {
        Set(([given(event.actor?.email)] + (event.targets ?? []).map { detail($0, "email") }).compactMap { $0?.lowercased() })
    }

    /// Counts as `name ×n`, most first, at most `limit` of them.
    static func tally(_ values: [String], limit: Int = 10) -> String {
        Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +).sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .prefix(limit).map { "\($0.key) ×\($0.value)" }.joined(separator: ", ")
    }

    /// The groups whose members run the account: a change to one is a change to privileged access.
    static let privilegedGroups: Set<String> = ["owners", "administrators", "recovery", "security", "provision managers"]

    static func privileged(_ event: Event) -> Bool {
        event.category == "group" && (event.targets ?? []).contains { target in
            guard case .text("group")? = target["type"], let name = detail(target, "name") else { return false }
            return privilegedGroups.contains(name.lowercased())
        }
    }

    /// One event on one line: when, what, who, on what, the change where 1Password describes it, and any failure.
    static func line(_ event: Event) -> String {
        var line = "- \(event.create_time ?? "?") \(event.action ?? "?") by \(who(event))"
        let targets = (event.targets ?? []).map(label)
        if !targets.isEmpty { line += ": " + targets.joined(separator: ", ") }
        if case .object(let after)? = event.diff?.new_value, case .list(let rights)? = after["aclDescription"] { line += "; now " + rights.joined(separator: ", ") }
        if privileged(event) { line += " [privileged group]" }
        if let result = given(event.outcome?.result), result != "success" { line += " [\(result)\(given(event.outcome?.reason).map { ": \($0)" } ?? "")]" }
        return line
    }

    static func limit(_ value: Int?) throws -> Int {
        try ReadLimit.listed(value, 50, maximum: 200, "Give a limit between 1 and 200.")
    }

    /// An action or the start of one, such as user.suspend or vault.access.
    static func action(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty, value.count <= 80, value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) }) else {
            throw ServiceError.input("Give an action as 1Password names it, such as user.suspend, or its start, such as vault.access.")
        }
        return value
    }

    /// A report of a read: its period, what was read and kept, counts, and the events listed.
    struct Report: Encodable {
        let since: String, until: String?, read: Int, complete: Bool, matched: Int
        let counts: [String: Int]
        let events: [Event]
    }

    static func report(_ window: Window, _ found: Found, counts: [String], listed: [Event]) -> Report {
        Report(since: window.since, until: window.until, read: found.read, complete: found.complete, matched: found.kept.count,
               counts: Dictionary(counts.map { ($0, 1) }, uniquingKeysWith: +), events: listed)
    }
}

extension OnePassword {
    static let periodInput: [String: JSONSchema] = [
        "since": .string("From when, in ISO 8601, such as 2026-11-01T00:00:00Z; at most 120 days ago. A week before until when left out."),
        "until": .string("Until when, in ISO 8601. Now when left out."),
        "email": .string("Only events naming this person's email, as who acted or who was affected."),
        "limit": .integer("How many events to list, newest first. 50 when left out.", minimum: 1, maximum: 200),
    ]

    /// Changes to people, access and settings, the account's own audit trail.
    struct AdminChanges: ServiceOperation {
        struct Input: Decodable, Sendable { let area: String?, action: String?, since: String?, until: String?, email: String?, limit: Int? }
        static let name = "admin-changes"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Who changed people, group membership, vault access or security settings in a period, with who made each change and when, privileged groups flagged."
        static let input = JSONSchema.object(OnePassword.periodInput.merging([
            "area": .string("people: joiners, leavers, suspensions, invitations, devices and other changes to users. access: group membership, vault access, service accounts, OAuth applications and tokens. settings: MFA, SSO, policies, firewall, domains and account settings, integrations. all: every change except sign-ins and item usage. all when left out.",
                            oneOf: ["people", "access", "settings", "all"]),
            "action": .string("Only this action or actions starting so, such as user.suspend or vault.access."),
        ]) { $1 })

        /// The categories of each area, as 1Password names them.
        static let areas: [String: Set<String>] = [
            "people": ["user", "invitation", "device"],
            "access": ["group", "vault", "service-account", "oauth-app", "oauth-grant", "access-token", "machine-identity", "managed-account"],
            "settings": ["mfa", "sso-settings", "policy", "policy-template", "account", "settings", "integration", "item-share-settings", "oidc-issuer"],
        ]

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let area = try ServiceInput.oneOf(input.area ?? "all", ["people", "access", "settings", "all"], "area")
            let action = try input.action.map(OnePassword.action)
            let email = try input.email.map(ServiceInput.email)
            let limit = try OnePassword.limit(input.limit)
            let window = try Window(since: input.since, until: input.until)
            let found = try await OnePassword.events(service, window) { event in
                guard let category = event.category else { return false }
                let inArea = area == "all" ? !["sign-in", "vault-item-usage"].contains(category) : Self.areas[area]!.contains(category)
                return inArea && action.map { event.action == $0 || event.action?.hasPrefix($0 + ".") == true } != false
                    && email.map { OnePassword.emails(event).contains($0) } != false
            }
            let actions = found.kept.map { $0.action ?? "?" }
            let privileged = found.kept.filter(OnePassword.privileged)
            var text = "\(found.kept.count) change\(found.kept.count == 1 ? "" : "s") in \(area == "all" ? "every area" : area) \(window.spoken)"
                + (email.map { " naming \($0)" } ?? "") + (action.map { ", action \($0)" } ?? "")
            text += found.kept.isEmpty ? "." : ": \(OnePassword.tally(actions, limit: 15))."
            if !privileged.isEmpty { text += " \(privileged.count) to privileged groups." }
            // Privileged changes first, so a long period cannot push them out of the list.
            let listed = Array((privileged + found.kept.filter { !OnePassword.privileged($0) }).prefix(limit))
            if !listed.isEmpty { text += "\n" + listed.map(OnePassword.line).joined(separator: "\n") }
            if found.kept.count > listed.count { text += "\n\(found.kept.count - listed.count) more not listed: raise limit, or ask for everything." }
            return try ServiceResult(text: text + OnePassword.notice(window, found), structured: OnePassword.report(window, found, counts: actions, listed: listed))
        }
    }

    /// Sign-in attempts and the lockouts they caused.
    struct SignInAttempts: ServiceOperation {
        struct Input: Decodable, Sendable { let show: String?, since: String?, until: String?, email: String?, limit: Int? }
        static let name = "sign-in-attempts"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection, .audit]
        static let summary = "Sign-in attempts in a period counted by outcome, and the failed ones listed with who, why, from where and with which app, with lockouts."
        static let input = JSONSchema.object(OnePassword.periodInput.merging([
            "show": .string("failed: only failed, timed-out and firewall-reported attempts, and lockouts. all: every attempt. failed when left out.", oneOf: ["failed", "all"]),
        ]) { $1 })

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let show = try ServiceInput.oneOf(input.show ?? "failed", ["failed", "all"], "show")
            let email = try input.email.map(ServiceInput.email)
            let limit = try OnePassword.limit(input.limit)
            let window = try Window(since: input.since, until: input.until)
            let found = try await OnePassword.events(service, window) { event in
                (event.category == "sign-in" || event.action == "user.lockout") && email.map { OnePassword.emails(event).contains($0) } != false
            }
            let attempts = found.kept.filter { $0.category == "sign-in" }, lockouts = found.kept.filter { $0.action == "user.lockout" }
            let failed = attempts.filter { $0.outcome?.result != "success" }
            let results = attempts.map { $0.outcome?.result ?? "unknown" }
            var text = "\(attempts.count) sign-in attempt\(attempts.count == 1 ? "" : "s") \(window.spoken)" + (email.map { " by \($0)" } ?? "")
            text += attempts.isEmpty ? "." : ": \(OnePassword.tally(results))."
            if !lockouts.isEmpty { text += " \(lockouts.count) lockout\(lockouts.count == 1 ? "" : "s")." }
            if !failed.isEmpty {
                text += "\nWhy they failed: " + OnePassword.tally(failed.map { OnePassword.given($0.outcome?.reason) ?? $0.outcome?.result ?? "unknown" }) + "."
                text += "\nWho failed most: " + OnePassword.tally(failed.map { OnePassword.given($0.actor?.email) ?? OnePassword.who($0) }) + "."
                text += "\nFrom: " + OnePassword.tally(failed.map { OnePassword.given($0.context?.location?.region_code) ?? "unknown country" }) + "."
            }
            let shown = show == "all" ? found.kept : lockouts + failed
            let listed = Array(shown.sorted { ($0.create_time ?? "") > ($1.create_time ?? "") }.prefix(limit))
            if !listed.isEmpty {
                text += "\n" + listed.map { event in
                    var line = "- \(event.create_time ?? "?") \(OnePassword.who(event))"
                    if event.action == "user.lockout" { line += " locked out" + ((event.targets ?? []).isEmpty ? "" : " (\((event.targets ?? []).map(OnePassword.label).joined(separator: ", ")))") }
                    else { line += ": \(event.outcome?.result ?? "?")\(OnePassword.given(event.outcome?.reason).map { " (\($0))" } ?? "")" }
                    if let stage = (event.targets ?? []).lazy.compactMap({ OnePassword.detail($0, "stage") }).first { line += " at \(stage)" }
                    if let place = OnePassword.place(event) { line += ", from \(place)" }
                    if let client = OnePassword.given(event.context?.client?.name) { line += ", with \(client)" }
                    return line
                }.joined(separator: "\n")
            }
            if shown.count > listed.count { text += "\n\(shown.count - listed.count) more not listed: raise limit, or ask for everything." }
            return try ServiceResult(text: text + OnePassword.notice(window, found), structured: OnePassword.report(window, found, counts: results, listed: listed))
        }
    }

    /// What people did with items: filled, revealed, copied, exported or shared them.
    struct ItemUsage: ServiceOperation {
        struct Input: Decodable, Sendable { let vault: String?, show: String?, since: String?, until: String?, email: String?, limit: Int? }
        static let name = "item-usage"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection, .audit]
        static let summary = "Who used items in a period, in one vault or by one person: counts by action and person, and each use listed with the item, place and app."
        static let input = JSONSchema.object(OnePassword.periodInput.merging([
            "vault": .string("Only items in this vault, by its ID as admin-changes shows it, or its name where 1Password gives one."),
            "show": .string("sensitive: only reveals, copies, exports, shares and grants to autofill agents. all: every use. all when left out.", oneOf: ["sensitive", "all"]),
        ]) { $1 })

        /// The uses that let a secret leave 1Password's own filling.
        static let sensitive: Set<String> = ["vault-item.concealed-field.reveal", "vault-item.concealed-field.copy", "vault-item.export",
                                             "vault-item.share", "vault-item.agentic-autofill.grant"]

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let show = try ServiceInput.oneOf(input.show ?? "all", ["sensitive", "all"], "show")
            let vault = try input.vault.map { try ServiceInput.quoted($0, "vault").lowercased() }
            let email = try input.email.map(ServiceInput.email)
            let limit = try OnePassword.limit(input.limit)
            let window = try Window(since: input.since, until: input.until)
            let found = try await OnePassword.events(service, window) { event in
                guard event.category == "vault-item-usage" else { return false }
                let inVault = vault.map { vault in (event.targets ?? []).contains { target in
                    guard case .text("vault")? = target["type"] else { return false }
                    let id: String? = if case .text(let value)? = target["id"] { value.lowercased() } else { nil }
                    return id == vault || OnePassword.detail(target, "name")?.lowercased() == vault
                } } != false
                return inVault && email.map { OnePassword.given(event.actor?.email)?.lowercased() == $0 } != false
            }
            let actions = found.kept.map { $0.action ?? "?" }
            var text = "\(found.kept.count) item use\(found.kept.count == 1 ? "" : "s") \(window.spoken)" + (vault.map { " in vault \($0)" } ?? "")
                + (email.map { " by \($0)" } ?? "")
            text += found.kept.isEmpty ? "." : ": \(OnePassword.tally(actions))."
            let risky = found.kept.filter { Self.sensitive.contains($0.action ?? "") }
            if !found.kept.isEmpty {
                text += "\nBy person: " + OnePassword.tally(found.kept.map { OnePassword.given($0.actor?.email) ?? OnePassword.who($0) }) + "."
                text += " \(risky.count) sensitive: reveals, copies, exports, shares and grants to autofill agents."
            }
            let shown = show == "sensitive" ? risky : found.kept
            let listed = Array(shown.prefix(limit))
            if !listed.isEmpty {
                text += "\n" + listed.map { event in
                    var line = OnePassword.line(event)
                    if let place = OnePassword.place(event) { line += ", from \(place)" }
                    if let client = OnePassword.given(event.context?.client?.name) { line += ", with \(client)" }
                    return line
                }.joined(separator: "\n")
            }
            if shown.count > listed.count { text += "\n\(shown.count - listed.count) more not listed: raise limit, or ask for everything." }
            return try ServiceResult(text: text + OnePassword.notice(window, found), structured: OnePassword.report(window, found, counts: actions, listed: listed))
        }
    }
}

extension OnePassword {
    static let fixes = AccessCheck.Fixes(
        rejected: "1Password did not accept the token: the client secret was rotated, the application was revoked, or the region is not the account's. Choose the region your account signs in at, or make a new Events reporting application, and enter its client ID and secret again in Settings › Tools.",
        forbidden: "the application may not read audit events: it lacks the \(scopeTitle) scope (`\(scope)`), or the account is not on 1Password Business or Enterprise Password Manager. An application's scopes are set when it is made: make a new Events reporting application with \(scopeTitle) alone and enter its client ID and secret.",
        rateLimited: "1Password is limiting requests: every integration of the account shares 600 a minute and 30,000 an hour. Wait before trying again.",
        notFound: "1Password has no Events API v3 at this region's address: check the region in Settings › Tools.")

    /// Reads the newest event of the last hour, which the one scope covers, and names the account it belongs to.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.detection, .audit]
        static let summary = "Reads one audit event once and says which account the application reads, and what to change if it cannot. It sends only reads."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var check = AccessCheck(OnePassword.fixes)
            var account: Event.Context.Account?
            guard await check.probe("Token and audit events", { () async throws -> String in
                let page = try await service.get(["audit-events"], query: ["max_page_size": "1"], as: Page.self)
                guard let event = page.results?.first else { return "audit events can be read; none was stored in the last hour" }
                account = event.context?.account
                return "audit events can be read; the newest of the last hour is \(event.action ?? "?") at \(event.create_time ?? "?")"
            }) else { return try check.result() }
            if let name = given(account?.name) { check.note("The application reads \(name)" + (given(account?.id).map { " (\($0))" } ?? "") + ".") }
            check.note("Sign-in attempts and item usage come in the same events: 1Password records sign-ins from 28 October 2026 and item usage from 9 July 2026, and keeps each for 120 days.")
            // 1Password returns the granted scopes with the token, but Pion's token exchange does not keep them yet.
            check.note("Pion does not yet read the scopes 1Password grants with the token: in Integrations, check that Pion's application has \(scopeTitle) alone.")
            return try check.result()
        }
    }
}
