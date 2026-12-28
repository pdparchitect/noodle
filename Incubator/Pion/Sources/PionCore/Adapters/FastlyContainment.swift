// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Fastly Containment: responding in one account, with a token of its own whose user holds only the role its actions
/// take, kept apart from the read-only tools'. Every action waits for the champion's approval, and each says what
/// undoing it involves.
///
/// Pion reads what it acts on first and refuses what is already as asked. It blocks addresses by adding entries to an
/// ACL the service's VCL already denies, never by changing VCL, and removes only the ACL entries and Next-Gen WAF rules
/// it made: one is Pion's only by Pion's own record, bound to the connection and the account, and what Fastly said it
/// made must still hold before Pion removes it. A change is confirmed only when a read afterwards shows it; anything
/// else is reported unverified.
extension Fastly {
    public static let containment = ToolDefinition(
        id: "3dcca4ac-f445-472e-a75f-f04e12367aaf", name: "Fastly Containment",
        summary: "Block an IP address or network through a service's ACL or Next-Gen WAF and remove the blocks it made, purge cached content, roll a service back to an earlier version, revoke an API or automation token, and turn a Next-Gen WAF workspace to blocking, in Fastly.",
        defaultInstructions: """
        Use Fastly Containment to respond in a Fastly account. Find the target with Fastly Detection first, then read \
        it here with service and record it as evidence before acting. block-ip adds an address or network to a \
        service's blocklist ACL, `pion_blocklist` unless another is named, which the service's VCL denies, and takes \
        effect within seconds with no new version; unblock removes an entry by its ID only if Pion made it. \
        waf-block-ip adds a Next-Gen WAF rule that blocks an address in a workspace until it expires; waf-unblock \
        removes one Pion made. set-waf-mode turns a workspace to blocking, or back to logging. purge removes a URL, a \
        surrogate key or everything from a service's cache, softly unless asked, so a defaced or poisoned object is \
        fetched again from the origin. rollback makes an earlier version of a service the active one, such as the one \
        before a suspicious change; activating the version that was active undoes it. revoke-token revokes an API or \
        automation token at once and for good. All of these are held for the champion's approval: give the exact \
        target, and in --approval-reason why, the expected effect and how to undo it, with the Investigation as \
        --approval-conversation. service and check-access read without approval. When something is refused, run \
        check-access and tell the champion exactly what it says to change.

        ## Caveats

        - block-ip works only where the service has the ACL and VCL that denies it, made once by hand as the setup \
        says: Pion never changes VCL. service says whether the ACL is there.
        - A purge cannot be undone, and purging everything sends every request to the origin until the cache fills \
        again: prefer a URL or a surrogate key. Purging everything is never soft.
        - A revoked token cannot be restored: its owner makes a new one.
        - Rolling back activates the whole earlier version, undoing every change made since, not only the suspicious one.
        - Next-Gen WAF and its rules exist only where the account has Next-Gen WAF on the Fastly control panel; \
        workspaces on the legacy Signal Sciences dashboard are not reached. waf-block-ip has not yet been tried on a live \
        account: read the rule back with service before reporting it working.
        - Fastly cannot lock a user or reset their two-factor authentication through its API: the champion does that \
        in the control panel. Revoking the user's tokens stops what was done with them.
        - A result Pion could not verify is never reported done and keeps the request's details.
        """,
        iconName: "fastly", configuration: configuration(adapter: "fastly-containment"),
        setup: setup(named: "Pion Containment", reads: false))

    public static let containmentAdapter = OperationAdapter(operations: operations, job: .containment, simultaneousRequests: 2)

    /// The ACL block-ip adds to unless told otherwise.
    static let blocklist = "pion_blocklist"

    static let aclEditNeed = Need(title: "A service's ACL entries", role: "Engineer, with full access to the service", scope: "global")
    static let purgeNeed = Need(title: "Purging", role: "Engineer, with purge access to the service", scope: "global, purge_select or purge_all")
    static let activateNeed = Need(title: "Activating a version", role: "Engineer, with full access to the service", scope: "global")
    static let revokeNeed = Need(title: "Revoking someone else's token", role: "Superuser", scope: "global")
    static let wafEditNeed = Need(title: "Next-Gen WAF rules and modes", role: "Engineer, with access to the workspace", scope: "global")

    // MARK: Pion's record of what it made

    /// An ACL entry or Next-Gen WAF rule Containment made: its kind, ID, where (service and ACL, or workspace), and
    /// what Fastly said it made, which must still hold before Pion removes it.
    struct Owned: Codable, Equatable, Sendable {
        /// acl-entry or waf-rule.
        let kind: String
        let id: String
        /// <service>/<acl> for an entry, the workspace's ID for a rule.
        let scope: String
        let label: String
        let created: Date
        let made: [String: String]
    }

    static let records = ContainmentRecords<Owned>()

    /// Keeps Pion's record of what Fastly Containment made in `file`, reading what it already holds; nil keeps it in memory.
    public static func keepContainmentRecords(at file: URL?) { records.keep(at: file) }

    static func recordKey(_ service: ServiceClient) async throws -> String {
        let customer = try id(try await customer(service).id ?? "", "the account")
        return try ContainmentRecords<Owned>.key(service, customer)
    }

    // MARK: Changing

    /// A change, sent once, through `need`'s refusals; Fastly's answer as a value, which may be empty.
    static func change(_ service: ServiceClient, _ path: [String], method: String, form: [String: String]? = nil, json: Any? = nil,
                       headers: [String: String] = [:], need: Need) async throws -> Resource {
        var headers = headers, body: Data? = nil
        if let form {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            body = Data(form.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        } else if let json {
            body = try Fastly.json(json)
        }
        let answer = try await read(need) { try await exchange(service, path, method: method, body: body, headers: headers) }
        return (try? JSONDecoder().decode(Resource.self, from: answer.data)) ?? Resource(.none)
    }

    /// What a change's request was, for a result that could not be verified.
    static func requested(_ method: String, _ path: [String], _ details: String) -> String {
        "Request: \(method) /\(path.joined(separator: "/")) \(details)."
    }

    /// Whether a read shows something gone.
    static func gone(_ read: () async throws -> Resource) async -> Bool {
        let (value, error) = await Vercel.readBack({ () async throws -> Bool in
            do { let found = try await read(); return found.text("deleted_at") != nil } catch ServiceError.notFound { return true }
        }, until: { $0 })
        return error == nil && value == true
    }

    /// An address or network as an ACL takes it: the address, and the prefix length when a network is given.
    static func network(_ value: String) throws -> (ip: String, subnet: Int?) {
        let parts = value.trimmingCharacters(in: .whitespaces).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count) else { throw ServiceError.input("Give an IP address, or a network as an address and prefix length, such as 203.0.113.0/24.") }
        let ip = try ServiceInput.ip(parts[0]), most = ip.contains(":") ? 128 : 32
        guard parts.count == 2 else { return (ip, nil) }
        guard let subnet = Int(parts[1]), (8...most).contains(subnet) else {
            throw ServiceError.input("Give a prefix length from 8 to \(most): Pion does not block wider networks.")
        }
        return (ip, subnet == most ? nil : subnet)
    }

    static func entryLabel(_ entry: Resource) -> String {
        (entry.text("negated").map { ["1", "true"].contains($0) ? "not " : "" } ?? "") + (entry.text("ip") ?? "?") + (entry.text("subnet").map { "/\($0)" } ?? "")
    }

    // MARK: Reading a service before acting

    /// A service's details, read whole first, so an action names exactly one service and version.
    static func target(_ value: String, _ service: ServiceClient) async throws -> (id: String, name: String, active: Int?, details: Resource) {
        let found: (id: String, name: String?)
        do { found = try await serviceID(value, service) }
        catch let error as ServiceError { throw ServiceError.input("Nothing was changed: \(error.localizedDescription)") }
        let details = try await read(servicesNeed) { try await get(service, ["service", found.id, "details"]) }
        let active = details.number("active_version.number").map { Int($0) }
        return (found.id, found.name ?? details.text("name") ?? found.id, active, details)
    }

    /// The ACL of the active version named `acl`, by its name or ID.
    static func acl(_ named: String?, of target: (id: String, name: String, active: Int?, details: Resource), _ service: ServiceClient) async throws -> Resource {
        let wanted = named?.trimmingCharacters(in: .whitespaces) ?? blocklist
        guard let active = target.active else { throw ServiceError.input("Nothing was changed: \(target.name) has no active version, so no ACL of it is serving.") }
        let acls = try await read(aclEditNeed) { try await get(service, ["service", target.id, "version", String(active), "acl"]) }.items()
        guard let acl = acls.first(where: { $0.id == wanted || $0.text("name") == wanted }), acl.id != nil else {
            throw ServiceError.input("Nothing was changed: version \(active) of \(target.name) has no ACL \(wanted). Make it once as the setup says: an ACL named \(blocklist) and a recv snippet that denies client.ip ~ \(blocklist), in a new version, then activate it. Its ACLs: \(acls.compactMap { $0.text("name") }.joined(separator: ", ").isEmpty ? "none" : acls.compactMap { $0.text("name") }.joined(separator: ", ")).")
        }
        return acl
    }

    struct ContainmentService: ServiceOperation {
        struct Input: Decodable, Sendable { let service: String }
        static let name = "service"
        static let jobs: Set<ToolJob> = [.containment]
        static let summary = "A service's state before acting, by name or ID: the version it serves and its recent versions with when each changed, its ACLs with their entries, whether it has the pion_blocklist ACL, and which entries and Next-Gen WAF rules Pion's record says it made. It changes nothing."
        static let input = JSONSchema.object(["service": .string("The service's ID or name.")], required: ["service"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let target = try await Fastly.target(input.service, service)
            var lines = ["\(target.name) [\(target.id)], serving \(target.active.map { "version \($0)" } ?? "no version")"]
            let versions = target.details.items("versions").sorted { ($0.number("number") ?? 0) > ($1.number("number") ?? 0) }
            lines.append("Recent versions, newest first:" + versions.prefix(10).map { version in
                "\n  \(version.text("number") ?? "?")\(version.flag("active") == true ? " (active)" : "")\(version.flag("locked") == true ? ", locked" : ""), changed \(version.text("updated_at") ?? "?")"
                    + (version.text("comment").map { ": " + FleetInventory.line($0, limit: 120) } ?? "")
            }.joined())
            let key = try await Fastly.recordKey(service)
            let owned = Fastly.records.all(key)
            var acls: [[String: CellValue]] = []
            if let active = target.active {
                do {
                    for acl in try await Fastly.get(service, ["service", target.id, "version", String(active), "acl"]).items() {
                        guard let aclID = acl.id else { continue }
                        let entries = try await Fastly.list(service, ["service", target.id, "acl", try Fastly.id(aclID, "the ACL"), "entries"], paging: .numbered)
                        acls.append(["acl": acl.value, "entries": .array(entries.items.map(\.value))])
                        lines.append("ACL \(acl.text("name") ?? "?") [\(aclID)]: \(Vercel.plural(entries.items.count, "entry"))" + entries.items.prefix(ReadLimit.most(50)).map { entry in
                            let ours = owned.contains { $0.kind == "acl-entry" && $0.id == entry.id && $0.scope == "\(target.id)/\(aclID)" }
                            return "\n  \(Fastly.entryLabel(entry))" + (entry.text("comment").map { ": " + FleetInventory.line($0, limit: 120) } ?? "") + " [\(entry.id ?? "?")]" + (ours ? " — Pion made this one" : "")
                        }.joined() + Fastly.stopped(entries, "entries"))
                    }
                } catch { lines.append("ACLs could not be read: \(error.localizedDescription)") }
                if !acls.contains(where: { Resource(.object($0)).text("acl.name") == Fastly.blocklist }) {
                    lines.append("No \(Fastly.blocklist) ACL: block-ip needs it, made once as the setup says.")
                }
            }
            let rules = owned.filter { $0.kind == "waf-rule" }
            if !rules.isEmpty { lines.append("Next-Gen WAF rules Pion made: " + rules.map { "\($0.label) in workspace \($0.scope) [\($0.id)]" }.joined(separator: ", ")) }
            struct Kept: Encodable { let details: Resource; let acls: [[String: CellValue]]; let pionMade: [Owned] }
            return try ServiceResult(text: lines.joined(separator: "\n"), structured: Kept(details: target.details, acls: acls, pionMade: owned))
        }
    }

    struct BlockIP: ServiceOperation {
        struct Input: Decodable, Sendable { let service: String; let ip: String; let acl: String?; let reason: String }
        static let name = "block-ip"
        static let jobs: Set<ToolJob> = [.containment]
        static let readOnly = false, destructive = true
        static let summary = "Blocks an IP address or network at a service's edge by adding it to the service's blocklist ACL, pion_blocklist unless another is named, which its VCL denies: no new version, in effect within seconds. Gives the entry's ID, which unblock removes."
        static let input = JSONSchema.object([
            "service": .string("The service's ID or name."),
            "ip": .string("An IP address, or a network such as 203.0.113.0/24."),
            "acl": .string("The ACL's name or ID. pion_blocklist when left out."),
            "reason": .string("Why, as the approval request says; kept as the entry's comment."),
        ], required: ["service", "ip", "reason"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let (ip, subnet) = try Fastly.network(input.ip)
            let note = try Vercel.approvalNote(input.reason)
            let key = try await Fastly.recordKey(service)
            let target = try await Fastly.target(input.service, service)
            let acl = try await Fastly.acl(input.acl, of: target, service)
            let aclID = try Fastly.id(acl.id!, "the ACL"), label = ip + (subnet.map { "/\($0)" } ?? "")
            let entries = try await Fastly.read(Fastly.aclEditNeed) { try await Fastly.list(service, ["service", target.id, "acl", aclID, "entries"], paging: .numbered) }
            if let existing = entries.items.first(where: { $0.text("ip") == ip && $0.text("subnet").flatMap(Int.init) == subnet && $0.flag("negated") != true }) {
                throw ServiceError.input("Nothing was changed: \(label) is already in \(acl.text("name") ?? aclID) of \(target.name) [\(existing.id ?? "?")].")
            }
            var form = ["ip": ip, "negated": "0", "comment": note]
            if let subnet { form["subnet"] = String(subnet) }
            let path = ["service", target.id, "acl", aclID, "entry"]
            let made = try await Fastly.change(service, path, method: "POST", form: form, need: Fastly.aclEditNeed)
            guard let entryID = made.id.flatMap({ try? Fastly.id($0, "the entry") }) else {
                return ServiceResult(text: "Unverified: Fastly's answer gave no entry ID, so whether \(label) is blocked is not known. Read the ACL with service. " + Fastly.requested("POST", path, "ip=\(ip)"))
            }
            try Fastly.records.change(key) { $0.append(Owned(kind: "acl-entry", id: entryID, scope: "\(target.id)/\(aclID)", label: label, created: Date(),
                                                              made: ["ip": ip, "subnet": subnet.map(String.init) ?? ""])) }
            let (read, _) = await Vercel.readBack({ try await Fastly.get(service, ["service", target.id, "acl", aclID, "entry", entryID]) },
                                                  until: { $0.text("ip") == ip })
            guard read?.text("ip") == ip else {
                return ServiceResult(text: "Unverified: Fastly made entry \(entryID) for \(label), but reading it back did not show it. " + Fastly.requested("POST", path, "ip=\(ip)"))
            }
            return try ServiceResult(text: "Blocked \(label) on \(target.name): entry \(entryID) in \(acl.text("name") ?? aclID), in effect within seconds. Undo with unblock, entry \(entryID).",
                                     structured: ["service": target.id, "acl": aclID, "entry": entryID, "blocked": label])
        }
    }

    struct Unblock: ServiceOperation {
        struct Input: Decodable, Sendable { let service: String; let entry: String }
        static let name = "unblock"
        static let jobs: Set<ToolJob> = [.containment]
        static let readOnly = false, destructive = true
        static let summary = "Removes an ACL entry block-ip made, by its ID, only if Pion's record says it made it and the entry still blocks what it was made to."
        static let input = JSONSchema.object(["service": .string("The service's ID or name."), "entry": .string("The entry's ID, as block-ip gave it.")], required: ["service", "entry"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let entryID = try Fastly.id(input.entry, "the entry")
            let key = try await Fastly.recordKey(service)
            let target = try await Fastly.target(input.service, service)
            guard let owned = Fastly.records.first(key, where: { $0.kind == "acl-entry" && $0.id == entryID && $0.scope.hasPrefix(target.id + "/") }) else {
                throw ServiceError.input("Nothing was changed: Pion has no record of making entry \(entryID) in \(target.name), so it leaves it to the control panel.")
            }
            let aclID = String(owned.scope.dropFirst(target.id.count + 1)), path = ["service", target.id, "acl", aclID, "entry", entryID]
            let entry: Resource
            do { entry = try await Fastly.read(Fastly.aclEditNeed) { try await Fastly.get(service, path) } }
            catch ServiceError.notFound {
                try Fastly.records.change(key) { $0.removeAll { $0.id == entryID } }
                throw ServiceError.input("Nothing was changed: entry \(entryID) is no longer there; Pion's record of it is removed.")
            }
            guard entry.text("ip") == owned.made["ip"], (entry.text("subnet") ?? "") == (owned.made["subnet"] ?? "") else {
                throw ServiceError.input("Nothing was changed: entry \(entryID) now holds \(Fastly.entryLabel(entry)), not \(owned.label) as Pion made it, so someone changed it: leave it to the control panel.")
            }
            _ = try await Fastly.change(service, path, method: "DELETE", need: Fastly.aclEditNeed)
            guard await Fastly.gone({ try await Fastly.get(service, path) }) else {
                return ServiceResult(text: "Unverified: Fastly took the removal of entry \(entryID), but it still reads back. " + Fastly.requested("DELETE", path, ""))
            }
            try Fastly.records.change(key) { $0.removeAll { $0.id == entryID } }
            return try ServiceResult(text: "Unblocked \(owned.label) on \(target.name): entry \(entryID) removed.", structured: ["service": target.id, "entry": entryID, "unblocked": owned.label])
        }
    }

    struct Purge: ServiceOperation {
        struct Input: Decodable, Sendable { let service: String?; let url: String?; let key: String?; let all: Bool?; let soft: Bool? }
        static let name = "purge"
        static let jobs: Set<ToolJob> = [.containment]
        static let readOnly = false, destructive = true
        static let summary = "Purges a service's cache: one URL, every object tagged with a surrogate key, or everything. Soft unless soft is false, marking objects stale so the origin is asked again; purging everything is never soft. Cannot be undone."
        static let input = JSONSchema.object([
            "service": .string("The service's ID or name; needed for a key or everything."),
            "url": .string("One URL to purge, such as https://www.example.com/index.html. Its query, if any, is not purged: use a key."),
            "key": .string("A surrogate key: every object tagged with it is purged."),
            "all": .boolean("Purge everything the service has cached."),
            "soft": .boolean("Mark stale rather than remove. True when left out; ignored for everything."),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let given = [input.url != nil, input.key != nil, input.all == true].filter { $0 }.count
            guard given == 1 else { throw ServiceError.input("Nothing was purged: give exactly one of url, key or all.") }
            let soft = input.all != true && input.soft != false
            let headers = soft ? ["Fastly-Soft-Purge": "1"] : [:]
            let path: [String], what: String
            if let url = input.url {
                guard let parsed = URL(string: url.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""),
                      let host = parsed.host?.lowercased(), parsed.user == nil else {
                    throw ServiceError.input("Nothing was purged: give the URL as http or https with its host, such as https://www.example.com/index.html.")
                }
                guard parsed.query == nil, parsed.fragment == nil else { throw ServiceError.input("Nothing was purged: a URL with a query cannot be purged here; purge its surrogate key.") }
                let parts = parsed.path.split(separator: "/").map(String.init)
                guard parts.allSatisfy({ $0 != "." && $0 != ".." }) else { throw ServiceError.input("Nothing was purged: the URL's path holds . or ..") }
                path = ["purge", try ServiceInput.domain(host)] + parts
                what = "\(host)\(parsed.path.isEmpty ? "/" : parsed.path)"
            } else {
                guard let named = input.service else { throw ServiceError.input("Nothing was purged: name the service for a key or everything.") }
                let target = try await Fastly.target(named, service)
                if let key = input.key {
                    let key = try ServiceInput.quoted(key, "key", limit: 1_024)
                    guard !key.contains(where: { $0.isWhitespace || "/?#".contains($0) }) else { throw ServiceError.input("Nothing was purged: give one surrogate key, without spaces or slashes.") }
                    path = ["service", target.id, "purge", key]
                    what = "surrogate key \(key) on \(target.name)"
                } else {
                    path = ["service", target.id, "purge_all"]
                    what = "everything on \(target.name)"
                }
            }
            let answer = try await Fastly.change(service, path, method: "POST", headers: headers, need: Fastly.purgeNeed)
            guard answer.text("status")?.lowercased() == "ok" else {
                return ServiceResult(text: "Unverified: Fastly's answer to purging \(what) did not say ok. " + Fastly.requested("POST", path, soft ? "with Fastly-Soft-Purge: 1" : ""))
            }
            return try ServiceResult(text: "Purged \(what)\(soft ? ", softly" : ""): Fastly said ok\(answer.text("id").map { " (purge \($0))" } ?? ""). This cannot be undone; the next requests are fetched from the origin.",
                                     structured: ["purged": what, "soft": soft ? "true" : "false", "id": answer.text("id") ?? ""])
        }
    }

    struct Rollback: ServiceOperation {
        struct Input: Decodable, Sendable { let service: String; let version: Int }
        static let name = "rollback"
        static let jobs: Set<ToolJob> = [.containment]
        static let readOnly = false, destructive = true
        static let summary = "Makes an earlier version of a service the active one, such as the version before a suspicious change, and gives the version that was active, which activating again undoes it."
        static let input = JSONSchema.object(["service": .string("The service's ID or name."), "version": .integer("The version's number to activate.", minimum: 1)],
                                             required: ["service", "version"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let target = try await Fastly.target(input.service, service)
            let versions = target.details.items("versions").compactMap { $0.number("number").map { Int($0) } }
            guard versions.contains(input.version) else { throw ServiceError.input("Nothing was changed: \(target.name) has no version \(input.version). service lists its recent versions.") }
            guard target.active != input.version else { throw ServiceError.input("Nothing was changed: version \(input.version) of \(target.name) is already active.") }
            let path = ["service", target.id, "version", String(input.version), "activate"]
            _ = try await Fastly.change(service, path, method: "PUT", need: Fastly.activateNeed)
            let (read, _) = await Vercel.readBack({ try await Fastly.get(service, ["service", target.id, "details"]) },
                                                  until: { $0.number("active_version.number").map { Int($0) } == input.version })
            guard read?.number("active_version.number").map({ Int($0) }) == input.version else {
                return ServiceResult(text: "Unverified: Fastly took activating version \(input.version) of \(target.name), but the active version did not read back as it. " + Fastly.requested("PUT", path, ""))
            }
            return try ServiceResult(text: "\(target.name) now serves version \(input.version)\(target.active.map { ", in place of \($0); activate \($0) again to undo it" } ?? "").",
                                     structured: ["service": target.id, "active": String(input.version), "was": target.active.map(String.init) ?? ""])
        }
    }

    struct RevokeToken: ServiceOperation {
        struct Input: Decodable, Sendable { let token: String }
        static let name = "revoke-token"
        static let jobs: Set<ToolJob> = [.containment]
        static let readOnly = false, destructive = true
        static let summary = "Revokes an API token or automation token by its ID, as event-log and api-tokens give it, at once and for good; Pion never revokes its own. Someone else's API token takes a superuser."
        static let input = JSONSchema.object(["token": .string("The token's ID.")], required: ["token"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let id = try Fastly.id(input.token, "the token")
            let own = try await Fastly.read(Fastly.revokeNeed) { try await Fastly.get(service, ["tokens", "self"]) }
            guard own.id != id else { throw ServiceError.input("Nothing was changed: \(id) is this tool's own token.") }
            var path = ["tokens", id], token: Resource
            do { token = try await Fastly.read(Fastly.revokeNeed) { try await Fastly.get(service, path) } }
            catch ServiceError.notFound {
                path = ["automation-tokens", id]
                do { token = try await Fastly.read(Fastly.revokeNeed) { try await Fastly.get(service, path) } }
                catch ServiceError.notFound { throw ServiceError.input("Nothing was changed: the account has no API or automation token \(id) that this token can see.") }
            }
            let label = "\(path[0] == "tokens" ? "API token" : "automation token") \(token.text("name") ?? id)" + (token.text("user_id").map { " of user \($0)" } ?? "")
            _ = try await Fastly.change(service, path, method: "DELETE", need: Fastly.revokeNeed)
            guard await Fastly.gone({ try await Fastly.get(service, path) }) else {
                return ServiceResult(text: "Unverified: Fastly took revoking \(label), but it still reads back. " + Fastly.requested("DELETE", path, ""))
            }
            return try ServiceResult(text: "Revoked \(label) [\(id)]. It cannot be restored: its owner makes a new token.", structured: ["revoked": id, "kind": path[0]])
        }
    }

    struct WAFBlockIP: ServiceOperation {
        struct Input: Decodable, Sendable { let workspace: String; let ip: String; let hours: Int?; let reason: String }
        static let name = "waf-block-ip"
        static let jobs: Set<ToolJob> = [.containment]
        static let readOnly = false, destructive = true
        static let summary = "Blocks an IP address in a Next-Gen WAF workspace with a request rule of its own that expires, 24 hours unless asked. Gives the rule's ID, which waf-unblock removes."
        static let input = JSONSchema.object([
            "workspace": .string("The workspace's ID or name."), "ip": .string("The IP address."),
            "hours": .integer("How long the block lasts. 24 when left out.", minimum: 1, maximum: 720),
            "reason": .string("Why, as the approval request says; kept as the rule's description."),
        ], required: ["workspace", "ip", "reason"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let ip = try ServiceInput.ip(input.ip), note = try Vercel.approvalNote(input.reason)
            let hours = input.hours ?? 24
            guard (1...720).contains(hours) else { throw ServiceError.input("Nothing was changed: give hours from 1 to 720.") }
            let key = try await Fastly.recordKey(service)
            let workspace = try await Fastly.workspaces(input.workspace, service).workspaces[0]
            let id = try Fastly.id(workspace.id ?? "", "the workspace"), path = ["ngwaf", "v1", "workspaces", id, "rules"]
            let expires = Fastly.iso(Date().addingTimeInterval(Double(hours) * 3_600))
            let made = try await Fastly.change(service, path, method: "POST", json: [
                "type": "request", "description": note, "enabled": true, "group_operator": "all", "expires_at": expires,
                "conditions": [["type": "single", "field": "ip", "operator": "equals", "value": ip]], "actions": [["type": "block"]],
            ] as [String: Any], need: Fastly.wafEditNeed)
            guard let ruleID = made.id.flatMap({ try? Fastly.id($0, "the rule") }) else {
                return ServiceResult(text: "Unverified: Fastly's answer gave no rule ID, so whether \(ip) is blocked is not known. " + Fastly.requested("POST", path, "blocking \(ip)"))
            }
            try Fastly.records.change(key) { $0.append(Owned(kind: "waf-rule", id: ruleID, scope: id, label: ip, created: Date(), made: ["ip": ip])) }
            let (read, _) = await Vercel.readBack({ try await Fastly.get(service, path + [ruleID]) }, until: { $0.id == ruleID })
            guard read?.id == ruleID else {
                return ServiceResult(text: "Unverified: Fastly made rule \(ruleID) blocking \(ip), but reading it back did not show it. " + Fastly.requested("POST", path, "blocking \(ip)"))
            }
            return try ServiceResult(text: "Blocked \(ip) in \(Fastly.workspaceName(workspace)) until \(expires): rule \(ruleID). Undo with waf-unblock, rule \(ruleID).",
                                     structured: ["workspace": id, "rule": ruleID, "blocked": ip, "expires": expires])
        }
    }

    struct WAFUnblock: ServiceOperation {
        struct Input: Decodable, Sendable { let workspace: String; let rule: String }
        static let name = "waf-unblock"
        static let jobs: Set<ToolJob> = [.containment]
        static let readOnly = false, destructive = true
        static let summary = "Removes a Next-Gen WAF rule waf-block-ip made, by its ID, only if Pion's record says it made it."
        static let input = JSONSchema.object(["workspace": .string("The workspace's ID or name."), "rule": .string("The rule's ID, as waf-block-ip gave it.")],
                                             required: ["workspace", "rule"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let ruleID = try Fastly.id(input.rule, "the rule")
            let key = try await Fastly.recordKey(service)
            let workspace = try await Fastly.workspaces(input.workspace, service).workspaces[0]
            let id = try Fastly.id(workspace.id ?? "", "the workspace")
            guard let owned = Fastly.records.first(key, where: { $0.kind == "waf-rule" && $0.id == ruleID && $0.scope == id }) else {
                throw ServiceError.input("Nothing was changed: Pion has no record of making rule \(ruleID) in \(Fastly.workspaceName(workspace)), so it leaves it to the control panel.")
            }
            let path = ["ngwaf", "v1", "workspaces", id, "rules", ruleID]
            do { _ = try await Fastly.read(Fastly.wafEditNeed) { try await Fastly.get(service, path) } }
            catch ServiceError.notFound {
                try Fastly.records.change(key) { $0.removeAll { $0.id == ruleID } }
                throw ServiceError.input("Nothing was changed: rule \(ruleID) is no longer there, as it may have expired; Pion's record of it is removed.")
            }
            _ = try await Fastly.change(service, path, method: "DELETE", need: Fastly.wafEditNeed)
            guard await Fastly.gone({ try await Fastly.get(service, path) }) else {
                return ServiceResult(text: "Unverified: Fastly took removing rule \(ruleID), but it still reads back. " + Fastly.requested("DELETE", path, ""))
            }
            try Fastly.records.change(key) { $0.removeAll { $0.id == ruleID } }
            return try ServiceResult(text: "Unblocked \(owned.label) in \(Fastly.workspaceName(workspace)): rule \(ruleID) removed.", structured: ["workspace": id, "rule": ruleID, "unblocked": owned.label])
        }
    }

    struct SetWAFMode: ServiceOperation {
        struct Input: Decodable, Sendable { let workspace: String; let mode: String }
        static let name = "set-waf-mode"
        static let jobs: Set<ToolJob> = [.containment]
        static let readOnly = false, destructive = true
        static let summary = "Turns a Next-Gen WAF workspace to blocking, so requests it judges attacks are blocked rather than only logged, or back to logging; gives the mode it had, which setting again undoes it."
        static let input = JSONSchema.object(["workspace": .string("The workspace's ID or name."), "mode": .string("The mode to set.", oneOf: ["block", "log"])],
                                             required: ["workspace", "mode"])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let mode = try ServiceInput.oneOf(input.mode.lowercased(), ["block", "log"], "mode")
            let workspace = try await Fastly.workspaces(input.workspace, service).workspaces[0]
            let id = try Fastly.id(workspace.id ?? "", "the workspace"), was = workspace.text("mode") ?? "not given"
            guard was != mode else { throw ServiceError.input("Nothing was changed: \(Fastly.workspaceName(workspace)) is already in \(mode) mode.") }
            let path = ["ngwaf", "v1", "workspaces", id]
            _ = try await Fastly.change(service, path, method: "PATCH", json: ["mode": mode], need: Fastly.wafEditNeed)
            let (read, _) = await Vercel.readBack({ try await Fastly.get(service, path) }, until: { $0.text("mode") == mode })
            guard read?.text("mode") == mode else {
                return ServiceResult(text: "Unverified: Fastly took setting \(Fastly.workspaceName(workspace)) to \(mode), but it did not read back so. " + Fastly.requested("PATCH", path, "mode \(mode)"))
            }
            return try ServiceResult(text: "\(Fastly.workspaceName(workspace)) is now in \(mode) mode, from \(was); set \(was) again to undo it.",
                                     structured: ["workspace": id, "mode": mode, "was": was])
        }
    }

    struct ContainmentCheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.containment]
        static let summary = "Which token and user this is, whether they may change services, and what Fastly Containment reads before acting, tried once: ✓ or ✗ with exactly what to change. It changes nothing."
        static let input = JSONSchema.object([:])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            try await Fastly.checkAccess(service, tool: Fastly.containment.name, writes: true, probes: [
                (Fastly.servicesNeed.title, Fastly.servicesNeed, { Vercel.plural(try await Fastly.list(service, ["service"], paging: .numbered, pages: 1).items.count, "service") }),
                (Fastly.revokeNeed.title, Fastly.revokeNeed, {
                    let customer = try Fastly.id(try await Fastly.customer(service).id ?? "", "the account")
                    return Vercel.plural(try await Fastly.list(service, ["customer", customer, "tokens"], paging: .numbered, pages: 1).items.count, "token") + " seen"
                }),
                (Fastly.wafNeed.title, Fastly.wafNeed, { Vercel.plural(try await Fastly.list(service, ["ngwaf", "v1", "workspaces"], paging: .ngwaf, pages: 1).items.count, "workspace") }),
            ])
        }
    }
}
