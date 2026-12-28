// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Jamf Pro: the Macs, iPhones and iPads it manages, with their OS versions, check-ins, FileVault and data protection,
/// security settings and owners, as evidence that endpoints are managed, encrypted and patched. Read through an API
/// client's ID and secret, exchanged for short tokens, at Jamf Cloud or at a self-hosted server's own address and port.
/// Three tools, each with a client of its own: Detection looks for what should not be on the Macs (JamfDetection.swift) with
/// only Read Computers, Audit, here, also takes Read Mobile Devices for mobile-devices, and Containment sends commands
/// (JamfContainment.swift). check-access tries each read once and lists any privilege the client holds beyond those,
/// where Jamf Pro says.
///
/// The tool's guide is Incubator/Pion/docs/tools/jamf.md. Change it with the setup steps, privileges or operations here.
public enum Jamf {
    static let instructions = """
        Use Jamf Pro Audit for evidence that endpoints are managed, encrypted and patched. computers counts every Mac Jamf Pro \
        manages, by macOS version, FileVault, when it was last in touch, and System Integrity Protection, Gatekeeper and \
        firewall, and lists those needing attention first; give minimumVersion to count Macs below the version the \
        policy requires. computer reads one Mac in full by serial number or name, with its owner, configuration \
        profiles and local administrator accounts, for a sampled device. local-users lists the local accounts across the \
        Macs, administrators first. mobile-devices does the same as computers for \
        iPhones and iPads: managed, supervised, passcode and data protection, jailbreak, iOS version. Record each \
        population and exception as evidence, citing the device's serial number and the date read. A device Jamf Pro \
        does not list is unmanaged as far as Jamf knows: compare the count with the asset inventory. These tools only \
        read. When a tool is refused, run check-access and tell the champion exactly what it says to change.

        ## Caveats

        - computers and mobile-devices read 2,000 devices each unless you ask for everything, and say so: until then, \
        counts of a larger fleet cover only those.
        - Jamf Pro does not collect local accounts until an admin turns that on, and hidden ones are a choice of their \
        own: a Mac that lists none has not been looked at.
        - Everything is as of each device's last inventory, which can be weeks old: check it before calling a device \
        compliant or not.
        - minimumVersion judges iPhones and iPads only among mobile devices. Apple TV, Apple Watch and Vision Pro are \
        counted but not judged.
        - A Mac whose FileVault is still encrypting, or waiting for a restart, counts as unknown, not as unencrypted.
        - Jamf Pro says how a device is set up, not what ran on it: nothing here shows malware or an attack.
        """

    public static let cloud = ToolDefinition(
        id: "a30f2d41-1c0a-4288-bd12-3796f2ba7a57", name: "Jamf Pro Audit",
        summary: "Macs, iPhones and iPads managed in Jamf Pro: OS versions, check-ins, FileVault, security settings, local accounts and owners, read-only.",
        defaultInstructions: instructions, iconName: "jamf",
        configuration: .connection(.init(endpointTemplate: "https://{host}/api",
                                         fields: [ToolField(key: "host", title: "Jamf Cloud host", placeholder: "kestrel.jamfcloud.com", kind: .host)],
                                         clientCredentials: ClientCredentialsPreset(tokenEndpointTemplate: "https://{host}/api/v1/oauth/token"),
                                         adapter: "jamf")),
        setup: cloudSetup)

    /// A Jamf Pro the organisation runs, usually on port 8443, at the address its console opens at.
    public static let server = ToolDefinition(
        id: "06fd3283-1bd0-497e-a13e-ef9a392fe787", name: "Self-Hosted Jamf Pro Audit",
        summary: "A self-hosted Jamf Pro: Macs, iPhones and iPads, OS versions, check-ins, FileVault, security settings and owners, read-only.",
        defaultInstructions: instructions, iconName: "jamf",
        configuration: .connection(.init(endpointTemplate: "{address}/api",
                                         fields: [ToolField(key: "address", title: "Jamf Pro address", placeholder: "https://jamf.example.com:8443", kind: .address)],
                                         clientCredentials: ClientCredentialsPreset(tokenEndpointTemplate: "{address}/api/v1/oauth/token"),
                                         adapter: "jamf")),
        setup: serverSetup)

    /// The privileges the tools read with, as Jamf Pro's API role page names them.
    static let readComputers = "Read Computers", readMobileDevices = "Read Mobile Devices"

    /// Jamf's own page on API roles and clients; the console has no stable link of its own.
    static let rolesGuide = "https://learn.jamf.com/bundle/jamf-pro-documentation-current/page/API_Roles_and_Clients.html"

    /// The steps that make a tool's role and client, both `named` after it, the role with `privileges`.
    static func client(named name: String, _ privileges: String) -> [String] { [
        "In Jamf Pro, open **Settings › System › [API roles and clients](\(rolesGuide))** and the **API Roles** tab, and choose **New**. Name it \(name) and, in **Jamf Pro API role privileges**, add \(privileges). Save it.",
        "Open the **API Clients** tab and choose **New**. Name it \(name), kept for this tool alone, add the \(name) role under **API Roles**, give **Access Token Lifetime** a short time such as 600 seconds, and save. Choose **Edit**, then **Enable API Client**, and save.",
        "Choose **Generate Client Secret**, then **Create Secret**, and copy the **Client ID** and **Client Secret** here; Jamf Pro shows the secret only once.",
    ] }

    private static let auditClient = client(named: "Pion Audit", "only **\(readComputers)** and **\(readMobileDevices)**; leave out \(readMobileDevices) to go without iPhones and iPads")

    static let cloudSetup = auditClient + [
        "For the host, give the name you open Jamf Pro at, without `https://`, such as `kestrel.jamfcloud.com`. Then ask an agent to run check-access.",
    ]

    static let serverSetup = auditClient + [
        "For the address, give the one you open Jamf Pro at, with `https://` and its port, such as `https://jamf.example.com:8443`, and any path it is served under. Then ask an agent to run check-access.",
    ]

    /// Every operation, each naming the jobs it serves.
    static let operations: [any ServiceOperation] = [
        IssueAccessToken(), Computers(), Computer(), MobileDevices(), Apps(), Services(), LocalUsers(), CheckAccess(), DetectionCheckAccess(),
        LockDevice(), RestartDevice(), ShutDownDevice(), EnableLostMode(), DisableLostMode(), DisableRemoteDesktop(), EnableRemoteDesktop(), ActionStatus(), ContainmentCheckAccess(),
    ]

    public static let auditAdapter = OperationAdapter(operations: operations, job: .audit)

    // MARK: Limits

    /// Devices asked for in each page: Jamf Pro's default.
    static let pageSize = 100
    /// The most pages one population reads, 2,000 devices; a larger fleet is counted from the first 2,000 and says so.
    static var maximumPages: Int { ReadLimit.most(20) }
    /// The values `show` takes, each a kind of issue but all and attention.
    static let shown = ["attention", "all", "unencrypted", "stale", "outdated", "unmanaged"]

    // MARK: Reading

    /// One page of a Jamf Pro inventory listing.
    struct Page<Item: Decodable>: Decodable { let totalCount: Int?; let results: [Item]? }

    /// Every record of an inventory listing with `sections`, page by page, up to `maximumPages`: the records, Jamf
    /// Pro's count, and whether every one was read. Pages are sorted by `sort`, a unique ID, since Jamf Pro's own
    /// order by name leaves ties free to move between pages.
    static func all<Item: Decodable>(_ service: ServiceClient, _ path: [String], sections: [String], sort: String, filter: String? = nil,
                                     pageSize: Int = Jamf.pageSize, pages: Int = maximumPages) async throws -> (items: [Item], total: Int?, complete: Bool) {
        var items: [Item] = [], total: Int?
        for page in 0..<pages {
            let answer = try await service.get(path, query: ["page": String(page), "page-size": String(pageSize), "sort": sort, "filter": filter],
                                               repeated: ["section": sections], as: Page<Item>.self)
            guard let results = answer.results else { throw ServiceError.unreadable }
            total = answer.totalCount ?? total
            items += results
            if results.count < pageSize || total.map({ items.count >= $0 }) == true { return (items, total, true) }
        }
        return (items, total, false)
    }

    /// A value for an RSQL filter, inside double quotes, refused when it holds one, a backslash or a line break.
    static func filterValue(_ value: String, _ name: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 200, !value.contains(where: { $0 == "\"" || $0 == "\\" || $0.isNewline }) else {
            throw ServiceError.input("Give \(name) on one line, without double quotes or backslashes.")
        }
        return value
    }

    /// What decides an issue: how long without contact is stale, and the oldest version allowed, if any.
    struct Rules {
        let staleDays: Int
        let minimum: (text: String, parts: [Int])?
        let show: String
        let limit: Int
        var now = Date()

        init(staleDays: Int?, minimumVersion: String?, show: String?, limit: Int?) throws {
            self.staleDays = staleDays ?? 30
            guard (1...365).contains(self.staleDays) else { throw ServiceError.input("Give staleDays between 1 and 365.") }
            if let text = minimumVersion?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
                guard let parts = ServiceInput.version(text), parts.count <= 3 else { throw ServiceError.input("Give minimumVersion as numbers and dots, such as 15.6 or 18.6.2.") }
                minimum = (text, parts)
            } else { minimum = nil }
            self.show = try ServiceInput.oneOf(show ?? "attention", Jamf.shown, "show")
            self.limit = limit ?? 50
            guard (1...200).contains(self.limit) else { throw ServiceError.input("List between 1 and 200 devices.") }
        }

        /// How many days since `time`, or nil when it is not a time.
        func days(since time: String?) -> Int? {
            ServiceAlert.time(time).map { Int(now.timeIntervalSince($0) / 86_400) }
        }
    }

    /// One device as the evidence lists show it, Mac or mobile, with what needs attention.
    struct Device: Encodable {
        let id: String?, name: String?, serialNumber: String?, model: String?, type: String
        let osVersion: String?, lastContact: String?, managed: Bool?, encrypted: Bool?
        let owner: String?
        /// What Jamf Pro said of the device's encryption and protections, by name.
        let settings: [String: String]
        /// What needs attention, said in words.
        var issues: [String] = []
        /// The kinds of `issues`, as `show` names them; settings such as a disabled firewall are only attention.
        var kinds: Set<String> = []

        enum CodingKeys: String, CodingKey { case id, name, serialNumber, model, type, osVersion, lastContact, managed, encrypted, owner, settings, issues }

        mutating func flag(_ kind: String, _ issue: String) { kinds.insert(kind); issues.append(issue) }

        /// The issues every device can have: unmanaged, not encrypted, out of touch, below the minimum version.
        mutating func judge(_ rules: Rules, versioned: Bool) {
            if managed == false { flag("unmanaged", "not managed") }
            if encrypted == false { flag("unencrypted", "not encrypted" + (settings["encryption"].map { " (\($0))" } ?? "")) }
            if let days = rules.days(since: lastContact) {
                if days >= rules.staleDays { flag("stale", "no contact for \(days) days") }
            } else { flag("stale", "no contact recorded") }
            if versioned, let minimum = rules.minimum {
                if let version = ServiceInput.version(osVersion) {
                    if ServiceInput.below(version, minimum.parts) { flag("outdated", "\(osVersion ?? "?") is below \(minimum.text)") }
                } else { flag("outdated", "no OS version recorded") }
            }
        }

        var line: String {
            var line = "- \(name ?? id ?? "?") (\([serialNumber, model].compactMap { $0 }.joined(separator: ", ")))"
            line += ", \(osVersion ?? "unknown OS"), last contact \(lastContact.map { String($0.prefix(10)) } ?? "never")"
            if let owner { line += ", \(owner)" }
            return line + (issues.isEmpty ? "" : ": " + issues.joined(separator: "; "))
        }
    }

    /// What a population read found: counts, the versions seen, and the devices `rules` lists, those with most
    /// issues first.
    struct Population: Encodable {
        let kind: String, total: Int, read: Int, complete: Bool
        let managed: Int, encrypted: Int, notEncrypted: Int, encryptionUnknown: Int
        let staleDays: Int, stale: Int
        let minimumVersion: String?, outdated: Int?
        let versions: [String: Int]
        /// How many devices have each issue, by its words without the device's own details.
        let issueCounts: [String: Int]
        let show: String, matching: Int
        let devices: [Device]

        init(kind: String, devices all: [Device], total: Int?, complete: Bool, rules: Rules, counted: [String: Int]) {
            self.kind = kind
            self.total = max(total ?? all.count, all.count); read = all.count; self.complete = complete
            managed = all.filter { $0.managed == true }.count
            encrypted = all.filter { $0.encrypted == true }.count
            notEncrypted = all.filter { $0.encrypted == false }.count
            encryptionUnknown = all.filter { $0.encrypted == nil }.count
            staleDays = rules.staleDays
            stale = all.filter { $0.kinds.contains("stale") }.count
            minimumVersion = rules.minimum?.text
            outdated = rules.minimum.map { _ in all.filter { $0.kinds.contains("outdated") }.count }
            versions = Dictionary(all.map { ($0.osVersion ?? "unknown", 1) }, uniquingKeysWith: +)
            issueCounts = counted
            show = rules.show
            let matched = all.filter { device in
                switch rules.show {
                case "all": true
                case "attention": !device.issues.isEmpty
                default: device.kinds.contains(rules.show)
                }
            }.sorted { ($0.issues.count, $1.name ?? "") > ($1.issues.count, $0.name ?? "") }
            matching = matched.count
            devices = Array(matched.prefix(rules.limit))
        }

        var text: String {
            var text = "\(total) \(kind)" + (complete ? "" : ", of which the first \(read) were read: the counts cover only those") + ": "
            text += "\(managed) managed; \(encrypted) encrypted, \(notEncrypted) not, \(encryptionUnknown) unknown; "
            text += "\(stale) without contact for \(staleDays) days or more"
            if let minimumVersion, let outdated { text += "; \(outdated) below \(minimumVersion)" }
            text += "."
            if !issueCounts.isEmpty {
                text += "\nAlso: " + issueCounts.sorted { $0.key < $1.key }.map { "\($0.key) on \($0.value)" }.joined(separator: ", ") + "."
            }
            text += "\nVersions: " + versions.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(12).map { "\($0.key) ×\($0.value)" }.joined(separator: ", ")
                + (versions.count > 12 ? ", and \(versions.count - 12) more" : "") + "."
            let what = show == "all" ? "All" : show == "attention" ? "Needing attention" : "Matching \(show)"
            if matching == 0 { return text + "\n\(what): none." }
            text += "\n\(what) (\(devices.count < matching ? "first \(devices.count) of \(matching)" : String(matching))):\n"
            return text + devices.map(\.line).joined(separator: "\n")
        }
    }
}

// MARK: Macs

extension Jamf {
    /// A Mac's inventory record, with the sections the tools ask for.
    struct Mac: Decodable {
        struct General: Decodable {
            struct Management: Decodable { let managed: Bool? }
            let name: String?, lastContact: String?, reportDate: String?, lastEnrolledDate: String?
            let remoteManagement: Management?
            let supervised: Bool?, userApprovedMdm: Bool?, enrolledViaAutomatedDeviceEnrollment: Bool?
            /// What a command names the device by.
            let managementId: String?
        }
        struct Hardware: Decodable { let serialNumber: String?, model: String? }
        struct OperatingSystem: Decodable { let name: String?, version: String?, build: String?, fileVault2Status: String? }
        struct DiskEncryption: Decodable {
            struct Boot: Decodable { let partitionFileVault2State: String?, partitionFileVault2Percent: Int? }
            let bootPartitionEncryptionDetails: Boot?, individualRecoveryKeyValidityStatus: String?
        }
        struct Security: Decodable { let sipStatus: String?, gatekeeperStatus: String?, firewallEnabled: Bool?, autoLoginDisabled: Bool? }
        struct User: Decodable { let username: String?, realname: String?, email: String? }
        struct Profile: Codable { let displayName: String?, profileIdentifier: String?, lastInstalled: String? }
        struct Account: Codable { let uid: String?, username: String?, fullName: String?, admin: Bool?, homeDirectory: String?, fileVault2Enabled: Bool? }
        struct App: Decodable { let name: String?, path: String?, version: String?, macAppStore: Bool?, bundleId: String? }
        struct Service: Decodable { let name: String? }
        let id: String?
        let general: General?, hardware: Hardware?, operatingSystem: OperatingSystem?, diskEncryption: DiskEncryption?, security: Security?
        let userAndLocation: User?
        let configurationProfiles: [Profile]?, localUserAccounts: [Account]?
        let applications: [App]?, services: [Service]?

        static let sections = ["GENERAL", "HARDWARE", "OPERATING_SYSTEM", "DISK_ENCRYPTION", "SECURITY", "USER_AND_LOCATION"]
        static let sort = "id:asc"

        /// The boot partition's FileVault states that are neither encrypted nor not: on its way, or waiting for a restart.
        static let encrypting: Set<String> = ["ENCRYPTING", "ENCRYPTING_PAUSED", "RESTART_NEEDED"]

        /// Whether the startup disk is encrypted: FileVault on the boot partition, or nil when Jamf Pro does not know
        /// or FileVault is still encrypting. Optimising follows encryption, so it counts as encrypted.
        var encrypted: Bool? {
            if let state = diskEncryption?.bootPartitionEncryptionDetails?.partitionFileVault2State, state != "UNKNOWN" {
                if Mac.encrypting.contains(state) { return nil }
                return state == "ENCRYPTED" || state == "OPTIMIZING"
            }
            switch operatingSystem?.fileVault2Status {
            case "BOOT_ENCRYPTED", "ALL_ENCRYPTED": return true
            case "NOT_ENCRYPTED", "SOME_ENCRYPTED": return false
            default: return nil
            }
        }

        func device(_ rules: Rules, counted: inout [String: Int]) -> Device {
            var settings: [String: String] = [:]
            settings["encryption"] = diskEncryption?.bootPartitionEncryptionDetails?.partitionFileVault2State ?? operatingSystem?.fileVault2Status
            settings["recoveryKey"] = diskEncryption?.individualRecoveryKeyValidityStatus
            settings["systemIntegrityProtection"] = security?.sipStatus
            settings["gatekeeper"] = security?.gatekeeperStatus
            settings["firewall"] = security?.firewallEnabled.map { $0 ? "on" : "off" }
            settings["automaticLogin"] = security?.autoLoginDisabled.map { $0 ? "off" : "on" }
            let owner = userAndLocation.flatMap { user in [user.realname, user.username ?? user.email].compactMap { $0 }.first }
            var device = Device(id: id, name: general?.name, serialNumber: hardware?.serialNumber, model: hardware?.model, type: "Mac",
                                osVersion: operatingSystem?.version, lastContact: general?.lastContact, managed: general?.remoteManagement?.managed,
                                encrypted: encrypted, owner: owner, settings: settings)
            device.judge(rules, versioned: true)
            // Protections turned off, which are only attention.
            let state = diskEncryption?.bootPartitionEncryptionDetails?.partitionFileVault2State
            for (off, issue) in [(state.map(Mac.encrypting.contains) == true, "FileVault not yet finished"),
                                 (security?.sipStatus == "DISABLED", "System Integrity Protection disabled"),
                                 (security?.gatekeeperStatus == "DISABLED", "Gatekeeper disabled"), (security?.firewallEnabled == false, "firewall off"),
                                 (security?.autoLoginDisabled == false, "automatic login on"),
                                 (diskEncryption?.individualRecoveryKeyValidityStatus == "INVALID", "FileVault recovery key invalid")] where off {
                device.issues.append(issue)
                counted[issue, default: 0] += 1
            }
            return device
        }
    }

    struct Computers: ServiceOperation {
        struct Input: Decodable, Sendable { let show: String?, staleDays: Int?, minimumVersion: String?, limit: Int? }
        static let name = "computers"
        static let capped = true
        static let jobs: Set<ToolJob> = [.detection, .audit]
        static let summary = "Every Mac Jamf Pro manages, counted by managed state, FileVault, last contact and macOS version, with System Integrity Protection, Gatekeeper, firewall and automatic login turned off, and those needing attention listed first, each with its serial number and owner."
        static let input = JSONSchema.object([
            "show": .string("Which Macs to list: attention, those with any issue (when left out); all; or only unencrypted, stale, outdated or unmanaged ones.", oneOf: Jamf.shown),
            "staleDays": .integer("A Mac not in touch with Jamf Pro for this many days counts as stale. 30 when left out.", minimum: 1, maximum: 365),
            "minimumVersion": .string("The oldest macOS version the policy allows, such as 15.6; Macs below it count as outdated. Versions are only counted when left out."),
            "limit": .integer("How many Macs to list, at most. 50 when left out.", minimum: 1, maximum: 200),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let rules = try Rules(staleDays: input.staleDays, minimumVersion: input.minimumVersion, show: input.show, limit: input.limit)
            let read: (items: [Mac], total: Int?, complete: Bool) = try await Jamf.all(service, ["v4", "computers-inventory"], sections: Mac.sections, sort: Mac.sort)
            var counted: [String: Int] = [:]
            let devices = read.items.map { $0.device(rules, counted: &counted) }
            let population = Population(kind: "Macs", devices: devices, total: read.total, complete: read.complete, rules: rules, counted: counted)
            return try ServiceResult(text: population.text, structured: population)
        }
    }

    /// One Mac in full, for a device an auditor sampled or an investigation names.
    struct Computer: ServiceOperation {
        struct Input: Decodable, Sendable { let serialNumber: String?, name: String? }
        static let name = "computer"
        static let jobs: Set<ToolJob> = [.detection, .audit, .containment]
        static let summary = "One Mac by serial number or name: its owner, enrolment, last contact and inventory, macOS version, FileVault and recovery key, System Integrity Protection, Gatekeeper, firewall, the configuration profiles installed and its local accounts, administrators marked."
        static let input = JSONSchema.object([
            "serialNumber": .string("The Mac's serial number. Give this or name."),
            "name": .string("The Mac's name as Jamf Pro shows it; end it with * to match names starting so."),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let filter: String, asked: String
            switch (input.serialNumber, input.name) {
            case (let serial?, nil):
                let value = try Jamf.filterValue(serial, "the serial number")
                filter = "hardware.serialNumber==\"\(value)\""; asked = "serial number \(value)"
            case (nil, let name?):
                let value = try Jamf.filterValue(name, "the name")
                filter = "general.name==\"\(value)\""; asked = "name \(value)"
            default: throw ServiceError.input("Give either serialNumber or name.")
            }
            let read: (items: [Mac], total: Int?, complete: Bool) = try await Jamf.all(
                service, ["v4", "computers-inventory"], sections: Mac.sections + ["CONFIGURATION_PROFILES", "LOCAL_USER_ACCOUNTS"], sort: Mac.sort, filter: filter, pageSize: 5, pages: 1)
            let rules = try Rules(staleDays: nil, minimumVersion: nil, show: nil, limit: nil)
            var counted: [String: Int] = [:]
            guard let mac = read.items.first else {
                return try ServiceResult(text: "Jamf Pro has no Mac with \(asked).", structured: ["asked": asked])
            }
            guard read.items.count == 1 else {
                let devices = read.items.map { $0.device(rules, counted: &counted) }
                return try ServiceResult(text: "\(read.total ?? devices.count) Macs match \(asked); ask again by serial number:\n" + devices.map(\.line).joined(separator: "\n"),
                                         structured: ["devices": devices])
            }
            struct Report: Encodable {
                let device: Device
                let enrolled: String?, lastInventory: String?, supervised: Bool?, userApprovedMDM: Bool?, automatedEnrollment: Bool?
                let os: String?, build: String?, email: String?
                let configurationProfiles: [Mac.Profile], localAccounts: [Mac.Account]
            }
            let device = mac.device(rules, counted: &counted)
            let general = mac.general
            let report = Report(device: device, enrolled: general?.lastEnrolledDate, lastInventory: general?.reportDate, supervised: general?.supervised,
                                userApprovedMDM: general?.userApprovedMdm, automatedEnrollment: general?.enrolledViaAutomatedDeviceEnrollment,
                                os: mac.operatingSystem?.name, build: mac.operatingSystem?.build, email: mac.userAndLocation?.email,
                                configurationProfiles: mac.configurationProfiles ?? [], localAccounts: mac.localUserAccounts ?? [])
            var text = device.line + "\n"
            text += "Enrolled \(report.enrolled.map { String($0.prefix(10)) } ?? "?")\(report.automatedEnrollment == true ? " through Automated Device Enrollment" : ""); "
            text += "last inventory \(report.lastInventory.map { String($0.prefix(10)) } ?? "?"); user-approved MDM \(report.userApprovedMDM.map { $0 ? "yes" : "no" } ?? "?")."
            text += "\n\(report.os ?? "macOS") \(device.osVersion ?? "?") (\(report.build ?? "?")). "
            text += device.settings.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + "."
            if let email = report.email { text += "\nOwner's email: \(email)." }
            let profiles = report.configurationProfiles
            text += "\n\(AccessCheck.count(profiles.count, "configuration profile", "configuration profiles"))" + (profiles.isEmpty ? "." : ": "
                + profiles.prefix(40).map { $0.displayName ?? $0.profileIdentifier ?? "?" }.joined(separator: ", ") + (profiles.count > 40 ? ", …" : "") + ".")
            let accounts = report.localAccounts
            text += "\nLocal accounts: " + (accounts.isEmpty ? "none listed." : accounts.map { account in
                (account.username ?? "?") + (account.admin == true ? " (administrator)" : "") + (account.fileVault2Enabled == true ? " (FileVault)" : "")
            }.joined(separator: ", ") + ".")
            return try ServiceResult(text: text, structured: report)
        }
    }
}

// MARK: Mobile devices

extension Jamf {
    /// An iPhone, iPad, Apple TV, Apple Watch or Vision Pro's inventory record, with the sections the tool asks for.
    struct Mobile: Decodable {
        struct General: Decodable {
            let displayName: String?, osVersion: String?, lastInventoryUpdateDate: String?, lastContactDate: String?
            let managed: Bool?, supervised: Bool?, deviceOwnershipType: String?, managementId: String?
        }
        struct Hardware: Decodable { let serialNumber: String?, model: String? }
        struct Security: Decodable { let dataProtected: Bool?, passcodePresent: Bool?, passcodeCompliant: Bool?, jailBreakDetected: Bool? }
        struct User: Decodable { let username: String?, realName: String?, emailAddress: String? }
        let mobileDeviceId: String?, deviceType: String?
        let general: General?, hardware: Hardware?, security: Security?, userAndLocation: User?

        static let sections = ["GENERAL", "HARDWARE", "SECURITY", "USER_AND_LOCATION"]
        static let sort = "mobileDeviceId:asc"

        func device(_ rules: Rules, counted: inout [String: Int]) -> Device {
            var settings: [String: String] = [:]
            settings["passcode"] = security?.passcodePresent.map { $0 ? "set" : "none" }
            settings["passcodeCompliant"] = security?.passcodeCompliant.map { $0 ? "yes" : "no" }
            settings["encryption"] = security?.dataProtected.map { $0 ? "data protection on" : "data protection off" }
            settings["supervised"] = general?.supervised.map { $0 ? "yes" : "no" }
            settings["ownership"] = general?.deviceOwnershipType
            let owner = userAndLocation.flatMap { user in [user.realName, user.username ?? user.emailAddress].compactMap { $0 }.first }
            var device = Device(id: mobileDeviceId, name: general?.displayName, serialNumber: hardware?.serialNumber, model: hardware?.model,
                                type: deviceType ?? "mobile", osVersion: general?.osVersion, lastContact: general?.lastContactDate ?? general?.lastInventoryUpdateDate,
                                managed: general?.managed, encrypted: security?.dataProtected, owner: owner, settings: settings)
            // The minimum version is iOS and iPadOS's; other kinds of device have versions of their own.
            device.judge(rules, versioned: deviceType == "iOS")
            for (off, issue) in [(security?.passcodePresent == false, "no passcode"),
                                 (security?.passcodePresent != false && security?.passcodeCompliant == false, "passcode not compliant"),
                                 (security?.jailBreakDetected == true, "jailbreak detected")] where off {
                device.issues.append(issue)
                counted[issue, default: 0] += 1
            }
            return device
        }
    }

    struct MobileDevices: ServiceOperation {
        struct Input: Decodable, Sendable { let show: String?, staleDays: Int?, minimumVersion: String?, limit: Int? }
        static let name = "mobile-devices"
        static let capped = true
        static let jobs: Set<ToolJob> = [.audit, .containment]
        static let summary = "Every iPhone, iPad and other mobile device Jamf Pro manages, counted by managed state, data protection, last contact and OS version, with missing or non-compliant passcodes and jailbreaks, and those needing attention listed first, each with its serial number and owner."
        static let input = JSONSchema.object([
            "show": .string("Which devices to list: attention, those with any issue (when left out); all; or only unencrypted, stale, outdated or unmanaged ones.", oneOf: Jamf.shown),
            "staleDays": .integer("A device not in touch with Jamf Pro for this many days counts as stale. 30 when left out.", minimum: 1, maximum: 365),
            "minimumVersion": .string("The oldest iOS and iPadOS version the policy allows, such as 18.6; devices below it count as outdated. Versions are only counted when left out."),
            "limit": .integer("How many devices to list, at most. 50 when left out.", minimum: 1, maximum: 200),
        ])

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let rules = try Rules(staleDays: input.staleDays, minimumVersion: input.minimumVersion, show: input.show, limit: input.limit)
            let read: (items: [Mobile], total: Int?, complete: Bool) = try await Jamf.all(service, ["v2", "mobile-devices", "detail"], sections: Mobile.sections, sort: Mobile.sort)
            var counted: [String: Int] = [:]
            let devices = read.items.map { $0.device(rules, counted: &counted) }
            let population = Population(kind: "mobile devices", devices: devices, total: read.total, complete: read.complete, rules: rules, counted: counted)
            return try ServiceResult(text: population.text, structured: population)
        }
    }
}

// MARK: Access

extension Jamf {
    static let fixes = AccessCheck.Fixes(
        rejected: "Jamf Pro did not accept the API client: the client ID or secret is wrong, the secret was rotated or has expired, or the client is disabled. In Settings › System › API roles and clients, check the client is enabled, generate a new client secret, and enter both again in Settings › Tools.",
        forbidden: "the API client's role lacks the privilege named here: add it to the role in Settings › System › API roles and clients (\(rolesGuide)). A role newly added to the client needs a new client secret before it counts.",
        rateLimited: "Jamf Pro is limiting requests: wait before trying again.",
        unreachable: "Pion could not reach Jamf Pro: check the host or address in Settings › Tools is the one you open Jamf Pro at, with a self-hosted server's port, and that this Mac may reach it.",
        notFound: "this Jamf Pro does not answer the inventory API Pion reads: Jamf Cloud does; upgrade a self-hosted server to a current Jamf Pro.")

    /// The check of the Audit tool's client, which may read mobile devices too.
    struct CheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.audit]
        static let summary = "Tries the API client once for each thing it reads, a Mac and a mobile device, says what works and, for what does not, which privilege to give, and names any privilege it holds beyond Read Computers and Read Mobile Devices. It sends only reads."
        static let input = JSONSchema.object([:])
        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult { try await Jamf.checkAccess([readComputers, readMobileDevices], collects: [], on: service) }
    }

    /// The check of the Detection tool's client, which also says what Jamf Pro is not collecting from the Macs.
    struct DetectionCheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.detection]
        static let summary = "Tries the API client on a few Macs, says whether it works and, if not, which privilege to give, whether Jamf Pro collects apps, services and local accounts, and names any privilege the client holds beyond Read Computers. It sends only reads."
        static let input = JSONSchema.object([:])
        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult { try await Jamf.checkAccess([readComputers], collects: Listed.allCases, on: service) }
    }

    /// Reads one Mac, and one mobile device where `privileges` have it, each with only its General section, says which of
    /// `collects` the Macs inventoried last list none of, then lists the privileges the client's token holds beyond
    /// `privileges`, where Jamf Pro says. Of `commands`, the privileges of those a tool sends, it says which are held.
    static func checkAccess(_ privileges: [String], commands: [String] = [], collects: [Listed], on service: ServiceClient) async throws -> ServiceResult {
        var check = AccessCheck(fixes)
        struct Version: Decodable { let version: String? }
        if let version = try? await service.get(["v1", "jamf-pro-version"], as: Version.self).version {
            check.note("Jamf Pro \(version) at \(service.base.host ?? "?").")
        }
        struct Item: Decodable {}
        guard await check.probe("Macs (\(readComputers))", forbidden: "the API client's role may not read Macs: add \(readComputers) to it in Settings › System › API roles and clients.", {
            let page = try await service.get(["v4", "computers-inventory"], query: ["page": "0", "page-size": "1"], repeated: ["section": ["GENERAL"]],
                                             as: Page<Item>.self)
            return page.totalCount.map { "\(AccessCheck.count($0, "Mac", "Macs")) listed" } ?? "Macs can be listed"
        }) else { return try check.result() }
        if privileges.contains(readMobileDevices) {
            await check.probe("Mobile devices (\(readMobileDevices))", forbidden: "the API client's role may not read mobile devices: add \(readMobileDevices) to it, or leave it out to go without iPhones and iPads.") {
                let page = try await service.get(["v2", "mobile-devices", "detail"], query: ["page": "0", "page-size": "1"], repeated: ["section": ["GENERAL"]],
                                                 as: Page<Item>.self)
                return page.totalCount.map { "\(AccessCheck.count($0, "mobile device", "mobile devices")) listed" } ?? "mobile devices can be listed"
            }
        }
        if privileges.contains(viewCommands) {
            await check.probe("Commands (\(viewCommands))", forbidden: "the API client's role may not send commands or see what became of them: add \(viewCommands) to it, not the one that begins with Send.") {
                _ = try await service.get(["v2", "mdm", "commands"], query: ["page": "0", "page-size": "1", "filter": "clientManagementId==\"00000000-0000-0000-0000-000000000000\""], as: Page<Item>.self)
                return "what became of a command can be read"
            }
        }
        if !collects.isEmpty, let macs = try? await service.get(["v4", "computers-inventory"], query: ["page": "0", "page-size": "5", "sort": "general.reportDate:desc"],
                                                                repeated: ["section": collects.map(\.section)], as: Page<Mac>.self).results, !macs.isEmpty {
            let missing = collects.filter { kind in !macs.contains { kind.count($0) > 0 } }.map(\.collected)
            check.note(missing.isEmpty ? "Jamf Pro collects \(collects.map(\.collected).joined(separator: ", "))."
                : "The Macs inventoried last list no \(missing.joined(separator: " and no ")): to have Jamf Pro collect them, turn that on under Settings › Computer management › Inventory collection (\(inventoryGuide)).")
        }
        // The privileges the token carries, where Jamf Pro lists them; nothing is said when it does not.
        struct Authorization: Decodable {
            struct Account: Decodable { let privilegesBySite: [String: [String]]? }
            let account: Account?
        }
        if let held = try? await service.get(["v1", "auth"], as: Authorization.self).account?.privilegesBySite, !held.isEmpty {
            let holds = Set(held.values.joined())
            for command in commands {
                if holds.contains(command) { check.pass(command, "held") } else { check.fail(command, "not held, so that command is refused: add it to the role, unless you never want it sent.") }
            }
            let extra = holds.subtracting(privileges + commands).sorted()
            if extra.isEmpty {
                check.note("The client holds only what the tools use.")
            } else {
                // View privileges show what Jamf Pro guards, such as recovery keys; the rest but Read change something.
                let views = extra.filter { $0.hasPrefix("View ") }, changes = extra.filter { !$0.hasPrefix("Read ") && !$0.hasPrefix("View ") }
                check.note("The client also holds \(extra.prefix(20).joined(separator: ", "))\(extra.count > 20 ? " and \(extra.count - 20) more" : ""), which these tools never use"
                    + (views.isEmpty ? "" : "; \(views.joined(separator: ", ")) can reveal secrets or sensitive records")
                    + (changes.isEmpty ? "" : "; \(changes.joined(separator: ", ")) can change Jamf Pro or its devices")
                    + ": give it a role with only \(privileges.joined(separator: " and "))\(commands.isEmpty ? "" : " and the commands you want sent"), and rotate its secret.")
            }
        }
        return try check.result()
    }
}
