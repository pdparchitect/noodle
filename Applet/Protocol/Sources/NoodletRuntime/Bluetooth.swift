// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

@preconcurrency import CoreBluetooth
import NoodletFormat
import SwiftUI
import WebKit

/// The radio behind a noodlet's `navigator.bluetooth`, on whichever device runs its page. A page
/// reaches only the devices the person chose for it while it was open, and there only the services
/// it named; everything ends with the page.
@MainActor final class NoodletBluetooth: NSObject {
    private let title: String
    private weak var web: WKWebView?
    /// Tells the page something it did not ask for: a new value, or a device that went.
    private let tell: ([String: Any]) -> Void
    /// Made only once the page needs it, as that is when the system asks the person about Bluetooth.
    private var central: CBCentralManager?

    /// A device the person chose, and the services the page may use on it.
    private final class Chosen {
        let peripheral: CBPeripheral
        var allowed: Set<CBUUID> = []
        /// What was looked for since it connected; nil before.
        var discovered: Set<CBUUID>?
        init(_ peripheral: CBPeripheral) { self.peripheral = peripheral }
    }
    /// By names made up for this page, so no two noodlets can tell they reach the same device.
    private var chosen: [String: Chosen] = [:]
    private var attributes: [String: CBAttribute] = [:]
    private var names: [ObjectIdentifier: String] = [:]

    /// What the page waits for the radio to answer.
    private struct Wait: Hashable {
        enum Kind { case connect, services, characteristics, read, write, room, notify }
        let kind: Kind
        let device: UUID
        var attribute: ObjectIdentifier?
    }
    private var waiting: [Wait: [CheckedContinuation<Void, Error>]] = [:]
    private var starting: [CheckedContinuation<Void, Never>] = []
    private var picker: NoodletBluetoothPicker?

    init(title: String, web: WKWebView, tell: @escaping ([String: Any]) -> Void) {
        self.title = title
        self.web = web
        self.tell = tell
    }

    func stop() {
        picker?.finish(nil)
        for device in chosen.values {
            central?.cancelPeripheralConnection(device.peripheral)
            gone(device.peripheral)
        }
        chosen.removeAll()
        central?.delegate = nil
        central = nil
        started()
    }

    func answer(_ body: [String: Any]) async throws -> Any {
        switch body["action"] as? String {
        case "available":
            try? await start()
            return central?.state == .poweredOn
        case "request": return try await request(NoodletBluetoothRequest(body))
        case "connect":
            let device = try device(body)
            try await connect(device.peripheral)
            return true
        case "disconnect":
            let device = try device(body)
            central?.cancelPeripheralConnection(device.peripheral)
            finish(.init(kind: .connect, device: device.peripheral.identifier), NoodletBluetoothError.disconnected, all: true)
            return true
        case "forget":
            if let name = body["device"] as? String, let device = chosen.removeValue(forKey: name) {
                central?.cancelPeripheralConnection(device.peripheral)
                gone(device.peripheral)
            }
            return true
        case "services":
            let device = try device(body)
            guard device.peripheral.state == .connected else { throw NoodletBluetoothError.disconnected }
            // Without a list CoreBluetooth finds every service, so a page that named none gets none.
            if device.discovered != device.allowed, !device.allowed.isEmpty {
                let looking = device.allowed
                try await wait(.init(kind: .services, device: device.peripheral.identifier), joining: true) {
                    device.peripheral.discoverServices(Array(looking))
                }
                device.discovered = looking
            }
            let wanted = try (body["uuid"] as? String).map(NoodletBluetoothRequest.uuid)
            return (device.peripheral.services ?? [])
                .filter { device.allowed.contains($0.uuid) && (wanted == nil || $0.uuid == wanted) }
                .map { ["id": name($0), "uuid": NoodletBluetoothRequest.text($0.uuid)] }
        case "characteristics":
            guard let service = attributes[body["service"] as? String ?? ""] as? CBService, let peripheral = service.peripheral
            else { throw NoodletBluetoothError.gone }
            if service.characteristics == nil {
                try await wait(.init(kind: .characteristics, device: peripheral.identifier, attribute: ObjectIdentifier(service)), joining: true) {
                    peripheral.discoverCharacteristics(nil, for: service)
                }
            }
            let wanted = try (body["uuid"] as? String).map(NoodletBluetoothRequest.uuid)
            return (service.characteristics ?? [])
                .filter { !NoodletBluetoothRequest.blockedCharacteristics.contains($0.uuid) && (wanted == nil || $0.uuid == wanted) }
                .map { ["id": name($0), "uuid": NoodletBluetoothRequest.text($0.uuid), "properties": Self.properties($0.properties)] as [String: Any] }
        case "read":
            let (characteristic, peripheral) = try characteristic(body, any: .read)
            try await wait(.init(kind: .read, device: peripheral.identifier, attribute: ObjectIdentifier(characteristic))) {
                peripheral.readValue(for: characteristic)
            }
            return (characteristic.value ?? Data()).base64EncodedString()
        case "write":
            let response = body["response"] as? Bool != false
            let (characteristic, peripheral) = try characteristic(body, any: response ? .write : .writeWithoutResponse)
            guard let value = Data(base64Encoded: body["value"] as? String ?? ""), value.count <= 512
            else { throw NoodletBluetoothError("InvalidModificationError", "A value can be at most 512 bytes.") }
            if response {
                try await wait(.init(kind: .write, device: peripheral.identifier, attribute: ObjectIdentifier(characteristic))) {
                    peripheral.writeValue(value, for: characteristic, type: .withResponse)
                }
            } else {
                // CoreBluetooth drops what is too long or written while its queue is full, without saying so.
                guard value.count <= peripheral.maximumWriteValueLength(for: .withoutResponse) else {
                    throw NoodletBluetoothError("InvalidModificationError", "This device takes at most \(peripheral.maximumWriteValueLength(for: .withoutResponse)) bytes at once without a response.")
                }
                while !peripheral.canSendWriteWithoutResponse {
                    guard peripheral.state == .connected else { throw NoodletBluetoothError.disconnected }
                    try await wait(.init(kind: .room, device: peripheral.identifier)) {}
                }
                peripheral.writeValue(value, for: characteristic, type: .withoutResponse)
            }
            return true
        case "notify":
            let (characteristic, peripheral) = try characteristic(body, any: [.notify, .indicate])
            let on = body["on"] as? Bool == true
            guard characteristic.isNotifying != on else { return true }
            try await wait(.init(kind: .notify, device: peripheral.identifier, attribute: ObjectIdentifier(characteristic))) {
                peripheral.setNotifyValue(on, for: characteristic)
            }
            return true
        default: throw NoodletPage.unknownOperation
        }
    }

    // MARK: - Choosing a device

    private func request(_ request: NoodletBluetoothRequest) async throws -> Any {
        guard let web, NoodletBluetoothPicker.canShow(over: web)
        else { throw NoodletBluetoothError("SecurityError", "Choosing a device needs the \(AppletFormat.noun) in front of the person, on the device it runs on.") }
        guard picker == nil else { throw NoodletBluetoothError("InvalidStateError", "The person is already choosing a device.") }
        let picker = NoodletBluetoothPicker(title: title, request: request)
        self.picker = picker
        defer {
            self.picker = nil
            if central?.state == .poweredOn { central?.stopScan() }
        }
        try await start()
        guard let central, NoodletBluetoothPicker.canShow(over: web) else { throw NoodletBluetoothError("NotFoundError", "No device was chosen.") }
        // One already connected to this device, such as a heart rate strap, no longer says it is there.
        for peripheral in request.scanned.map(central.retrieveConnectedPeripherals) ?? [] {
            picker.found(peripheral, .init(name: peripheral.name, services: request.scanned ?? []))
        }
        central.scanForPeripherals(withServices: request.scanned, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        guard let peripheral = await picker.choose(over: web) else { throw NoodletBluetoothError("NotFoundError", "No device was chosen.") }
        let name = chosen.first { $0.value.peripheral.identifier == peripheral.identifier }?.key ?? UUID().uuidString
        let device = chosen[name] ?? Chosen(peripheral)
        device.allowed.formUnion(request.allowed)
        device.peripheral.delegate = self
        chosen[name] = device
        return ["id": name, "name": peripheral.name.map { $0 as Any } ?? NSNull()]
    }

    /// Returns once the radio is on, or throws why it is not.
    private func start() async throws {
        if central == nil { central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false]) }
        if central?.state == .unknown || central?.state == .resetting { await withCheckedContinuation { starting.append($0) } }
        switch central?.state {
        case .poweredOn: return
        case .poweredOff: throw NoodletBluetoothError("NotFoundError", "Bluetooth is off.")
        case .unauthorized: throw NoodletBluetoothError("NotAllowedError", "This app may not use Bluetooth. Allow it in Privacy & Security settings.")
        default: throw NoodletBluetoothError("NotFoundError", "Bluetooth is not available on this device.")
        }
    }
    private func started() {
        let pending = starting
        starting.removeAll()
        for one in pending { one.resume() }
    }

    private func connect(_ peripheral: CBPeripheral) async throws {
        try await start()
        guard peripheral.state != .connected else { return }
        // CoreBluetooth waits for a device for ever.
        let limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.central?.cancelPeripheralConnection(peripheral)
            self?.finish(.init(kind: .connect, device: peripheral.identifier), NoodletBluetoothError("NetworkError", "The device did not answer."), all: true)
        }
        defer { limit.cancel() }
        try await wait(.init(kind: .connect, device: peripheral.identifier), joining: true) { central?.connect(peripheral) }
    }

    // MARK: - What the page names

    private func device(_ body: [String: Any]) throws -> Chosen {
        guard let device = chosen[body["device"] as? String ?? ""] else { throw NoodletBluetoothError("InvalidStateError", "Ask for this device again.") }
        return device
    }
    private func characteristic(_ body: [String: Any], any needed: CBCharacteristicProperties) throws -> (CBCharacteristic, CBPeripheral) {
        guard let characteristic = attributes[body["characteristic"] as? String ?? ""] as? CBCharacteristic,
              let peripheral = characteristic.service?.peripheral else { throw NoodletBluetoothError.gone }
        guard !characteristic.properties.isDisjoint(with: needed)
        else { throw NoodletBluetoothError("NotSupportedError", "This characteristic does not do that.") }
        return (characteristic, peripheral)
    }
    private func name(_ attribute: CBAttribute) -> String {
        if let name = names[ObjectIdentifier(attribute)] { return name }
        let name = UUID().uuidString
        names[ObjectIdentifier(attribute)] = name
        attributes[name] = attribute
        return name
    }
    private func forget(_ matches: (CBAttribute) -> Bool) {
        for (name, attribute) in attributes where matches(attribute) {
            attributes[name] = nil
            names[ObjectIdentifier(attribute)] = nil
        }
    }
    private static func properties(_ properties: CBCharacteristicProperties) -> [String] {
        let all: [(CBCharacteristicProperties, String)] = [
            (.broadcast, "broadcast"), (.read, "read"), (.writeWithoutResponse, "writeWithoutResponse"), (.write, "write"),
            (.notify, "notify"), (.indicate, "indicate"), (.authenticatedSignedWrites, "authenticatedSignedWrites"),
        ]
        return all.filter { properties.contains($0.0) }.map(\.1)
    }

    // MARK: - Waiting for the radio

    /// `joining` is for what one answer serves however many asked.
    private func wait(_ key: Wait, joining: Bool = false, _ begin: () -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let first = waiting[key] == nil
            waiting[key, default: []].append(continuation)
            if first || !joining { begin() }
        }
    }
    private func finish(_ key: Wait, _ error: Error? = nil, all: Bool = false) {
        guard var pending = waiting.removeValue(forKey: key), !pending.isEmpty else { return }
        let done = all ? pending : [pending.removeFirst()]
        if !all, !pending.isEmpty { waiting[key] = pending }
        for one in done {
            if let error {
                one.resume(throwing: error is NoodletBluetoothError ? error : NoodletBluetoothError("NetworkError", error.localizedDescription))
            } else { one.resume() }
        }
    }
    /// The device is no longer connected: nothing the page held on it works, and no answer will come.
    private func gone(_ peripheral: CBPeripheral) {
        for key in waiting.keys where key.device == peripheral.identifier { finish(key, NoodletBluetoothError.disconnected, all: true) }
        forget { (($0 as? CBService) ?? ($0 as? CBCharacteristic)?.service)?.peripheral?.identifier == peripheral.identifier }
        guard let (name, device) = chosen.first(where: { $0.value.peripheral.identifier == peripheral.identifier }) else { return }
        device.discovered = nil
        tell(["type": "disconnected", "device": name])
    }
}

extension NoodletBluetooth: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state != .unknown, central.state != .resetting else { return }
        started()
        guard central.state != .poweredOn else { return }
        picker?.finish(nil)
        // Turned off, the radio drops every connection without a word about each.
        for device in chosen.values where device.discovered != nil || waiting.keys.contains(where: { $0.device == device.peripheral.identifier }) {
            gone(device.peripheral)
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        picker?.found(peripheral, .init(
            name: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name,
            services: advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [],
            manufacturer: advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data))
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        finish(.init(kind: .connect, device: peripheral.identifier), all: true)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        finish(.init(kind: .connect, device: peripheral.identifier), error ?? NoodletBluetoothError.disconnected, all: true)
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) { gone(peripheral) }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        finish(.init(kind: .services, device: peripheral.identifier), error, all: true)
    }
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        let ended = Set(invalidatedServices.map(ObjectIdentifier.init))
        forget { (($0 as? CBService) ?? ($0 as? CBCharacteristic)?.service).map { ended.contains(ObjectIdentifier($0)) } ?? true }
        chosen.values.first { $0.peripheral.identifier == peripheral.identifier }?.discovered = nil
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        finish(.init(kind: .characteristics, device: peripheral.identifier, attribute: ObjectIdentifier(service)), error, all: true)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        finish(.init(kind: .read, device: peripheral.identifier, attribute: ObjectIdentifier(characteristic)), error)
        guard error == nil, let name = names[ObjectIdentifier(characteristic)] else { return }
        tell(["type": "value", "characteristic": name, "value": (characteristic.value ?? Data()).base64EncodedString()])
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        finish(.init(kind: .write, device: peripheral.identifier, attribute: ObjectIdentifier(characteristic)), error)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        finish(.init(kind: .notify, device: peripheral.identifier, attribute: ObjectIdentifier(characteristic)), error)
    }
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        finish(.init(kind: .room, device: peripheral.identifier), all: true)
    }
}
