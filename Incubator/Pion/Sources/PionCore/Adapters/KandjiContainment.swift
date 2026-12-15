import Foundation
import NoodleCore
import NoodleToolConnections

/// Kandji Containment: the few MDM commands that contain a device in one tenant, sent with a token of its own so that
/// Detection's and Audit's only read. Each waits for the champion's approval and says how it is undone.
///
/// Kandji queues a command and the device obeys when it next answers, so a result says a command was sent, never that it
/// was done; action-status says that. Iru's network isolation is not in its API, and erasing is left out: it destroys
/// the evidence and cannot be undone.
extension Kandji {
    public static let containment = ToolDefinition(
        id: "5fc78698-2d27-414f-ae98-cc97458bcad5", name: "Kandji Containment",
        summary: "Lock or shut down a device Kandji, now Iru Endpoint, manages, put an iPhone or iPad in Lost Mode or take it out, and turn a Mac's Remote Management off or on.",
        defaultInstructions: """
        Use Kandji Containment to contain one device Kandji, now called Iru Endpoint, manages. Read it first with device \
        and record it as evidence. Every command takes the device's whole serial number, never a name. lock-device \
        restarts a Mac to a PIN, which only Kandji shows, on the device's record: nobody can use the Mac, and it runs \
        nothing more, until someone types the PIN at it. An iPhone or iPad only locks to its own passcode, so for a lost \
        or stolen one use enable-lost-mode, which disable-lost-mode ends. shut-down-device turns a device off until \
        someone turns it on. Both lose what is in memory, so collect what the investigation needs first. \
        disable-remote-desktop turns a Mac's Remote Management off, for a Mac controlled through it, and \
        enable-remote-desktop turns it on again, for every user. Kandji cannot isolate a device from the network through \
        its API: ask the champion to do that in Iru, under the device's actions, when it must stay on. Every command is \
        held for the champion's approval: give the exact device, and in --approval-reason why, the expected effect and \
        how to undo it, with the Investigation as --approval-conversation. A command is only sent: the device obeys when \
        it next answers, so run action-status until it has. Run check-access when something is refused, and tell the \
        champion exactly which permission it says to tick.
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
        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult { try await Kandji.checkAccess(containmentPermissions, on: service) }
    }

    // MARK: Sending a command

    static let serialField = JSONSchema.string("The device's whole serial number.")
    struct DeviceInput: Decodable, Sendable { let serialNumber: String }
    static let deviceSchema = JSONSchema.object(["serialNumber": serialField], required: ["serialNumber"])

    /// The one device with exactly this serial number.
    static func target(_ serialNumber: String, on service: ServiceClient) async throws -> (id: String, platform: String, named: String) {
        let serial = try serial(serialNumber)
        // The filter matches part of a serial number: only the whole one counts.
        let found = try await devices(service, ["serial_number": serial], pages: 1).devices.filter { $0.serial_number?.caseInsensitiveCompare(serial) == .orderedSame }
        guard found.count == 1, let id = found[0].device_id else {
            throw ServiceError.input("Nothing was sent: Kandji has \(found.isEmpty ? "no device" : "\(found.count) devices") with the whole serial number \(serial).")
        }
        return (id, found[0].platform ?? "?", "\(line(found[0].device_name ?? id)) (\(serial.uppercased()))")
    }

    /// Text shown on a locked screen, on one line.
    static func shown(_ text: String?, _ name: String) throws -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        guard text.count <= 200, !text.contains(where: \.isNewline) else { throw ServiceError.input("Give \(name) on one line of up to 200 characters.") }
        return text
    }

    /// Sends `command` to the device of `serialNumber`, if it is one of `platforms`. What Kandji answers is never shown:
    /// for a locked Mac it is the PIN that opens it.
    static func send(_ command: String, to serialNumber: String, platforms: Set<String>, body: Data? = nil, doing what: String, recovery: String,
                     on service: ServiceClient) async throws -> ServiceResult {
        let device = try await target(serialNumber, on: service)
        guard platforms.contains(device.platform) else {
            throw ServiceError.input("Nothing was sent: \(device.named) is \(device.platform == "?" ? "of an unknown kind" : "a device of kind \(device.platform)"), and this is only for \(platforms.sorted().joined(separator: ", ")).")
        }
        _ = try await service.data(["devices", device.id, "action", command], method: "POST", body: body)
        struct Outcome: Encodable { let device: String, serialNumber: String, command: String, sent: Bool, recovery: String }
        return try ServiceResult(text: "Sent: \(what) \(device.named). It obeys when it next answers Kandji: run action-status to see when it has.\n\(recovery)",
                                 structured: Outcome(device: device.id, serialNumber: serialNumber, command: command, sent: true, recovery: recovery))
    }

    // MARK: Commands

    struct LockDevice: ServiceOperation {
        struct Input: Decodable, Sendable { let serialNumber: String, message: String?, phoneNumber: String? }
        static let name = "lock-device"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: type the PIN at the Mac; an administrator reads it on the device's record in Kandji. An iPhone or iPad opens with its own passcode."
        static let summary = "Lock a Mac, which restarts to a PIN and runs nothing until it is typed, or an iPhone or iPad to its own passcode. A Mac with Apple silicon before macOS 11.5 is deactivated instead, until an administrator signs in over the network. \(recovery)"
        static let input = JSONSchema.object(["serialNumber": Kandji.serialField, "message": .string("What the locked screen says."),
                                              "phoneNumber": .string("A phone number for the locked screen.")], required: ["serialNumber"])
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            let body = ["Message": try Kandji.shown(input.message, "message"), "PhoneNumber": try Kandji.shown(input.phoneNumber, "phoneNumber")].compactMapValues { $0 }
            return try await Kandji.send("lock", to: input.serialNumber, platforms: ["Mac", "iPhone", "iPad"], body: body.isEmpty ? nil : try JSONEncoder().encode(body), doing: "lock", recovery: Self.recovery, on: service)
        }
    }

    struct ShutDownDevice: ServiceOperation {
        typealias Input = DeviceInput
        static let name = "shut-down-device"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: someone turns it on by hand; Kandji cannot. It can be used again as soon as it is on."
        static let summary = "Shut down a Mac, iPhone or iPad, losing what is in memory and unsaved. \(recovery)"
        static let input = Kandji.deviceSchema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            try await Kandji.send("shutdown", to: input.serialNumber, platforms: ["Mac", "iPhone", "iPad"], doing: "shut down", recovery: Self.recovery, on: service)
        }
    }

    struct EnableLostMode: ServiceOperation {
        struct Input: Decodable, Sendable { let serialNumber: String, message: String, phoneNumber: String? }
        static let name = "enable-lost-mode"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: disable-lost-mode."
        static let summary = "Put an iPhone or iPad in Lost Mode, which locks it, whoever knows its passcode, and shows a message. \(recovery)"
        static let input = JSONSchema.object(["serialNumber": Kandji.serialField, "message": .string("What its screen says."),
                                              "phoneNumber": .string("A phone number for its screen.")], required: ["serialNumber", "message"])
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            guard let message = try Kandji.shown(input.message, "message") else { throw ServiceError.input("Give the message its screen shows.") }
            let body = ["Message": message, "PhoneNumber": try Kandji.shown(input.phoneNumber, "phoneNumber")].compactMapValues { $0 }
            return try await Kandji.send("enablelostmode", to: input.serialNumber, platforms: ["iPhone", "iPad"], body: try JSONEncoder().encode(body), doing: "turn on Lost Mode on", recovery: Self.recovery, on: service)
        }
    }

    struct DisableLostMode: ServiceOperation {
        typealias Input = DeviceInput
        static let name = "disable-lost-mode"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: enable-lost-mode again."
        static let summary = "Take an iPhone or iPad out of Lost Mode, so whoever knows its passcode can use it. Held like the rest, as it gives access back. \(recovery)"
        static let input = Kandji.deviceSchema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            try await Kandji.send("disablelostmode", to: input.serialNumber, platforms: ["iPhone", "iPad"], doing: "turn off Lost Mode on", recovery: Self.recovery, on: service)
        }
    }

    struct DisableRemoteDesktop: ServiceOperation {
        typealias Input = DeviceInput
        static let name = "disable-remote-desktop"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: enable-remote-desktop, which turns it on for every user, whoever had it before."
        static let summary = "Turn a Mac's Remote Management off, so nobody can watch or control it through Apple Remote Desktop or Screen Sharing. Other remote tools keep working. \(recovery)"
        static let input = Kandji.deviceSchema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            try await Kandji.send("remotedesktop", to: input.serialNumber, platforms: ["Mac"], body: try JSONEncoder().encode(["EnableRemoteDesktop": false]), doing: "turn off Remote Management on", recovery: Self.recovery, on: service)
        }
    }

    struct EnableRemoteDesktop: ServiceOperation {
        typealias Input = DeviceInput
        static let name = "enable-remote-desktop"
        static let jobs: Set<ToolJob> = [.containment]
        static let recovery = "Recovery: disable-remote-desktop."
        static let summary = "Turn a Mac's Remote Management on, letting every user of the Mac observe and control it. Only to undo disable-remote-desktop. \(recovery)"
        static let input = Kandji.deviceSchema
        static let readOnly = false
        static let destructive = true

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            try await Kandji.send("remotedesktop", to: input.serialNumber, platforms: ["Mac"], body: try JSONEncoder().encode(["EnableRemoteDesktop": true]), doing: "turn on Remote Management on", recovery: Self.recovery, on: service)
        }
    }

    // MARK: Whether it was done

    struct ActionStatus: ServiceOperation {
        typealias Input = DeviceInput
        struct Command: Codable { let command_type: String?, status: Int?, date_requested: String?, date_completed: String? }
        static let name = "action-status"
        static let jobs: Set<ToolJob> = [.containment]
        static let summary = "The last MDM commands sent to an Apple device and whether it has carried each out, for one a containment tool sent."
        static let input = Kandji.deviceSchema
        /// What Kandji's numbers mean.
        static let states = [1: "waiting for the device", 2: "running", 3: "done", 4: "failed", 5: "put off by the device, which is asked again"]

        func run(_ input: Input, on service: ServiceClient) async throws -> ServiceResult {
            struct Answer: Decodable {
                struct Page: Decodable { let results: [Command]? }
                let commands: Page?
            }
            let device = try await Kandji.target(input.serialNumber, on: service)
            let commands = (try await service.get(["devices", device.id, "commands"], query: ["limit": "100"], as: Answer.self).commands?.results ?? [])
                .sorted { ($0.date_requested ?? "") > ($1.date_requested ?? "") }.prefix(20)
            var text = commands.isEmpty ? "\(device.named) has been sent no commands." : "The last commands sent to \(device.named):"
            for command in commands {
                text += "\n- \(command.command_type ?? "?"): \(command.status.flatMap { Self.states[$0] } ?? "unknown"), sent \(Kandji.moment(command.date_requested))"
                    + (command.date_completed.map { ", answered \(Kandji.moment($0))" } ?? "")
            }
            struct Result: Encodable { let device: String, commands: [Command] }
            return try ServiceResult(text: text, structured: Result(device: device.named, commands: Array(commands)))
        }
    }
}
