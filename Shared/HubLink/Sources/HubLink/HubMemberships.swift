// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation

/// Every Hub this device joined, such as its own and a friend's. Each keeps its own folder
/// and key, so Hubs cannot tell they are talking to the same device.
@MainActor @Observable public final class HubMemberships {
    public private(set) var hubs: [HubPairing] = [] {
        didSet {
            for pairing in hubs {
                pairing.setForeground(foreground)
                pairing.routeHistory.setNetwork(network)
            }
            if watching > 0 { updateCheckIns() }
        }
    }
    @ObservationIgnored private var watching = 0
    @ObservationIgnored private var changes: Task<Void, Never>?
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var network: HubRouteHistory.Network = .unknown
    @ObservationIgnored private var checkIns: [ObjectIdentifier: Task<Void, Never>] = [:]
    public private(set) var isJoining = false
    /// The invitation being joined, while it is.
    public private(set) var joining: LinkInvitation?
    public private(set) var joiningRoutes: HubRouteHistory?
    public private(set) var joinError: String?
    /// The invitation of a join that reached no address of its Hub, for working out why.
    public private(set) var unreachableInvitation: LinkInvitation?
    /// An invitation from an opened link, waiting for the person to confirm it.
    public private(set) var offered: LinkInvitation?
    @ObservationIgnored private let save: ((Data, URL) throws -> Void)?
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let deviceName: String
    @ObservationIgnored private var folders: [ObjectIdentifier: URL] = [:]
    @ObservationIgnored private var joinTask: Task<Void, Never>?
    @ObservationIgnored private var joinCancelled = false
    /// Folders of Hubs this device left without telling them yet.
    @ObservationIgnored private var leaving: [URL] = []
    @ObservationIgnored private var sending: Task<Void, Never>?

    public init(directory: URL, deviceName: String, save: ((Data, URL) throws -> Void)? = nil) {
        self.save = save
        self.directory = directory
        self.deviceName = deviceName
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for folder in folders.sorted(by: Self.created) {
            if HubPairing.isLeaving(folder) {
                leaving.append(folder)
                continue
            }
            let pairing = HubPairing(directory: folder, deviceName: deviceName, save: save)
            guard pairing.hub != nil else { continue }
            hubs.append(pairing)
            self.folders[ObjectIdentifier(pairing)] = folder
        }
    }

    /// Joins the invitation's Hub; one already joined is joined again in place. `deviceEndpoints` are this device's own
    /// addresses for it, such as loopback for a Hub on this computer; nil keeps those of a Hub joined again.
    public func join(_ invitationText: String, deviceEndpoints: [LinkEndpoint]? = nil) async {
        guard !isJoining else { return }
        joiningRoutes = nil
        isJoining = true
        defer { isJoining = false }
        let invitation: LinkInvitation
        do {
            invitation = try LinkInvitation(text: invitationText)
        } catch {
            joinError = error.localizedDescription
            unreachableInvitation = nil
            return
        }
        let existing = hubs.first { $0.hub?.key == invitation.hubKey }
        let folder = existing.flatMap { folders[ObjectIdentifier($0)] }
            ?? directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let pairing = existing ?? HubPairing(directory: folder, deviceName: deviceName, save: save)
        pairing.routeHistory.setNetwork(network)
        joiningRoutes = pairing.routeHistory
        joining = invitation
        defer { joining = nil }
        joinCancelled = false
        let task = Task { await pairing.join(invitationText, deviceEndpoints: deviceEndpoints) }
        joinTask = task
        await task.value
        joinTask = nil
        if joinCancelled {
            joinError = nil
            unreachableInvitation = nil
            if existing == nil, pairing.hub == nil { try? FileManager.default.removeItem(at: folder) }
            guard existing == nil, pairing.hub != nil else { return }
            hubs.append(pairing)
            folders[ObjectIdentifier(pairing)] = folder
            return
        }
        if pairing.error == nil { joiningRoutes = nil }
        joinError = pairing.error
        unreachableInvitation = pairing.isUnreachable ? invitation : nil
        guard existing == nil else { return }
        if pairing.hub == nil {
            try? FileManager.default.removeItem(at: folder)
        } else {
            hubs.append(pairing)
            folders[ObjectIdentifier(pairing)] = folder
        }
    }

    /// Holds an opened link's invitation for the person to confirm, since any web page or app can open one.
    public func offer(_ invitationText: String) {
        do {
            offered = try LinkInvitation(text: invitationText)
            joinError = nil
            unreachableInvitation = nil
        } catch {
            offered = nil
            joinError = error.localizedDescription
            unreachableInvitation = nil
        }
    }

    public func declineOffered() { offered = nil }

    /// Leaves the Hub at once and tells it, now or, while it cannot be reached, at a later check-in.
    /// This device's key for it goes once the Hub has heard.
    public func leave(_ pairing: HubPairing) {
        pairing.leave()
        if let folder = folders.removeValue(forKey: ObjectIdentifier(pairing)) { leaving.append(folder) }
        hubs.removeAll { $0 === pairing }
        Task { await sendLeaves() }
    }

    public var hasUnsentLeaves: Bool { !leaving.isEmpty }

    /// Tells the Hubs this device left; those that cannot be reached are told next time.
    public func sendLeaves() async {
        if let sending { return await sending.value }
        let task = Task {
            for folder in leaving where await HubPairing.sendLeave(from: folder) {
                try? FileManager.default.removeItem(at: folder)
                leaving.removeAll { $0 == folder }
            }
        }
        sending = task
        await task.value
        sending = nil
    }

    public func refreshAll() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.sendLeaves() }
            for hub in hubs { group.addTask { await hub.refresh() } }
        }
    }

    /// Only interactive clients look for a better path while one is still working.
    public func setForeground(_ active: Bool) {
        foreground = active
        for hub in hubs { hub.setForeground(active) }
    }

    public func setNetwork(_ kind: HubRouteHistory.Network) {
        network = kind
        for hub in hubs { hub.routeHistory.setNetwork(kind) }
    }

    /// Hosts can also signal a resume from sleep, even when the interface has the same name.
    public func networkChanged() {
        for hub in hubs { hub.pathChanged() }
    }

    /// A slow or absent Hub never holds up another Hub's next check-in.
    private func updateCheckIns() {
        for (id, task) in checkIns where !hubs.contains(where: { ObjectIdentifier($0) == id }) {
            task.cancel()
            checkIns[id] = nil
        }
        for hub in hubs where checkIns[ObjectIdentifier(hub)] == nil {
            checkIns[ObjectIdentifier(hub)] = Task { await hub.stayConnected() }
        }
    }

    public func stayConnected() async {
        watching += 1
        updateCheckIns()
        if changes == nil {
            changes = Task {
                for await path in HubNetworkChanges.live() {
                    guard !Task.isCancelled else { break }
                    setNetwork(path.kind)
                    if path.changed { networkChanged() }
                }
            }
        }
        defer {
            watching -= 1
            if watching == 0 {
                changes?.cancel()
                changes = nil
                for task in checkIns.values { task.cancel() }
                checkIns.removeAll()
            }
        }
        while !Task.isCancelled {
            await sendLeaves()
            try? await Task.sleep(for: HubPairing.checkInInterval)
        }
    }

    /// Gives up on the join under way; it ends without a problem to show.
    public func cancelJoin() {
        joinCancelled = true
        joinTask?.cancel()
    }

    public func clearJoinError() {
        joiningRoutes = nil
        joinError = nil
        unreachableInvitation = nil
    }

    private static func created(_ lhs: URL, _ rhs: URL) -> Bool {
        let date = { (url: URL) in (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
        return (date(lhs), lhs.lastPathComponent) < (date(rhs), rhs.lastPathComponent)
    }
}
