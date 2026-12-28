// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CoreBluetooth
import Foundation

/// A refusal the page catches as the web's own DOMException of that name.
struct NoodletBluetoothError: LocalizedError {
    let errorDescription: String?
    init(_ name: String, _ message: String) { errorDescription = "\(name): \(message)" }
    static let gone = NoodletBluetoothError("InvalidStateError", "Connect to this device again.")
    static let disconnected = NoodletBluetoothError("NetworkError", "The device disconnected.")
}

/// What a page asked for when it asked the person to choose a device: which ones to offer, and the
/// only services it may then use.
struct NoodletBluetoothRequest {
    /// What a device says of itself while it waits to be found.
    struct Advertisement: Equatable {
        var name: String?
        var services: [CBUUID]
        var manufacturer: Data?
    }
    private struct Filter {
        var services: [CBUUID] = []
        var name: String?
        var namePrefix: String?
        var makers: [Data] = []

        init(_ given: [String: Any]) throws {
            if let texts = given["services"] as? [String] { services = try texts.map(NoodletBluetoothRequest.uuid) }
            name = given["name"] as? String
            namePrefix = given["namePrefix"] as? String
            for maker in given["manufacturerData"] as? [[String: Any]] ?? [] {
                guard let company = (maker["companyIdentifier"] as? NSNumber)?.intValue, let id = UInt16(exactly: company),
                      let prefix = Data(base64Encoded: maker["dataPrefix"] as? String ?? "")
                else { throw NoodletBluetoothError("TypeError", "A maker needs its 16-bit companyIdentifier.") }
                // Advertised with the company first, low byte before high.
                makers.append(Data([UInt8(id & 0xFF), UInt8(id >> 8)]) + prefix)
            }
            guard !services.isEmpty || name != nil || namePrefix?.isEmpty == false || !makers.isEmpty
            else { throw NoodletBluetoothError("TypeError", "A filter needs services, a name, a namePrefix or manufacturerData.") }
        }

        func matches(_ device: Advertisement) -> Bool {
            services.allSatisfy(device.services.contains) && (name == nil || name == device.name)
                && (namePrefix == nil || device.name?.hasPrefix(namePrefix!) == true)
                && makers.allSatisfy { device.manufacturer?.starts(with: $0) == true }
        }
    }

    /// The services the page named, less those the web keeps from every page.
    let allowed: Set<CBUUID>
    private let filters: [Filter]?
    private let exclusions: [Filter]

    /// Keyboards and mice, security keys, and the firmware updates of common chips.
    static let blockedServices = Set(["1812", "FFFD", "00001530-1212-EFDE-1523-785FEABCD123", "F000FFC0-0451-4000-B000-000000000000"].map { CBUUID(string: $0) })
    /// A device's serial number, and the address it reconnects by.
    static let blockedCharacteristics = Set(["2A25", "2A03"].map { CBUUID(string: $0) })

    init(_ body: [String: Any]) throws {
        let all = body["acceptAllDevices"] as? Bool == true
        let given = body["filters"] as? [[String: Any]]
        guard all != (given != nil), given?.isEmpty != true
        else { throw NoodletBluetoothError("TypeError", "Give either filters or acceptAllDevices.") }
        filters = try given?.map(Filter.init)
        exclusions = try (body["exclusionFilters"] as? [[String: Any]] ?? []).map(Filter.init)
        let wanted = Set(filters?.flatMap(\.services) ?? [])
        guard wanted.isDisjoint(with: Self.blockedServices)
        else { throw NoodletBluetoothError("SecurityError", "A page may not use this service.") }
        allowed = wanted.union(try (body["optionalServices"] as? [String] ?? []).map(Self.uuid)).subtracting(Self.blockedServices)
    }

    /// The services to scan for, or nil for every device, when a filter goes by something else.
    var scanned: [CBUUID]? {
        guard let filters, filters.allSatisfy({ !$0.services.isEmpty }) else { return nil }
        return Set(filters.flatMap(\.services)).sorted { $0.uuidString < $1.uuidString }
    }

    func matches(_ device: Advertisement) -> Bool {
        (filters?.contains { $0.matches(device) } ?? true) && !exclusions.contains { $0.matches(device) }
    }

    private static let base = "-0000-1000-8000-00805f9b34fb"
    /// Reads a full UUID as the page writes it. CBUUID raises an exception for text that is not one.
    static func uuid(_ text: String) throws -> CBUUID {
        guard let full = UUID(uuidString: text) else { throw NoodletBluetoothError("TypeError", "\(text.prefix(40)) is not a UUID.") }
        let text = full.uuidString.lowercased()
        return text.hasPrefix("0000") && text.hasSuffix(base) ? CBUUID(string: String(text.dropFirst(4).prefix(4))) : CBUUID(nsuuid: full)
    }
    /// Writes a UUID as the web does: in full, in lower case.
    static func text(_ uuid: CBUUID) -> String {
        let text = uuid.uuidString.lowercased()
        return text.count == 4 ? "0000" + text + base : text.count == 8 ? text + base : text
    }
}
