// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CoreBluetooth
import WebKit
import XCTest

@testable import NoodletRuntime

/// Web Bluetooth for noodlets: which devices and services a page may reach, and the standard API a
/// page finds. A scripted device stands in for the radio, which no test turns on.
@MainActor final class BluetoothTests: XCTestCase {
    private let heartRate = "0000180d-0000-1000-8000-00805f9b34fb"
    private let battery = "0000180f-0000-1000-8000-00805f9b34fb"

    // MARK: - What a page may reach

    func testARequestMatchesOnlyTheDevicesItAsksFor() throws {
        let request = try NoodletBluetoothRequest(["filters": [["services": [heartRate], "namePrefix": "Polar"], ["name": "Lamp"]]])
        XCTAssertTrue(request.matches(.init(name: "Polar H10", services: [CBUUID(string: "180D")])))
        XCTAssertFalse(request.matches(.init(name: "Polar H10", services: [])))
        XCTAssertFalse(request.matches(.init(name: "Other", services: [CBUUID(string: "180D")])))
        XCTAssertTrue(request.matches(.init(name: "Lamp", services: [])))
        XCTAssertFalse(request.matches(.init(name: "Lamp 2", services: [])))
        XCTAssertFalse(request.matches(.init(name: nil, services: [])))
        // One filter names no service, so the scan cannot be narrowed to services.
        XCTAssertNil(request.scanned)
        XCTAssertEqual(try NoodletBluetoothRequest(["filters": [["services": [heartRate]]]]).scanned, [CBUUID(string: "180D")])
        XCTAssertTrue(try NoodletBluetoothRequest(["acceptAllDevices": true]).matches(.init(name: nil, services: [])))
        let maker = try NoodletBluetoothRequest(["filters": [["manufacturerData": [["companyIdentifier": 76, "dataPrefix": Data([2, 21]).base64EncodedString()]]]]])
        XCTAssertTrue(maker.matches(.init(name: nil, services: [], manufacturer: Data([76, 0, 2, 21, 9]))))
        XCTAssertFalse(maker.matches(.init(name: nil, services: [], manufacturer: Data([76, 0, 3]))))
        XCTAssertFalse(maker.matches(.init(name: nil, services: [], manufacturer: Data([77, 0, 2, 21]))))
        XCTAssertFalse(maker.matches(.init(name: nil, services: [])))
    }

    /// Only what the page named when the person chose the device, and never what the web keeps from
    /// pages: keyboards, security keys and firmware updates.
    func testAPageReachesOnlyTheServicesItNamed() throws {
        let request = try NoodletBluetoothRequest(["filters": [["services": [heartRate]]], "optionalServices": [battery, "00001812-0000-1000-8000-00805f9b34fb"]])
        XCTAssertEqual(request.allowed, [CBUUID(string: "180D"), CBUUID(string: "180F")])
        for body: [String: Any] in [
            [:], ["filters": [[String: Any]]()], ["filters": [[String: Any]()]], ["filters": [["services": ["nonsense"]]]],
            ["filters": [["services": [heartRate]]], "acceptAllDevices": true],
            ["filters": [["services": ["00001812-0000-1000-8000-00805f9b34fb"]]]],
        ] { XCTAssertThrowsError(try NoodletBluetoothRequest(body), "\(body)") }
        XCTAssertEqual(NoodletBluetoothRequest.text(CBUUID(string: "180D")), heartRate)
        XCTAssertEqual(NoodletBluetoothRequest.text(CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")), "6e400001-b5a3-f393-e0a9-e50e24dcca9e")
    }

    // MARK: - What a page finds

    private func page(_ permissions: [String]?, offline: Bool = false) async throws -> NoodletPage {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".noodlet")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("<title>Heart</title><script>window.early = navigator.bluetooth?.requestDevice({acceptAllDevices: true}).catch(error => error.message)</script>".utf8).write(to: root.appendingPathComponent("index.html"))
        var manifest = NoodletManifest(title: "Heart")
        manifest.permissions = permissions
        let page = NoodletPage(root: root, manifest: manifest, store: MemoryStore(), dataStore: .nonPersistent(),
                               frame: CGRect(x: 0, y: 0, width: 320, height: 240), offline: offline, log: { _, _ in })
        addTeardownBlock {
            await MainActor.run { page.stop() }
            try? FileManager.default.removeItem(at: root)
        }
        try await page.load()
        return page
    }

    func testOnlyANoodletThatDeclaresBluetoothHasIt() async throws {
        for (permissions, offline) in [(nil, false), (["camera"], false), (["bluetooth"], true)] as [([String]?, Bool)] {
            let page = try await page(permissions, offline: offline)
            let found = try await page.evaluate("return ['bluetooth' in navigator, 'BluetoothUUID' in window]")
            XCTAssertEqual(found, "[false,false]")
            XCTAssertFalse(page.features.contains("bluetooth"))
            let (_, error) = await page.handleBridge(operation: "bluetooth", body: ["action": "request", "acceptAllDevices": true])
            XCTAssertEqual(error, "Unknown bridge operation.")
        }
        let page = try await page(["bluetooth"])
        let found = try await page.evaluate("return ['bluetooth' in navigator, BluetoothUUID.getService('heart_rate'), BluetoothUUID.canonicalUUID(0x2a19)]")
        XCTAssertEqual(found, #"[true,"\#(heartRate)","00002a19-0000-1000-8000-00805f9b34fb"]"#)
        XCTAssertTrue(page.features.contains("bluetooth"))
    }

    /// The code a web page would have, unchanged: choose, connect, read, write, listen.
    func testAWebPagesOwnCodeReachesADevice() async throws {
        let page = try await page(["bluetooth"])
        var asked: [String] = []
        var written: [Data] = []
        page.bluetoothAnswer = { [heartRate, weak page] body in
            let action = body["action"] as? String ?? ""
            asked.append(action)
            switch action {
            case "request":
                let request = try NoodletBluetoothRequest(body)
                XCTAssertEqual(request.allowed, [CBUUID(string: "180D"), CBUUID(string: "180F")])
                return ["id": "device", "name": "Polar H10"]
            case "connect", "disconnect": return true
            case "services": return [["id": "service", "uuid": heartRate]]
            case "characteristics":
                return [["id": "rate", "uuid": "00002a37-0000-1000-8000-00805f9b34fb", "properties": ["read", "write", "notify"]]]
            case "read": return Data([0, 61]).base64EncodedString()
            case "write":
                written.append(Data(base64Encoded: body["value"] as? String ?? "") ?? Data())
                return true
            case "notify":
                if body["on"] as? Bool == true {
                    for rate in [70, 71] as [UInt8] {
                        page?.bluetoothEvent(["type": "value", "characteristic": "rate", "value": Data([0, rate]).base64EncodedString()])
                    }
                }
                return true
            default: throw AppletError("unexpected \(action)")
            }
        }
        let result = try await page.evaluate("""
            const device = await navigator.bluetooth.requestDevice({filters: [{services: ['heart_rate']}], optionalServices: ['battery_service']});
            const server = await device.gatt.connect();
            const service = await server.getPrimaryService('heart_rate');
            const rate = await service.getCharacteristic('heart_rate_measurement');
            const same = rate === await service.getCharacteristic(0x2a37);
            const read = (await rate.readValue()).getUint8(1);
            await rate.writeValueWithResponse(new Uint8Array([1, 2]));
            await rate.writeValueWithoutResponse(new DataView(new Uint8Array([9, 3, 9]).buffer, 1, 1));
            const heard = [];
            const two = new Promise(done => rate.addEventListener('characteristicvaluechanged', event => {
              heard.push(event.target.value.getUint8(1)); if (heard.length === 2) done();
            }));
            await rate.startNotifications();
            await two;
            return {name: device.name, connected: server.connected, same, read, heard, notify: rate.properties.notify, indicate: rate.properties.indicate};
            """)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(result.utf8)) as? NSDictionary, [
            "name": "Polar H10", "connected": true, "same": true, "read": 61, "heard": [70, 71], "notify": true, "indicate": false,
        ])
        XCTAssertEqual(written, [Data([1, 2]), Data([3])])
        XCTAssertEqual(asked, ["request", "connect", "services", "characteristics", "characteristics", "read", "write", "write", "notify"])
    }

    func testThePageLearnsTheDeviceWentAndWhyARequestFailed() async throws {
        let page = try await page(["bluetooth"])
        page.bluetoothAnswer = { [weak page] body in
            switch body["action"] as? String {
            case "request": return ["id": "device", "name": NSNull()]
            case "connect":
                Task { @MainActor in page?.bluetoothEvent(["type": "disconnected", "device": "device"]) }
                return true
            default: throw NoodletBluetoothError("NetworkError", "The device is not connected.")
            }
        }
        let result = try await page.evaluate("""
            const device = await navigator.bluetooth.requestDevice({acceptAllDevices: true});
            const gone = new Promise(done => device.ongattserverdisconnected = event => done(event.target === device));
            await device.gatt.connect();
            const told = await gone;
            let refused, malformed;
            try { await device.gatt.getPrimaryServices(); } catch (error) { refused = [error instanceof DOMException, error.name]; }
            try { await navigator.bluetooth.requestDevice({filters: [{services: ['no such service']}]}); } catch (error) { malformed = error.name; }
            return [told, device.gatt.connected, device.name === undefined, refused, malformed];
            """)
        XCTAssertEqual(result, #"[true,false,true,[true,"NetworkError"],"TypeError"]"#)
    }

    /// As in a browser: a page cannot put the list in front of the person on its own.
    func testAPageAsksForADeviceOnlyFromAClick() async throws {
        let early = try await page(["bluetooth"]).evaluate("return await window.early")
        XCTAssertEqual(early, #""Ask for a device from a click.""#)
    }

    /// Out of sight nobody can choose, as for a bot trying its noodlet, and the page is told so.
    func testNobodyChoosesADeviceForAPageOutOfSight() async throws {
        let page = try await page(["bluetooth"])
        let result = try await page.evaluate("""
            try { await navigator.bluetooth.requestDevice({acceptAllDevices: true}); return 'chosen'; } catch (error) { return error.name; }
            """)
        XCTAssertEqual(result, #""SecurityError""#)
        let unknown = await page.handleBridge(operation: "bluetooth", body: ["action": "read", "characteristic": "made up"])
        XCTAssertEqual(unknown.1, "InvalidStateError: Connect to this device again.")
    }
}
