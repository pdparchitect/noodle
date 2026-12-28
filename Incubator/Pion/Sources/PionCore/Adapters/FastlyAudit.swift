// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Fastly Audit: how the account and its services are set up, as evidence of who may act in it, where its logs go and
/// how its traffic is protected, read with a token of its own.
extension Fastly {
    public static let audit = ToolDefinition(
        id: "6625ad15-690b-44ff-a6b1-00fc1b8ff278", name: "Fastly Audit",
        summary: "How a Fastly account is set up: required two-factor authentication and SSO, users and their roles, API and automation tokens, each service's backends, HTTPS, ACLs and logging endpoints, TLS certificates and Next-Gen WAF modes, read-only.",
        defaultInstructions: """
        Use Fastly Audit for evidence of how a Fastly account is set up. account reads the account's settings, such as \
        whether two-factor authentication or SSO is required. users lists who holds which role, superusers first, \
        flagging those without two-factor authentication, with invitations not yet taken up. api-tokens lists every \
        user's API tokens and the automation tokens, those that can change the account, reach every service, never \
        expire or have gone unused first, each with when and from which IP address it was last used. services lists \
        the services; service-config reads one service's version in full: its domains, backends and whether they reach \
        the origin over TLS and check its certificate, whether HTTPS is forced, its ACLs and VCL snippets, and every \
        logging endpoint with where it sends logs. tls lists certificates expired or close to it, TLS subscriptions \
        that failed, and TLS configurations that still allow TLS 1.0 or 1.1. waf-config lists Next-Gen WAF workspaces, \
        those not blocking first, with their rules and the virtual patches turned off. event-log reads who changed \
        what, for the history behind a setting. Record each population and exception as evidence, citing the user, \
        token, service and version, and the date read. When a tool is refused, run check-access and tell the champion \
        exactly what it says to change.

        ## Caveats

        - Fastly gives no user's last sign-in: use event-log's user.login events, kept 365 days, and never call a user \
        inactive for want of them in a shorter window.
        - A user's two-factor authentication is Fastly's own: users who sign in through the company's SSO may show it \
        off while their identity provider requires it. account says whether SSO is required.
        - api-tokens and the event log need a superuser's token. A token's last use is when Fastly last saw it, not each \
        use.
        - service-config reads one version, the active one unless asked: a draft or older version may differ. It reads \
        each of Fastly's logging endpoint types it knows, one request each; a type Fastly adds later is not read.
        - Products the account has not bought, such as Next-Gen WAF or Platform TLS, show as refused or empty, which says \
        nothing of the service.
        - These tools only read.
        """,
        iconName: "fastly", configuration: configuration(adapter: "fastly-audit"),
        setup: setup(named: "Pion Audit", reads: true))

    public static let auditAdapter = OperationAdapter(operations: operations, job: .audit)

    /// The logging endpoint types Fastly offers, by the path of each one's listing.
    static let loggingTypes = ["azureblob", "bigquery", "cloudfiles", "datadog", "digitalocean", "elasticsearch", "ftp", "gcs", "grafanacloudlogs",
                               "heroku", "honeycomb", "https", "kafka", "kinesis", "logentries", "loggly", "logshuttle", "newrelic", "newrelicotlp",
                               "openstack", "papertrail", "pubsub", "s3", "scalyr", "sftp", "splunk", "sumologic", "syslog"]

    /// A service by its ID or its name.
    static func serviceID(_ value: String, _ service: ServiceClient) async throws -> (id: String, name: String?) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let candidate = try? Fastly.id(value, "the service"), let found = try? await get(service, ["service", candidate]), found.id == candidate {
            return (candidate, found.text("name"))
        }
        let found: Resource
        do { found = try await read(servicesNeed) { try await get(service, ["service", "search"], query: ["name": try ServiceInput.quoted(value, "service", limit: 200)]) } }
        catch ServiceError.notFound { throw ServiceError.input("The account has no service \(value) that the token can see: services lists them.") }
        guard let id = found.id else { throw ServiceError.unreadable }
        return (try Fastly.id(id, "the service"), found.text("name"))
    }

    struct Account: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "account"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "The account's settings, every field Fastly gives: whether two-factor authentication and SSO are required, who owns it, the addresses allowed to use it, its security contact and more, those not required said first."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let customer = try await Fastly.customer(service)
            var lines = ["\(customer.text("name") ?? "Account") [\(customer.id ?? "?")]"]
            if customer.flag("force_2fa") != true { lines.append("⚠ Two-factor authentication is not required\(customer.flag("force_2fa") == nil ? " (not given)" : "").") }
            if customer.flag("force_sso") != true { lines.append("SSO is not required\(customer.flag("force_sso") == nil ? " (not given)" : "").") }
            lines.append("Owner: \(customer.text("owner_id") ?? "not given"); security contact: \(customer.text("security_contact_id") ?? "none set")")
            lines.append("Allowed addresses: \(customer.text("ip_whitelist") ?? "any")")
            struct Kept: Encodable { let account: Resource }
            return try ServiceResult(text: lines.joined(separator: "\n") + "\nEvery field is in the structured result.", structured: Kept(account: customer))
        }
    }

    struct Users: ServiceOperation {
        struct Input: Decodable, Sendable { let role: String? }
        static let name = "users"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Every user of the account with their role, superusers first, flagging those without two-factor authentication, locked, or due a new password, and whether each is held to some services, with the invitations not yet taken up."
        static let roleOrder = ["superuser", "engineer", "tls_admin", "billing", "tls_viewer", "user"]
        static let input = JSONSchema.object(["role": .string("Only users with this role.", oneOf: roleOrder)])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let role = try input.role.map { try ServiceInput.oneOf($0.lowercased(), Self.roleOrder, "role") }
            let customer = try await Fastly.customer(service)
            let sso = customer.flag("force_sso") == true
            let users = try await Fastly.users(service).filter { role == nil || $0.text("role")?.lowercased() == role }
            func rank(_ user: Resource) -> Int { Self.roleOrder.firstIndex(of: user.text("role")?.lowercased() ?? "") ?? Self.roleOrder.count }
            let ordered = users.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
            var withoutMFA = 0
            let lines = ordered.map { user -> String in
                var flags: [String] = []
                if user.flag("two_factor_auth_enabled") == false { withoutMFA += 1; flags.append(sso ? "no Fastly two-factor authentication (SSO is required)" : "⚠ no two-factor authentication") }
                if user.flag("locked") == true { flags.append("locked") }
                if user.flag("require_new_password") == true { flags.append("due a new password") }
                if user.flag("limit_services") == true { flags.append("held to some services") }
                return "\(user.text("login") ?? user.text("name") ?? "?"): \(user.text("role") ?? "role not given")" + (flags.isEmpty ? "" : "; " + flags.joined(separator: ", "))
                    + (user.text("created_at").map { ", added \($0)" } ?? "") + " [\(user.id ?? "?")]"
            }
            var text = lines.isEmpty ? "No users\(role.map { " with the role \($0)" } ?? "")." : "\(Vercel.plural(lines.count, "user")), \(withoutMFA) without Fastly two-factor authentication:\n" + lines.joined(separator: "\n")
            var invitations: [Resource] = []
            do {
                let listing = try await Fastly.list(service, ["invitations"], paging: .jsonAPI)
                invitations = listing.items
                if !invitations.isEmpty {
                    text += "\nInvitations not yet taken up:\n" + invitations.map { invitation in
                        "\(invitation.field("email") ?? "?"): \(invitation.field("role") ?? "role not given")" + (invitation.field("created_at").map { ", sent \($0)" } ?? "") + " [\(invitation.id ?? "?")]"
                    }.joined(separator: "\n")
                }
                text += Fastly.stopped(listing, "invitations")
            } catch { text += "\nInvitations could not be read: \(error.localizedDescription)" }
            struct Kept: Encodable { let ssoRequired: Bool; let users: [Resource]; let invitations: [Resource] }
            return try ServiceResult(text: text, structured: Kept(ssoRequired: sso, users: ordered, invitations: invitations))
        }
    }

    struct APITokens: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "api-tokens"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Every user's API tokens and the account's automation tokens, those that can change the account, reach every service, never expire or have not been used for 90 days first, each with its user or role, scope, services, when it expires, and when and from which IP address it was last used."
        static let input = JSONSchema.object([:])

        struct Token: Encodable {
            let kind: String, record: Resource
            var concerns: [String]
        }

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let customer = try Fastly.id(try await Fastly.customer(service).id ?? "", "the account")
            let personal = try await Fastly.read(Fastly.tokensNeed) { try await Fastly.list(service, ["customer", customer, "tokens"], paging: .numbered) }
            var notes = Fastly.stopped(personal, "API tokens")
            var automation: [Resource] = []
            do {
                let listing = try await Fastly.read(Fastly.automationNeed) { try await Fastly.list(service, ["automation-tokens"], paging: .numbered) }
                automation = listing.items
                notes += Fastly.stopped(listing, "automation tokens")
            } catch { notes += "\nAutomation tokens could not be read: \(error.localizedDescription)" }
            let logins = await Fastly.logins(service), stale = Date().addingTimeInterval(-90 * 86_400)
            func token(_ record: Resource, _ kind: String) -> Token {
                var concerns: [String] = []
                let scopes = Set((record.text("scope") ?? "").split(separator: " ").map(String.init))
                if scopes.contains("global") { concerns.append("can change the account") }
                if record.texts("services").isEmpty { concerns.append("reaches every service") }
                if record.text("expires_at") == nil { concerns.append("never expires") }
                if let used = record.date("last_used_at") { if used < stale { concerns.append("unused for 90 days") } } else { concerns.append("never used") }
                return Token(kind: kind, record: record, concerns: concerns)
            }
            let tokens = (personal.items.map { token($0, "API token") } + automation.map { token($0, "automation token") })
                .enumerated().sorted { ($0.element.concerns.count, $1.offset) > ($1.element.concerns.count, $0.offset) }.map(\.element)
            let lines = tokens.map { token -> String in
                let record = token.record, owner = token.kind == "automation token" ? "role \(record.text("role") ?? "not given")"
                    : record.text("user_id").map { logins[$0] ?? "user \($0)" } ?? "user not given"
                let services = record.texts("services")
                return "\(record.text("name") ?? "?") (\(token.kind), \(owner)): scope \(record.text("scope") ?? "not given"), "
                    + (services.isEmpty ? "all services" : "services " + services.joined(separator: ", "))
                    + ", " + (record.text("expires_at").map { "expires \($0)" } ?? "never expires")
                    + ", " + (record.text("last_used_at").map { "last used \($0)" } ?? "never used") + (record.text("ip").map { " from \($0)" } ?? "")
                    + (token.concerns.isEmpty ? "" : "; ⚠ " + token.concerns.joined(separator: ", ")) + " [\(record.id ?? "?")]"
            }
            let text = (lines.isEmpty ? "No tokens." : "\(Vercel.plural(lines.count, "token")):\n" + lines.joined(separator: "\n")) + notes
            struct Kept: Encodable { let tokens: [Token]; let logins: [String: String] }
            return try ServiceResult(text: text, structured: Kept(tokens: tokens, logins: logins))
        }
    }

    struct ServiceConfig: ServiceOperation {
        struct Input: Decodable, Sendable { let service: String; let version: Int? }
        static let name = "service-config"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "One service's version in full, the active one unless asked: domains, backends with whether they reach the origin over TLS and check its certificate, whether HTTPS is forced, headers, VCL snippets, ACLs, and every logging endpoint with where it sends logs; what is weak first."
        static let input = JSONSchema.object([
            "service": .string("The service's ID or name."),
            "version": .integer("A version's number. The active version when left out.", minimum: 1),
        ], required: ["service"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let (id, name) = try await Fastly.serviceID(input.service, service)
            let details = try await Fastly.read(Fastly.servicesNeed) {
                try await Fastly.get(service, ["service", id, "details"], query: ["version": input.version.map(String.init)])
            }
            // Asked for a version, Fastly gives it as version; otherwise the active one is active_version.
            var chosen = details["version"]
            if input.version == nil, case .object? = details["active_version"] { chosen = details["active_version"] }
            let version = Resource(chosen ?? .none)
            guard let number = version.number("number").map({ String(Int($0)) }) else {
                throw ServiceError.input("\(name ?? id) has no \(input.version.map { "version \($0)" } ?? "active version") the token can read.")
            }
            var weak: [String] = [], lines: [String] = []
            for backend in version.items("backends") {
                let label = "backend \(backend.text("name") ?? "?") (\(backend.text("address") ?? backend.text("hostname") ?? "?"):\(backend.text("port") ?? "?"))"
                if backend.flag("use_ssl") != true { weak.append("\(label) reaches the origin without TLS") }
                else if backend.flag("ssl_check_cert") == false { weak.append("\(label) does not check the origin's certificate") }
                lines.append("\(label): TLS \(backend.flag("use_ssl") == true ? "on" : "off")" + (backend.text("ssl_cert_hostname").map { ", certificate for \($0)" } ?? "")
                             + (backend.text("min_tls_version").map { ", TLS \($0) or later" } ?? "") + (backend.text("override_host").map { ", Host \($0)" } ?? ""))
            }
            let settings = version.items("request_settings")
            if settings.allSatisfy({ $0.flag("force_ssl") != true }) { weak.append("HTTPS is not forced by any request setting (VCL may still do it)") }
            let domains = version.items("domains").compactMap { $0.text("name") }
            let snippets = version.items("snippets").map { "\($0.text("name") ?? "?") (\($0.text("type") ?? "?")\($0.flag("dynamic") == true ? ", dynamic" : ""))" }
            var acls: [Resource] = [], logging: [Resource] = [], unread: [String] = []
            do { acls = try await Fastly.get(service, ["service", id, "version", number, "acl"]).items() } catch { unread.append("ACLs: \(error.localizedDescription)") }
            for type in Fastly.loggingTypes {
                do {
                    let endpoints = try await Fastly.get(service, ["service", id, "version", number, "logging", type]).items()
                    logging += endpoints.map { endpoint in
                        guard case .object(var fields) = endpoint.value else { return endpoint }
                        fields["logging_type"] = .text(type)
                        return Resource(.object(fields))
                    }
                } catch ServiceError.notFound { continue } catch { unread.append("\(type) logging: \(error.localizedDescription)") }
            }
            let destinations = logging.map { endpoint -> String in
                let target = ["url", "address", "hostname", "host", "bucket_name", "dataset", "topic", "project_id", "region", "account_name"].lazy.compactMap { endpoint.text($0) }.first
                return "\(endpoint.text("logging_type") ?? "?") \(endpoint.text("name") ?? "?") → \(target ?? "destination not given")"
            }
            var text = "\(name ?? id) [\(id)] version \(number)\(version.flag("active") == true ? ", active" : "")\(version.flag("locked") == true ? ", locked" : "")"
                + (version.text("comment").map { ": \(FleetInventory.line($0, limit: 200))" } ?? "")
            text += weak.isEmpty ? "\nNothing weak found in what was read." : "\nWeak:\n" + weak.map { "- " + $0 }.joined(separator: "\n")
            text += "\nDomains: " + (domains.isEmpty ? "none" : domains.joined(separator: ", "))
            text += lines.isEmpty ? "\nNo backends." : "\nBackends:\n" + lines.map { "- " + $0 }.joined(separator: "\n")
            text += "\nACLs: " + (acls.isEmpty ? "none" : acls.map { "\($0.text("name") ?? "?") [\($0.id ?? "?")]" }.joined(separator: ", "))
            text += "\nVCL snippets: " + (snippets.isEmpty ? "none" : snippets.joined(separator: ", "))
            text += destinations.isEmpty ? "\nNo logging endpoints." : "\nLogging endpoints:\n" + destinations.map { "- " + $0 }.joined(separator: "\n")
            for line in unread { text += "\nNot read: " + line }
            struct Kept: Encodable { let service: String; let version: Resource; let acls: [Resource]; let logging: [Resource]; let weak: [String]; let notRead: [String] }
            return try ServiceResult(text: text, structured: Kept(service: id, version: version, acls: acls, logging: logging, weak: weak, notRead: unread))
        }
    }

    struct TLS: ServiceOperation {
        struct Input: Decodable, Sendable { let days: Int? }
        static let name = "tls"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "TLS across the account: certificates the account uploaded, expired or expiring first, TLS subscriptions that failed or are still pending, and TLS configurations that still allow TLS 1.0 or 1.1, with each one's domains."
        static let input = JSONSchema.object(["days": .integer("Flag certificates expiring within this many days. 30 when left out.", minimum: 1, maximum: 365)])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let days = Double(input.days ?? 30), now = Date(), soon = now.addingTimeInterval(days * 86_400)
            var text = "", kept: [String: [Resource]] = [:], notes = ""
            func part(_ title: String, _ path: [String], _ describe: ([Resource]) -> String) async {
                do {
                    let listing = try await Fastly.read(Fastly.tlsNeed) { try await Fastly.list(service, path, paging: .jsonAPI) }
                    kept[title] = listing.items
                    text += "\n\(title): " + describe(listing.items)
                    notes += Fastly.stopped(listing, title.lowercased())
                } catch { text += "\n\(title) could not be read: \(error.localizedDescription)" }
            }
            func expiry(_ certificates: [Resource]) -> String {
                let dated = certificates.sorted { ($0.date("not_after") ?? .distantFuture) < ($1.date("not_after") ?? .distantFuture) }
                let flagged = dated.filter { ($0.date("not_after") ?? .distantFuture) < soon }
                return "\(certificates.count), \(flagged.count) expired or expiring within \(Int(days)) days" + flagged.map { certificate in
                    "\n- \(certificate.field("name") ?? certificate.field("issued_to") ?? "?") from \(certificate.field("issuer") ?? "?"): "
                        + ((certificate.date("not_after") ?? .distantFuture) < now ? "⚠ expired " : "expires ") + (certificate.field("not_after") ?? "?") + " [\(certificate.id ?? "?")]"
                }.joined()
            }
            await part("Uploaded certificates", ["tls", "certificates"], expiry)
            await part("Platform TLS certificates", ["tls", "bulk", "certificates"], expiry)
            await part("TLS subscriptions", ["tls", "subscriptions"]) { subscriptions in
                let troubled = subscriptions.filter { !["issued", "renewing"].contains($0.field("state")?.lowercased() ?? "") }
                return "\(subscriptions.count), \(troubled.count) not issued" + troubled.map { "\n- \($0.field("certificate_authority") ?? "?") subscription: \($0.field("state") ?? "state not given") [\($0.id ?? "?")]" }.joined()
            }
            await part("TLS configurations", ["tls", "configurations"]) { configurations in
                let old = configurations.filter { configuration in configuration.texts("attributes.tls_protocols").contains { ["1.0", "1.1"].contains($0) } }
                return "\(configurations.count), \(old.count) allowing TLS 1.0 or 1.1" + old.map { "\n- \($0.field("name") ?? "?"): \($0.texts("attributes.tls_protocols").joined(separator: ", ")) [\($0.id ?? "?")]" }.joined()
            }
            struct Kept: Encodable { let parts: [String: [Resource]] }
            return try ServiceResult(text: "TLS, as of \(Fastly.iso(now)):" + text + notes, structured: Kept(parts: kept))
        }
    }

    struct WAFConfig: ServiceOperation {
        struct Input: Decodable, Sendable { let workspace: String? }
        static let name = "waf-config"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Next-Gen WAF workspaces, those not blocking first, each with its mode, attack thresholds and blocking response, its request rules with what each does, and the virtual patches turned off or only logging."
        static let input = JSONSchema.object(["workspace": .string("One workspace, by its ID or name. Every workspace when left out, up to 20.")])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let (workspaces, notice) = try await Fastly.workspaces(input.workspace, service)
            struct Found: Encodable { let workspace: Resource; let rules: [Resource]; let virtualPatches: [Resource]; let notRead: [String] }
            var found: [Found] = []
            for workspace in workspaces {
                guard let id = workspace.id.flatMap({ try? Fastly.id($0, "the workspace") }) else { continue }
                var rules: [Resource] = [], patches: [Resource] = [], unread: [String] = []
                do { rules = try await Fastly.list(service, ["ngwaf", "v1", "workspaces", id, "rules"], paging: .ngwaf).items } catch { unread.append("rules: \(error.localizedDescription)") }
                do { patches = try await Fastly.list(service, ["ngwaf", "v1", "workspaces", id, "virtual-patches"], paging: .ngwaf).items } catch { unread.append("virtual patches: \(error.localizedDescription)") }
                found.append(Found(workspace: workspace, rules: rules, virtualPatches: patches, notRead: unread))
            }
            found.sort { ($0.workspace.text("mode") == "block" ? 1 : 0) < ($1.workspace.text("mode") == "block" ? 1 : 0) }
            var text = found.isEmpty ? "No Next-Gen WAF workspaces." : "\(Vercel.plural(found.count, "workspace")):"
            for item in found {
                let mode = item.workspace.text("mode") ?? "not given"
                text += "\n\(Fastly.workspaceName(item.workspace)): mode \(mode)\(mode == "block" ? "" : " ⚠ not blocking")"
                    + (item.workspace.brief("attack_signal_thresholds").map { ", thresholds \($0)" } ?? "")
                    + (item.workspace.text("default_blocking_response_code").map { ", blocks with \($0)" } ?? "")
                text += "\n  \(Vercel.plural(item.rules.count, "rule"))" + item.rules.prefix(ReadLimit.most(20)).map { rule in
                    "\n  - \(rule.text("description") ?? rule.id ?? "?"): \(rule.flag("enabled") == false ? "off, " : "")\(rule.brief("actions", limit: 120) ?? "actions not given")"
                        + (rule.text("expires_at").map { ", until \($0)" } ?? "")
                }.joined()
                let off = item.virtualPatches.filter { $0.flag("enabled") == false || $0.text("mode")?.lowercased() == "log" }
                text += "\n  \(Vercel.plural(item.virtualPatches.count, "virtual patch")), \(off.count) off or only logging" + off.prefix(ReadLimit.most(20)).map { "\n  - \($0.text("description") ?? $0.id ?? "?")" }.joined()
                for line in item.notRead { text += "\n  Not read: " + line }
            }
            struct Kept: Encodable { let workspaces: [Found] }
            return try ServiceResult(text: text + notice, structured: Kept(workspaces: found))
        }
    }

    struct AuditCheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Which token and user this is, whether the token can only read, and each thing Fastly Audit reads, tried once: ✓ or ✗ with exactly what to change. It changes nothing."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            try await Fastly.checkAccess(service, tool: Fastly.audit.name, writes: false, probes: Fastly.readProbes(service) + [
                (Fastly.tokensNeed.title, Fastly.tokensNeed, {
                    let customer = try Fastly.id(try await Fastly.customer(service).id ?? "", "the account")
                    return Vercel.plural(try await Fastly.list(service, ["customer", customer, "tokens"], paging: .numbered, pages: 1).items.count, "token")
                }),
                (Fastly.automationNeed.title, Fastly.automationNeed, { Vercel.plural(try await Fastly.list(service, ["automation-tokens"], paging: .numbered, pages: 1).items.count, "automation token") }),
                (Fastly.tlsNeed.title, Fastly.tlsNeed, { Vercel.plural(try await Fastly.list(service, ["tls", "certificates"], paging: .jsonAPI, pages: 1).items.count, "uploaded certificate") }),
                (Fastly.wafNeed.title, Fastly.wafNeed, { Vercel.plural(try await Fastly.list(service, ["ngwaf", "v1", "workspaces"], paging: .ngwaf, pages: 1).items.count, "workspace") }),
            ])
        }
    }
}
