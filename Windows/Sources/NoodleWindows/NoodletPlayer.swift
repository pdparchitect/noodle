// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CNoodletPlayer
import Foundation
import HubLink
import NoodletFormat
import NoodletWeb
import WinUI

@MainActor final class NoodletPlayer {
    private static var windows = [UInt64: NoodletPlayer]()
    private static var next: UInt64 = 0
    private let window: UInt64
    private let page = NoodletPageSession()
    private let pairing: HubPairing
    private let key: LinkPublicKey
    private let user: UUID
    private let copy: UUID
    private let sender: String?
    private let root: FrameworkElement
    private let store: NoodletPlayerStore
    private let manifest: NoodletManifest
    private let files: [String: Data]
    private let network = WebNetwork(localNetwork: false)
    private var prompts = [String: Task<Bool, Never>]()
    private var active: Bool {
        Self.windows[window] === self && pairing.hub?.key == key && pairing.status?.userID == user
    }
    private var profile: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("NoodlePlayer-" + page.id.uuidString)
    }

    private init(item: LinkKeptNoodlet, pairing: HubPairing, package: NoodletExport.Opened, root: FrameworkElement) throws {
        guard let share = item.share, let key = pairing.hub?.key, let user = pairing.status?.userID else {
            throw LinkError("Reconnect to the Hub to open this copy.")
        }
        Self.next += 1
        window = Self.next
        self.pairing = pairing
        self.key = key
        self.user = user
        copy = item.id
        sender = share.isOwner && share.ownerID == user ? nil : share.ownerName
        self.root = root
        store = NoodletPlayerStore(session: package.session)
        manifest = package.manifest
        files = package.files
    }

    static func open(item: LinkKeptNoodlet, pairing: HubPairing, package: NoodletExport.Opened, root: FrameworkElement) async throws {
        let player = try NoodletPlayer(item: item, pairing: pairing, package: package, root: root)
        let entry = try player.page.entry(package.manifest.entry)
        let source = NoodletBridge.pageScript("Bridge")
        guard !source.isEmpty else { throw LinkError("The noodlet player scripts are missing.") }
        windows[player.window] = player
        do {
            let personal = await package.session.noodlet.personalStore == true
            guard player.active, !Task.isCancelled else { throw CancellationError() }
            let script = player.page.bridge(source, personal: personal)
            try FileManager.default.createDirectory(at: player.profile, withIntermediateDirectories: false)
            let started = PlayerOpen(player.window, player.manifest.title, player.profile.path, entry, script) { id, kind, request, text in
                guard let kind, let text else { return }
                let event = String(cString: kind), value = String(cString: text)
                MainActor.assumeIsolated { NoodletPlayer.windows[id]?.receive(event, request, value) }
            }
            guard started != 0 else { throw LinkError("Couldn’t start WebView2. Check the WebView2 Runtime installation.") }
        } catch {
            player.finish()
            throw error
        }
    }

    static func reconcile(_ allowed: (HubPairing, UUID) -> Bool) {
        for player in Array(windows.values) where !player.active || !allowed(player.pairing, player.copy) {
            player.close()
        }
    }

    private func close() {
        PlayerClose(window)
        if Self.windows[window] === self { finish() }
    }

    private func finish() {
        Self.windows[window] = nil
        prompts.values.forEach { $0.cancel() }
        network.stop()
        let directory = profile
        Task.detached(priority: .utility) {
            // Chromium subprocesses release locks after the controller closes.
            for delay in [1, 2, 4, 8, 16] {
                try? await Task.sleep(for: .seconds(delay))
                do { try FileManager.default.removeItem(at: directory); return } catch {}
            }
        }
    }

    private func receive(_ event: String, _ request: UInt64, _ text: String) {
        if event == "closed" { finish(); return }
        guard active else { close(); return }
        switch event {
        case "error":
            Task { await Dialog.tell("Couldn’t open noodlet", text, over: root) }
        case "resource":
            Task { await resource(request, text) }
        case "camera":
            Task {
                let declared = manifest.permissions?.contains("camera") == true
                let allow = declared ? await permission("camera") : false
                PlayerCamera(window, request, active && allow ? 1 : 0)
            }
        case "message":
            Task { await message(text) }
        default: break
        }
    }

    private static func preference(_ key: LinkPublicKey, _ user: UUID, _ copy: UUID, _ kind: String) -> String {
        "noodlet.\(key.x963.base64EncodedString()).\(user).\(copy).\(kind)"
    }

    static func permissions(_ copy: UUID, pairing: HubPairing) -> String? {
        guard let key = pairing.hub?.key, let user = pairing.status?.userID else { return nil }
        let choices = ["internet", "camera"].compactMap { kind -> String? in
            guard let allowed = UserDefaults.standard.object(forKey: preference(key, user, copy, kind)) as? Bool else { return nil }
            return kind.capitalized + (allowed ? ": Allowed" : ": Not allowed")
        }
        return choices.isEmpty ? nil : choices.joined(separator: " · ")
    }

    static func internet(_ key: LinkPublicKey, _ user: UUID, _ copy: UUID) -> Bool? {
        UserDefaults.standard.object(forKey: preference(key, user, copy, "internet")) as? Bool
    }

    static func setInternet(_ allowed: Bool, key: LinkPublicKey, user: UUID, copy: UUID) {
        for player in Array(windows.values) where player.copy == copy && player.key == key && player.user == user {
            player.close()
        }
        UserDefaults.standard.set(allowed, forKey: preference(key, user, copy, "internet"))
    }

    static func resetPermissions(_ copy: UUID, pairing: HubPairing) {
        guard let key = pairing.hub?.key, let user = pairing.status?.userID else { return }
        for player in Array(windows.values) where player.copy == copy && player.key == key && player.user == user {
            player.close()
        }
        for kind in ["camera", "internet"] {
            UserDefaults.standard.removeObject(forKey: preference(key, user, copy, kind))
        }
    }

    private func permission(_ kind: String) async -> Bool {
        guard active else { return false }
        if kind == "internet", sender == nil { return true }
        let name = Self.preference(key, user, copy, kind)
        if let saved = UserDefaults.standard.object(forKey: name) as? Bool { return saved }
        if let asking = prompts[kind] { return await asking.value }
        let prior = prompts.values.first
        let asking = Task { @MainActor in
            if let prior { _ = await prior.value }
            guard active, !Task.isCancelled else { return false }
            let internet = kind == "internet"
            let title = internet ? "Allow “\(manifest.title)” from \(sender ?? "") to use the internet?" : "Allow camera access?"
            let message = internet ? "This noodlet can send what you enter to other sites." : "“\(manifest.title)” wants to use your camera."
            let dialog = Dialog.load("""
            <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                           Style="{StaticResource DefaultContentDialogStyle}" Title="\(MessageText.escaped(title))"
                           PrimaryButtonText="Allow" SecondaryButtonText="Don’t Allow" DefaultButton="Secondary">
              <TextBlock TextWrapping="Wrap" Text="\(MessageText.escaped(message))"/>
            </ContentDialog>
            """, over: root)
            let result = await Dialog.show(dialog) {
                self.active && !Task.isCancelled && UserDefaults.standard.object(forKey: name) == nil
            }
            guard active, !Task.isCancelled else { return false }
            if let saved = UserDefaults.standard.object(forKey: name) as? Bool { return saved }
            if result == .primary || result == .secondary { UserDefaults.standard.set(result == .primary, forKey: name) }
            return result == .primary
        }
        prompts[kind] = asking
        defer { prompts[kind] = nil }
        return await asking.value
    }

    private func message(_ text: String) async {
        guard active, let (id, body) = try? page.decode(text) else { return }
        let value = try? await store.handle(body)
        guard active else { return }
        PlayerReply(window, #"{"id":"\#(id.uuidString.lowercased())","ok":\#(value != nil),"value":\#(value ?? "null")}"#)
    }

    private func resource(_ request: UInt64, _ text: String) async {
        var result: (String, Data)?
        defer {
            if active, let (mime, bytes) = result {
                bytes.withUnsafeBytes { PlayerResource(window, request, mime, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(bytes.count)) }
            } else { PlayerResource(window, request, nil, nil, 0) }
        }
        guard active, let url = URL(string: text), url.scheme == "https", let host = url.host else { return }
        if host == page.host {
            guard let name = page.file(url), let bytes = files[name] else { return }
            result = (NoodletPackageSite.mimeType(name), bytes)
            return
        }
        guard !host.hasSuffix(".invalid"), !WebNetwork.isLocalDestination(url),
              await permission("internet"), active,
              let reply = try? await network.fetch(["id": UUID().uuidString, "url": text]),
              let file = reply["file"] as? URL else { return }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let status = reply["status"] as? Int, (200..<300).contains(status),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16 * 1024 * 1024,
              let data = try? Data(contentsOf: file) else { return }
        let headers = reply["headers"] as? [String: String]
        let type = headers?.first { $0.key.lowercased() == "content-type" }?.value ?? NoodletPackageSite.mimeType(url.path)
        result = (type, data)
    }
}
