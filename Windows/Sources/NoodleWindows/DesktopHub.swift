// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubLink
import NoodleCore
import NoodleRuntime
import Observation

/// Hosts the same workspace the window uses. HubCore owns pairing, authentication,
/// message delivery and access checks, just as it does on the Mac and in noodled.
@MainActor @Observable final class DesktopHub {
    let access: HubAccess
    private let repository: WorkspaceRepository
    private let bots: HubBots
    private let connections: HubConnections
    private(set) var link: HubLinkService?
    private(set) var allowed = Organisation.allows(.hubHosting)
    private var enabledKey: String { "DesktopHub.enabled." + repository.rootURL.standardizedFileURL.path }
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var detach: (() -> Void)?
    @ObservationIgnored private var opening: Task<Void, Never>?

    init(repository: WorkspaceRepository, access: HubAccess, bots: HubBots, connections: HubConnections) {
        self.repository = repository
        self.access = access
        self.bots = bots
        self.connections = connections
    }

    func restore() {
        observer = NotificationCenter.default.addObserver(forName: Organisation.didChangeNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPolicy() }
        }
        applyPolicy()
    }

    func setEnabled(_ enabled: Bool) {
        guard !enabled || Organisation.allows(.hubHosting) else { return }
        UserDefaults.standard.set(enabled, forKey: enabledKey)
        UserDefaults.standard.synchronize()
        applyPolicy()
    }

    func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        stop()
    }

    private func applyPolicy() {
        allowed = Organisation.allows(.hubHosting)
        guard allowed, UserDefaults.standard.bool(forKey: enabledKey) else { return stop() }
        guard link == nil, opening == nil else { return }
        opening = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let service = self.makeLink()
            self.link = service
            await service.start()
            guard !Task.isCancelled else { return }
            self.opening = nil
        }
    }

    private func stop() {
        opening?.cancel()
        opening = nil
        link?.stop()
        // Drop the service and its unused invitations. The key and paired devices persist.
        link = nil
        detach?()
        detach = nil
    }

    private func makeLink() -> HubLinkService {
        let directory = repository.rootURL.appendingPathComponent("Link", isDirectory: true)
        let refresh = bots.onChange, signedIn = connections.onSignInEnded
        let closed = bots.onClosed, hostChange = bots.onHostChange, connected = bots.isHostConnected
        let changed = connections.onChanged
        let service = HubLinkService(
            hubName: HubSource.deviceName, directory: directory, access: access,
            profiles: HarnessProfilesController(store: repository.harnessProfiles),
            bots: bots, connections: connections, port: LinkEndpoint.defaultPort + 2,
            listen: QUICListener.listen(certificates: directory.appendingPathComponent("Certificates", isDirectory: true)),
            network: nil
        )
        // HubLinkService installs its own hooks. Both the window and paired devices need
        // updates, including when a tool sign-in completes. Restore the originals on close.
        let push = bots.onChange, notify = connections.onSignInEnded
        bots.onChange = { user, event in
            push?(user, event)
            refresh?(user, event)
        }
        connections.onSignInEnded = { user in
            notify?(user)
            signedIn?(user)
        }
        detach = { [bots, connections] in
            bots.onChange = refresh
            bots.onClosed = closed
            bots.onHostChange = hostChange
            bots.isHostConnected = connected
            connections.onChanged = changed
            connections.onSignInEnded = signedIn
        }
        return service
    }
}
