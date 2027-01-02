// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodletRuntime

extension HubChats {
    private var saveRoot: URL? {
        guard let key = pairing.hub?.key, let user = pairing.status?.userID else { return nil }
        return pairing.directory.appendingPathComponent("Noodlet Saves")
            .appendingPathComponent(NoodletIndex.sha256(key.x963)).appendingPathComponent(user.uuidString, isDirectory: true)
    }

    private func saves(at folder: URL) -> NoodletSaves {
        if let store = localStores[folder] { return store }
        let store = NoodletSaves(folder: folder, changed: { [weak self] status in
            Task { @MainActor in self?.saveStatus[folder] = status }
        })
        localStores[folder] = store
        return store
    }

    var hasExpiredSaves: Bool {
        saveStatus.contains { $0.key.deletingLastPathComponent().path == saveRoot?.path && $0.value.expired }
    }

    func dismissExpiredSaves() {
        for (folder, status) in saveStatus where status.expired && folder.deletingLastPathComponent().path == saveRoot?.path {
            let store = saves(at: folder)
            Task { try? await store.acknowledgeExpiry() }
        }
    }

    func saveNotice(_ id: UUID) -> String? {
        guard let root = saveRoot, let status = saveStatus[root.appendingPathComponent(id.uuidString, isDirectory: true)],
              status.waiting else { return nil }
        if let problem = status.problem { return "Saved only here. " + problem }
        return "Saved here. Waiting to sync"
    }

    func revokeSharedCopy(_ id: UUID) {
        if let hub = pairing.hub?.key.x963, let person = pairing.status?.userID {
            NoodletInternetConsent().revoke(.init(hub: hub, person: person, id: id))
        }
        if let person = pairing.status?.userID { NoodletGrants(person: person).revoke(id) }
        let cache = NoodletCache(root: noodletCache)
        let local = saveRoot.map { root in
            let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
            let local = saves(at: folder)
            localStores.removeValue(forKey: folder)
            saveStatus.removeValue(forKey: folder)
            return local
        }
        Task {
            await local?.revoke()
            try? await NoodletDownload.discard(id, from: cache)
        }
    }

    func forgetSaves() {
        if let hub = pairing.hub?.key.x963, let person = pairing.status?.userID {
            NoodletInternetConsent().revoke(hub: hub, person: person)
        }
        library.forgetShares()
        let all = localStores.values, directory = pairing.directory.appendingPathComponent("Noodlet Saves")
        localStores.removeAll()
        saveStatus.removeAll()
        Task {
            for store in all { await store.revoke() }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func link(_ id: UUID, root: URL?, listed: Bool,
                      session: @escaping @Sendable () async throws -> LinkNoodletSession) -> NoodletDataLink {
        NoodletDataLink(id: id, connected: { [weak self] in
            guard let self, self.pairing.hub != nil, self.saveRoot == root, self.offersNoodlets,
                  !self.library.streamsOnly(id), !listed || self.library.noodlets.contains(where: { $0.id == id }) else {
                throw AppletError("Access to this noodlet ended.")
            }
            return !listed || (self.isConnected && self.library.unavailable != true)
        }, session: session)
    }

    func phoneStore(_ opening: NoodletOpening) async throws -> PhoneNoodletStore {
        let id = opening.id, root = saveRoot
        guard !library.streamsOnly(id) else { throw AppletError(LiveItem.needsPion) }
        let listed = library.noodlets.contains { $0.id == id }
        let link = link(id, root: root, listed: listed) { try await opening.session() }
        let local = listed ? root.map { saves(at: $0.appendingPathComponent(id.uuidString, isDirectory: true)) } : nil
        let personal: Bool
        let ready = try await local?.readyOffline() == true
        if opening.installed == nil || !ready {
            if !isConnected && opening.installed != nil { throw NoodletSaves.needsConnection }
            let grant: LinkNoodlet
            do { grant = try await opening.session().noodlet }
            catch let error as LinkError where error.isUnreachable { throw NoodletSaves.needsConnection }
            try await local?.granted(grant)
            try await local?.prepare(using: link)
            personal = grant.personalStore == true
            Task { await local?.resume(using: link) }
        } else {
            personal = try await local?.personalStore() == true
        }
        return PhoneNoodletStore(supportsPersonalStore: personal, link: link, saves: local)
    }

    /// Relaunch also visits unopened items. A failed listing never hides or deletes a save.
    func recoverSaves(reconnected: Bool) async {
        guard let root = saveRoot else { return }
        let ids = await Task.detached {
            ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).compactMap(UUID.init(uuidString:))
        }.value
        for id in ids {
            guard root == saveRoot else { return }
            let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
            let local = saves(at: folder)
            if library.streamsOnly(id) {
                localStores.removeValue(forKey: folder)
                await local.revoke()
                continue
            }
            try? await local.expire()
            guard reconnected, offersNoodlets, root == saveRoot,
                  NoodletSaves.authoritative(unavailable: library.unavailable, disabled: library.disabled, empty: library.noodlets.isEmpty) else { continue }
            guard library.noodlets.contains(where: { $0.id == id }) else {
                localStores.removeValue(forKey: folder)
                try? await local.hide()
                continue
            }
            let link = link(id, root: root, listed: true) { [pairing] in
                try await pairing.openNoodlet(.own(.noodlet(id)))
            }
            Task { await local.resume(using: link) }
        }
    }
}
