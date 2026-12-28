// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Jamf Pro Detection: what is on the Macs (apps, active services and local accounts), read across the fleet so that what
/// is odd or on one Mac only stands out. Jamf Pro keeps less of each than Kandji: a service is only a name, nothing says
/// when a thing first appeared, and services and accounts are there only once an admin has it collect them.
extension Jamf {
    public static let detection = ToolDefinition(
        id: "75e781c1-8e9c-4704-a420-237933a3b29b", name: "Jamf Pro Detection",
        summary: "What is on the Macs Jamf Pro manages: apps, active services, local accounts and protections turned off, across the fleet, read-only.",
        defaultInstructions: """
        Use Jamf Pro Detection to look for what should not be on the Macs Jamf Pro manages. apps lists the apps across \
        the fleet, services the background services running, and local-users the accounts, administrators first: each \
        groups the same thing on every Mac and puts what looks odd, then what is on fewest Macs, first. Something on one \
        Mac only is a lead, not a finding: developers and IT staff have software nobody else does, so look it up by name \
        and bundle ID with your other tools, and ask whose Mac it is. Give apps a name to see its versions, such as when \
        one is known to be vulnerable, or serialNumber for one Mac under investigation. computers names the Macs with \
        System Integrity Protection, Gatekeeper, the firewall or FileVault off, and those out of touch; computer reads \
        one Mac in full, with its owner, profiles and accounts. Cite each Mac's serial number. These tools only read. \
        When a tool is refused, run check-access and tell the champion exactly what it says to change.

        ## Caveats

        - Jamf Pro lists what is on a Mac and does not judge it: nothing here says a thing is malware, and you are not \
        woken for anything. Detections are in the organisation's endpoint security product, such as Jamf Protect.
        - Apps are looked for only in /Applications and in the folders an admin added, so one run from Downloads, a home \
        folder or a hidden folder is most likely not listed: never say an app is on no Mac, only that Jamf Pro lists none.
        - Jamf Pro does not collect services or local accounts until an admin turns that on, and hidden accounts are a \
        choice of their own. A Mac that lists none has not been looked at.
        - A service is only a name: not what it runs, where from or who signed it, nor is an app's signature given. \
        Anything may call itself com.apple.something.
        - Everything is as of each Mac's last inventory, often a day or more old, and Jamf Pro does not say when a thing \
        first appeared: to know what is new, keep what you found and compare.
        - 2,000 Macs are read unless you ask for everything. Until then what looks rare may not be.
        - This tool changes nothing. Locking or shutting down a Mac is Jamf Pro Containment's, and neither isolates one from \
        the network: ask the champion to.
        """,
        iconName: "jamf",
        configuration: .connection(.init(endpointTemplate: "{address}/api",
                                         fields: [addressField],
                                         clientCredentials: ClientCredentialsPreset(tokenEndpointTemplate: "{address}/api/v1/oauth/token"),
                                         adapter: "jamf-detection")),
        setup: client(named: "Pion Detection", "only **\(readComputers)**") + [
            "Jamf Pro lists less than it could until it is told to. In **Settings › Computer management › [Inventory collection](\(inventoryGuide))**, choose **Edit** and have it collect local user accounts, hidden ones too, and active services, and under **Software** add search paths for apps kept outside `/Applications`. Each Mac reports them at its next inventory.",
            addressStep,
        ])

    /// Jamf Cloud's address or a self-hosted server's, for the tools that take either.
    static let addressField = ToolField(key: "address", title: "Jamf Pro address", placeholder: "https://kestrel.jamfcloud.com", kind: .address)
    static let addressStep = "For the address, give the one you open Jamf Pro at, with `https://`, such as `https://kestrel.jamfcloud.com`; a self-hosted server's with its port and any path, such as `https://jamf.example.com:8443`. Then ask an agent to run check-access."

    /// Jamf's own page on what its inventory collects.
    static let inventoryGuide = "https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Configuring_the_Computer_Inventory_Collection_Settings"

    public static let detectionAdapter = OperationAdapter(operations: operations, auditTool: true)

    // MARK: Reading

    /// One kind of thing a Mac's inventory lists.
    enum Listed: CaseIterable {
        case apps, services, accounts
        var section: String { switch self { case .apps: "APPLICATIONS"; case .services: "SERVICES"; case .accounts: "LOCAL_USER_ACCOUNTS" } }
        /// What Jamf Pro calls them where it is told to collect them.
        var collected: String { switch self { case .apps: "applications"; case .services: "active services"; case .accounts: "local user accounts" } }
        func count(_ mac: Mac) -> Int {
            switch self { case .apps: mac.applications?.count ?? 0; case .services: mac.services?.count ?? 0; case .accounts: mac.localUserAccounts?.count ?? 0 }
        }
    }

    /// Macs read in each page of an inventory: a Mac can list hundreds of things, and one answer may hold 8 MiB.
    static let inventoryPageSize = 25

    /// Whether any of `values` contains what was asked for, as everything does when nothing was.
    private static func matches(_ asked: String?, _ values: String?...) -> Bool {
        asked.map { asked in values.contains { $0?.localizedCaseInsensitiveContains(asked) == true } } ?? true
    }

    /// What every Mac lists of `kind`, or one Mac, as `describe` says each thing: nil for one to leave out, which `note`
    /// then counts.
    static func inventory(_ kind: Listed, _ input: FleetInventory.Input, _ things: (one: String, many: String), on service: ServiceClient, note: (Int) -> String?,
                          _ describe: (Mac) throws -> [(name: String, detail: String, concerns: [String])?]) async throws -> ServiceResult {
        _ = try input.listed
        _ = try input.asked
        guard input.days == nil else { throw ServiceError.input("Jamf Pro does not say when a thing first appeared, so days cannot be asked for.") }
        let serial = try input.serialNumber.map { try filterValue($0, "the serial number") }
        let read: (items: [Mac], total: Int?, complete: Bool) = try await all(
            service, ["v4", "computers-inventory"], sections: ["GENERAL", "HARDWARE", kind.section], sort: Mac.sort, filter: serial.map { "hardware.serialNumber==\"\($0)\"" },
            pageSize: inventoryPageSize, pages: ReadLimit.most(2_000 / inventoryPageSize))
        if let serial, read.items.isEmpty { return try ServiceResult(text: "Jamf Pro has no Mac with serial number \(serial).", structured: ["serialNumber": serial]) }
        let none = read.items.filter { kind.count($0) == 0 }.count
        if none > 0, none == read.items.count {
            let macs = none == 1 ? "The one Mac read lists no" : "None of the \(none) Macs read lists any"
            return try ServiceResult(text: "\(macs) \(kind.collected). That does not mean there are none: Jamf Pro lists them only where it is set to collect them, under Settings › "
                                        + "Computer management › Inventory collection, from each Mac's next inventory on. Ask the champion whether it is.",
                                     structured: FleetInventory(records: 0, complete: read.complete, macs: 0, different: 0, toLookAt: 0, macsListingNone: none, items: []))
        }
        var omitted = 0, records: [FleetInventory.Record] = []
        for mac in read.items {
            let named = "\(FleetInventory.line(mac.general?.name ?? mac.id ?? "?")) (\(mac.hardware?.serialNumber ?? "no serial number"))"
            for thing in try describe(mac) {
                guard let thing else { omitted += 1; continue }
                records.append(.init(key: mac.id ?? named, mac: named, name: thing.name, detail: thing.detail, concerns: thing.concerns))
            }
        }
        let unlisted = none == 0 ? nil : "\(none) of the \(read.items.count) Macs read \(none == 1 ? "lists none, so what is on it is" : "list none, so what is on them is") not known."
        let notes = [note(omitted), unlisted].compactMap { $0 }
        return try FleetInventory.result(records, complete: read.complete, input, service: "Jamf Pro", things, narrowing: "serialNumber", macsListingNone: none,
                                         note: notes.isEmpty ? nil : notes.joined(separator: "\n"))
    }

    // MARK: Apps and services

    struct Apps: ServiceOperation {
        typealias Input = FleetInventory.Input
        static let name = "apps"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "The apps Jamf Pro lists on the Macs: where each is, its bundle ID and how many Macs have it, oddly placed and rare ones first. Give a name to find one app and tell its versions apart. Jamf Pro looks only in /Applications and folders an admin added, and does not say who signed an app."
        static let input = FleetInventory.schema(name: "Only apps whose name or bundle ID contains this, each version on its own.")

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let asked = try input.asked
            return try await Jamf.inventory(.apps, input, ("app", "apps"), on: service, note: { _ in nil }) { mac in
                (mac.applications ?? []).filter { matches(asked, $0.name, $0.bundleId) }.map { app in
                    let path = app.path ?? ""
                    var concerns = FleetInventory.oddPlaces(path)
                    if app.bundleId?.hasPrefix("com.apple.") == true, !path.isEmpty, !path.hasPrefix("/Applications/"), !path.hasPrefix("/System/") {
                        concerns.append("named as Apple's but outside /Applications and /System")
                    }
                    // Versions are told apart only for the app asked about: across the fleet they would make every app rare.
                    let name = [app.name ?? app.bundleId ?? "?", asked == nil ? nil : app.version].compactMap { $0 }.map { FleetInventory.line($0) }.joined(separator: " ")
                    let detail = [path, app.bundleId ?? ""].filter { !$0.isEmpty }.map { ", " + FleetInventory.line($0) }.joined()
                    return (name, detail + (app.macAppStore == true ? ", from the App Store" : ""), concerns)
                }
            }
        }
    }

    struct Services: ServiceOperation {
        typealias Input = FleetInventory.Input
        static let name = "services"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "The background services running on the Macs at their last inventory, by name, with how many Macs have each, rare ones first, leaving out those named as Apple's. Jamf Pro gives only the name, and only where it is set to collect active services."
        static let input = FleetInventory.schema(name: "Only services whose name contains this, such as com.example.", all: "Also list those named com.apple.something.")

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let asked = try input.asked
            return try await Jamf.inventory(.services, input, ("service", "services"), on: service, note: {
                $0 == 0 ? nil : "\($0) named as Apple's left out, though anything may take such a name: give all to list them."
            }) { mac in
                (mac.services ?? []).map { $0.name ?? "?" }.filter { matches(asked, $0) }
                    .map { input.all != true && $0.hasPrefix("com.apple.") ? nil : (FleetInventory.line($0), "", []) }
            }
        }
    }

    // MARK: Local accounts

    struct LocalUsers: ServiceOperation {
        typealias Input = FleetInventory.Input
        static let name = "local-users"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection, .audit]
        static let summary = "The local accounts on the Macs, leaving out macOS's own: administrators, those numbered as system accounts and those with an oddly placed home first, with the Macs each is on. Jamf Pro lists them only where it is set to collect local user accounts, and hidden ones only where it is set to."
        static let input = FleetInventory.schema(name: "Only accounts whose username contains this.")

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let asked = try input.asked
            return try await Jamf.inventory(.accounts, input, ("local account", "local accounts"), on: service, note: FleetInventory.systemAccountsNote) { mac in
                (mac.localUserAccounts ?? []).filter { matches(asked, $0.username) }.map { account in
                    guard FleetInventory.isPersons(account.username) else { return nil }
                    return (FleetInventory.account(account.username, fullName: account.fullName), account.uid.map { ", uid " + FleetInventory.line($0) } ?? "",
                            FleetInventory.accountConcerns(administrator: account.admin == true, hidden: false, uid: account.uid.flatMap { Int($0) })
                                + FleetInventory.oddPlaces(account.homeDirectory ?? "").map { "home " + $0 })
                }
            }
        }
    }
}
