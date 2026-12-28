// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Jamf Pro Containment: the few MDM commands that contain a Mac, iPhone or iPad, sent with an API client of its own so
/// that Detection's and Audit's only read. Each waits for the champion's approval and says how it is undone.
///
/// Jamf Pro queues a command and the device obeys when it next answers, as DeviceCommand.swift says. It has no network
/// isolation, and erasing is left out: it destroys the evidence and cannot be undone.
extension Jamf {
    public static let containment = ToolDefinition(
        id: "c91bdf32-bf82-446b-8905-2202482ec5d8", name: "Jamf Pro Containment",
        summary: "Lock, restart or shut down a Mac, iPhone or iPad Jamf Pro manages, put an iPhone or iPad in Lost Mode or take it out, and turn a Mac's Remote Management off or on.",
        defaultInstructions: """
        Use Jamf Pro Containment to contain one Mac, iPhone or iPad Jamf Pro manages. Read it first, a Mac with computer \
        and an iPhone or iPad with mobile-devices, and record it as evidence. Every command takes the device's whole \
        serial number, never a name. lock-device restarts a Mac to a PIN: nobody can use it, and it runs nothing more, \
        until someone types the PIN at it. shut-down-device turns a device off until someone turns it on; \
        restart-device only ends what is running now, and what starts by itself starts again. For a lost or stolen \
        iPhone or iPad use enable-lost-mode, which disable-lost-mode ends. disable-remote-desktop turns a Mac's Remote \
        Management off, for a Mac controlled through it, and enable-remote-desktop turns it on again. Every command is \
        held for the champion's approval: give the exact device, and in --approval-reason why, the expected effect and \
        how to undo it, with the Investigation as --approval-conversation. A command is only sent: the device obeys when \
        it next answers, so run action-status until it has. Run check-access when something is refused, and tell the \
        champion exactly which privilege it says to add.

        ## Caveats

        - Locking, restarting or shutting down loses what is in memory: collect what the Investigation needs first.
        - Jamf Pro cannot isolate a Mac from the network, so no tool here does. When a Mac must stay on, so that what is \
        in its memory survives, ask the champion to isolate it in the organisation's endpoint security product, or whoever \
        is at the Mac to turn Wi-Fi off and unplug its network cable, leaving it on. If nobody can, lock it.
        - An administrator reads a locked Mac's PIN on its record in Jamf Pro. lock-device also keeps a copy in a file it \
        names, as a Mac whose PIN nobody has can only be erased: tell the champion where it is, and open or quote it only \
        if they say Jamf Pro does not show the PIN.
        - A Mac with Apple silicon before macOS 11.5 takes no PIN: it restarts to Recovery instead, and opens once an \
        administrator signs in there with a network connection.
        - An iPhone or iPad only locks to its own passcode, so locking does not stop whoever knows it; Lost Mode does.
        - Lost Mode, and restarting or shutting down an iPhone or iPad, need it to be supervised.
        - A device that is off or offline is not contained until it is back: say so, and never report a sent command as done.
        - Erasing a device is left out, as it destroys evidence: the champion does that in Jamf Pro.
        """,
        iconName: "jamf",
        configuration: .connection(.init(endpointTemplate: "{address}/api", fields: [addressField],
                                         clientCredentials: ClientCredentialsPreset(tokenEndpointTemplate: "{address}/api/v1/oauth/token"),
                                         adapter: "jamf-containment")),
        setup: client(named: "Pion Containment", "only **\(readComputers)**, **\(readMobileDevices)** and **\(viewCommands)**, then one for each command you want sent: "
                      + commandPrivileges.map { "**\($0)**" }.joined(separator: ", ") + ". Leave out any you never want sent") + [addressStep])

    /// What sending any command takes besides its own privilege. Jamf Pro has another that begins with Send, which does
    /// not do.
    static let viewCommands = "View MDM command information in Jamf Pro API"

    /// The privilege of each command Pion sends, one for Macs and one for mobile devices, as Jamf Pro's role page names them.
    static let commandPrivileges = [
        "Send Computer Remote Lock Command", "Send Computer Restart Command", "Send Computer Shut Down Command", "Send Computer Remote Desktop Command",
        "Send Mobile Device Remote Lock Command", "Send Mobile Device Restart Device Command", "Send Mobile Device Shut Down Command", "Send Mobile Device Lost Mode Command",
    ]

    public static let containmentAdapter = OperationAdapter(operations: operations, job: .containment, simultaneousRequests: 2)

    /// The check of the Containment tool's client. No command is tried: what it may send is read from its token.
    struct ContainmentCheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.containment]
        static let summary = "Tries the API client once for each thing it reads, says which commands it may send and which privilege each of the others takes, and names any it holds beyond those. It sends no command."
        static let input = JSONSchema.object([:])
        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            try await Jamf.checkAccess([readComputers, readMobileDevices, viewCommands], commands: commandPrivileges, collects: [], on: service)
        }
    }

    // MARK: Sending a command

    private static let mac = "Mac", mobile = "iPhone or iPad"

    /// The one device with exactly this serial number, looked for only among `kinds`, if Jamf Pro still manages it; a
    /// mobile one must be supervised when `supervised`.
    private static func target(_ serialNumber: String, _ kinds: Set<String>, supervised: Bool = false, on service: ServiceClient) async throws -> DeviceCommand.Target {
        let serial = try DeviceCommand.serial(serialNumber)
        func target(_ id: String?, _ kind: String, _ name: String?, managed: Bool?) throws -> DeviceCommand.Target {
            let target = DeviceCommand.Target(id: id ?? "", kind: kind, name: name ?? serial, serial: serial)
            guard !target.id.isEmpty, managed != false else { throw ServiceError.input("Nothing was sent: Jamf Pro lists \(target.named) but no longer manages it, so it takes no commands.") }
            return target
        }
        if kinds.contains(mac) {
            let found: [Mac] = try await all(service, ["v4", "computers-inventory"], sections: ["GENERAL", "HARDWARE"], sort: Mac.sort,
                                             filter: "hardware.serialNumber==\"\(serial)\"", pageSize: 5, pages: 1).items
            if !found.isEmpty || !kinds.contains(mobile) {
                let device = try DeviceCommand.one(of: found, serial: serial, { $0.hardware?.serialNumber }, in: "Jamf Pro", what: mac)
                return try target(device.general?.managementId, mac, device.general?.name, managed: device.general?.remoteManagement?.managed)
            }
        }
        let found: [Mobile] = try await all(service, ["v2", "mobile-devices", "detail"], sections: ["GENERAL", "HARDWARE"], sort: Mobile.sort,
                                            filter: "serialNumber==\"\(serial)\"", pageSize: 5, pages: 1).items
        let device = try DeviceCommand.one(of: found, serial: serial, { $0.hardware?.serialNumber }, in: "Jamf Pro", what: kinds.contains(mac) ? "device" : mobile)
        let one = try target(device.general?.managementId, device.deviceType == "iOS" ? mobile : device.deviceType ?? "?", device.general?.displayName, managed: device.general?.managed)
        try DeviceCommand.check(one, isOneOf: kinds)
        guard !supervised || device.general?.supervised == true else {
            throw ServiceError.input("Nothing was sent: \(one.named) is not supervised, and an iPhone or iPad takes this only when it is.")
        }
        return one
    }

    private static func send(_ type: String, _ values: [String: String] = [:], to target: DeviceCommand.Target, serialNumber: String, doing what: String, recovery: String,
                             on service: ServiceClient) async throws -> ServiceResult {
        struct Request: Encodable { let clientData: [[String: String]], commandData: [String: String] }
        let body = try JSONEncoder().encode(Request(clientData: [["managementId": target.id]], commandData: values.merging(["commandType": type]) { $1 }))
        _ = try await service.data(["v2", "mdm", "commands"], method: "POST", body: body)
        return try DeviceCommand.sent(type, to: target, serialNumber: serialNumber, doing: what, recovery: recovery, by: "Jamf Pro")
    }

    // MARK: Commands

    struct LockDevice: ServiceOperation {
        typealias Input = DeviceCommand.ScreenInput
        static let name = "lock-device"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: type the PIN at the Mac; an administrator reads it on the Mac's record in Jamf Pro. An iPhone or iPad opens with its own passcode."
        static let summary = "Lock a Mac, which restarts to a PIN and runs nothing until it is typed, or an iPhone or iPad to its own passcode. A Mac with Apple silicon before macOS 11.5 restarts to Recovery instead, until an administrator signs in over the network. \(recovery)"
        static let input = Input.schema(messageRequired: false)
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            var values = try input.shown(message: "message", phone: "phoneNumber"), recovery = Self.recovery
            let target = try await Jamf.target(input.serialNumber, [mac, mobile], on: service)
            if target.kind == mac {
                // Jamf Pro takes the PIN from whoever sends the lock. It is kept before anything is sent, or a Mac could be
                // locked to one nobody has, and is never in what is answered.
                let pin = String(format: "%06d", Int.random(in: 0...999_999))
                values["pin"] = pin
                let kept = try await service.access.writePrivateFile(JSONEncoder().encode(["serialNumber": input.serialNumber, "pin": pin]), named: UUID().uuidString.lowercased() + ".json")
                recovery += " If Jamf Pro does not show it, a copy is in \(kept) in the agent's workspace: do not quote it here."
            }
            return try await Jamf.send("DEVICE_LOCK", values, to: target, serialNumber: input.serialNumber, doing: "lock", recovery: recovery, on: service)
        }
    }

    struct RestartDevice: ServiceOperation {
        typealias Input = DeviceCommand.Input
        static let name = "restart-device"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: none needed, it comes back by itself. A Mac with FileVault waits for someone to sign in before it is online again."
        static let summary = "Restart a Mac, or a supervised iPhone or iPad, ending what is running and losing what is in memory and unsaved. What starts by itself starts again. \(recovery)"
        static let input = DeviceCommand.schema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let target = try await Jamf.target(input.serialNumber, [mac, mobile], supervised: true, on: service)
            return try await Jamf.send("RESTART_DEVICE", to: target, serialNumber: input.serialNumber, doing: "restart", recovery: Self.recovery, on: service)
        }
    }

    struct ShutDownDevice: ServiceOperation {
        typealias Input = DeviceCommand.Input
        static let name = "shut-down-device"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: someone turns it on by hand; Jamf Pro cannot. It can be used again as soon as it is on."
        static let summary = "Shut down a Mac, or a supervised iPhone or iPad, losing what is in memory and unsaved. \(recovery)"
        static let input = DeviceCommand.schema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let target = try await Jamf.target(input.serialNumber, [mac, mobile], supervised: true, on: service)
            return try await Jamf.send("SHUT_DOWN_DEVICE", to: target, serialNumber: input.serialNumber, doing: "shut down", recovery: Self.recovery, on: service)
        }
    }

    struct EnableLostMode: ServiceOperation {
        typealias Input = DeviceCommand.ScreenInput
        static let name = "enable-lost-mode"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: disable-lost-mode."
        static let summary = "Put a supervised iPhone or iPad in Lost Mode, which locks it, whoever knows its passcode, and shows a message. \(recovery)"
        static let input = Input.schema(messageRequired: true)
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let values = try input.shown(message: "lostModeMessage", phone: "lostModePhone", messageRequired: true)
            let target = try await Jamf.target(input.serialNumber, [mobile], supervised: true, on: service)
            return try await Jamf.send("ENABLE_LOST_MODE", values, to: target, serialNumber: input.serialNumber, doing: "turn on Lost Mode on", recovery: Self.recovery, on: service)
        }
    }

    struct DisableLostMode: ServiceOperation {
        typealias Input = DeviceCommand.Input
        static let name = "disable-lost-mode"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: enable-lost-mode again."
        static let summary = "Take an iPhone or iPad out of Lost Mode, so whoever knows its passcode can use it. Held like the rest, as it gives access back. \(recovery)"
        static let input = DeviceCommand.schema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let target = try await Jamf.target(input.serialNumber, [mobile], on: service)
            return try await Jamf.send("DISABLE_LOST_MODE", to: target, serialNumber: input.serialNumber, doing: "turn off Lost Mode on", recovery: Self.recovery, on: service)
        }
    }

    struct DisableRemoteDesktop: ServiceOperation {
        typealias Input = DeviceCommand.Input
        static let name = "disable-remote-desktop"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: enable-remote-desktop."
        static let summary = "Turn a Mac's Remote Management off, so nobody can watch or control it through Apple Remote Desktop or Screen Sharing. Other remote tools keep working. \(recovery)"
        static let input = DeviceCommand.schema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let target = try await Jamf.target(input.serialNumber, [mac], on: service)
            return try await Jamf.send("DISABLE_REMOTE_DESKTOP", to: target, serialNumber: input.serialNumber, doing: "turn off Remote Management on", recovery: Self.recovery, on: service)
        }
    }

    struct EnableRemoteDesktop: ServiceOperation {
        typealias Input = DeviceCommand.Input
        static let name = "enable-remote-desktop"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: disable-remote-desktop."
        static let summary = "Turn a Mac's Remote Management on, letting it be watched and controlled over the network. Only to undo disable-remote-desktop. \(recovery)"
        static let input = DeviceCommand.schema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let target = try await Jamf.target(input.serialNumber, [mac], on: service)
            return try await Jamf.send("ENABLE_REMOTE_DESKTOP", to: target, serialNumber: input.serialNumber, doing: "turn on Remote Management on", recovery: Self.recovery, on: service)
        }
    }

    // MARK: Whether it was done

    struct ActionStatus: ServiceOperation {
        typealias Input = DeviceCommand.Input
        struct Command: Codable {
            struct Failure: Codable { let errorCode: Int?, errorEnglishDescription: String?, errorLocalizedDescription: String? }
            let commandType: String?, commandState: String?, dateSent: String?, dateCompleted: String?, commandError: Failure?

            /// What became of it, with why when the device said.
            var state: String? {
                let why = (commandError?.errorEnglishDescription ?? commandError?.errorLocalizedDescription).map { " (\(FleetInventory.line($0)))" } ?? ""
                return switch commandState {
                case "PENDING": DeviceCommand.waiting
                case "ACKNOWLEDGED": DeviceCommand.done
                case "NOT_NOW": DeviceCommand.putOff
                case "ERROR", "COMMAND_FORMAT_ERROR": DeviceCommand.failed + why
                default: commandState
                }
            }
        }
        static let name = "action-status"
        static let jobs: Set<ToolJob> = [.containment]
        static let summary = "The last 20 MDM commands sent to a device and whether it has carried each out, for one a containment tool sent."
        static let input = DeviceCommand.schema

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let target = try await Jamf.target(input.serialNumber, [mac, mobile], on: service)
            guard let commands = try await service.get(["v2", "mdm", "commands"], query: ["page": "0", "page-size": "20", "sort": "dateSent:desc", "filter": "clientManagementId==\"\(target.id)\""],
                                                       as: Page<Command>.self).results else { throw ServiceError.unreadable }
            struct Result: Encodable { let device: String, commands: [Command] }
            return try ServiceResult(text: DeviceCommand.history(target, commands.map { ($0.commandType, $0.state, $0.dateSent, $0.dateCompleted) }),
                                     structured: Result(device: target.named, commands: commands))
        }
    }
}
