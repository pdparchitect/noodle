// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import NoodleCore
import NoodleToolConnections

/// Kandji Containment: the few MDM commands that contain a device in one tenant, sent with a token of its own so that
/// Detection's and Audit's only read. Each waits for the champion's approval and says how it is undone.
///
/// Kandji queues a command and the device obeys when it next answers, as DeviceCommand.swift says. Iru's network isolation is not in its API, and erasing is left out: it destroys
/// the evidence and cannot be undone.
extension Kandji {
    public static let containment = ToolDefinition(
        id: "5fc78698-2d27-414f-ae98-cc97458bcad5", name: "Kandji Containment",
        summary: "Lock or shut down a device Kandji, now Iru Endpoint, manages, put an iPhone or iPad in Lost Mode or take it out, and turn a Mac's Remote Management off or on.",
        defaultInstructions: """
        Use Kandji Containment to contain one device Kandji, now called Iru Endpoint, manages. Read it first with device \
        and record it as evidence. Every command takes the device's whole serial number, never a name. lock-device \
        restarts a Mac to a PIN: nobody can use it, and it runs nothing more, until someone types the PIN at it. \
        shut-down-device turns a device off until someone turns it on. For a lost or stolen iPhone or iPad use \
        enable-lost-mode, which disable-lost-mode ends. disable-remote-desktop turns a Mac's Remote Management off, for a \
        Mac controlled through it, and enable-remote-desktop turns it on again, for every user. Every command is held for \
        the champion's approval: give the exact device, and in --approval-reason why, the expected effect and how to undo \
        it, with the Investigation as --approval-conversation. A command is only sent: the device obeys when it next \
        answers, so run action-status until it has. Run check-access when something is refused, and tell the champion \
        exactly which permission it says to tick.

        ## Isolating a Mac

        Kandji's API cannot isolate a Mac from the network, so no tool here does. The champion does it in Iru, for a Mac \
        with a detection and the Endpoint Detection and Response add-on. Ask for it rather than locking or shutting down \
        when the Mac must stay on, so that what is in its memory survives and it can still be looked into. Give these steps:

        1. In Iru, open Detections and select the detection.
        2. Beside the Mac, choose … › Isolate device, then Partial Isolation, and confirm with Isolate Device.
        3. To undo it, choose the release globe beside the Mac in the same place, then Restore Access.

        - Partial Isolation cuts the Mac off the network but keeps Iru's own connection, so it can still be managed and \
        Iru's Remote Shell still works. Ask for this one.
        - Complete Isolation cuts that off too: nothing here reaches the Mac until it is released.
        - Iru does not say whether isolation lasts through a restart, which lock-device causes, so do not count on both.
        - No tool here shows whether a Mac is isolated: ask the champion to confirm it, and record that.
        - Without the add-on or a detection, ask whoever is at the Mac to turn Wi-Fi off and unplug its network cable, \
        leaving it on; if nobody is, lock it.

        ## Caveats

        - Locking or shutting down loses what is in memory: collect what the Investigation needs first.
        - Only Kandji shows a locked Mac's PIN, on the device's record. Never ask for it in the conversation.
        - A Mac with Apple silicon before macOS 11.5 is deactivated by a lock instead.
        - An iPhone or iPad only locks to its own passcode, so locking does not stop whoever knows it; Lost Mode does.
        - A Mac that is off or offline is not contained until it is back: say so, and never report a sent command as done.
        - Erasing a device and deleting an account are left out, as they destroy evidence: the champion does those in Iru.
        """,
        iconName: "kandji", configuration: configuration(adapter: "kandji-containment"),
        setup: setup(named: "Pion Containment", permissions: containmentPermissions, only: "the reads that find a device and the commands Pion sends"))

    static let containmentPermissions: [Permission] = [
        .deviceList, .deviceDetails, .deviceLibraryItems, .deviceParameters, .deviceCommands, .lock, .shutdown, .enableLostMode, .disableLostMode, .remoteDesktop,
    ]

    public static let containmentAdapter = OperationAdapter(operations: operations, job: .containment, simultaneousRequests: 2)

    struct ContainmentCheckAccess: ServiceOperation {
        struct Input: Decodable, Sendable {}
        static let name = "check-access"
        static let jobs: Set<ToolJob> = [.containment]
        static let summary = "Tries the token once for each permission this tool uses and says which to tick. The commands are tried on a device that does not exist, which changes nothing."
        static let input = JSONSchema.object([:])
        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult { try await Kandji.checkAccess(containmentPermissions, tool: Kandji.containment.name, on: service) }
    }

    // MARK: Sending a command

    /// The one device with exactly this serial number.
    static func target(_ serialNumber: String, on service: ServiceClient) async throws -> DeviceCommand.Target {
        let serial = try DeviceCommand.serial(serialNumber)
        let device = try DeviceCommand.one(of: try await devices(service, ["serial_number": serial], pages: 1).devices.filter { $0.device_id != nil }, serial: serial, { $0.serial_number }, in: "Kandji")
        return DeviceCommand.Target(id: device.device_id ?? "", kind: device.platform ?? "?", name: device.device_name, serial: serial)
    }

    /// Sends `command` to the device of `serialNumber`, if it is one of `platforms`.
    static func send(_ command: String, to serialNumber: String, platforms: Set<String>, body: Data? = nil, doing what: String, recovery: String,
                     on service: ServiceClient) async throws -> ServiceResult {
        let target = try await target(serialNumber, on: service)
        try DeviceCommand.check(target, isOneOf: platforms)
        _ = try await service.data(["devices", target.id, "action", command], method: "POST", body: body)
        return try DeviceCommand.sent(command, to: target, serialNumber: serialNumber, doing: what, recovery: recovery, by: "Kandji")
    }

    // MARK: Commands

    struct LockDevice: ServiceOperation {
        typealias Input = DeviceCommand.ScreenInput
        static let name = "lock-device"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: type the PIN at the Mac; an administrator reads it on the device's record in Kandji. An iPhone or iPad opens with its own passcode."
        static let summary = "Lock a Mac, which restarts to a PIN and runs nothing until it is typed, or an iPhone or iPad to its own passcode. A Mac with Apple silicon before macOS 11.5 is deactivated instead, until an administrator signs in over the network. \(recovery)"
        static let input = Input.schema(messageRequired: false)
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let body = try input.shown(message: "Message", phone: "PhoneNumber")
            return try await Kandji.send("lock", to: input.serialNumber, platforms: ["Mac", "iPhone", "iPad"], body: body.isEmpty ? nil : try JSONEncoder().encode(body), doing: "lock", recovery: Self.recovery, on: service)
        }
    }

    struct ShutDownDevice: ServiceOperation {
        typealias Input = DeviceCommand.Input
        static let name = "shut-down-device"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: someone turns it on by hand; Kandji cannot. It can be used again as soon as it is on."
        static let summary = "Shut down a Mac, iPhone or iPad, losing what is in memory and unsaved. \(recovery)"
        static let input = DeviceCommand.schema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            try await Kandji.send("shutdown", to: input.serialNumber, platforms: ["Mac", "iPhone", "iPad"], doing: "shut down", recovery: Self.recovery, on: service)
        }
    }

    struct EnableLostMode: ServiceOperation {
        typealias Input = DeviceCommand.ScreenInput
        static let name = "enable-lost-mode"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: disable-lost-mode."
        static let summary = "Put an iPhone or iPad in Lost Mode, which locks it, whoever knows its passcode, and shows a message. \(recovery)"
        static let input = Input.schema(messageRequired: true)
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let body = try input.shown(message: "Message", phone: "PhoneNumber", messageRequired: true)
            return try await Kandji.send("enablelostmode", to: input.serialNumber, platforms: ["iPhone", "iPad"], body: try JSONEncoder().encode(body), doing: "turn on Lost Mode on", recovery: Self.recovery, on: service)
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
            try await Kandji.send("disablelostmode", to: input.serialNumber, platforms: ["iPhone", "iPad"], doing: "turn off Lost Mode on", recovery: Self.recovery, on: service)
        }
    }

    struct DisableRemoteDesktop: ServiceOperation {
        typealias Input = DeviceCommand.Input
        static let name = "disable-remote-desktop"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: enable-remote-desktop, which turns it on for every user, whoever had it before."
        static let summary = "Turn a Mac's Remote Management off, so nobody can watch or control it through Apple Remote Desktop or Screen Sharing. Other remote tools keep working. \(recovery)"
        static let input = DeviceCommand.schema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            try await Kandji.send("remotedesktop", to: input.serialNumber, platforms: ["Mac"], body: try JSONEncoder().encode(["EnableRemoteDesktop": false]), doing: "turn off Remote Management on", recovery: Self.recovery, on: service)
        }
    }

    struct EnableRemoteDesktop: ServiceOperation {
        typealias Input = DeviceCommand.Input
        static let name = "enable-remote-desktop"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: disable-remote-desktop."
        static let summary = "Turn a Mac's Remote Management on, letting every user of the Mac observe and control it. Only to undo disable-remote-desktop. \(recovery)"
        static let input = DeviceCommand.schema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            try await Kandji.send("remotedesktop", to: input.serialNumber, platforms: ["Mac"], body: try JSONEncoder().encode(["EnableRemoteDesktop": true]), doing: "turn on Remote Management on", recovery: Self.recovery, on: service)
        }
    }

    // MARK: Whether it was done

    struct ActionStatus: ServiceOperation {
        typealias Input = DeviceCommand.Input
        struct Command: Codable { let command_type: String?, status: Int?, date_requested: String?, date_completed: String?, error_chain: CellValue? }
        static let name = "action-status"
        static let jobs: Set<ToolJob> = [.containment]
        static let summary = "The last MDM commands sent to an Apple device and whether it has carried each out, for one a containment tool sent."
        static let input = DeviceCommand.schema
        /// What Kandji's numbers mean.
        static let states = [1: DeviceCommand.waiting, 2: "running", 3: DeviceCommand.done, 4: DeviceCommand.failed, 5: DeviceCommand.putOff]

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            struct Answer: Decodable {
                struct Page: Decodable { let results: [Whole<Command>]? }
                let commands: Page?
            }
            let device = try await Kandji.target(input.serialNumber, on: service)
            let commands = (try await service.get(["devices", device.id, "commands"], query: ["limit": "100"], as: Answer.self).commands?.results ?? [])
                .sorted { ($0.item.date_requested ?? "") > ($1.item.date_requested ?? "") }.prefix(20)
            let text = DeviceCommand.history(device, commands.map(\.item).map { command in
                let why = command.error_chain.map(Kandji.said) ?? "", state = command.status.flatMap { Self.states[$0] }
                return (command.command_type, why.isEmpty ? state : "\(state ?? "unknown") (\(FleetInventory.line(why)))", command.date_requested, command.date_completed)
            })
            struct Result: Encodable { let device: String, commands: [Whole<Command>] }
            return try ServiceResult(text: text, structured: Result(device: device.named, commands: Array(commands)))
        }
    }
}
