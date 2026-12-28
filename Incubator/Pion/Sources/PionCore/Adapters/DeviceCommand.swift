// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A command a containment tool sends one device through its MDM server, the same whichever server it is: the device is
/// named by its whole serial number, nothing goes to one that cannot take it, and what is said after is that the command
/// was sent, never that it was done, as a device obeys only when it next answers.
enum DeviceCommand {
    static let serialField = JSONSchema.string("The device's whole serial number.")

    struct Input: Decodable, Sendable { let serialNumber: String }
    static let schema = JSONSchema.object(["serialNumber": serialField], required: ["serialNumber"])

    /// A command whose device shows a message, on its locked screen.
    struct ScreenInput: Decodable, Sendable {
        let serialNumber: String, message: String?, phoneNumber: String?

        static func schema(messageRequired: Bool) -> JSONSchema {
            .object(["serialNumber": serialField, "message": .string("What its screen says."), "phoneNumber": .string("A phone number for its screen.")],
                    required: ["serialNumber"] + (messageRequired ? ["message"] : []))
        }

        /// What the screen shows, under the names the server gives the two.
        func shown(message messageKey: String, phone phoneKey: String, messageRequired: Bool = false) throws -> [String: String] {
            func text(_ value: String?, _ name: String) throws -> String? {
                guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
                guard value.count <= 200, !value.contains(where: \.isNewline) else { throw ServiceError.input("Give \(name) on one line of up to 200 characters.") }
                return value
            }
            let message = try text(message, "message")
            if messageRequired, message == nil { throw ServiceError.input("Give the message its screen shows.") }
            return [messageKey: message, phoneKey: try text(phoneNumber, "phoneNumber")].compactMapValues { $0 }
        }
    }

    static func serial(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(value.count), value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw ServiceError.input("Give the serial number as letters and digits.")
        }
        return value
    }

    /// The device a command goes to, with the ID its server takes.
    struct Target {
        let id: String, kind: String, named: String
        init(id: String, kind: String, name: String?, serial: String) {
            self.id = id; self.kind = kind; named = "\(FleetInventory.line(name ?? id)) (\(serial.uppercased()))"
        }
    }

    /// The one of `found` with exactly this serial number, as a server may also find those that only contain it.
    static func one<Device>(of found: [Device], serial: String, _ own: (Device) -> String?, in server: String, what: String = "device") throws -> Device {
        let found = found.filter { own($0)?.caseInsensitiveCompare(serial) == .orderedSame }
        guard found.count == 1 else {
            throw ServiceError.input("Nothing was sent: \(server) has \(found.isEmpty ? "no \(what)" : "\(found.count) devices") with the whole serial number \(serial).")
        }
        return found[0]
    }

    static func check(_ target: Target, isOneOf kinds: Set<String>) throws {
        guard kinds.contains(target.kind) else {
            throw ServiceError.input("Nothing was sent: \(target.named) is \(target.kind == "?" ? "of an unknown kind" : "a device of kind \(target.kind)"), and this is only for \(kinds.sorted().joined(separator: ", ")).")
        }
    }

    /// What is said once `server` took `command`. What it answered is never shown: it can be the PIN that opens a Mac.
    static func sent(_ command: String, to target: Target, serialNumber: String, doing what: String, recovery: String, by server: String) throws -> ServiceResult {
        struct Outcome: Encodable { let device: String, serialNumber: String, command: String, sent: Bool, recovery: String }
        return try ServiceResult(text: "Sent: \(what) \(target.named). It obeys when it next answers \(server): run action-status to see when it has.\n\(recovery)",
                                 structured: Outcome(device: target.id, serialNumber: serialNumber, command: command, sent: true, recovery: recovery))
    }

    // MARK: Whether it was done

    static let waiting = "waiting for the device", done = "done", failed = "failed", putOff = "put off by the device, which is asked again"

    /// The last commands sent to `target`, newest first, each with what became of it.
    static func history(_ target: Target, _ commands: [(type: String?, state: String?, sent: String?, answered: String?)]) -> String {
        var text = commands.isEmpty ? "\(target.named) has been sent no commands." : "The last commands sent to \(target.named):"
        for command in commands {
            text += "\n- \(command.type ?? "?"): \(command.state ?? "unknown"), sent \(moment(command.sent))" + (command.answered.map { ", answered \(moment($0))" } ?? "")
        }
        return text
    }

    /// A time as listed: the day and the time to the second.
    static func moment(_ text: String?) -> String { text.map { String($0.prefix(19)).replacingOccurrences(of: "T", with: " ") } ?? "?" }
}
