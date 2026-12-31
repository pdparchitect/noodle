// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CoreBluetooth
import NoodletFormat
import SwiftUI
import WebKit

/// Lists the devices nearby that suit what a page asked for, for the person to choose one or none.
/// The page learns nothing of the others.
@MainActor final class NoodletBluetoothPicker {
    private let choices: NoodletBluetoothChoices
    private let request: NoodletBluetoothRequest
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var heard: [UUID: NoodletBluetoothRequest.Advertisement] = [:]
    private var answer: CheckedContinuation<CBPeripheral?, Never>?
    private var ended = false
    private var close: (() -> Void)?

    init(title: String, request: NoodletBluetoothRequest) {
        choices = NoodletBluetoothChoices(title: title)
        self.request = request
    }

    static func canShow(over web: WKWebView) -> Bool {
        #if os(macOS)
        NoodletFiles.seenWindow(of: web) != nil
        #else
        web.window != nil
        #endif
    }

    /// A device says a little at a time: its name often comes after its services.
    func found(_ peripheral: CBPeripheral, _ said: NoodletBluetoothRequest.Advertisement) {
        var known = heard[peripheral.identifier] ?? said
        known.name = said.name ?? known.name
        known.services += said.services.filter { !known.services.contains($0) }
        known.manufacturer = said.manufacturer ?? known.manufacturer
        // It repeats itself many times a second.
        guard heard[peripheral.identifier] != known else { return }
        heard[peripheral.identifier] = known
        guard request.matches(known) else { return }
        peripherals[peripheral.identifier] = peripheral
        choices.add(peripheral.identifier, named: known.name)
    }

    func choose(over web: WKWebView) async -> CBPeripheral? {
        guard !ended else { return nil }
        return await withCheckedContinuation { continuation in
            answer = continuation
            let view = NoodletBluetoothPickerView(choices: choices) { [weak self] in self?.finish($0) }
            #if os(macOS)
            guard let window = NoodletFiles.seenWindow(of: web) else { return finish(nil) }
            let sheet = NSWindow(contentViewController: NSHostingController(rootView: view))
            sheet.styleMask = [.titled]
            window.beginSheet(sheet)
            close = { [weak window] in window?.endSheet(sheet) }
            #else
            guard var top = web.window?.rootViewController else { return finish(nil) }
            while let shown = top.presentedViewController { top = shown }
            let sheet = UIHostingController(rootView: view)
            sheet.sheetPresentationController?.detents = [.medium(), .large()]
            // Swiped away, nothing would tell the page; Cancel does.
            sheet.isModalInPresentation = true
            top.present(sheet, animated: true)
            close = { [weak sheet] in sheet?.dismiss(animated: true) }
            #endif
        }
    }

    func finish(_ choice: UUID?) {
        ended = true
        close?()
        close = nil
        answer?.resume(returning: choice.flatMap { peripherals[$0] })
        answer = nil
    }
}

@MainActor @Observable final class NoodletBluetoothChoices {
    struct Device: Identifiable, Equatable {
        let id: UUID
        var name: String?
    }
    let title: String
    private(set) var devices: [Device] = []
    private(set) var searchMessage: String? = "Looking for devices"
    init(title: String) { self.title = title }

    func waitForDevices(sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async {
        guard devices.isEmpty else { return }
        do { try await sleep(.seconds(10)) } catch { return }
        guard !Task.isCancelled, devices.isEmpty else { return }
        searchMessage = "No devices found yet. Make sure your device is on, nearby and not connected elsewhere. Still looking."
    }

    /// Named devices first, each group in the order it was found, so rows stay under the pointer.
    func add(_ id: UUID, named name: String?) {
        searchMessage = nil
        let name = name?.isEmpty == false ? name : nil
        if let index = devices.firstIndex(where: { $0.id == id }) {
            guard devices[index].name != name, name != nil else { return }
            if devices[index].name != nil { return devices[index].name = name }
            devices.remove(at: index)
        }
        let device = Device(id: id, name: name)
        if name == nil { devices.append(device) } else {
            devices.insert(device, at: devices.firstIndex { $0.name == nil } ?? devices.endIndex)
        }
    }
}

struct NoodletBluetoothPickerView: View {
    let choices: NoodletBluetoothChoices
    let choose: (UUID?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text("“\(choices.title)” would like to connect to a Bluetooth device")
                .font(.headline).multilineTextAlignment(.center).lineLimit(3).padding()
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let message = choices.searchMessage {
                        Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary).padding()
                            .task { await choices.waitForDevices() }
                    }
                    ForEach(choices.devices) { device in
                        Button { choose(device.id) } label: {
                            HStack {
                                Text(device.name ?? "Unnamed Device").foregroundStyle(device.name == nil ? .secondary : .primary)
                                Spacer()
                                if device.name == nil { Text(device.id.uuidString.suffix(4)).foregroundStyle(.tertiary).monospaced() }
                            }
                            .padding(.horizontal).padding(.vertical, 10).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading)
                    }
                }
            }
            .defaultScrollAnchor(choices.devices.isEmpty ? .center : .top, for: .alignment)
            Divider()
            HStack {
                ProgressView().controlSize(.small)
                Spacer()
                Button("Cancel", role: .cancel) { choose(nil) }.keyboardShortcut(.cancelAction)
            }
            .padding()
        }
        #if os(macOS)
        .frame(width: 360, height: 380)
        #endif
    }
}
